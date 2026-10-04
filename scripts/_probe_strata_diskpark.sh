#!/usr/bin/env bash
SRC=/home/cx/src/Strata
echo "=== 引擎 help 里所有 file/dir/disk/mmap/pin 相关开关 ==="
"$SRC/engine/strata" --help 2>&1 | grep -i -E "file|dir|path|disk|ssd|swap|mmap|pin|lock" | head -40
echo
echo "=== conversation cache 是否有文件后端 ==="
"$SRC/engine/strata" --help 2>&1 | grep -i -B2 -A4 "conversation-cache" 
echo
echo "=== 文档里停放快照的实现细节（pin/page-lock/swap/file）==="
grep -n -i -E "parked|parking" "$SRC/docs/DETAILS.md" | head -20
echo "---- 上下文"
grep -n -A6 -i "Snapshots contain running state" "$SRC/docs/DETAILS.md"
echo
echo "=== swap 在哪里、是不是 NVMe ==="
cat /proc/swaps
echo "--- 块设备"
lsblk -o NAME,ROTA,SIZE,MOUNTPOINT 2>/dev/null | head -25
echo "--- WSL swap vhdx 位置（Windows 侧默认）"
ls -la /mnt/c/Users/chenx/AppData/Local/Temp/swap.vhdx 2>/dev/null || echo "(默认位置没有)"
ls -la /mnt/d/*swap* /mnt/e/*swap* /mnt/f/*swap* 2>/dev/null | head
echo
echo "=== 本机 NVMe/SSD 盘型 ==="
/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -Command "Get-PhysicalDisk | Select-Object DeviceId,FriendlyName,MediaType,Size,BusType | Format-Table -AutoSize" 2>/dev/null | tr -d '\r'
