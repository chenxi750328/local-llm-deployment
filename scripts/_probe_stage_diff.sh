#!/usr/bin/env bash
# 对比 patches/strata-file-cache 暂存文件与 /home/cx/src/Strata 工作树，确认无未保存差异。
set -u
SRC=/home/cx/src/Strata
STAGE="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache"

echo "=== 暂存目录内容 ==="
find "$STAGE/include" "$STAGE/src" -type f | sed "s|$STAGE/||" | sort

echo
for rel in $(cd "$STAGE" && find include src -type f); do
  if [ -f "$SRC/$rel" ]; then
    if cmp -s "$STAGE/$rel" "$SRC/$rel"; then
      echo "SAME    $rel"
    else
      echo "DIFFER  $rel"
      diff -u "$SRC/$rel" "$STAGE/$rel" | head -40
    fi
  else
    echo "NEW     $rel  (只在暂存)"
  fi
done

echo
echo "=== 构建产物 vs 部属二进制 ==="
ls -la "$SRC/build/strata" "$SRC/engine/strata" 2>&1
md5sum "$SRC/build/strata" "$SRC/engine/strata" 2>&1
