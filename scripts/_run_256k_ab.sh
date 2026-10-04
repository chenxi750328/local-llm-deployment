#!/usr/bin/env bash
# Run the multilane harness and show the engine-side parking/restore lines it caused.
set -u
LOG=/home/cx/src/Strata/strata-q2_0.log
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
BEFORE=$(wc -l < "$LOG")
echo "=== 运行前日志行数 $BEFORE ==="
date
echo
python3 "$HARNESS" --tokens "${1:-254000}" --lanes 2 --rounds 3
echo
echo "=== 引擎侧日志（本次新增）==="
tail -n +$((BEFORE+1)) "$LOG" | grep -E "conversation cache|prompt [0-9]+ tokens|resident RAM:" | head -40
echo
echo "=== 内存 / arena 现状 ==="
free -g | head -2
ENG=$(pgrep -f "engine/strata --serve" | head -1)
awk '/^[0-9a-f]/{h=$0} /^Size:/{if (h ~ /strata-conv/) print "arena: Size "$2" kB | "h}' /proc/$ENG/smaps
awk '/^[0-9a-f]/{h=$0} /^Rss:/{if (h ~ /strata-conv/) print "arena: Rss  "$2" kB"}' /proc/$ENG/smaps
df -h /home/cx | tail -1
