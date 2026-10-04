#!/usr/bin/env bash
# 在“当前这一次启动”的引擎上直接跑 2 路 256K，不重启，尽量保住满驻留状态。
set -u
LOG=/home/cx/src/Strata/strata-q2_0.log
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
OUT=${OUT:-/tmp/full-residency}
mkdir -p "$OUT"

echo "=== 当前驻留状态 ==="
grep -E 'resident RAM mode|lendable slots|file arena' "$LOG" | tail -3 | sed 's/^/  /'
echo "  MemAvailable=$(awk '/MemAvailable/{printf "%.2f GiB", $2/1048576}' /proc/meminfo)"
ENG=$(pgrep -f "engine/strata --serve" | head -1)
awk '/^[0-9a-f]/{h=$0} /^Rss:/{if (h ~ /strata-conv/) print "  arena Rss "$2" kB"}' /proc/$ENG/smaps

BEFORE=$(wc -l < "$LOG")
echo
echo "=== 2 路 254000 tokens × 3 轮 ==="
date
MULTILANE_OUT="$OUT/results.json" python3 "$HARNESS" --tokens 254000 --lanes 2 --rounds 3 | tee "$OUT/harness.txt"
tail -n +$((BEFORE+1)) "$LOG" > "$OUT/engine.txt"

echo
echo "=== 引擎侧记录 ==="
grep -E "conversation cache|prompt [0-9]+ tokens =|resident RAM:" "$OUT/engine.txt" | sed 's/^strata serve: /  /'
echo
echo "=== 汇总 ==="
echo "  restore: $(grep -c 'restored' "$OUT/engine.txt") 次  拒绝停放: $(grep -c 'skip parking' "$OUT/engine.txt") 次"
grep -oE "evictions=[0-9]+" "$OUT/engine.txt" | sort -u | sed 's/^/  /'
grep -oE "restored [0-9]+ tokens \(checkpoint\) in [0-9.]+ ms" "$OUT/engine.txt" | sed 's/^/  /'
grep -oE "prompt [0-9]+ tokens = [0-9]+ reused \+ [0-9]+ read in [0-9]+ ms \([0-9.]+ tok/s\)" "$OUT/engine.txt" | sed 's/^/  /'
