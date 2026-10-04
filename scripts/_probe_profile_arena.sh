#!/usr/bin/env bash
set -u
SRC=/home/cx/src/Strata
echo "=== expert-profile.bin ==="
ls -la "$SRC/data/expert-profile.bin"
stat -c '%y %s %n' "$SRC/data/expert-profile.bin"
echo
echo "=== 是否有 pristine 备份 ==="
ls -la /tmp/expert-profile.pristine.bin 2>&1
stat -c '%y %s %n' /tmp/expert-profile.pristine.bin 2>&1
echo
echo "=== 当前 profile 与 pristine 是否相同 ==="
cmp "$SRC/data/expert-profile.bin" /tmp/expert-profile.pristine.bin && echo SAME || echo DIFFER
echo
echo "=== arena 目录 ==="
ls -la /home/cx/strata-data/conv-cache 2>&1
echo
echo "=== mount / 相关 ==="
findmnt -T /home/cx/strata-data/conv-cache -o TARGET,SOURCE,FSTYPE,SIZE,AVAIL 2>&1
findmnt -T /home/cx/src/Strata -o TARGET,SOURCE,FSTYPE,SIZE,AVAIL 2>&1
echo
echo "=== 内核 THP / 水位 ==="
grep -E 'AnonHugePages|Shmem|Unevictable|MemLocked' /proc/meminfo
for f in /sys/kernel/mm/transparent_hugepage/enabled /sys/kernel/mm/transparent_hugepage/defrag; do
  [ -r "$f" ] && echo "$f: $(cat $f)"
done
echo
echo "=== vm 参数 ==="
sysctl vm.overcommit_memory vm.min_free_kbytes vm.swappiness 2>&1
echo
echo "=== strata 服务上限 ==="
systemctl show strata -p LimitMEMLOCK -p MemoryMax -p MemoryHigh -p MemoryCurrent 2>&1
