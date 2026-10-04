#!/usr/bin/env bash
set -u
SRC=/home/cx/src/Strata
echo "=== unit 文件位置 ==="
systemctl show strata -p FragmentPath -p DropInPaths
echo
echo "=== unit 全文（前 40 行） ==="
systemctl cat strata 2>/dev/null | head -40
echo
echo "=== strata-q2_0.json 是否被 git 跟踪 ==="
cd "$SRC" && git ls-files --error-unmatch strata-q2_0.json 2>&1 | head -2
git check-ignore -v strata-q2_0.json 2>&1 | head -2
echo
echo "=== json 中 arena 相关参数 ==="
python3 - <<'PY'
import json
a = json.load(open('/home/cx/src/Strata/strata-q2_0.json'))['args']
for i, t in enumerate(a):
    if t in ('--conversation-cache-file', '--conversation-cache-mib', '--conversation-cache-slots',
             '--conversation-cache-min-free-mib', '--max-context', '--expert-cache'):
        print(f"{t} {a[i+1]}")
PY
