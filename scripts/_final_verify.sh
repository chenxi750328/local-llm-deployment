#!/usr/bin/env bash
# 收尾核验：服务/配置/部属/补丁/交付物，全部对照当前真实状态。
set -u
S=/home/cx/src/Strata
P="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache"
LOG=$S/strata-q2_0.log

echo "=== 1. 服务 ==="
systemctl is-active strata
curl -s -o /dev/null -w '  /v1/models HTTP %{http_code}\n' http://127.0.0.1:8080/v1/models

echo
echo "=== 2. 引擎本次启动的驻留与 arena ==="
grep -E 'resident RAM mode|lendable slots|file arena' "$LOG" | tail -3 | sed 's/^/  /'
echo "  arena 目录内容: $(ls -A /home/cx/strata-data/conv-cache 2>/dev/null | wc -l) 项（未链接文件属正常）"
ENG=$(pgrep -f 'engine/strata --serve' | head -1)
awk '/^[0-9a-f]/{h=$0} /^Size:/{if (h ~ /strata-conv/) s+=$2} /^Rss:/{if (h ~ /strata-conv/) r+=$2} END{if(s) printf "  arena 映射: size=%d MiB rss=%d MiB\n", s/1024, r/1024}' /proc/$ENG/smaps

echo
echo "=== 3. 生效配置 ==="
python3 - "$S/strata-q2_0.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))['args']
for k in ('--max-context', '--conversation-cache-mib', '--conversation-cache-slots',
          '--conversation-cache-min-free-mib', '--conversation-cache-file', '--resident-experts'):
    if k in a: print(f"  {k} {a[a.index(k)+1]}")
PY
systemctl cat strata | grep -E 'Environment=HOME' | sed 's/^/  /'

echo
echo "=== 4. 部属一致性 ==="
md5sum "$S/build/strata" "$S/engine/strata" | sed 's/^/  /'

echo
echo "=== 5. 暂存补丁与工作树一致性 ==="
cd "$S"
for rel in include/strata/core/conversation_arena.hpp include/strata/core/conversation_buffer.hpp \
           src/core/conversation_arena.cpp src/core/conversation_arena_test.cpp; do
  cmp -s "$P/$rel" "$S/$rel" && echo "  SAME   $rel" || echo "  DIFFER $rel"
done
for rel in CMakeLists.txt src/program/generate.cpp; do
  echo "  $rel: $(git diff --stat -- $rel | tail -1 | sed 's/^ *//')"
done

echo
echo "=== 6. 补丁可干净应用性 ==="
TMP=$(mktemp -d); git archive HEAD | tar -x -C "$TMP"
(cd "$TMP" && git apply --check -p1 "$P/strata-file-cache.patch" && echo "  OK 可应用到 base $(git -C "$S" rev-parse --short HEAD)")
rm -rf "$TMP"

echo
echo "=== 7. 交付物 ==="
ls -la "$P" | sed 's/^/  /'
