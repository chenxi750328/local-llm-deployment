#!/usr/bin/env bash
# 重启分布实验：带/不带 drop_caches 各 4 次，看满驻留 2983 出现的条件。
set -u
LOG=/home/cx/src/Strata/strata-q2_0.log

boot() {
  local label=$1 drop=$2
  systemctl stop strata >/dev/null 2>&1
  pkill -f 'engine/strata --serve' >/dev/null 2>&1
  sleep 8
  if [ "$drop" = yes ]; then sync; echo 3 > /proc/sys/vm/drop_caches; sleep 4; fi
  local base; base=$(wc -l < "$LOG")
  systemctl start strata
  for i in $(seq 1 150); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)" = "200" ] && break
    sleep 2
  done
  local gib slots
  gib=$(tail -n +$((base+1)) "$LOG" | grep -oE 'resident RAM mode: [0-9.]+ GiB' | tail -1 | grep -oE '[0-9.]+')
  slots=$(tail -n +$((base+1)) "$LOG" | grep -oE '^FileExpertSource: [0-9]+ of' | tail -1 | grep -oE '[0-9]+')
  printf "  %-4s drop=%-3s -> resident=%s GiB slots=%s  MemAvailable(after)=%.2f GiB\n" \
    "$label" "$drop" "${gib:-?}" "${slots:-?}" "$(awk '/MemAvailable/{print $2/1048576}' /proc/meminfo)"
}

echo "=== 带 drop_caches ==="
for i in 1 2 3; do boot "n$i" yes; done
echo
echo "=== 不带 drop_caches ==="
for i in 4 5 6; do boot "n$i" no; done
