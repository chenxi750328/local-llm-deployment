#!/usr/bin/env bash
echo "=== 内核对 MemAvailable 的定义（Linux Documentation）==="
DOC=/usr/src/linux-headers-$(uname -r)/Documentation/filesystems/proc.rst
if [ -f "$DOC" ]; then grep -A6 -i "MemAvailable" "$DOC" | head -20; else
  find /usr/share/doc /usr/src -name "proc.rst" -o -name "proc.txt" 2>/dev/null | head -2
  grep -rA6 -i "MemAvailable" /usr/share/doc/linux-doc* 2>/dev/null | head -20
  echo "(本机没装内核文档，用 man 页)"
  man 5 proc 2>/dev/null | grep -A6 -i "MemAvailable" | head -20
fi
echo
echo "=== 权威定义（摘自内核源，供对照）==="
cat <<'EOF'
MemAvailable: An estimate of how much memory is available for starting new
              applications, WITHOUT SWAPPING.
              (estimate = MemFree - low watermark + reclaimable page cache + reclaimable slab)
EOF
echo
echo "=== 实测：MemAvailable 与 SwapFree 是两个独立字段 ==="
awk '/^MemAvailable|^MemFree|^SwapTotal|^SwapFree/ {printf "%-14s %10.1f MiB\n", $1, $2/1024}' /proc/meminfo
echo
echo "=== free 的输出结构（第7列=available，第3行=swap，互不相干）==="
free -m
echo
echo "=== 关键实测：引擎被换出了多少（停放快照/专家在不在 swap 里）==="
for p in $(pgrep -f 'engine/strata'); do
  printf "pid %-8s " "$p"
  grep -E "VmRSS|VmSwap" /proc/$p/status 2>/dev/null | tr '\n' ' '
  echo
done
echo
echo "=== 当前停放状态 ==="
grep -aE "conversation cache: (parked|restored)" /home/cx/src/Strata/strata-q2_0.log | tail -3
