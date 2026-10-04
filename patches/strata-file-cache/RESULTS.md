# Strata NVMe 文件 arena · 证据

目标：多路并发下 KV 快照停放不牺牲专家驻留，切换命中 100% 前缀、秒级恢复。

组成：
- `strata-file-cache.patch` —— 引擎源码补丁（6 文件，+883/−164），可干净 `git apply` 到 base `99f3dbd`。
- `apply-to-strata.sh` —— 一键重打：打补丁 → 改 unit/config → 编译 → 部属到 `engine/strata` → 重启 → 跑测试族。
- `make-patch.sh` —— 从工作树重新生成补丁（含新增文件）。
- `sync-build-run.sh` —— 开发循环：暂存文件 → 工作树 → 编译 → 跑测试族。
- `multilane-test.py` —— 多路长会话压测harness（`--tokens --lanes --rounds`）。

---

## 1. 功能验收（254K token/路，满驻留 2983/2983 = 22.75 GiB）

### 2 路 × 3 轮（`headline-run.sh`）

```
lane0 turn0: cache_n=0      read=255519  prefill=2016.5 tok/s (126715.7 ms) wall=136.6s
lane1 turn0: cache_n=0      read=255379  prefill=1933.4 tok/s (132089.8 ms) wall=146.0s
lane0 turn1: cache_n=255514 read=33      prefill=4.9 tok/s (6782.3 ms)  wall=10.4s
lane1 turn1: cache_n=255374 read=33      prefill=10.9 tok/s (3030.7 ms) wall=3.8s
lane0 turn2: cache_n=255542 read=33      prefill=9.4 tok/s (3523.2 ms)  wall=4.2s
lane1 turn2: cache_n=255402 read=33      prefill=10.1 tok/s (3278.9 ms) wall=3.9s
```

引擎侧：

```
prompt 255519 tokens = 0 reused + 255519 read in 126716 ms (2016.5 tok/s)
resident RAM: 22.75 GiB of experts in RAM, 0 exchanged with the VRAM tier, 0 blob reads from the file
conversation cache: parked 255527 tokens in 3553.4 ms; parked=2 bytes=5060557288 evictions=0
conversation cache: restored 255514 tokens (checkpoint) in 2443.5 ms
conversation cache: restored 255374 tokens (checkpoint) in 2367.6 ms
conversation cache: restored 255542 tokens (checkpoint) in 2775.6 ms
conversation cache: restored 255402 tokens (checkpoint) in 2559.9 ms
```

- 恢复耗时 **2.37 – 2.78 s**，`evictions=0`，冷 prefill **1933 – 2016 tok/s**，**0 次 blob 读**。

### 3 路 × 3 轮（`_run_lanes.sh`，`LANES=3`）

```
lane0/1/2 turn0: prefill = 2013.0 / 1958.7 / 1914.0 tok/s
6/6 restore 全中，cache_n ≈ 255.4k – 255.6k，每次只 read 33 token
restored 255514 … in 2793.7 ms
restored 255374 … in 2843.9 ms
restored 255573 … in 2872.8 ms
restored 255542 … in 2754.6 ms
restored 255402 … in 3436.0 ms
restored 255601 … in 3213.6 ms
evictions=0，parked=3，停放总量 16243359388 B = 15.13 GiB
```

- **3 路是上限**：停放预算 `--conversation-cache-mib 16384`（16 GiB），3 路已占 15.13 GiB，4 路必然溢出驱逐。每路 254K 快照 ≈ 4.7–5.1 GiB。

## 2. 「专家不损失」的量级（超线性）

| 驻留 | prefill | blob 读次数 |
|---|---|---|
| 22.65 GiB（2903/2983 槽） | **1198 tok/s** | 5280 |
| 22.75 GiB（2983/2983 槽） | **2016 tok/s** | **0** |

差 80 个槽、0.1 GiB，速度差 1.7 倍。机制：缺槽专家走 mmap 冷页错误，一次缺专家触发数百次 4K 页读。所以「专家全驻留」是 prefill 速度的关键开关，`STRATA_RESIDENT_HEADROOM_GIB=4` 就是为此。

## 3. 代价：停放确实写盘（实测）

`_probe_wear.sh`，2 路 × 2 轮（4 次 park），`/sys/block/sdd/stat` 与进程 `write_bytes` 双向交叉验证：

| 场景 | 落盘 |
|---|---|
| 默认脏页阈值 | **8.264 GiB**（进程侧 8.249 GiB，一致） |
| `dirty_background_bytes=16G` + `dirty_bytes=24G` | **7.441 GiB**（−10%） |
| 合成探针：写 8 GiB + 停留 5 s + punch（内存宽裕） | 默认 1603.5 MiB → 提高阈值后 **27.6 MiB** |

结论：
- 满驻留时专家吃掉 RAM，内核**必须回写**才能把快照页变成可回收的干净页 —— 回写是「换回 RAM」的代价，不是 bug。`PUNCH_HOLE` 只免掉尚未回写的部分。
- **提高全局脏页阈值无效（−10%）**，而且在无专家驻留时会给出「27.6 MiB」的假象；不要为此改系统 sysctl。
- 换算：约 2 GiB/次换道；600 TBW 盘约 30 万次换道。相对「不修 = 每次重算 255K 前缀（130 s + 19 GiB 只读）」仍大幅划算。

## 4. 回归

```
conversation_arena_test       6212 checks passed
conversation_cache_test       4175 checks passed
conversation_memory_test        23 checks passed
conversation_transfer_test      exit 0
conversation_validation_test   972 host-only checks passed
conversation_snapshot_test    1889 checks passed
```

## 5. 代码提交

Strata 源码已提交到分支 `feat/conversation-cache-file`：

```
commit ec6421d9d9fb2660eafe84eb99e6712348c9d07c
feat(conversation): park KV snapshots on an NVMe file arena

 CMakeLists.txt                              |   8 +-
 include/strata/core/conversation_arena.hpp  | 104 ++++++++
 include/strata/core/conversation_buffer.hpp | 399 +++++++++++++++++-----------
 src/core/conversation_arena.cpp             | 227 ++++++++++++++++
 src/core/conversation_arena_test.cpp        | 250 +++++++++++++++++
 src/program/generate.cpp                    |  59 +++-
 6 files changed, 883 insertions(+), 164 deletions(-)
```

- **只提交 6 个源码文件**。`strata-q2_0.json.bak*`、`vramcache-*.json`、`vt-*.json` 是实验残留，而且**没有被 `.gitignore` 覆盖**（已用 `git check-ignore` 逐个确认），所以按路径显式挑选提交，没用 `git add -A`。提交后工作树剩下的全是这些残留。
- 该分支**没有配置上游**，所以提交只在本机，**未 push**（远端是 `gh-proxy.com` 代理的第三方仓库）。
- `strata-file-cache.patch` 就是这个提交的等价可移植副本，供其它机器/检出使用。

## 6. 复现

```bash
# 一次性重打（含编译、部属、重启、回归）
bash apply-to-strata.sh

# 头条测量：满驻留 + 2 路 254K × 3 轮
bash /mnt/d/work/AI\ PROGRAME/CURSORT1/scripts/headline-run.sh

# 3 路
LANES=3 bash /mnt/d/work/AI\ PROGRAME/CURSORT1/scripts/_run_lanes.sh
```

判读三件事，缺一不可：
1. `FileExpertSource: N of the prompt path's 2983 lendable slots` —— 专家驻留。
2. `cache_n` vs `read` —— 前缀命中（应 `read=33`）。
3. `evictions=0` + `restored … in … ms` —— 停放没被挤掉、恢复是秒级。

**报数字前先确认 VM 是干净的**：旧的、被其它服务污染的 VM 会让驻留单调下滑并给出 872 tok/s 的假数字；干净基线上 6/6 次启动都是 2983/2983。
