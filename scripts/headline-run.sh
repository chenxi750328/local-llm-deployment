#!/usr/bin/env bash
# Headline run: alternate several 256K lanes so every switch is served from the
# conversation cache (100% prefix reuse) while the experts stay in RAM.
#
# Residency at boot is a function of the RAM the engine can see at the moment it
# pins the complement, so it drifts with whatever else the VM is doing.  The
# earlier version kept restarting until it hit exactly 2983/2983 and, when it
# never did, silently measured the *last* (worst) boot - which is why it reported
# 872 tok/s.  This one accepts the first boot at or above the goal's bar
# (22.46 GiB resident) and stops there, so the measurement matches the best
# engine the machine can give, and it reports the residency it measured.
#
#   LANES=2 ROUNDS=3 TOKENS=254000 ./headline-run.sh
set -u
SRC=/home/cx/src/Strata
LOG=$SRC/strata-q2_0.log
ARENA=${ARENA:-/home/cx/strata-data/conv-cache}
PROFILE=$SRC/data/expert-profile.bin
PRISTINE=/tmp/expert-profile.pristine.bin
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
LANES=${LANES:-2}
ROUNDS=${ROUNDS:-3}
TOKENS=${TOKENS:-254000}
ATTEMPTS=${ATTEMPTS:-8}
# The goal's bar: "22.46+ GiB resident".  22.70 GiB is the whole complement
# (2983 of 2983 lendable slots); anything at or above the bar is a valid run.
ACCEPT_GIB=${ACCEPT_GIB:-22.46}
OUT=${OUT:-/tmp/headline-l${LANES}}
mkdir -p "$OUT"
[ -f "$PRISTINE" ] || cp "$PROFILE" "$PRISTINE"

# make sure the arena arm is the configured one
python3 - "$SRC/strata-q2_0.json" "$ARENA" <<'PY'
import json, sys
path, arena = sys.argv[1], sys.argv[2]
d = json.load(open(path)); args = d["args"]; flag = "--conversation-cache-file"
while flag in args:
    i = args.index(flag); del args[i:i+2]
at = args.index("--conversation-cache-min-free-mib") + 2
args[at:at] = [flag, arena]
json.dump(d, open(path, "w"), indent=2)
print("arena arm configured")
PY

echo
echo "=== 重启直到驻留 >= ${ACCEPT_GIB} GiB（最多 $ATTEMPTS 次） ==="
BEST=0
BEST_SLOTS=0
for attempt in $(seq 1 "$ATTEMPTS"); do
  systemctl stop strata >/dev/null 2>&1
  pkill -f 'engine/strata --serve' >/dev/null 2>&1
  cp "$PRISTINE" "$PROFILE"
  sync; echo 3 > /proc/sys/vm/drop_caches; sleep 6
  BOOT_FROM=$(wc -l < "$LOG")
  systemctl start strata
  for i in $(seq 1 150); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)" = "200" ] && break
    sleep 2
  done
  TAIL=$(tail -n +$((BOOT_FROM+1)) "$LOG")
  GIB=$(echo "$TAIL" | grep -oE 'resident RAM mode: [0-9.]+ GiB' | tail -1 | grep -oE '[0-9.]+')
  SLOTS=$(echo "$TAIL" | grep -oE '^FileExpertSource: [0-9]+ of' | tail -1 | grep -oE '[0-9]+')
  echo "  尝试 $attempt: resident=${GIB:-?} GiB  slots=${SLOTS:-?}  $(awk '/MemAvailable/{printf "MemAvailable=%.2f GiB", $2/1048576}' /proc/meminfo)"
  if [ -n "${GIB:-}" ]; then
    awk -v a="$GIB" -v b="$BEST" 'BEGIN{exit !(a>b)}' && { BEST=$GIB; BEST_SLOTS=${SLOTS:-0}; }
    awk -v a="$GIB" -v b="$ACCEPT_GIB" 'BEGIN{exit !(a>=b)}' && { echo "  -> 达标，采用本次"; break; }
  fi
done
echo "  最高驻留: ${BEST} GiB (slots=${BEST_SLOTS})；本次采用 ${GIB:-?} GiB / ${SLOTS:-?} slots"
grep -E "file arena|resident RAM mode" "$LOG" | tail -2

echo
echo "=== ${LANES} 路 ${TOKENS} 完整测试（${ROUNDS} 轮） ==="
date
BEFORE=$(wc -l < "$LOG")
MULTILANE_OUT="$OUT/results.json" python3 "$HARNESS" --tokens "$TOKENS" --lanes "$LANES" --rounds "$ROUNDS" | tee "$OUT/harness.txt"
tail -n +$((BEFORE+1)) "$LOG" > "$OUT/engine.txt"

echo
echo "=== 每个请求的引擎侧记录 ==="
grep -E "conversation cache|prompt [0-9]+ tokens =|resident RAM:" "$OUT/engine.txt" | sed 's/^strata serve: /  /'

echo
echo "=== 汇总 ==="
echo "  驻留: ${GIB:-?} GiB / slots=${SLOTS:-?}"
echo "  restore: $(grep -c 'restored' "$OUT/engine.txt") 次，拒绝停放: $(grep -c 'skip parking' "$OUT/engine.txt") 次"
grep -oE "evictions=[0-9]+" "$OUT/engine.txt" | sort -u | sed 's/^/  /'
grep -oE "bytes=[0-9]+" "$OUT/engine.txt" | tail -1 | sed 's/^/  停放总量 /'
echo "  恢复耗时:"; grep -oE "restored [0-9]+ tokens \(checkpoint\) in [0-9.]+ ms" "$OUT/engine.txt" | sed 's/^/    /'
echo "  内存:"; free -g | sed -n 2p | sed 's/^/    /'
ENG=$(pgrep -f "engine/strata --serve" | head -1)
awk '/^[0-9a-f]/{h=$0} /^Rss:/{if (h ~ /strata-conv/) print "    arena Rss "$2" kB"}' /proc/$ENG/smaps
df -h /home/cx | tail -1 | sed 's/^/    /'
