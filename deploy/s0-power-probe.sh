#!/usr/bin/env bash
# s0 电源/网卡/WoL 只读探测 v4
# 2026-12-10 修订：新增 WoL 可行性判定与休眠档位判定。
set -uo pipefail

echo "=== 1. NIC 与链路 ==="
ip -br addr 2>&1
ip route 2>&1
command -v ethtool || echo "NO ethtool"
for i in $(ls /sys/class/net | grep -v "^lo$"); do
  echo "--- $i ---"
  echo "mac=$(cat /sys/class/net/$i/address 2>/dev/null) carrier=$(cat /sys/class/net/$i/carrier 2>/dev/null) wol=$(cat /sys/class/net/$i/wol 2>/dev/null)"
  echo "sysfs: $(readlink -f /sys/class/net/$i 2>/dev/null)"
  ethtool -i "$i" 2>&1 | head -4
  ethtool "$i" 2>&1 | grep -Ei "wake-on|supports wake|link detected"
done
lspci -nn 2>/dev/null | grep -Ei "ethernet|network"
lsusb 2>/dev/null | grep -Ei "net|wireless|realtek"
lsusb -t 2>&1 | head -30

echo
echo "=== 2. 电源状态 ==="
cat /sys/power/state 2>&1
cat /sys/power/mem_sleep 2>&1

echo
echo "=== 3. RTC 闹钟 ==="
ls -l /dev/rtc* 2>&1
ls /sys/class/rtc 2>&1
cat /sys/class/rtc/rtc0/wakealarm 2>&1
command -v rtcwake || echo "NO rtcwake"

echo
echo "=== 4. 内存与交换 ==="
free -h 2>&1
swapon --show 2>&1

echo
echo "=== 5. 关键服务 ==="
for u in ssh tailscaled nginx docker openbot; do echo "$u: $(systemctl is-active $u 2>&1)"; done

echo
echo "=== 6. BIOS / ACPI ==="
cat /sys/class/dmi/id/product_name /sys/class/dmi/id/bios_version /sys/class/dmi/id/board_name 2>&1

echo
echo "=== 7. 局域网常开主机 ==="
ip neigh show 2>&1 | head -30
