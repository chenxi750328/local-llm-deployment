#!/usr/bin/env bash
# 回归：运行会话测试族（不重建，二进制已与当前源码一致）。
set -u
SRC=/home/cx/src/Strata
ARENA_DIR=/home/cx/strata-data/conv-cache-test
mkdir -p "$ARENA_DIR"
cd "$SRC" || exit 1
FAILED=0
for t in conversation_arena_test conversation_cache_test conversation_memory_test \
         conversation_transfer_test conversation_validation_test conversation_snapshot_test; do
  if [ ! -x "build/$t" ]; then echo "--- $t  未构建"; continue; fi
  out=$(STRATA_ARENA_TEST_DIR="$ARENA_DIR" "./build/$t" 2>&1); code=$?
  summary=$(echo "$out" | grep -iE 'checks passed|PASS|checks' | tail -2 | tr '\n' ' ')
  if [ "$code" -eq 0 ]; then
    echo "--- $t  PASS  $summary"
  elif [ "$code" -eq 77 ]; then
    echo "--- $t  SKIP  $(echo "$out" | tail -1)"
  else
    echo "--- $t  FAIL(exit=$code)"; echo "$out" | tail -25; FAILED=1
  fi
done
echo "TESTS_FAILED=$FAILED"
exit $FAILED
