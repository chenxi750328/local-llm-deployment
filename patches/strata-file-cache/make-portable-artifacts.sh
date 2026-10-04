#!/usr/bin/env bash
# 把 WSL 里的提交做成可移植产物，落到 D 盘（Windows 侧）：
#   1) git bundle —— 自包含，可直接 clone/fetch，含提交元数据
#   2) format-patch —— 保留作者/日期/提交信息，可用 git am 应用
set -u
cd /home/cx/src/Strata || exit 1
OUT="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache"
HEAD=$(git rev-parse HEAD)
SHORT=$(git rev-parse --short HEAD)

echo "=== 源提交 ==="
git log -1 --pretty='  %h  %s'

echo
echo "=== 1) git bundle ==="
BUNDLE="$OUT/strata-file-cache-$SHORT.bundle"
rm -f "$BUNDLE"
git bundle create "$BUNDLE" "refs/heads/feat/conversation-cache-file" 2>&1 | tail -4
ls -la "$BUNDLE" | awk '{printf "  大小 %.1f MB  %s\n", $5/1048576, $9}'

echo
echo "=== bundle 自校验 ==="
git bundle verify "$BUNDLE" 2>&1 | sed 's/^/  /'

echo
echo "=== 端到端验证：从 bundle 克隆出来能否还原同样的树 ==="
TMP=$(mktemp -d)
git clone -q --branch feat/conversation-cache-file "$BUNDLE" "$TMP/restored" 2>&1 | sed 's/^/  /'
R_HEAD=$(git -C "$TMP/restored" rev-parse HEAD)
echo "  克隆出的 HEAD: $R_HEAD"
[ "$R_HEAD" = "$HEAD" ] && echo "  HEAD 一致 OK" || echo "  !! HEAD 不一致"
for f in include/strata/core/conversation_arena.hpp src/core/conversation_arena.cpp \
         src/core/conversation_arena_test.cpp include/strata/core/conversation_buffer.hpp \
         src/program/generate.cpp CMakeLists.txt; do
  if cmp -s "$TMP/restored/$f" "/home/cx/src/Strata/$f"; then echo "  一致  $f"; else echo "  !! 不一致  $f"; fi
done
# 还原出来的树能否直接编译？只做语法级别的存在性检查，避免耗时编译
echo "  还原仓库文件数: $(git -C "$TMP/restored" ls-files | wc -l)"
rm -rf "$TMP"

echo
echo "=== 2) format-patch（git am 可用）==="
rm -f "$OUT"/0*.patch
git format-patch -1 --no-signature --output-directory "$OUT" "$HEAD" >/dev/null 2>&1
ls -la "$OUT"/0*.patch 2>/dev/null | awk '{printf "  大小 %.1f KB  %s\n", $5/1024, $9}'

echo
echo "=== 3) 交付目录现状 ==="
ls -la "$OUT" | sed 's/^/  /'
