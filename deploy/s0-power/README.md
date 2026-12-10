# s0 电源管理（睡眠 / 唤醒）

## 现状（2026-12-10 核实）

- s0 目前处于**关机**状态（Henry 2026-12-09 晚手动关机）。关机状态下 RTC 闹钟与魔术包都无效——两者都只对休眠/待机态生效。
- s0 真正的上网链路是 USB 免驱网卡 NetGear WNA1000M（rtl8192cu，MAC 04:a1:51:6b:35:98，接口 wlx04a1516b3598）；母板板载有线口 `enp3s0` **没插网线**（NO-CARRIER）。
- 后果：**USB WiFi 网卡不吃魔术包**，且 S3/S5 下 USB 口常掉电。所以「局域网某台机器发魔术包唤醒 s0」在当前硬件下无效，除非先接有线口。

两条互不替代的路：

**A. RTC 自醒（不依赖硬件改动）** — s0 自己设闹钟再睡，到点自己醒。需要 s0 已经开机并跑起睡眠循环。这是当前唯一不靠任何常开机器的路，也是本目录这套脚本做的事。

**B. 魔术包按需唤醒（真正「想叫醒就叫醒」）** — 必须先满足硬件前提，见下。

## 路径 A：RTC 自醒

原理：`rtcwake -m no -t <epoch>` 先把 RTC 闹钟武装好，再 `rtcwake -m mem|disk -t <epoch>` 休眠。RTC 到点把机器叫醒，**不经过网卡、不需要任何人在线**。

装（需要 s0 在线；s0 关机时这一步做不了）：
```bash
ACTION=install bash deploy/s0-power/s0-sleep-ctl.sh
```
或者由 CI 远程做（**推荐**，见下节）：
```
workflow: s0-power.yml   stage=sleep-install   mode=auto   sleep_at=02:00   wake_at=07:30
```

只读校验：
```bash
bash /usr/local/sbin/s0-sleep-cycle.sh --status
```
输出 `wakealarm=` 与 `next_wake=`；`wakealarm=0` 表示闹钟没武装上。

实测一轮（睡 5 分钟自己回来）：
```bash
ACTION=sleep-now WAKE_IN=5 bash /usr/local/sbin/s0-sleep-ctl.sh
```
醒来后看 `tailscale status` 里 s0 是否恢复 online、`openbot.service` 是否 active。

配置在 `/etc/s0/sleep-cycle.env`：`MODE`（auto/suspend/hibernate）、`SLEEP_AT`、`WAKE_AT`。

### S3 还是 S4

`MODE=auto` 的判定：内核支持 S4 且 `swap >= 物理内存` 就用 hibernate，否则用 suspend。

理由是本机的 USB 网卡：**S3 下 USB 口常掉电，resume 后网卡可能起不来**——机器醒了但在网络上等于没醒，还可能把 RTC 闹钟消耗掉却没人知道。S4 休眠到磁盘 resume 像开机，USB 会重新枚举。

代价：swap 必须 ≥ 物理内存，否则 resume 会失败。`swap_total_kb` 与 `mem_total_kb` 在 `--status` 里能看到。

## CI 远程控制面（s0-power.yml 的 stage 输入）

我可以从 CI 直接控制 s0 的睡眠循环，不必手上有 shell：

| stage | 作用 |
|---|---|
| `probe` | 只跑硬件体检（默认动作） |
| `sleep-status` | 只读：定时器状态、配置、RTC 闹钟、下次唤醒时刻 |
| `sleep-install` | 装脚本 + systemd timer，设 `SLEEP_AT`/`WAKE_AT`/`MODE` |
| `sleep-disarm` | 停用定时器、清零 RTC 闹钟 |
| `sleep-now` | 立刻睡；配合 `wake_in`（分钟）或 `wake_at`（HH:MM）指定何时醒 |

触发方式：仓库 `ffstreet/openbot-x`、分支 `deploy/s0-power-x`、工作流 `s0-power.yml`，用它的 `stage` 输入选择动作（probe / sleep-status / sleep-install / sleep-disarm / sleep-now），可再带 `mode`、`sleep_at`、`wake_at`、`wake_in`。

工作流会先把 `deploy/s0-power/` 下的控制文件送到 s0 的 `/tmp/s0-sleep/`，再用 `tailscale ssh` 执行 `s0-sleep-ctl.sh`。

**注意**：GitHub 只登记默认分支（main）上的工作流；只存在于特性分支的新工作流文件，push 触发正常但 API dispatch 会报 404 "Workflow not found"。所以控制面并入了已登记的 `s0-power.yml`，不另开文件。

已知坑：
- ~~`ssh-strict: false`~~ **这条是错的，已在 commit 73a538d 删掉**：`tailscale/github-action@v2` 根本不接受 `ssh-strict` 这个输入（GitHub 注解原话 `Unexpected input(s) 'ssh-strict'`），写它不生效。本工作流用 `tailscale ssh`（认证走 tailnet，不经宿主机的 known_hosts），主机密钥严格校验不适用。真正起作用的是 commit 68c63dc 里的**透传远端退出码**（不再用 `|| true` 吞掉失败）。
- s0 的 `device.sshEnabled` 现为 true。
- 若日志出现 `Tailscale SSH requires an additional check` 或 502 dial timeout，把日志里的 `https://login.tailscale.com/a/<code>` 链接给 Henry 点开完成一次校验。
- 步骤日志存在 blob 存储，常被代理挡住；结论看 `$GITHUB_STEP_SUMMARY` 或用 GitHub API 读 job steps 的 conclusion。
- 工作流第一步是 `bash -n` 自检，脚本语法错会在 runner 上就挡住，不会带到 s0。
- probe 阶段现在会显式打印 `PROBE_VERDICT=S0_OFFLINE`（s0 在 tailnet 上为 offline，关机或休眠，**不是** CI 通道故障）。看到这一行就不要再往通道方向查了。
- s0 关机时 `tailscale ssh` 会挂住直到 workflow timeout（20 分钟），这是预期现象，不是通道故障。

## 路径 B：魔术包按需唤醒

硬件前提（两条都要满足）：
1. 网线插到**母板板载口 `enp3s0`**（不是 USB 网卡）。
2. BIOS：`Wake on LAN = Enabled`、`ErP Ready = Disabled`、`Resume by PCI-E/PME = Enabled`。

拿到 MAC：s0 在线时 `cat /sys/class/net/enp3s0/address`；或从网关 192.168.1.1 的 ARP/DHCP 绑定表查 192.168.1.10 对应 MAC。**不要用 USB 网卡的 MAC 04:a1:51:6b:35:98**。

发送端必须在 `192.168.1.0/24` 内（魔术包是二层帧，不跨路由器）：
- 192.168.1.6 msi-z790p（Windows）
- hp（Debian）——局域网 IP 历史记录有 192.168.1.11 与 192.168.1.3 两种说法，动手前先 ARP 核对
- 192.168.1.2 dh-mbp.local（Mac）
- 192.168.1.1 网关（192.168.1.0/24 的路由器，中国移动智能家庭网关，仅 HTTP，是否自带「网络唤醒」待确认）

CI 出口在公网，**发不到家里广播**，所以唤醒包必须由家里那台的机器发。

发包命令（先 `ip route get 192.168.1.10` 确认自己在同网段）：
```bash
etherwake -i <出口网卡名> <MAC>            # 首选
wakeonlan -i <网卡> <MAC>                  # 次选
python3 -c "import socket;p=b'\xff'*6+bytes.fromhex('<MAC去冒号>')*16;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1);s.sendto(p,('192.168.1.255',9))"
```

## CI 体检通道

- `.github/workflows/s0-power.yml`（`stage=probe`）：dispatch 触发 → Tailscale SSH 到 `root@100.125.10.2` 执行 `deploy/s0-power-probe.sh`，输出写 `$GITHUB_STEP_SUMMARY`（步骤日志在 blob 存储上会被代理挡，只能读 summary）。
- 体检内容：网卡归属、`Supports Wake-on`、`mem_sleep` 支持档位、swap 与物理内存关系、RTC 是否存在、服务状态，输出 `VERDICT_S3` / `VERDICT_S4` / `VERDICT_HIBERNATE` / `VERDICT_WOL`。

## 文件

- `deploy/s0-power/s0-sleep-cycle.sh` — 睡眠循环本体（设 RTC 闹钟、休眠、醒来自检、`--status` 只读、`MODE=auto` 判定）。
- `deploy/s0-power/s0-sleep-ctl.sh` — 控制面：install / status / disarm / sleep-now。
- `deploy/s0-power/s0-sleep-cycle.service` / `.timer` — systemd 单元。
- `deploy/s0-power/sleep-cycle.env.example` — 配置样例。
- `deploy/s0-power-probe.sh` — 硬件体检与档位判定。
- `deploy/s0-wake.sh` — 魔术包发包脚本（旧版，按 ARP 查 MAC，需有线口已接好）。

## 怎么判断 s0 是「关机」还是「在睡」（2026-12-10 实测）

tailnet 侧看不出关机与休眠的区别，两者都是 `s0 ... offline`。区分要看 s0 自己的 RTC 闹钟：

| 证据 | 结论 |
|---|---|
| tailnet 里 `s0 ... offline` + `dial tcp 100.125.10.2:22: connect: connection timed out` | s0 没在跑（关机或休眠） |
| `/sys/class/rtc/rtc0/wakealarm` **非 0** | s0 在睡，且**到点会自己醒**（RTC 闹钟已武装） |
| `/sys/class/rtc/rtc0/wakealarm` = 0 | s0 是彻底关机（RTC 闹钟只对休眠态生效） |
| `s0-sleep-cycle.timer` enabled+active | 每日定时睡/醒循环已装好 |

**RTC 闹钟只对休眠态有效，对「拔电/按电源键关机」无效。** 所以完全关机状态下，唯一能远程叫醒的路径是路径 B（魔术包 + 板载有线口）；路径 A（RTC 自醒）只能在 s0 还醒着的时候武装好。

2026-12-10 09:02 CST 实测（CI run #12，runner 视角）：
- `100.125.10.2 s0 xudeheng.nx@ linux offline`
- `Dial("s0.bombay-char.ts.net.", 22): ... dial tcp 100.125.10.2:22: connect: connection timed out`
- 结论：s0 处于关机态，与 Henry 2026-12-09 晚手动关机一致，**不是故障**。

## 当前唯一需要 Henry 动手的一步

s0 现在是关机态，任何远程手段都叫不醒它。请到 s0 旁边**按一次电源键开机**。开机后我做这三件事，无需你再介入：
1. dispatch `stage=probe` 取 `VERDICT_S3` / `VERDICT_S4` / `VERDICT_HIBERNATE`（定休眠档位的唯一依据）；
2. dispatch `stage=sleep-install`（mode=auto、sleep_at=02:00、wake_at=07:30）装上定时睡/醒循环；
3. dispatch `stage=sleep-now` + `wake_in=5` 实测一轮：睡 5 分钟自己回来，核对 tailnet online、openbot.service active、8445 能出登录页。

装好后，s0 每天 02:00 自己睡、07:30 自己醒，**不经过网卡、不需要任何常开机器**。

若还要「随时叫醒」（不等 07:30），需要 Henry 做两件硬件事：网线插到母板板载口 `enp3s0`；BIOS 设 `Wake on LAN=Enabled`、`ErP Ready=Disabled`、`Resume by PCI-E/PME=Enabled`。之后由同网段机器发魔术包（CI 出口在公网，发不到家里广播）。

另：内置浏览器可以直连家里网关 192.168.1.1（登录页可达），说明浏览器宿主在家中 LAN 上；s0 开机后除 tailnet 域名外，也可直接用 `http://192.168.1.10:8445/app` 复核。网关的「网络唤醒」功能是否存在尚未核实（需要 router-pass 登录后看），但即便有，也只能对**有线的** s0 生效。
