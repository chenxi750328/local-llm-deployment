#!/usr/bin/env bash
set -u
SRC=/home/cx/src/Strata
LOG=$SRC/strata-q2_0.log
echo "=== 诊断：引擎内存形态 ==="
ENG=$(pgrep -f 'engine/strata --serve' | head -1)
echo "engine pid=$ENG"
grep -E "VmRSS|VmLck|VmSwap|VmPin" /proc/$ENG/status 2>/dev/null
echo "--- smaps_rollup"
grep -E "Rss|Shared_Clean|Shared_Dirty|Private_Clean|Private_Dirty|Swap" /proc/$ENG/smaps_rollup 2>/dev/null
echo "--- /dev/shm"
df -h /dev/shm 2>/dev/null
echo "--- free"
free -m
echo
echo "=== 启动决策行里有没有 parking 参数 ==="
grep -aE "conversation|parking|INFO " "$LOG" | head -10
echo "--- 全日志行数：$(wc -l < "$LOG")"
echo
echo "=== 双路 A/B ==="
python3 /mnt/d/work/AI\ PROGRAME/CURSORT1/scripts/_ab_strata_parking.py 12000 2>&1
