#!/usr/bin/env bash
# Controlled A/B/A/B: the previous comparison was confounded by the residency
# decision at startup, which is computed from MemAvailable and drifted between
# restarts, and by the adaptive expert profile, which the engine rewrites on
# QUIT. This drops caches and restores a pristine profile before every run.
set -u
SRC=/home/cx/src/Strata
LOG=$SRC/strata-q2_0.log
ARENA=/home/cx/strata-data/conv-cache
PROFILE=$SRC/data/expert-profile.bin
PRISTINE=/tmp/expert-profile.pristine.bin
HARNESS="/mnt/d/work/AI PROGRAME/CURSORT1/patches/strata-file-cache/multilane-test.py"
TOKENS=${1:-32768}
OUT=/tmp/ctrl
mkdir -p "$OUT"

[ -f "$PRISTINE" ] || cp "$PROFILE" "$PRISTINE"
echo "pristine profile: $(md5sum "$PRISTINE" | cut -c1-16)  ($(stat -c%s "$PRISTINE") bytes)"

set_arm() {
  python3 - "$SRC/strata-q2_0.json" "$ARENA" "$1" <<'PY'
import json, sys
path, arena, arm = sys.argv[1], sys.argv[2], sys.argv[3]
d = json.load(open(path)); args = d["args"]; flag = "--conversation-cache-file"
while flag in args:
    i = args.index(flag); del args[i:i+2]
if arm == "arena":
    at = args.index("--conversation-cache-min-free-mib") + 2
    args[at:at] = [flag, arena]
json.dump(d, open(path, "w"), indent=2)
PY
}

run_arm() {
  local arm=$1 tag=$2
  set_arm "$arm"
  systemctl stop strata >/dev/null 2>&1
  # The profile is rewritten on QUIT, so every run must start from the same one.
  cp "$PRISTINE" "$PROFILE"
  sync
  echo 3 > /proc/sys/vm/drop_caches
  sleep 2
  systemctl start strata
  for i in $(seq 1 60); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)" = "200" ] && break
    sleep 5
  done
  local before=$(wc -l < "$LOG")
  local memstart=$(awk '/MemAvailable/{printf "%.2f", $2/1048576}' /proc/meminfo)
  MULTILANE_OUT="$OUT/$tag.json" python3 "$HARNESS" --tokens "$TOKENS" --lanes 1 --rounds 1 --stop-after 1 > "$OUT/$tag.harness" 2>&1
  tail -n +$((before+1)) "$LOG" > "$OUT/$tag.engine"
  echo "===== $tag ($arm)  MemAvailable@start=${memstart} GiB ====="
  grep -E "of the prompt path's 2983 lendable" "$LOG" | tail -1 | sed 's/^FileExpertSource: /  驻留: /'
  grep -E "resident RAM mode" "$LOG" | tail -1 | sed 's/^strata generate: /  模式: /'
  grep -E "prompt [0-9]+ tokens|blob reads from the file|expert tiers" "$OUT/$tag.engine" | grep -vE "6020 tokens" | sed 's/^stackta serve: //; s/^strata serve: /  /'
  grep -E "^lane0|^lane" "$OUT/$tag.harness" | sed 's/^/  /'
}

echo
for arm in ${ARMS:-noarena arena noarena arena}; do
  run_arm "$arm" "ctrl-${arm}-$(date +%H%M%S)"
done

echo
echo "=== 汇总（冷读 $TOKENS tokens）==="
for f in "$OUT"/ctrl-*.harness; do
  tag=$(basename "$f" .harness)
  rate=$(grep -oE "prefill=[0-9.]+ tok/s" "$f" | head -1)
  eng=$OUT/$tag.engine
  mem=$(grep -oE "read in [0-9]+ ms \([0-9.]+ tok/s\)" "$eng" | grep -v 6020 | head -1)
  files=$(grep -E "expert tiers" "$eng" | grep -vE "files 0 blobs" | head -1 | grep -oE "files [0-9]+ blobs [0-9.]+ MB")
  res=$(grep -oE "resident RAM: [0-9.]+ GiB" "$eng" | tail -1)
  echo "$tag: $rate | $mem | $files | $res"
done
