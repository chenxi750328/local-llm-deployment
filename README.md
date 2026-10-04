# 本地大模型部署 · Strata + Qwen3.8-Flash-Next

本机（单张 RTX 4090）跑 **Qwen3.8-Flash-Next（Q2_0 量化）**、**256K 上下文**的本地推理部署记录，
以及一项针对**多路长会话并发**的性能优化：把 KV 快照停放从 RAM 搬到 NVMe 文件 arena，
使专家驻留不再被迫让位，会话切换从「重算 25 万 token」降到「秒级恢复」。

> **目标**：不牺牲专家常驻 RAM 的前提下，多路 256K 会话交替时前缀 KV 命中 100%、恢复秒级、预填充 >1800 tok/s。
> **结论：达成**。2 路 / 3 路 254K token 实测全中，0 驱逐，冷预填充 1914–2017 tok/s。

---

## 一、硬件与模型

| 项 | 配置 |
|---|---|
| GPU | NVIDIA GeForce RTX 4090（24 GB，compute capability 8.9） |
| CPU | i7-13700K（8 P-core，混合架构，引擎自动识别） |
| 内存 | WSL 侧约 36 GiB（专家驻留 22.75 GiB + KV 3.09 GiB 常驻） |
| 存储 | NVMe（`/dev/sdd`，1 TB；快照 arena 落在此） |
| 模型 | Qwen3.8-Flash-Next **GSQ-RCO-Q2_0**（双分片 GGUF + 原生 pack） |
| 结构 | MoE，48 层 × 512 专家 = 24576 专家；Q2_0 下每专家约 1.3183 MiB |
| 上下文 | 262144（模型原生训练长度，无需 RoPE 扩展） |
| 量化 | KV int8；专家 Q2_0；视觉投影 mmproj 865 MiB（可选） |

## 二、关键运行参数与理由

| 参数 | 值 | 为什么 |
|---|---|---|
| `--resident-experts` | 开 | 专家常驻 RAM。**这是预填充速度的命门**：满驻留 2016 tok/s、缺 80 个槽即掉到 1198 tok/s |
| `--pool-workers` / `--pool-affinity` | `7` / `auto` | 默认 `all` 会把 CPU 专家线程铺到 E-core，decode 只有 6–8 tok/s；auto 后 67–118 tok/s |
| `--expert-cache` | `9890` | 12.73 GiB 显存；在「省显存」与「命中率」之间取平衡 |
| `--kv` / `--kv-resident` | `int8` / `32768` | KV 流式：整段 KV 放 pinned RAM，显存只留 32768 cell 窗口，加长上下文几乎不吃显存 |
| `--max-context` | `262144` | 256K 是甜点（原生长度、几乎不掉速）；512K 会让 prefill 崩到 1/4 |
| `--conversation-cache-mib` | `16384` | 停放预算；决定最多能同时停放几路（见下） |
| `--conversation-cache-file` | `<NVMe 目录>` | **本次优化新增**：让快照停放落到 NVMe 文件 arena |
| `STRATA_RESIDENT_HEADROOM_GIB` | `4` | 专家 arena 让出的 RAM 余量。优化后可回到 4（此前为停放快照被迫调到 12） |

### 停放容量边界

每路 254K 会话的快照约 **4.7–5.1 GiB**，每轮新增约 1.68 GiB：

| 路数 | 停放占用 | 16 GiB 预算下 |
|---|---|---|
| 2 路 | 约 10.6 GiB | ✅ |
| 3 路 | **15.13 GiB** | ✅ 接近上限 |
| 4 路 | 会溢出 | ❌ 触发最旧快照驱逐 |

要更多路数，把 `--conversation-cache-mib` 抬到 24–32 GiB（磁盘有 321 GiB 空闲）。

## 三、这项优化解决什么问题

**现象**：多路长会话交替时，会话 KV 前缀每轮都重算一整遍（25 万 token，130 秒以上）。

**根因链**：

1. 引擎只有一条常驻序列（单序列 FIFO），多路交替会互相顶掉 KV。
2. 唯一出路是「停放」（parking）当前会话的快照，下次恢复。
3. 但停放准入**只认 `MemAvailable`，故意不算 swap**。
4. 而 RAM 已被 22.75 GiB 常驻专家占满，物理余量仅 2 GiB 出头 —— 一块 5 GiB 快照放不下。
5. 于是准入被拒：`skip parking (physical RAM admission; ...)` → 命中归 0 → 每轮重算。

**旧解法的代价**：把 `STRATA_RESIDENT_HEADROOM_GIB` 调大让专家让位，确实停得下，
但让出的专家要走 mmap 冷页错误读 SSD，**冷预填充从 1382 掉到 685 tok/s**。

**本方案**：把快照的落脚点从 RAM 换成 **NVMe 上的未链接文件映射**。
快照变成页缓存后，内核可以回写、回收它，**不碰专家、也不吃 swap**，于是准入闸门不再需要拒绝它。

三个组件（见 `patches/strata-file-cache/`）：

| 组件 | 角色 |
|---|---|
| `ConversationArena`（**新增**） | 未链接文件 + `mmap`；4096 字节粒度、首次适配 + 空闲链合并，`FALLOC_FL_PUNCH_HOLE` 回收；打开时用 `statvfs` 校验容量 |
| `ConversationBuffer`（**改动**） | 新增 `MappedSegment` 后端从 arena 切内存；无 arena 时回退 `operator new`，保持「追加零开销、地址不迁移、可深拷贝」三条硬契约 |
| `generate.cpp`（**改动**） | 新增 `--conversation-cache-file DIR`；开 arena 后停放准入从「物理内存」改看「空闲磁盘」 |

### 实测结果（254K token/路，专家满驻留 2983/2983 = 22.75 GiB）

| 路数 | 冷预填充 | 切换命中 | 恢复耗时 | 驱逐 | 落盘 blob 读 |
|---|---|---|---|---|---|
| 2 路 × 3 轮 | 2016.5 / 1933.4 tok/s | `cache_n` 255514 / 255374 / 255542 / 255402 | 2.44 / 2.37 / 2.78 / 2.56 s | 0 | **0** |
| 3 路 × 3 轮 | 2013.0 / 1958.7 / 1914.0 tok/s | 6/6 全中 | 2.75 – 3.44 s | 0 | **0** |

每次切换只新读 33 个 token，即前缀 **100% 复用**。

### 代价（必须知道）

**停放会真写 NVMe**：一个 2 路周期（4 次 park）实测落盘 **7.44–8.26 GiB**
（`/sys/block/sdd/stat` 与进程 `write_bytes` 双向交叉验证）。

原因：满驻留时专家吃掉 RAM，内核无法把快照留成脏页，**必须回写**才能把 RAM 让出来。
`PUNCH_HOLE` 只能免掉「在回写窗口内已被取代」的那部分。提高全局脏页阈值只降 10%（8.26 → 7.44 GiB），
**杠杆无效**，不要为此改系统 sysctl。

换算：约 2 GiB/次换道，600 TBW 盘约合 30 万次；对照「不修 = 每次重算 130 秒 + 19 GiB 只读」仍然划算。

### 边界

- **解决的是「交替」，不是「并行」**。引擎仍是单序列 FIFO，多路请求依然排队串行，聚合吞吐不因此上涨。
- **3 路是 16 GiB 预算下的上限**（见上表）。

## 四、目录结构

```
README.md                                   本文件：部署总览与优化结论
docs/
  Strata_多路并发优化报告.html               优化报告完整版（含样式与图表）
  多路并发优化报告.md                        同上，Markdown 版
  Strata_原理_总结报告.html                  Strata 引擎原理（三层存储／专家缓存／KV 流式／MTP／视觉）

patches/strata-file-cache/
  strata-file-cache.patch                  引擎源码补丁（6 文件，+883/−164，基线 99f3dbd）
  apply-to-strata.sh                       一键重打：打补丁→改配置→编译→部属→重启→回归
  apply-generate-patch.py                  补丁生成器（早期版本，保留）
  make-patch.sh                            从工作树重新生成补丁
  make-portable-artifacts.sh               导出 bundle / format-patch 等可移植产物
  sync-build-run.sh                        开发循环：暂存→工作树→编译→跑测试族
  commit-message.txt / commit-work.sh      提交信息与提交脚本（只提交 6 个源码文件）
  multilane-test.py                        多路长会话压测 harness
  RESULTS.md                               原始证据：日志片段、测试结果、提交信息
  include/strata/core/*.hpp               补丁涉及的改动后头文件（完整文件，便于对照）
  src/core/*.cpp                          补丁涉及的改动后源文件
```

### `scripts/` 脚本清单

**基准与压测**

| 脚本 | 用途 |
|---|---|
| `headline-run.sh` | 头条基准：满驻留 + 2 路 254K × 3 轮 |
| `_run_lanes.sh` | 多路压测（`LANES=n`） |
| `_run_full_residency.sh` | 在「当前这次启动」上直接跑，保住满驻留不重启 |
| `_multi256k_strata_test.py` | 多路 256K 压测主 harness（每路独立前缀，交替请求） |
| `_ab_strata_parking.py` | 双路交替 A/B：验证 parking 是否生效（读 `/v1/status` + 引擎日志） |
| `multilane-test.py` | 参数化多路 harness（在 `patches/` 下） |

**A/B 对照**

| 脚本 | 用途 |
|---|---|
| `ab-arm.sh` | 同 prompt、同 headroom、同构建下对照 arena / noarena |
| `ab-control.sh` | A/B/A/B 受控对照：每轮先 drop caches 并还原 expert profile，排除启动期漂移 |
| `ab-diag.sh` | 单请求冷跑 + 全程内存采样，把引擎日志与内核行为并排读 |
| `_run_256k_ab.sh` / `_run_strata_ab.sh` | 跑 harness 并回显引擎侧 parking/restore 行 |

**写盘代价与内存**

| 脚本 | 用途 |
|---|---|
| `_probe_wear.sh` | 写盘实测（设备级 + 进程级交叉验证） |
| `_probe_wear_raise.sh` | 脏页阈值杠杆验证（证明只降 10%） |
| `_probe_arena_write.py` | 合成探针：隔离 arena 落盘机制（内存宽裕时的「假象」来源） |
| `_probe_ssd_wear.sh` | 物理盘型号／容量／磨损读数 |
| `_probe_memavailable.sh` | 内核对 `MemAvailable` 的定义与内核侧口径 |

**驻留与可复现性**

| 脚本 | 用途 |
|---|---|
| `_probe_repro_4.sh` | 可复现性：连续 4 次启动的驻留（干净基线 6/6 满） |
| `_probe_boot_dist.sh` | 带／不带 `drop_caches` 的启动分布 |
| `_probe_lendable.sh` | 驻留／配置／内存探针 |
| `_probe_bootblocks.sh` | 从引擎日志提取每次启动的决策块 |
| `_probe_restart_degrade.sh` | 重启退化探查 |
| `_probe_profile_arena.sh` | profile／arena／内核参数探针 |
| `_probe_strata_diskpark.sh` / `_probe_strata_lend.sh` | 引擎开关与启动 INFO 勘察 |

**收尾**

| 脚本 | 用途 |
|---|---|
| `_run_regression.sh` | 会话测试族回归 |
| `_final_verify.sh` | 收尾核验（服务／配置／部属／补丁／交付物） |
| `_probe_unit.sh` | systemd 单元与生效配置探针 |
| `_probe_stage_diff.sh` | 暂存补丁与工作树一致性 |
| `_sync_after_comment.sh` | 源码改动同步回工作树（开发用） |
| `_prep_multi256k.sh` / `_kill_256k_test.sh` | 压测前准备／中断后收场 |

## 五、如何复现

```bash
# 1) 打补丁 + 编译 + 部属 + 重启 + 回归
bash patches/strata-file-cache/apply-to-strata.sh

# 2) 头条基准（需引擎已在满驻留下运行）
bash scripts/headline-run.sh

# 3) 多路
LANES=3 bash scripts/_run_lanes.sh

# 4) 写盘代价
bash scripts/_probe_wear.sh
```

**判读三件事，缺一不可**：

1. `FileExpertSource: N of the prompt path's 2983 lendable slots` —— 专家驻留够不够（要 2983）。
2. `cache_n` 对比 `read` —— 前缀有没有命中（应看到 `read=33`）。
3. `evictions=0` 加 `restored … in … ms` —— 停放没被挤掉、恢复是秒级。

> **脚本路径说明**：这些脚本是为本机布局写的，里面写死了检出路径
> （如 `/mnt/d/work/AI PROGRAME/CURSORT1` 与 `/home/cx/src/Strata`），
> 换机器运行时请按自己的检出调整 `SRC` / `HARNESS` 等变量。

> **报数字的前提**：先确认 VM 干净。被其它服务污染的宿主机（swap 已用、docker/ollama 等争抢）会让驻留单调下滑，
> 并给出 872 tok/s 这类假数字；干净基线上连续 6 次启动都是 2983/2983。

## 六、已知问题与注意

- **引擎的「page-locked」是 `cudaHostAlloc` 的页锁（计入 `Shmem`），不是 `mlock`**（`LimitMEMLOCK=64 MiB`、`VmLck: 0`）。
- **`cache_n=0` 不等于专家缓存有问题**。专家缓存命中率一直正常（89–94%）；`cache_n` 指的是会话 KV 前缀命中，两层缓存别混。
- **上游仓库已前进**：本补丁基线是 `99f3dbd`；若上游 HEAD 已移动，`git apply` 可能需要处理上下文偏移。
- 快照落盘会消耗 SSD 写入寿命（见「代价」一节）。

## 七、双远程

同一份代码推两个远程，GitHub 连不上时用 Gitee：

| 远程 | 地址 |
|---|---|
| `origin` | GitHub — `https://github.com/chenxi750328ai/local-llm-deployment.git` |
| `gitee` | Gitee — `https://gitee.com/chenxi0328/local-llm-deployment.git` |

```bash
git push origin main && git push gitee main
```

认证用 PAT（**不要把令牌写进 `git remote` URL**，会落到 `.git/config`）。
