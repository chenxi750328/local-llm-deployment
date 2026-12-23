#!/usr/bin/env bash
# ROLE: launcher（Qwen4-35B-A3B · llama.cpp · 8123 · 128K 档：专家全上卡，PLE 留 CPU，MTP 投机开）
# 依据：2026-12-08 干净窗口实测 —— prefill 7,292 tok/s / decode 117–199 / 质量门 6/7
set -uo pipefail
BINDIR=${BINDIR:-/home/cx/llama-b13046-128}
MODEL=${MODEL:-/mnt/wsl-models/qwen4-gguf/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf}
PORT=${PORT:-8123}
LOG=${LOG:-/home/cx/dptest/kv-lanes/llama-qwen4-35b.log}
cd "$BINDIR" || exit 1
# 2026-12-08 陈正秋：补齐 27B 那套的前缀复用配置（总裁指出「不是放 NVMe / 各自保存各自」后核代码确认）：
#   ① --cache-ram 6144→10240：单状态实测中位 1,673 MiB（含 draft+checkpoints），6 GiB 只保住 3 个会话
#      ⇒ 2.5 小时淘汰 178 次、≥10K 全量重填 199 次。
#   ② --ctx-checkpoints 8：b13046 支持 -ctxcp；27B 笔记记明「旧 build 不存 checkpoint ⇒ restore 后首条必全量重算
#      （72k 实测 33s vs 4 token/0.9s）」。
#   ③ --slot-save-path 单独目录：与 27B 快照隔离（模型不同，跨模型 restore 无意义）；跨进程旧格式不兼容，
#      启动前清 fp-*.bin（快照只是缓存，删了最多退化成一次全量 prefill）。
SLOTS=${SLOTS:-/mnt/wsl-models/kv-slots-35b}
mkdir -p "$SLOTS" 2>/dev/null || true
find "$SLOTS" -maxdepth 1 -name 'fp-*.bin' -delete 2>/dev/null || true
LD_LIBRARY_PATH="$BINDIR" exec "$BINDIR/llama-server" \
  -m "$MODEL" --host 127.0.0.1 --port "$PORT" \
  -c 131072 -np 1 -ngl 99 -fa on -ctk q8_0 -ctv q8_0 \
  --cache-ram 10240 --ctx-checkpoints 8 --slot-save-path "$SLOTS" \
  -ot "per_layer.*=CPU" --no-webui \
  --mmproj "/mnt/wsl-models/qwen4-gguf/mmproj-F16.gguf" \
  --spec-type draft-mtp --alias qwen4-35b-a3b-128k \
  --reasoning-budget "${REASONING_BUDGET:-4096}" \
  --reasoning-budget-message "思考预算已用尽。立即停止推演与自我复核，直接输出正文或下一步工具调用。" \
  ${EXTRA_ARGS:-} \
  --metrics >> "$LOG" 2>&1
