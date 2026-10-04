#!/usr/bin/env bash
# 3 路 256K：验证多路并发在满驻留下依然 100% 命中、0 驱逐，并找出停放容量边界。
set -u
LOG=/home/cx/src/Strata/strata-q2_0.log
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
LANES=${LANES:-3}
OUT=${OUT:-/tmp/lanes-$(date +%s)}
mkdir -p "$OUT"

grep -E 'resident RAM mode|lendable slots' "$LOG" | tail -2 | sed 's/^/  /'

BEFORE=$(wc -l < "$LOG")
date
MULTILANE_OUT="$OUT/results.json" python3 "$HARNESS" --tokens 254000 --lanes "$LANES" --rounds 3 | tee "$OUT/harness.txt"
tail -n +$((BEFORE+1)) "$LOG" > "$OUT/engine.txt"

echo
echo "=== 引擎侧记录 ==="
grep -E "conversation cache|prompt [0-9]+ tokens =|resident RAM:" "$OUT/engine.txt" | sed 's/^strata serve: /  /'
echo
echo "=== 汇总 ==="
echo "  restore=$(grep -c 'restored' "$OUT/engine.txt")  拒绝停放=$(grep -c 'skip parking' "$OUT/engine.txt")"
grep -oE "evictions=[0-9]+" "$OUT/engine.txt" | sort | uniq -c | sed 's/^/  /'
grep -oE "restored [0-9]+ tokens \(checkpoint\) in [0-9.]+ ms" "$OUT/engine.txt" | sed 's/^/  /'
grep -oE "prompt [0-9]+ tokens = [0-9]+ reused \+ [0-9]+ read in [0-9]+ ms \([0-9.]+ tok/s\)" "$OUT/engine.txt" | sed 's/^/  /'
echo "  明细: $OUT"
