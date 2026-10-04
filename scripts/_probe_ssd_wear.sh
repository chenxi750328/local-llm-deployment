#!/usr/bin/env bash
echo "=== WSL 根文件系统挂在哪块物理盘 ==="
lsblk -o NAME,ROTA,SIZE,MOUNTPOINT 2>/dev/null | head -12
echo
echo "=== 宿主 NVMe 型号与容量 ==="
/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -Command "Get-PhysicalDisk | Select-Object DeviceId,FriendlyName,MediaType,@{n='GB';e={[math]::Round(\$_.Size/1GB,0)}},SerialNumber | Format-Table -AutoSize" 2>/dev/null | tr -d '\r'
echo
echo "=== 各盘符归属 ==="
/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -Command "Get-Partition | Where-Object DriveLetter | ForEach-Object { \$d=Get-Disk -Number \$_.DiskNumber; '{0}: disk{1} {2}' -f \$_.DriveLetter,\$d.Number,\$d.FriendlyName }" 2>/dev/null | tr -d '\r'
echo
echo "=== WSL ext4 当前已写量（如果能看到）==="
cat /sys/block/sdd/stat 2>/dev/null | awk '{printf "reads=%s  read_sectors=%s  writes=%s  write_sectors=%s (1 sector=512B)\n",$1,$3,$5,$7}'
echo "累计写入: $(awk '{printf "%.1f GiB\n",$7*512/1024/1024/1024}' /sys/block/sdd/stat 2>/dev/null)"
echo
echo "=== swap 的写入量（对比：现在这条路的写放大）==="
grep -E "pswpin|pswpout" /proc/vmstat 2>/dev/null | awk '{printf "%s = %s 页 = %.1f GiB\n",$1,$2,$2*4096/1024/1024/1024}'
