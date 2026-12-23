#!/bin/bash
# qwen4-vision-swap-chain.sh — 总裁令「那就换啊」：给 QW4 35B 加视觉（mmproj）
# 链路：断点续传下载 → 校验(size+GGUF magic) → 备份 run 脚本 → 梯度换装 A/B/C → 每级冒烟 → 全败自动回滚 D
#       → 成功后才走 dsh-config-apply 闸门给 qwen4/qwen4-a3b 加 image modality
# 取消：touch /tmp/qwen4-vision-swap-CANCEL
set -u
LOG=/home/cx/dptest/reports/qwen4-vision-swap.log
CANCEL=/tmp/qwen4-vision-swap-CANCEL
RUN=/home/cx/dptest/kv-lanes/run-qwen4-35b.sh
MM=/mnt/wsl-models/qwen4-gguf/mmproj-F16.gguf
TARGET=899283200
URL="https://hf-mirror.com/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/mmproj-F16.gguf"
UNIT=llama-qwen4-35b.service
ANCHOR='-ot "per_layer.*=CPU" --no-webui \'
log(){ echo "[$(date '+%F %T')] $*" | tee -a "$LOG"; }
fail_exit(){ log "FAIL: $*"; exit 1; }

# ---------- 阶段0：下载（断点续传，最长 6h） ----------
log "=== 阶段0 下载 mmproj（当前 $(stat -c%s "$MM" 2>/dev/null || echo 0)/$TARGET B） ==="
DL_DEADLINE=$(( $(date +%s) + 21600 ))
while [ "$(date +%s)" -lt "$DL_DEADLINE" ]; do
  [ -f "$CANCEL" ] && { log "取消旗标出现，中止"; exit 3; }
  sz=$(stat -c%s "$MM" 2>/dev/null || echo 0)
  [ "$sz" -ge "$TARGET" ] && break
  curl -sL -C - --retry 3 --retry-delay 10 --max-time 600 -o "$MM" "$URL"
  sz=$(stat -c%s "$MM" 2>/dev/null || echo 0)
  log "下载进度 $sz/$TARGET B"
  sleep 15
done
sz=$(stat -c%s "$MM" 2>/dev/null || echo 0)
[ "$sz" -ge "$TARGET" ] || fail_exit "下载未完成（$sz/$TARGET B），放弃换装，服务保持原状"
head -c4 "$MM" | grep -q GGUF || fail_exit "mmproj 校验失败：前4字节不是 GGUF magic"
log "下载完成且 magic 校验通过（$sz B）"

# ---------- 阶段1：备份 + 工具函数 ----------
BAK="${RUN}.bak-$(date +%Y%m%d-%H%M%S)"
cp "$RUN" "$BAK" || fail_exit "备份失败"
log "备份 run 脚本 → $BAK"

svc_nr(){ sudo systemctl show -p NRestarts --value "$UNIT" 2>/dev/null || echo 0; }
wait_health(){
  local i
  for i in $(seq 1 96); do
    curl -sf --max-time 3 http://127.0.0.1:8123/health >/dev/null 2>&1 && return 0
    if ! sudo systemctl is-active --quiet "$UNIT"; then return 2; fi
    sleep 5
  done
  return 1
}
smoke(){
  python3 -c "from PIL import Image; Image.new('RGB',(224,224),(220,20,20)).save('/tmp/qwen4-vision-smoke.png')" 2>>"$LOG" || return 1
  local b64 resp
  b64=$(base64 -w0 /tmp/qwen4-vision-smoke.png)
  resp=$(curl -s --max-time 120 http://127.0.0.1:8123/v1/chat/completions \
    -H 'Content-Type: application/json' \
    -d "{\"model\":\"qwen4-35b-a3b-128k\",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:image/png;base64,$b64\"}},{\"type\":\"text\",\"text\":\"这张图是什么颜色？只回答一个词。\"}]},{\"max_tokens\":20}]" 2>>"$LOG")
  log "冒烟响应：$(echo "$resp" | head -c 300)"
  echo "$resp" | grep -qE '红|red' && return 0 || return 1
}

# ---------- 阶段2：梯度换装 ----------
# A: 仅 --mmproj；B: A + -ub 256；C: B + -c 降到 98304；D: 回滚
LADDER=("A|--mmproj" "B|--mmproj -ub 256" "C|--mmproj -ub 256 -c 98304")
SUCCESS=0
for step in "${LADDER[@]}"; do
  [ -f "$CANCEL" ] && { log "取消旗标出现，中止（当前服务状态保留）"; exit 3; }
  label=${step%%|*}; extra=${step#*|}
  log "=== 尝试 $label：$extra ==="
  cp "$BAK" "$RUN"
  # 在锚点行后插入 --mmproj 与额外参数
  python3 - "$RUN" "$MM" "$extra" <<'PYEOF'
import sys, re
run, mm, extra = sys.argv[1], sys.argv[2], sys.argv[3]
lines = open(run, encoding='utf-8').read().splitlines(keepends=True)
out = []
anchor = '-ot "per_layer.*=CPU" --no-webui'
ins = f'  --mmproj "{mm}"' + (' ' + extra.replace('--mmproj', '').strip() if extra.replace('--mmproj', '').strip() else '') + ' \\\n'
hit = False
for ln in lines:
    out.append(ln)
    if anchor in ln and not hit:
        out.append(ins)
        hit = True
if not hit:
    sys.exit('anchor not found')
# C 级：把 -c 131072 降为 -c 98304
if '-c 98304' in extra:
    out = [l.replace('-c 131072', '-c 98304') for l in out]
open(run, 'w', encoding='utf-8').writelines(out)
PYEOF
  [ $? -eq 0 ] || fail_exit "$label：run 脚本打补丁失败（锚点未找到）"
  NR0=$(svc_nr)
  sudo systemctl stop "$UNIT" 2>/dev/null
  sudo systemctl reset-failed "$UNIT" 2>/dev/null
  sudo systemctl restart "$UNIT"
  log "$label：服务已重启，等待 :8123 探活（≤8min）"
  wait_health; rc=$?
  if [ "$rc" -eq 2 ]; then log "$label：服务进程挂了（crash），判失败"; continue; fi
  if [ "$rc" -ne 0 ]; then log "$label：8min 内未探活成功，判失败"; continue; fi
  NR1=$(svc_nr)
  if [ "$NR1" -gt "$NR0" ]; then log "$label：NRestarts 增长（$NR0→$NR1），判失败"; continue; fi
  log "$label：探活通过，跑视觉冒烟（红 224×224 PNG）"
  if smoke; then
    log "$label：冒烟通过 ✅ 视觉换装成功"
    SUCCESS=1
    break
  fi
  log "$label：冒烟未通过，试下一级"
done

# ---------- 阶段3：回滚或收尾 ----------
if [ "$SUCCESS" -ne 1 ]; then
  log "=== 梯度全败，回滚到 $BAK ==="
  cp "$BAK" "$RUN"
  sudo systemctl restart "$UNIT"
  wait_health && log "回滚后探活通过，服务恢复原状" || log "警告：回滚后探活仍失败，请人工检查"
  fail_exit "视觉换装失败（A/B/C 全败），已回滚"
fi

# ---------- 阶段4：DSH modality 过闸门（仅成功后） ----------
[ -f "$CANCEL" ] && { log "取消旗标出现：视觉服务已换好，但跳过 DSH 配置变更"; exit 0; }
log "=== 阶段4：DSH 配置加 image modality（走闸门） ==="
CFG_SRC=/home/cx/.dsh-02/profiles/web/cordis.patch.yml
python3 - "$CFG_SRC" /tmp/cfg-new.yml <<'PYEOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
text = open(src, encoding='utf-8').read()
count = 0
for marker in ('\n      qwen4:\n', '\n      qwen4-a3b:\n'):
    i = text.find(marker)
    if i < 0:
        sys.exit(f'marker not found: {marker!r}')
    j = text.find('defaultInput:\n          - text\n', i, i + 4000)
    if j < 0:
        sys.exit(f'defaultInput anchor not found after {marker!r}')
    ins_at = j + len('defaultInput:\n          - text\n')
    text = text[:ins_at] + '          - image\n' + text[ins_at:]
    count += 1
open(dst, 'w', encoding='utf-8').write(text)
print(f'inserted image modality into {count} provider blocks')
PYEOF
[ $? -eq 0 ] || fail_exit "配置副本生成失败"
bash /home/cx/dptest/tools/dsh-config-apply.sh /tmp/cfg-new.yml --dry-run >>"$LOG" 2>&1 \
  || fail_exit "配置闸门 dry-run 失败"
bash /home/cx/dptest/tools/dsh-config-apply.sh /tmp/cfg-new.yml >>"$LOG" 2>&1 \
  || fail_exit "配置闸门 apply 失败（闸门应已自动回滚）"
python3 /home/cx/dptest/tools/dsh-frontend-check.py >>"$LOG" 2>&1 \
  && log "前端检查通过" || log "警告：前端检查未全绿，见日志"
log "=== 全部完成：QW4 35B 视觉已上线（DSH qwen4/qwen4-a3b 已含 image modality） ==="
exit 0
