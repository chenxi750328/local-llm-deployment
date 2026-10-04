#!/usr/bin/env bash
# 决定性实验：满驻留 + 提高脏页阈值，停放是否仍被迫落盘？
# 若写量不变，则回写是“内存不够”的必然，而非阈值造成。
set -u
DEV=sdd
LOG=/home/cx/src/Strata/strata-q2_0.log
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
OUT=${OUT:-/tmp/wear-raise-$(date +%s)}
mkdir -p "$OUT"

get_w() { awk '{print $7}' /sys/block/$DEV/stat; }
restore_limits() { sysctl -qw vm.dirty_background_ratio=10 vm.dirty_ratio=20; }
trap restore_limits EXIT

echo "=== 提高脏页阈值（16 GiB / 24 GiB）==="
sysctl -qw vm.dirty_background_bytes=17179869184
sysctl -qw vm.dirty_bytes=25769803776
sysctl vm.dirty_background_bytes vm.dirty_bytes

echo
echo "=== 重启取得满驻留 ==="
systemctl stop strata >/dev/null 2>&1; sleep 8
systemctl start strata
for i in $(seq 1 150); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)" = "200" ] && break
  sleep 2
done
grep -E 'resident RAM mode' "$LOG" | tail -1 | sed 's/^/  /'
sleep 3
W0=$(get_w)
echo "  起始 write_sectors=$W0  MemAvailable=$(awk '/MemAvailable/{printf "%.2f GiB", $2/1048576}' /proc/meminfo)"

BEFORE=$(wc -l < "$LOG")
echo
echo "=== 2 路 256K × 2 轮 ==="
MULTILANE_OUT="$OUT/results.json" python3 "$HARNESS" --tokens 254000 --lanes 2 --rounds 2 | tee "$OUT/harness.txt"
W1=$(get_w)
tail -n +$((BEFORE+1)) "$LOG" > "$OUT/engine.txt"

echo
echo "=== 结果 ==="
awk -v w0="$W0" -v w1="$W1" 'BEGIN{printf "  设备写入增量: %.3f GiB\n", (w1-w0)*512/1073741824}'
grep -oE "parked [0-9]+ tokens in [0-9.]+ ms; parked=[0-9]+ bytes=[0-9]+ evictions=[0-9]+" "$OUT/engine.txt" | sed 's/^/  /'
grep -oE "restored [0-9]+ tokens \(checkpoint\) in [0-9.]+ ms" "$OUT/engine.txt" | sed 's/^/  /'
echo "  对照（默认阈值，同形状）: 8.264 GiB"
echo "  明细: $OUT"
