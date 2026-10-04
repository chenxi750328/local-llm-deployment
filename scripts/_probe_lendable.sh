#!/usr/bin/env bash
cd /home/cx/src/Strata || exit 1
echo "=== meminfo ==="
grep -E 'MemTotal|MemFree|MemAvailable|SwapTotal|SwapFree|Cached|Dirty|SReclaimable' /proc/meminfo
echo
echo "=== 最近 lendable / 驻留 / arena 日志行 ==="
grep -nE 'lendable|resident RAM mode|file arena' strata-q2_0.log | tail -25
echo
echo "=== config args ==="
python3 - <<'PY'
import json
d = json.load(open('strata-q2_0.json'))
a = d['args']
for i, tok in enumerate(a):
    print(i, tok)
PY
echo
echo "=== service unit ExecStart ==="
systemctl cat strata 2>/dev/null | grep -E 'ExecStart|Environment'
echo
echo "=== engine env residency knobs ==="
tr '\0' '\n' < /proc/$(pgrep -f 'engine/strata --serve' | head -1)/environ 2>/dev/null | grep -iE 'STRATA|HEADROOM|RESIDENT|MIN_FREE' || echo '(none)'
