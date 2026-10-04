#!/usr/bin/env bash
set -u
CFG=/home/cx/src/Strata/strata-q2_0.json
LOG=/home/cx/src/Strata/strata-q2_0.log

echo "=== 0) 安全闸 ==="
IF=$(curl -s -m 5 http://127.0.0.1:8080/v1/status | python3 -c "import json,sys;print(json.load(sys.stdin).get('activity',{}).get('in_flight',0))" 2>/dev/null || echo 0)
echo "in_flight=$IF"
if [ "$IF" != "0" ]; then echo "ABORTED_INFLIGHT"; exit 0; fi

echo "=== 1) 预算 4096 -> 16384，slots 4 -> 6（让 256K 测试不被预算拦）==="
python3 - "$CFG" <<'PY'
import json, sys
p = sys.argv[1]
cfg = json.load(open(p, encoding='utf-8'))
a = cfg['args']
a[a.index('--conversation-cache-mib') + 1] = '16384'
a[a.index('--conversation-cache-slots') + 1] = '6'
json.dump(cfg, open(p, 'w', encoding='utf-8'), indent=1, ensure_ascii=False)
print('mib=16384 slots=6 floor=512')
PY

echo "=== 2) 重启 ==="
: > "$LOG"
sudo -n systemctl restart strata
for i in $(seq 1 90); do curl -sf -m 3 http://127.0.0.1:8080/v1/models >/dev/null 2>&1 && break; sleep 5; done
echo "ready ~$((i*5))s"
grep -aE "resident RAM mode|expert cache [0-9]+ slots" "$LOG" | head -3
awk '/^MemAvailable|^Shmem/ {printf "%-14s %8.1f MiB\n", $1, $2/1024}' /proc/meminfo
free -m | sed -n '3p'

echo
echo "=== 3) 多路 256K 压测（2 路交替 3 轮）==="
python3 /mnt/d/work/AI\ PROGRAME/CURSORT1/scripts/_multi256k_strata_test.py 2 1020000 3 2>&1
