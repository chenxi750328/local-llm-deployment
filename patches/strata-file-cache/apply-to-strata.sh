#!/usr/bin/env bash
#
# One-shot reapply: put the NVMe file-backed conversation cache back on a machine.
#
#   bash apply-to-strata.sh [--arena-dir DIR] [--skip-tests] [--no-restart]
#
# What it does, in order:
#   1. applies strata-file-cache.patch to the Strata checkout
#   2. ensures the systemd unit exports STRATA_RESIDENT_HEADROOM_GIB=4
#   3. ensures the engine config passes --conversation-cache-file <arena dir>
#   4. configures + builds (strata + the conversation test family)
#   5. deploys build/strata to engine/strata (that is what the unit runs)
#   6. restarts the service and reports residency + arena status
#   7. runs the conversation test family
#
# Why each piece:
#   * ConversationArena  - a sparse, unlinked file on the NVMe (4096-byte chunks,
#     first-fit coalescing, FALLOC_FL_PUNCH_HOLE on release) that a parked KV
#     snapshot is mmap'd from.  Snapshots leave RAM, so the experts keep it.
#   * ConversationBuffer - its segment backend carves from the arena when one is
#     open, and falls back to operator new otherwise; every buffer invariant
#     (zero-cost append, non-relocating addresses, deep copy) is preserved.
#   * generate.cpp       - opens the arena from --conversation-cache-file and, when
#     it is open, sizes the admission check from free DISK (statvfs) instead of
#     MemAvailable, since the snapshot no longer lives in RAM.
#   * headroom 4 GiB     - with snapshots on disk the engine no longer needs the
#     RAM slack a parked conversation used to want, but the runtime still does.
#
set -u

ARENA_DIR=${ARENA_DIR:-/home/cx/strata-data/conv-cache}
SRC=${SRC:-/home/cx/src/Strata}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PATCH="$HERE/strata-file-cache.patch"
SKIP_TESTS=0
NO_RESTART=0

while [ $# -gt 0 ]; do
  case "$1" in
    --arena-dir) ARENA_DIR=$2; shift 2 ;;
    --src)       SRC=$2; shift 2 ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --no-restart) NO_RESTART=1; shift ;;
    -h|--help) sed -n '2,25p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

say() { printf '\n=== %s ===\n' "$*"; }
die() { printf 'FAILED: %s\n' "$*" >&2; exit 1; }

[ -f "$PATCH" ] || die "patch not found: $PATCH"
[ -d "$SRC/.git" ] || die "$SRC is not a git checkout"

say "1/7 应用代码补丁"
cd "$SRC" || die "cannot enter $SRC"
if git apply --check --reverse "$PATCH" >/dev/null 2>&1; then
  echo "补丁已经在树里，跳过"
else
  git apply --check "$PATCH" || die "补丁无法干净应用（工作树可能已改动）"
  git apply "$PATCH" || die "git apply 失败"
  echo "已应用 $PATCH"
fi

say "2/7 systemd 单元：STRATA_RESIDENT_HEADROOM_GIB=4"
UNIT=$(systemctl show strata -p FragmentPath --value 2>/dev/null)
[ -n "$UNIT" ] && [ -f "$UNIT" ] || die "找不到 strata.service（systemctl show 未给出 FragmentPath）"
if grep -q 'STRATA_RESIDENT_HEADROOM_GIB' "$UNIT"; then
  sed -i -E 's/STRATA_RESIDENT_HEADROOM_GIB=[0-9.]+/STRATA_RESIDENT_HEADROOM_GIB=4/' "$UNIT"
  echo "已确保 $UNIT 中为 4"
else
  sed -i -E "s|^Environment=HOME=/home/cx$|Environment=HOME=/home/cx STRATA_RESIDENT_HEADROOM_GIB=4|" "$UNIT"
  grep -q 'STRATA_RESIDENT_HEADROOM_GIB' "$UNIT" || die "无法写入 $UNIT"
  echo "已向 $UNIT 增加 STRATA_RESIDENT_HEADROOM_GIB=4"
fi
systemctl daemon-reload

say "3/7 引擎配置：--conversation-cache-file"
mkdir -p "$ARENA_DIR"
CFG=$(python3 - "$SRC/strata-q2_0.json" "$ARENA_DIR" <<'PY'
import json, sys
path, arena = sys.argv[1], sys.argv[2]
d = json.load(open(path)); args = d["args"]; flag = "--conversation-cache-file"
while flag in args:
    i = args.index(flag); del args[i:i+2]
anchor = "--conversation-cache-min-free-mib"
at = args.index(anchor) + 2 if anchor in args else len(args)
args[at:at] = [flag, arena]
json.dump(d, open(path, "w"), indent=2)
print(path)
PY
) || die "配置改写失败"
echo "已写入 $CFG （arena=$ARENA_DIR）"

say "4/7 配置 + 编译"
cmake -S . -B build -G Ninja -DSTRATA_BUILD_TESTS=ON -DSTRATA_BUILD_CONVERSATION_TESTS=ON >/tmp/strata-cfg.log 2>&1 \
  || { tail -20 /tmp/strata-cfg.log; die "cmake 配置失败"; }
ninja -C build strata \
      conversation_arena_test conversation_cache_test conversation_memory_test \
      conversation_transfer_test conversation_validation_test conversation_snapshot_test \
  >/tmp/strata-build.log 2>&1 || { tail -30 /tmp/strata-build.log; die "编译失败"; }
tail -3 /tmp/strata-build.log
[ -x build/strata ] || die "build/strata 未生成"

say "5/7 部属到 engine/strata"
install -m 755 build/strata engine/strata
md5sum build/strata engine/strata

if [ "$NO_RESTART" -eq 1 ]; then
  say "跳过重启（--no-restart）"
  exit 0
fi

say "6/7 重启并检查"
BEFORE=$(wc -l < "$SRC/strata-q2_0.log" 2>/dev/null || echo 0)
systemctl restart strata
for i in $(seq 1 150); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)" = "200" ] && break
  sleep 2
done
tail -n +$((BEFORE+1)) "$SRC/strata-q2_0.log" | grep -E 'file arena|resident RAM mode|lendable slots' | sed 's/^/  /'
echo "  MemAvailable: $(awk '/MemAvailable/{printf "%.2f GiB", $2/1048576}' /proc/meminfo)"

if [ "$SKIP_TESTS" -eq 0 ]; then
  say "7/7 会话测试族回归"
  TESTDIR=/tmp/strata-arena-regression
  mkdir -p "$TESTDIR"
  FAILED=0
  for t in conversation_arena_test conversation_cache_test conversation_memory_test \
           conversation_transfer_test conversation_validation_test conversation_snapshot_test; do
    out=$(STRATA_ARENA_TEST_DIR="$TESTDIR" "./build/$t" 2>&1); code=$?
    if [ "$code" -eq 0 ]; then
      echo "  $t  PASS  $(printf '%s' "$out" | grep -iE 'checks passed' | tail -1)"
    elif [ "$code" -eq 77 ]; then
      echo "  $t  SKIP"
    else
      echo "  $t  FAIL(exit=$code)"; printf '%s\n' "$out" | tail -20; FAILED=1
    fi
  done
  [ "$FAILED" -eq 0 ] || die "会话测试族有失败"
else
  say "跳过测试（--skip-tests）"
fi

say "完成"
echo "会话缓存停放在 NVMe：$ARENA_DIR"
echo "观测：curl 两路 256K 会话，每次切换应 hit cache_n≈255k、只 read 33 tokens、无 eviction。"
