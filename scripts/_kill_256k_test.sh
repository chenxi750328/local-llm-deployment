#!/usr/bin/env bash
echo "=== 杀掉压测客户端 ==="
pkill -f _multi256k_strata_test.py 2>/dev/null && echo "client killed" || echo "no client"
sleep 2
echo "remaining=$(pgrep -fc _multi256k_strata_test.py || echo 0)"
echo "=== 引擎在途 ==="
curl -s -m 5 http://127.0.0.1:8080/v1/status | python3 -c 'import json,sys;d=json.load(sys.stdin);print("in_flight",d["activity"]["in_flight"],"requests",d["activity"]["requests"])'
echo "=== 当前内存 ==="
awk '/^MemAvailable|^Shmem/ {printf "%-14s %8.1f MiB\n", $1, $2/1024}' /proc/meminfo
