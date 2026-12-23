#!/bin/bash
# qwen4-mmproj-aria2.sh — aria2c 多连接拉 mmproj（替代被 429 截断的 curl 循环），完成后直接续跑换装链
set -u
LOG=/home/cx/dptest/reports/qwen4-vision-swap.log
DIR=/mnt/wsl-models/qwen4-gguf
OUT=mmproj-F16.gguf
TARGET=899283200
URL="https://hf-mirror.com/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/mmproj-F16.gguf"
log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }

log "=== aria2c 下载启动（4 连接，无限重试，续传靠 aria2 控制文件） ==="
aria2c -x4 -s4 -k 1M \
  --max-tries=0 --retry-wait=15 --timeout=60 --connect-timeout=30 \
  --summary-interval=60 --console-log-level=warn \
  --allow-overwrite=true --auto-file-renaming=false \
  --file-allocation=none \
  -d "$DIR" -o "$OUT" "$URL" >>"$LOG" 2>&1
rc=$?
sz=$(stat -c%s "$DIR/$OUT" 2>/dev/null || echo 0)
log "aria2c 退出 rc=$rc，文件 $sz/$TARGET B"
[ "$rc" -eq 0 ] && [ "$sz" -ge "$TARGET" ] || { log "FAIL: aria2c 未成功完成"; exit 1; }
head -c4 "$DIR/$OUT" | grep -q GGUF || { log "FAIL: GGUF magic 校验失败"; exit 1; }
log "aria2c 完成且 magic 校验通过，移交换装链"
exec bash /home/cx/dptest/kv-lanes/qwen4-vision-swap-chain.sh
