#!/usr/bin/env bash
# 磨损实测：一次完整的停放/恢复周期，盘上到底写了多少、读了多少、多快。
set -u
DEV=sdd
LOG=/home/cx/src/Strata/strata-q2_0.log
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
OUT=${OUT:-/tmp/wear-$(date +%s)}
mkdir -p "$OUT"

echo "=== 盘型号 ==="
lsblk -dno NAME,MODEL,SIZE /dev/$DEV 2>/dev/null || true
cat /sys/block/$DEV/queue/rotational 2>/dev/null | sed 's/^/  rotational=/'

# /sys/block/X/stat: 读完成, 读合并, 读扇区, 读ms, 写完成, 写合并, 写扇区, 写ms, ...
stat_line() { awk '{printf "read_sectors=%s write_sectors=%s read_ms=%s write_ms=%s io_ms=%s\n", $1*0+$3, $7, $4, $8, $13}' /sys/block/$DEV/stat; }
sectors() { awk -v k="$1" 'BEGIN{}'; }

get_w() { awk '{print $7}' /sys/block/$DEV/stat; }
get_r() { awk '{print $3}' /sys/block/$DEV/stat; }
get_wms() { awk '{print $8}' /sys/block/$DEV/stat; }
get_rms() { awk '{print $4}' /sys/block/$DEV/stat; }

# 清空 arena：重启一次，取满驻留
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

W0=$(get_w); R0=$(get_r); WMS0=$(get_wms); RMS0=$(get_rms)
PID=$(pgrep -f 'engine/strata --serve' | head -1)
PIO0=$(awk '/^write_bytes/{print $2}' /proc/$PID/io)
echo "  起始: write_sectors=$W0 read_sectors=$R0  进程 write_bytes=$PIO0"
echo "  挂载点可用: $(df --output=avail /home/cx | tail -1) KiB"

BEFORE=$(wc -l < "$LOG")
echo
echo "=== 2 路 256K × 2 轮（产生 4 次停放 + 2 次恢复） ==="
MULTILANE_OUT="$OUT/results.json" python3 "$HARNESS" --tokens 254000 --lanes 2 --rounds 2 | tee "$OUT/harness.txt"

W1=$(get_w); R1=$(get_r); WMS1=$(get_wms); RMS1=$(get_rms)
PIO1=$(awk '/^write_bytes/{print $2}' /proc/$PID/io)
tail -n +$((BEFORE+1)) "$LOG" > "$OUT/engine.txt"

echo
echo "=== 磁盘增量 ==="
awk -v w0="$W0" -v w1="$W1" -v r0="$R0" -v r1="$R1" \
    -v wm0="$WMS0" -v wm1="$WMS1" -v rm0="$RMS0" -v rm1="$RMS1" \
    -v p0="$PIO0" -v p1="$PIO1" 'BEGIN{
  printf "  写: %.3f GiB (%.1f s 写墙钟)\n", (w1-w0)*512/1073741824, (wm1-wm0)/1000;
  printf "  读: %.3f GiB (%.1f s 读墙钟)\n", (r1-r0)*512/1073741824, (rm1-rm0)/1000;
  printf "  进程 write_bytes 增量: %.3f GiB\n", (p1-p0)/1073741824;
}'

echo
echo "=== 停放与恢复规模 ==="
grep -oE "parked [0-9]+ tokens in [0-9.]+ ms; parked=[0-9]+ bytes=[0-9]+ evictions=[0-9]+ snapshot_bytes=[0-9]+" "$OUT/engine.txt" | sed 's/^/  /'
grep -oE "restored [0-9]+ tokens \(checkpoint\) in [0-9.]+ ms" "$OUT/engine.txt" | sed 's/^/  /'
echo
echo "  停放总量: $(grep -oE 'bytes=[0-9]+' "$OUT/engine.txt" | tail -1)"
echo "  明细: $OUT"
