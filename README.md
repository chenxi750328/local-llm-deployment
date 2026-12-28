# 本地大模型部署 · QW35B / QW27（llama.cpp）+ KV 快照停放

本机（WSL2 · 单张 RTX 4090 24GB · WSL 侧约 36 GiB 内存）的本地大模型推理部署记录。

**当前状态（2026-12-23）**：

| 后端 | 模型 | 引擎 | 端口 | 状态 |
|---|---|---|---|---|
| QW35B | Qwen4-35B-A3B-UD-IQ4_XS（双分片 GGUF，`/mnt/wsl-models/qwen4-gguf/`） | llama.cpp b13046-128（`/home/cx/llama-b13046-128`） | **8123** | **在用（主力）**，128K 档 |
| QW27 | 27B（ollama blob GGUF） | llama.cpp b11313-26004（`/home/cx/llama-b11313-26004`） | 8093 | **已停**（2026-12-08 起 watchdog 互斥静音，见 `config/llama-8093.mute` 说明；2026-12-16 实测无监听。总裁令：只报告不动它） |

统一 OpenAI 兼容入口为 llm-proxy（:8310，配置在 `~/.config/llm-proxy/upstreams.json`，仓库外）；
客户端侧统一 35B 模型 id：`qwen4-35b-a3b-balanced / -32k / -64k / -96k / -128k`，默认 **`qwen4-35b-a3b-128k`**。

---

## 一、QW35B（:8123，主力）

启动器：`kv-lanes/run-qwen4-35b.sh`

- 模型 `Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf`，`-c 131072 -np 1 -ngl 99`，128K 档：专家全上卡、PLE 留 CPU（`-ot "per_layer.*=CPU"`）、MTP 投机解码开（`--spec-type draft-mtp`）
- KV：`-ctk q8_0 -ctv q8_0`，`--cache-ram 10240`（单状态中位 1,673 MiB，含 draft+checkpoints），`--ctx-checkpoints 8`（b13046 支持 -ctxcp，restore 后不全量重算）
- 槽位快照落 `/mnt/wsl-models/kv-slots-35b`（独立 ext4 虚拟盘，写 1.6 GB/s；启动时清 `fp-*.bin`——快照只是缓存）
- 视觉：`--mmproj mmproj-F16.gguf`（拉取与梯度换装见 `kv-lanes/qwen4-mmproj-aria2.sh` + `kv-lanes/qwen4-vision-swap-chain.sh`）
- 2026-12-08 干净窗口实测：prefill 7,292 tok/s，decode 117–199 tok/s，质量门 6/7

## 二、QW27（:8093，已停）

启动器：`kv-lanes/run-128k.sh`（llama-b11313 + PR #26004 自建版：context checkpoints 跨 save/restore 保持）

- `-c 131072 -np 1 -ngl 99`，`--cache-ram 16384`，槽位快照落 `/mnt/wsl-models/kv-slots`
- 停机原因：8093-watchdog 与 8123-watchdog 均 enabled 且经 `Conflicts=` 互斥，每 ~10min 互踢一次（每次互踢 = 整机 KV cache 全丢 + 40s 冷启），2026-12-08 陈正秋手动静音 8093 侧；恢复方式 = 删除静音标记文件并理顺两个 unit 的互斥关系
- 历史故障流水见 `reports/llama-8093-outage-*.md`（dptest 仓，未入库）

## 三、KV 快照停放（两路共用机制）

- 快照目录：`/mnt/wsl-models/kv-slots`（27B）、`/mnt/wsl-models/kv-slots-35b`（35B）
- 清理：`kv-lanes/kv-slots-cleanup.sh`（每小时定时；每目录保留最新若干 `fp-*.bin` + `s-session-*.bin`；被进程打开的文件永不删。2026-12-21 扩到全部 slot 目录）
- 跨进程恢复旧快照会把 llama-server 打崩（GGML_ASSERT → abort，2026-10-29 实证），所以启动时清空快照目录，只允许恢复本进程自己写的文件
- 多路切换逻辑参考实现：`kv-lanes/kv_lanes.py`（含 `test_kv_lanes.py` 单测）

## 四、目录说明

```
kv-lanes/     当前部署脚本（35B/27B 启动器、KV 清理、视觉 mmproj 链路、多路切换参考实现）
docs/         报告与历史记录（含 strata 时代的原理/并发优化报告）
patches/      strata 时代的 file-cache 补丁（历史）
scripts/      strata 时代的探测/压测脚本（历史）
```

## 五、历史：Strata 时代（2026-10 ~ 2026-11-18）

本仓 2026-10 的初始资料是 **Strata 引擎 + Qwen3.8-Flash-Next（Q2_0，256K）** 的部署记录
（原 README 已移至 `docs/历史部署_Strata_Qwen3.8-Flash-Next_202610.md`）。

**Strata 引擎已于 2026-11-18 退役**（裁决 TSK-DEC-20261176，选项 B），此后本机改为
llama.cpp 双后端（QW27:8093 / QW35B:8123）。`docs/`、`patches/`、`scripts/` 中的 strata
内容仅作历史保留，不再维护。

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) file for details.
