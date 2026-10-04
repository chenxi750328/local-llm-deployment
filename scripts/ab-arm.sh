#!/usr/bin/env bash
# A/B the file-backed conversation arena against the shipped behaviour on the
# same prompts, the same headroom, and the same engine build.
#   $1 = arm: arena | noarena
set -u
ARM=${1:?usage: ab-arm.sh arena|noarena}
SRC=/home/cx/src/Strata
LOG=$SRC/strata-q2_0.log
ARENA=/home/cx/strata-data/conv-cache
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
OUT=/tmp/ab-$ARM
TOKENS=${2:-254000}
REQUESTS=${3:-3}

mkdir -p "$OUT"

echo "=== 1) 配置切到 $ARM ==="
python3 - "$SRC/strata-q2_0.json" "$ARENA" "$ARM" <<'PY'
import json, sys
path, arena, arm = sys.argv[1], sys.argv[2], sys.argv[3]
d = json.load(open(path))
args = d["args"]
flag = "--conversation-cache-file"
while flag in args:
    i = args.index(flag)
    del args[i:i+2]
if arm == "arena":
    at = args.index("--conversation-cache-min-free-mib") + 2
    args[at:at] = [flag, arena]
json.dump(d, open(path, "w"), indent=2)
print("  arm =", arm)
print("  cache args:", " ".join(args[args.index("--conversation-cache-mib"):]))
PY

echo
echo "=== 2) 重启并等就绪 ==="
systemctl restart strata
for i in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/v1/models || true)
  [ "$code" = "200" ] && { echo "  就绪（第 ${i} 次探测，约 $((i*5))s）"; break; }
  sleep 5
done
free -g | head -2
awk '/MemAvailable/{printf "  MemAvailable %.2f GiB\n", $2/1048576}' /proc/meminfo
grep -E "file arena|resident RAM mode" "$LOG" | tail -3

BEFORE=$(wc -l < "$LOG")
echo
echo "=== 3) 跑测试（$TOKENS tokens × 2 路，最多 $REQUESTS 次请求）==="
python3 "$HARNESS" --tokens "$TOKENS" --lanes 2 --rounds 2 --stop-after "$REQUESTS" | tee "$OUT/harness.txt"

echo
echo "=== 4) 引擎侧日志 ==="
tail -n +$((BEFORE+1)) "$LOG" | grep -E "conversation cache|prompt [0-9]+ tokens =" | tee "$OUT/engine.txt"

echo
echo "=== 5) 是否有 RAM 准入拒绝 ==="
if grep -q "physical RAM admission\|free disk below" "$OUT/engine.txt"; then
  grep -n "physical RAM admission\|free disk below" "$OUT/engine.txt" | head
else
  echo "  无"
fi
echo
echo "arm=$ARM 输出在 $OUT"
