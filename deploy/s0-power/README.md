# s0 电源管理（睡眠 / 唤醒）

## 现状（2026-12-10 核实）

- s0 目前处于**关机**状态（Henry 2026-12-09 晚手动关机）。关机状态下 RTC 闹钟与魔术包都无效——两者都只对休眠/待机态生效。
- s0 真正的上网链路是 USB 免驱网卡 NetGear WNA1000M（rtl8192cu，MAC 04:a1:51:6b:35:98，接口 wlx04a1516b3598）；母板板载有线口 `enp3s0` **没插网线**（NO-CARRIER）。
- 后果：**USB WiFi 网卡不吃魔术包**，且 S3/S5 下 USB 口常掉电。所以「局域网某台机器发魔术包唤醒 s0」在当前硬件下无效，除非先接有线口。

两条互不替代的路：

**A. RTC 自醒（不依赖硬件改动）** — s0 自己设闹钟再睡，到点自己醒。需要 s0 已经开机并跑起睡眠循环。这是当前唯一不靠任何常开机器的路。

**B. 魔术包按需唤醒（真正「想叫醒就叫醒」）** — 必须先满足硬件前提，见下。

## 路径 A：RTC 自醒

1. s0 开机（目前唯一手段是机箱电源键；一旦路径 B 打通就不用了）。
2. 装睡眠循环：
   ```bash
   bash deploy/s0-power/install-sleep-cycle.sh
   ```
3. 只读校验：
   ```bash
   bash /usr/local/sbin/s0-sleep-cycle.sh --status
   ```
   输出 `wakealarm=` 与 `next_wake=`；`wakealarm=0` 表示闹钟没武装上。
4. 实测一轮（睡 5 分钟自己回来）：
   ```bash
   bash /usr/local/sbin/s0-sleep-cycle.sh --wake-in 5
   ```
   醒来后看 `tailscale status` 里 s0 是否恢复 online、`openbot.service` 是否 active。

配置在 `/etc/s0/sleep-cycle.env`：`MODE`（suspend/hibernate）、`SLEEP_AT`、`WAKE_AT`。改完 `systemctl restart s0-sleep-cycle.timer` 生效。

S3 vs S4 的取舍：
- `suspend`（S3）：唤醒快，但 S3 下 USB 口常掉电，**USB WiFi 网卡可能醒不过来**，等于醒来但失联。
- `hibernate`（S4）：resume 像开机，USB 网卡会重新枚举，最适合 USB 网卡的 s0；代价是 swap 必须 ≥ 物理内存，且唤醒慢一点。
判定看 `deploy/s0-power-probe.sh` 的 `VERDICT_S3` / `VERDICT_S4` / `VERDICT_HIBERNATE`。

## 路径 B：魔术包按需唤醒

硬件前提（两条都要满足）：
1. 网线插到**母板板载口 `enp3s0`**（不是 USB 网卡）。
2. BIOS：`Wake on LAN = Enabled`、`ErP Ready = Disabled`、`Resume by PCI-E/PME = Enabled`。

拿到 MAC：s0 在线时 `cat /sys/class/net/enp3s0/address`；或从网关 192.168.1.1 的 ARP/DHCP 绑定表查 192.168.1.10 对应 MAC。**不要用 USB 网卡的 MAC 04:a1:51:6b:35:98**。

发送端必须在 `192.168.1.0/24` 内（魔术包是二层帧，不跨路由器）：
- 192.168.1.6 msi-z790p（Windows）
- 192.168.1.11 hp（Debian）
- 192.168.1.2 dh-mbp.local（Mac）
- 192.168.1.1 网关（192.168.1.0/24 的路由器，中国移动智能家庭网关，是否自带「网络唤醒」待确认）

CI 出口在公网，**发不到家里广播**，所以唤醒包必须由家里那台的机器发。

发包命令（先 `ip route get 192.168.1.10` 确认自己在同网段）：
```bash
etherwake -i <出口网卡名> <MAC>            # 首选
wakeonlan -i <网卡> <MAC>                  # 次选
python3 -c "import socket;p=b'\xff'*6+bytes.fromhex('<MAC去冒号>')*16;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1);s.sendto(p,('192.168.1.255',9))"
```

## CI 通道

- 仓库 `ffstreet/openbot-x`，分支 `deploy/s0-power-x`。
- `.github/workflows/s0-power.yml`：dispatch 触发 → Tailscale SSH 到 `root@100.125.10.2` 执行 `deploy/s0-power-probe.sh`，输出写 `$GITHUB_STEP_SUMMARY`（步骤日志在 blob 存储上会被代理挡，只能读 summary）。
- 已知坑：tailscale/action 默认 `ssh-strict: true`，runner 上没有 s0 的主机密钥会直接失败；已改 `ssh-strict: false` 并透传远端退出码（commit 68c63dc）。s0 的 `device.sshEnabled` 现为 true。

## 文件

- `deploy/s0-power/s0-sleep-cycle.sh` — 睡眠循环本体（设 RTC 闹钟、休眠、醒来自检、`--status` 只读）。
- `deploy/s0-power/install-sleep-cycle.sh` — 在 s0 上装脚本 + systemd timer。
- `deploy/s0-power/s0-sleep-cycle.service` / `.timer` — systemd 单元。
- `deploy/s0-power/sleep-cycle.env.example` — 配置样例。
- `deploy/s0-power-probe.sh` — 硬件体检：网卡归属、`Supports Wake-on`、`mem_sleep`、swap、RTC、服务状态，输出 `VERDICT_S3` / `VERDICT_S4` / `VERDICT_HIBERNATE` / `VERDICT_WOL`。
- `deploy/s0-wake.sh` — 魔术包发包脚本（旧版，按 ARP 查 MAC，需有线口已接好）。
