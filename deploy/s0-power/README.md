# s0 休眠与唤醒（runbook）

s0 = Gigabyte B85M-D2V 台式机，Debian 13.7，家庭 LAN 192.168.1.10，tailnet 100.125.10.2。
s0 承载 openbot-x 全栈（openbot.service、nginx 反代、tailscale serve 8444/8445、llama.cpp、
Chatterbox、CI 落地通道），睡着 = 这些全断。

## 0. 当前最大约束：网卡是 USB WiFi，不是板载有线

实测（2026-12-06 开机日志 + 2026-12-10 复核）：

- 上网链路是 USB 免驱网卡 NetGear WNA1000M（rtl8192cu），
  MAC 04:a1:51:6b:35:98，接口名 wlx04a1516b3598。
- 母板板载有线口 enp3s0 **没有插网线**（NO-CARRIER）。

后果：**魔术包（WoL）对 s0 当前配置无效**。USB WiFi 网卡不吃魔术包，
且 S3/S5 下 USB 口常掉电。想走 WoL，必须先把网线插到母板有线口。

因此唤醒有三条路，优先级如下：
1. RTC 自唤醒（rtcwake）——完全不依赖网卡，也不需要任何人醒着。**首选**。
2. 板载有线口 + BIOS 开启 Wake on LAN 后的魔术包——需要硬件改动。
3. 机箱电源键（人工）。

## 1. 三种"睡"的档位

| 档位 | 命令 | 耗电 | 恢复 | 前提 |
|---|---|---|---|---|
| 挂起 S3 | `systemctl suspend` | RAM 供电 ~2-5W | 秒级 | mem_sleep 含 s3 |
| 休眠 S4 | `systemctl hibernate` | ~0W | 10-60s | swap >= 物理内存 + mem_sleep 含 disk |
| 关机 S5 | `systemctl poweroff` | 0W | 开机 | 只能靠 WoL / 上电恢复 |

s0 能否用 S3/S4 由 probe 实测确定（见 §4 的 VERDICT_S3 / VERDICT_S4 /
VERDICT_HIBERNATE）。这些数字在本 runbook 写定之前**都是未知数**，
不要凭猜测下结论。

## 2. 怎么让 s0 睡

在 s0 本机（root）执行：

    bash deploy/s0-sleep.sh check                 # 只看能力，不改状态
    bash deploy/s0-sleep.sh suspend               # 挂起到内存
    bash deploy/s0-sleep.sh hibernate             # 休眠到磁盘
    bash deploy/s0-sleep.sh suspend --wake-in 240 # 睡 4 小时后自己醒

`--wake-in <分钟>` 用 rtcwake 设 RTC 闹钟，是**不依赖任何人的定时自醒**。

## 3. 怎么唤醒

### 3.1 首选：RTC 定时自醒
睡前用 `--wake-in` 设好闹钟即可，机器到点自己起来。

### 3.2 次选：板载有线口的魔术包（需 Henry 做硬件与 BIOS 两步）
1. 网线插到母板板载有线口（enp3s0）。
2. BIOS（B85M-D2V，需物理操作）：
   - Wake on LAN = Enabled
   - ErP Ready = Disabled（否则网卡待机断电，WoL 无效）
   - Resume by PCI-E / PME = Enabled
3. 系统侧武装（s0 本机）：`ethtool -s enp3s0 wol g`
   持久化：/etc/systemd/system/s0-wol.service，Type=oneshot，
   ExecStart=/bin/sh -c "/sbin/ethtool -s enp3s0 wol g || true"，WantedBy=multi-user.target
4. 在同一网段的常开机器上发包：
   `bash deploy/s0-wake.sh probe`（自动查 s0 的 MAC）
   `bash deploy/s0-wake.sh --target`（查 MAC 并直接发）
   发包方候选：192.168.1.1 路由器（若固件带"网络唤醒"）、
   192.168.1.2 dh-mbp.local（MacBook，会自己睡）、192.168.1.6 msi-z790p、
   192.168.1.11 hp。魔术包是二层帧，不跨路由器。

### 3.3 兜底：机箱电源键

## 4. 体检

s0 本机（root）：`bash deploy/s0-power-probe.sh`

输出含关键判定行：
- `VERDICT_WOL=` 魔术包是否可行（当前预期：不可用，网卡在 USB 上）
- `VERDICT_S3=` / `VERDICT_S4=` 支持哪些睡眠档位
- `VERDICT_HIBERNATE=` 休眠到磁盘是否可行（swap 够不够）

CI 侧通道：分支 deploy/s0-power-x 的 .github/workflows/s0-power.yml。
**注意**：此前所有 run 显示 success 都是假绿——tailscale github-action 默认
ssh-strict=true，runner 上没有 s0 的主机密钥，命令根本没进 s0，而步骤末尾的
`|| true` 又把失败吞掉。现已改为 ssh-strict: false 并透传远端退出码。

## 5. 唤醒后验收

- tailnet 上 s0 重新出现（connectedToControl=true）
- openbot.service、nginx、openbot-serve-sync.timer 回 active
- https://s0.bombay-char.ts.net:8445/app 出登录页
- CI -> s0 的 tailscale ssh 恢复
