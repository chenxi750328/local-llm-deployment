#!/bin/bash
# Hourly KV slot checkpoint cleanup.
# 2026-12-21: 原版只扫 /mnt/wsl-models/kv-slots（27B 道），kv-slots-35b 无人清理
#   一直涨（总裁 12-21 发现）。现扩到全部 slot 目录，且 fp-*.bin 与 s-session-*.bin
#   两类分别限量；任何被进程打开的文件永不删。
# 政策：每目录保留最新 KEEP_FP 个 fp-*.bin + 最新 KEEP_SESS 个 s-session-*.bin
set -u
DIRS=(/mnt/wsl-models/kv-slots /mnt/wsl-models/kv-slots-35b /mnt/wsl-models/kv-slots-matrix /mnt/wsl-models/qwen4-slots /mnt/h/kv-slots /home/cx/dptest/kv-lanes/slots)
KEEP_FP=8
KEEP_SESS=4

declare -A OPEN=()
for fd in /proc/[0-9]*/fd/*; do
  target=$(readlink "$fd" 2>/dev/null) || continue
  case "$target" in
    /mnt/wsl-models/kv-slots*/*|/mnt/wsl-models/qwen4-slots/*|/mnt/h/kv-slots/*|/home/cx/dptest/kv-lanes/slots/*) OPEN["$target"]=1 ;;
  esac
done

clean_pattern() { # $1=dir $2=pattern $3=keep
  local DIR=$1 PAT=$2 KEEP=$3
  [ -d "$DIR" ] || return 0
  mapfile -t FILES < <(find "$DIR" -maxdepth 1 -type f -name "$PAT" -printf '%T@\t%p\n' | sort -nr | cut -f2-)
  local kept=0 removed=0 f
  for f in "${FILES[@]}"; do
    if [[ -n "${OPEN[$f]:-}" ]]; then kept=$((kept + 1)); continue; fi
    if (( kept < KEEP )); then kept=$((kept + 1)); continue; fi
    rm -f -- "$f"
    echo "removed $f"
    removed=$((removed + 1))
  done
  echo "kv-slots-cleanup dir=$DIR pattern=$PAT kept=$kept removed=$removed total=${#FILES[@]}"
}

for d in "${DIRS[@]}"; do
  clean_pattern "$d" 'fp-*.bin' "$KEEP_FP"
  clean_pattern "$d" 's-session-*.bin' "$KEEP_SESS"
done
