#!/usr/bin/env bash
# 探查：为什么武装 file arena 后连续重启会让 lendable 单调下滑。
# 每轮：停服务 -> 等 -> 记录 meminfo（引擎不在时的干净基线）-> 启服务 -> 记录结果。
set -u
SRC=/home/cx/src/Strata
LOG=$SRC/strata-q2_0.log

mem() {
  awk '/MemTotal|MemFree|MemAvailable|Cached|SwapTotal|SwapFree|Dirty|Mlocked/{printf "%s=%s ", $1, $2}' /proc/meminfo
  echo
}

for round in 1 2 3; do
  echo "########## 轮 $round ##########"
  systemctl stop strata >/dev/null 2>&1
  pkill -f 'engine/strata --serve' >/dev/null 2>&1
  sleep 12
  echo "[停止后-干净基线]"; mem
  echo "  残留进程: $(pgrep -fc 'engine/strata --serve' || echo 0)"
  echo "  arena 文件残留: $(ls -la /home/cx/strata-data/conv-cache 2>/dev/null | tail -n +2 | wc -l) 项"

  BEFORE=$(wc -l < "$LOG")
  systemctl start strata
  for i in $(seq 1 90); do
    code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/v1/models || true)
    [ "$code" = "200" ] && break
    sleep 2
  done
  sleep 3
  TAIL=$(tail -n +$((BEFORE+1)) "$LOG")
  echo "[启动后]"
  echo "$TAIL" | grep -E 'lendable slots|resident RAM mode' | sed 's/^/  /'
  echo "  $(mem)"
  echo
done
