#!/usr/bin/env bash
# s0 电源/网卡/WoL 只读探测（不改任何状态）
set -uo pipefail
echo "=== 1. NIC 与链路 ==="
ip -br addr 2>&1
ip route 2>&1
command -v ethtool || echo "NO ethtool"
for i in $(ls /sys/class/net | grep -v "^lo$"); do
  echo "--- $i ---"
  echo "mac: $(cat /sys/class/net/$i/address 2>/dev/null)"
  echo "carrier: $(cat /sys/class/net/$i/carrier 2>/dev/null)"
  echo "wol: $(cat /sys/class/net/$i/wol 2>/dev/null)"
  ethtool -i "$i" 2>&1 | head -4
  ethtool "$i" 2>&1 | grep -Ei "wake-on|supports wake|link detected|speed|duplex"
  cat /sys/class/net/$i/device/uevent 2>/dev/null | head -6
done
lspci -nn 2>/dev/null | grep -Ei "ethernet|network"

echo "=== 2. 电源状态 ==="
cat /sys/power/state 2>&1
cat /sys/power/mem_sleep 2>&1
systemctl list-units --type=target 2>/dev/null | grep -Ei "sleep|suspend|hibernate"
grep -rIn . /etc/systemd/logind.conf.d/ 2>/dev/null
grep -Ei "HandleLidSwitch|IdleAction|IdleTimeout" /etc/systemd/logind.conf 2>/dev/null

echo "=== 3. RTC 闹钟 ==="
ls -l /dev/rtc* 2>&1
ls /sys/class/rtc 2>&1
cat /sys/class/rtc/rtc0/wakealarm 2>&1
command -v rtcwake || echo "NO rtcwake"

echo "=== 4. 内存与交换 ==="
free -h 2>&1
swapon --show 2>&1

echo "=== 5. 运行中的服务 ==="
systemctl list-units --type=service --state=running --no-pager 2>/dev/null | head -35

echo "=== 6. BIOS / ACPI ==="
cat /sys/class/dmi/id/product_name /sys/class/dmi/id/bios_version /sys/class/dmi/id/board_name 2>&1
dmesg 2>/dev/null | grep -iE "rtc|acpi|pm:" | tail -20

echo "=== 7. 局域网常开主机盘点（唤醒包必须同网段广播） ==="
ip neigh show 2>&1 | head -30
for h in $(seq 1 24); do
  ip=$(printf "192.168.1.%s" "$h")
  if ping -c1 -W1 "$ip" >/dev/null 2>&1; then
    mac=$(ip neigh show "$ip" 2>/dev/null | awk "{print \$5}")
    echo "UP  $ip  mac=$mac"
  fi
done
