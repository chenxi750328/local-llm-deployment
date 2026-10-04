#!/usr/bin/env bash
# Sync the staged Strata patch into the working tree, rebuild, run the
# conversation test family. Used as the dev loop and as the basis of the
# one-shot reapply script.
set -u
SRC=/home/cx/src/Strata
STAGE="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache"
ARENA_DIR=${STRATA_ARENA_TEST_DIR:-/home/cx/strata-data/conv-cache}

echo "=== 同步暂存文件 -> $SRC ==="
while IFS= read -r f; do
  rel=${f#"$STAGE"/}
  mkdir -p "$SRC/$(dirname "$rel")"
  cp -v "$f" "$SRC/$rel"
done < <(cd "$STAGE" && find include src -type f \( -name '*.hpp' -o -name '*.cpp' \) | sed "s|^|$STAGE/|")

cd "$SRC" || exit 1
echo
echo "=== 配置 ==="
cmake -S . -B build -G Ninja -DSTRATA_BUILD_TESTS=ON -DSTRATA_BUILD_CONVERSATION_TESTS=ON >/tmp/cfg.log 2>&1
echo "CFG_EXIT=$?"; tail -2 /tmp/cfg.log

echo
echo "=== 编译 ==="
TARGETS="strata conversation_arena_test conversation_cache_test conversation_memory_test conversation_transfer_test conversation_validation_test conversation_snapshot_test"
ninja -C build $TARGETS 2>&1 | tail -30
NINJA=${PIPESTATUS[0]}
echo "NINJA_EXIT=$NINJA"
[ "$NINJA" -ne 0 ] && exit 1

echo
echo "=== 运行会话测试族 ==="
mkdir -p "$ARENA_DIR"
FAILED=0
for t in conversation_arena_test conversation_cache_test conversation_memory_test conversation_transfer_test conversation_validation_test conversation_snapshot_test; do
  [ -x "build/$t" ] || { echo "--- $t (未构建)"; continue; }
  out=$(cd "$SRC" && STRATA_ARENA_TEST_DIR="$ARENA_DIR" "./build/$t" 2>&1)
  code=$?
  if [ "$code" -eq 0 ]; then
    echo "--- $t  PASS  $(echo "$out" | grep -E 'checks passed|PASS' | tail -1)"
  elif [ "$code" -eq 77 ]; then
    echo "--- $t  SKIP  $(echo "$out" | tail -1)"
  else
    echo "--- $t  FAIL(exit=$code)"
    echo "$out" | tail -20
    FAILED=1
  fi
done
echo "TESTS_FAILED=$FAILED"
exit $FAILED
