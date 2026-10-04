#!/usr/bin/env bash
# 只把 6 个源码文件提交到 feat/conversation-cache-file，绝不带实验残留。
set -u
cd /home/cx/src/Strata || exit 1
MSG="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/commit-message.txt"
[ -f "$MSG" ] || { echo "缺少提交信息文件 $MSG"; exit 1; }

git reset -q
git add -- CMakeLists.txt \
           include/strata/core/conversation_buffer.hpp \
           src/program/generate.cpp \
           include/strata/core/conversation_arena.hpp \
           src/core/conversation_arena.cpp \
           src/core/conversation_arena_test.cpp

echo "=== 暂存内容（应恰好 6 个源码文件）==="
git diff --cached --name-status
echo
echo "=== 暂存统计 ==="
git diff --cached --stat | tail -3
echo
echo "=== 暂存文件数核对 ==="
n=$(git diff --cached --name-only | wc -l)
if [ "$n" -ne 6 ]; then echo "  !! 期望 6，实际 $n —— 中止"; exit 1; fi
echo "  OK: 6"

sed -i 's/\r$//' "$MSG"
git commit -q -F "$MSG" || { echo "提交失败"; exit 1; }

echo
echo "=== 提交结果 ==="
git log -1 --pretty='  %H%n  %an <%ae>%n  %ci%n  %s'
echo
echo "=== 该提交改动的文件 ==="
git show --stat --oneline HEAD | tail -10
echo
echo "=== 工作树剩余（应只剩实验残留）==="
git status --porcelain | sed 's/^/  /'
