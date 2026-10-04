#!/usr/bin/env bash
# 打印 strata-q2_0.log 里每一次启动的关键块：arena 行 -> resident 决策 -> lendable 结果
set -u
LOG=/home/cx/src/Strata/strata-q2_0.log
grep -nE 'file arena|RAM room for the complement|RAM budget|allocating .* cache complement|resident complement|resident RAM mode|lendable slots|available RAM|WARNING: the whole resident|complement:|GPU cache' "$LOG" | tail -80
echo
echo "=== 只看 'available' 数值 ==="
grep -oE '\([0-9.]+ GiB available minus' "$LOG" | tail -20
