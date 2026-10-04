#!/usr/bin/env bash
set -e
S=/home/cx/src/Strata
P="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache"
cp -v "$P/include/strata/core/conversation_arena.hpp" "$S/include/strata/core/conversation_arena.hpp"
cd "$S"
ninja -C build strata conversation_arena_test 2>&1 | tail -4
install -m 755 build/strata engine/strata
md5sum build/strata engine/strata
bash "$P/make-patch.sh"
echo
echo "=== 暂存与工作树一致性 ==="
cmp -s "$P/include/strata/core/conversation_arena.hpp" "$S/include/strata/core/conversation_arena.hpp" && echo "arena.hpp SAME" || echo "arena.hpp DIFFER"
