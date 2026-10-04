#!/usr/bin/env bash
SRC=/home/cx/src/Strata
echo "=== help 里 lend / resident 相关开关 ==="
"$SRC/engine/strata" --help 2>&1 | grep -i -B1 -A4 -E "lend|resident" | head -50
echo
echo "=== 日志里引擎自报的启动 INFO（含 parking 参数）==="
grep -aE "context=|conversation_cache" "$SRC/strata-q2_0.log" | head -5
echo "(若空，看服务日志)"
grep -aE "context=|conversation_cache" /home/cx/strata-data/logs/*.log 2>/dev/null | tail -3
echo
echo "=== 当前可停放额度估算 ==="
free -m | awk 'NR==2{printf "MemAvailable=%d MiB, 地板1536 -> 可停 %d MiB\n",$7,$7-1536}'
echo
echo "=== 已停放快照字节（最近 3 条）==="
grep -aE "conversation cache: parked" "$SRC/strata-q2_0.log" | tail -3
