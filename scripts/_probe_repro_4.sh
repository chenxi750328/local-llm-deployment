#!/usr/bin/env bash
# 干净 VM 上的可复现性实验：连续 4 次启动，记录引擎决策瞬间的 MemAvailable。
set -u
SRC=/home/cx/src/Strata
LOG=$SRC/strata-q2_0.log

for round in 1 2 3 4; do
  echo "########## 轮 $round ##########"
  systemctl stop strata >/dev/null 2>&1
  sleep 10
  echo "  停止后 MemAvailable=$(awk '/MemAvailable/{printf "%.2f", $2/1048576}' /proc/meminfo) GiB  SwapFree=$(awk '/SwapFree/{printf "%.2f", $2/1048576}' /proc/meminfo) GiB"

  BEFORE=$(wc -l < "$LOG")
  : > /tmp/avail-sample.txt
  ( while true; do awk '/MemAvailable/{print $2}' /proc/meminfo >> /tmp/avail-sample.txt; sleep 0.2; done ) &
  SAMP=$!
  systemctl start strata
  for i in $(seq 1 150); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)" = "200" ] && break
    sleep 2
  done
  kill "$SAMP" >/dev/null 2>&1
  wait "$SAMP" 2>/dev/null
  MIN=$(sort -n /tmp/avail-sample.txt | head -1)
  echo "  启动期采样最低 MemAvailable=$(awk -v k="${MIN:-0}" 'BEGIN{printf "%.2f", k/1048576}') GiB（$(wc -l < /tmp/avail-sample.txt) 个采样）"
  tail -n +$((BEFORE+1)) "$LOG" | grep -E 'allocating .*complement|lendable slots|resident RAM mode' | sed 's/^/  /'
  sleep 3
  echo "  就绪后 MemAvailable=$(awk '/MemAvailable/{printf "%.2f", $2/1048576}' /proc/meminfo) GiB"
  echo
done
