#!/usr/bin/env bash
# One cold request per arm, with memory counters sampled throughout, so the
# engine's own lines can be read next to what the kernel was doing.
#   $1 = arm (arena|noarena)   $2 = tokens (default 32768)
set -u
ARM=${1:?usage: ab-diag.sh arena|noarena [tokens]}
TOKENS=${2:-32768}
SRC=/home/cx/src/Strata
LOG=$SRC/strata-q2_0.log
ARENA=/home/cx/strata-data/conv-cache
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
OUT=/tmp/diag-$ARM
mkdir -p "$OUT"

python3 - "$SRC/strata-q2_0.json" "$ARENA" "$ARM" <<'PY'
import json, sys
path, arena, arm = sys.argv[1], sys.argv[2], sys.argv[3]
d = json.load(open(path)); args = d["args"]; flag = "--conversation-cache-file"
while flag in args:
    i = args.index(flag); del args[i:i+2]
if arm == "arena":
    at = args.index("--conversation-cache-min-free-mib") + 2
    args[at:at] = [flag, arena]
json.dump(d, open(path, "w"), indent=2)
print("arm =", arm, "| cache args:", " ".join(args[args.index("--conversation-cache-mib"):]))
PY

systemctl restart strata
for i in $(seq 1 60); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)" = "200" ] && break
  sleep 5
done
echo "就绪"
ENG=$(pgrep -f "engine/strata --serve" | head -1)
BEFORE=$(wc -l < "$LOG")

# Sampler: MEMAVAIL DIRTY WRITEBACK CACHED ARENA_RSS arena size in kB
(
  while true; do
    M=$(awk '/MemAvailable/{a=$2}/^Dirty:/{d=$2}/^Writeback:/{w=$2}/^Cached:/{c=$2}END{printf "%d %d %d %d", a, d, w, c}' /proc/meminfo)
    A=$(awk '/^[0-9a-f]/{h=$0} /^Rss:/{if (h ~ /strata-conv/) s+=$2} END{print s+0}' /proc/$ENG/smaps 2>/dev/null)
    echo "$(date +%H:%M:%S) memAvail=${M%% *}kB dirty/writeback=$(echo "$M" | cut -d' ' -f2,3 | tr ' ' '/')kB cached=$(echo "$M" | cut -d' ' -f4)kB arenaRss=${A}kB"
    sleep 3
  done
) > "$OUT/samples.txt" 2>/dev/null &
SAMPLER=$!

echo
echo "=== 单次冷读 $TOKENS tokens ==="
MULTILANE_OUT="$OUT/harness.json" python3 "$HARNESS" --tokens "$TOKENS" --lanes 1 --rounds 1 --stop-after 1 | tee "$OUT/harness.txt"

sleep 2
kill $SAMPLER 2>/dev/null
wait $SAMPLER 2>/dev/null

echo
echo "=== 引擎侧全部日志（本次）==="
tail -n +$((BEFORE+1)) "$LOG" | tee "$OUT/engine.txt"
echo
echo "=== 启动期专家驻留决策 ==="
grep -E "lendable slots|resident RAM mode|resident N|pin|headroom" "$LOG" | head -10 | tee "$OUT/startup.txt"
cp "$LOG" "$OUT/full.log"
echo
echo "=== 采样（看 dirty/writeback 是否飙升）==="
cat "$OUT/samples.txt"
