#!/bin/bash
# PROMPT_CACHE_NOTE: --cache-ram 16384 MiB (16GiB) Q8; cold lane via --slot-save-path ./slots
set -u
# 2026-11-30 陈正秋：改用「上游 b11313 + PR #26004(保持 context checkpoints 跨越 save/restore)」自建版。
#   原因：旧内置 d222767c7 的 SLOT_SAVE 不存 checkpoint ⇒ restore 后首条必全量重算（72k 实测 33s vs 4 token/0.9s）。
#   回退：cp run-128k.sh.bak-26004-<时间戳> run-128k.sh && systemctl restart llama-kv-lanes.service
export LD_LIBRARY_PATH=/usr/lib/wsl/lib:/home/cx/llama-b11313-26004
unset GGML_BACKEND_PATH
export LLAMA_SERVER_SLOTS_DEBUG=2
exec >> /home/cx/dptest/kv-lanes/llama-128k.log 2>&1
echo "=== start $(date -Is) ==="
mkdir -p /dev/shm/kv-lanes
# 2026-10-27 DP: slot-save-path 从 ./slots（根盘 /home/cx/dptest/kv-lanes/slots 一天写 95GB，
#   撑爆宿主 E 盘 969GB 导致 WSL 无法启动）迁到 H 盘 /mnt/h/kv-slots；并装 kv-slots-cleanup.timer
#   每小时只保留最新 8 个检查点。回退：cp run-128k.sh.bak-slotpath-20261027-164711 run-128k.sh
# 2026-10-29 总裁：/mnt/h 是 9p(drvfs) 挂 Windows H: 盘，实测写 162 MB/s / 读 180 MB/s，
#   3 GB 快照 save/restore 要 13~16 s；本机 /mnt/wsl-models 是独立 ext4 虚拟盘（/dev/sde，503G，
#   剩 186G），实测写 1.6 GB/s（约 10 倍）⇒ 迁到 /mnt/wsl-models/kv-slots。
#   回退：cp run-128k.sh.bak-ext4slot-20261029-113104 run-128k.sh
mkdir -p /mnt/wsl-models/kv-slots
# 2026-10-29 实测（必须保留这条）：跨进程恢复旧快照会把 llama-server 打崩 ——
#   11:36:44 恢复上一进程写的 fp-ea0865f0 时触发
#   llama-memory-recurrent.cpp:995 GGML_ASSERT(head + cell_count <= size) failed
#   → libllama.so llama_state_seq_load_file → 进程 abort（systemd 重启 NRestarts=1）。
#   同一进程内 save→restore 正常（11:26~11:28 三次成功）。所以启动时清空快照目录，
#   只允许恢复本进程自己写的文件。快照是缓存，删了最多退化成一次全量 prefill。
# 2026-11-30 陈正秋：该 abort 的根因即 checkpoint 未随槽位文件持久化（PR #26004 已修）。
#   新版本存盘格式含 SCKP 版本化 appendix，**与旧格式不兼容**（旧读新报 400 invalid slot save file），
#   所以仍然清空目录；留着的旧 fp-*.bin 一个也用不了。
find /mnt/wsl-models/kv-slots -maxdepth 1 -name 'fp-*.bin' -delete 2>/dev/null || true
exec /home/cx/llama-b11313-26004/llama-server \
  --model /home/cx/.ollama/models/blobs/sha256-f5f1dd8920d417aac2718b0bda3403da274301efdd6760b4f0f4b864ff2ad57d \
  --mmproj /home/cx/.ollama/models/blobs/sha256-ac3714bfdddeca31351f2752bf1a63f266f4df87c0b68c895e44945ca704448e \
  --host 127.0.0.1 --port 8093 \
  --no-webui --offline \
  -c 131072 -np 1 -ngl 99 \
  --cache-type-k q8_0 --cache-type-v q8_0 \
  --flash-attn auto -b 512 -ub 512 \
  --spec-type draft-mtp --spec-draft-n-max 4 \
  --context-shift --keep 4 \
  --swa-full --ctx-checkpoints 8 \
  --cache-ram 16384 \
  --slot-save-path /mnt/wsl-models/kv-slots \
  --metrics
