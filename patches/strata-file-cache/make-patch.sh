#!/usr/bin/env bash
# 生成可复用的 git 补丁：已跟踪文件改动 + 新增的 arena/buffer/test 文件。
set -u
SRC=/home/cx/src/Strata
OUT="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache"
cd "$SRC" || exit 1

NEW="include/strata/core/conversation_arena.hpp src/core/conversation_arena.cpp src/core/conversation_arena_test.cpp"

# intent-to-add 让新文件进入 diff（只动 index，不动工作树）
git add -N $NEW

{
  echo "# Strata: NVMe file-backed conversation cache (ConversationArena)"
  echo "#"
  echo "# Lets a multi-lane 256K conversation park its KV snapshot on disk instead of"
  echo "# giving up expert residency, so switching lanes restores from the file arena"
  echo "# (100% prefix reuse, no recompute) while the experts stay in RAM."
  echo "#"
  echo "# Base commit:"
  echo "#   $(git rev-parse HEAD)  $(git log -1 --pretty=%s)"
  echo "#"
  echo "# Apply from the repository root with:"
  echo "#   git apply --index <this file>     (or: patch -p1 < this file)"
  echo "#"
  echo "# Files touched:"
  echo "#   CMakeLists.txt                              (build conversation tests)"
  echo "#   include/strata/core/conversation_buffer.hpp (MappedSegment backend)"
  echo "#   src/program/generate.cpp                    (--conversation-cache-file)"
  echo "#   include/strata/core/conversation_arena.hpp  (new)"
  echo "#   src/core/conversation_arena.cpp             (new)"
  echo "#   src/core/conversation_arena_test.cpp        (new)"
  echo ""
  git diff --binary --no-color -- CMakeLists.txt include/strata/core/conversation_buffer.hpp src/program/generate.cpp $NEW
} > "$OUT/strata-file-cache.patch"

git reset -q   # index 复原；新文件回到 untracked

echo "=== 补丁已生成 ==="
ls -la "$OUT/strata-file-cache.patch"
echo
echo "=== 校验：把补丁反向应用于工作树之外 ==="
TMP=$(mktemp -d)
git -C "$SRC" archive HEAD | tar -x -C "$TMP"
(cd "$TMP" && git apply --check -p1 "$OUT/strata-file-cache.patch" && echo "apply --check: OK（可干净应用于 base commit）")
rm -rf "$TMP"
echo
echo "=== 补丁统计 ==="
git apply --stat "$OUT/strata-file-cache.patch" 2>/dev/null || true
