# s0 休眠与唤醒（runbook）

前提（2026-12-10 实测）：s0 = Gigabyte B85M-D2V 台式机，Debian 13.7，家庭 LAN 192.168.1.10，
tailnet 100.125.10.2。2026-12-10 00:20:49（UTC 16:20:49）之后 s0 不再出现在 tailnet 上；
CI -> s0 的 Tailscale SSH 另被 check mode 卡住。

## 0. 先恢复通道（与睡眠无关，是当前独立故障）

`tailscale ssh` 报 "Tailscale SSH requires an additional check" -> 交互式 check 未完成。
- 一次性：浏览器打开 CI 日志里 https://login.tailscale.com/a/<code> 完成校验；
- 长期：s0 上 `tailscale set --ssh-check-mode=disable`，或改走普通 sshd + 部署密钥。

## 1. 三种"睡"的档位

| 档位 | 命令 | 耗电 | 恢复 | 前提 |
|---|---|---|---|---|
| 挂起 S3 | `systemctl suspend` | RAM 供电 ~2-5W | 秒级 | 网卡 S3 保持供电且支持魔术包 |
| 休眠 S4 | `systemctl hibernate` | ~0W | 10-60s | swap >= 物理内存 + resume 支持 |
| 关机 S5 | `systemctl poweroff` | 0W | 开机 | 只能靠 WoL / 上电恢复 |

s0 承载 openbot-x 全栈（openbot.service、nginx 反代、tailscale serve 8444/8445、llama.cpp、
Chatterbox、CI 落地通道），睡着 = 这些全断。

## 2. 唤醒只能从本 LAN 内部发起

魔术包是二层帧，不跨路由器。唤醒人必须是 192.168.1.0/24 内一台常开机器，或路由器自带 WoL。
候选（2026-12-10 实测）：192.168.1.1 路由器（常开，固件有无"网络唤醒"待确认）；
192.168.1.2 dh-mbp.local（MacBook，会自己睡）；192.168.1.6 msi-z790p 与 192.168.1.11 hp
（当时 tailnet offline）。

前提：s0 的 192.168.1.10 必须挂在**支持魔术包的有线网卡**上。若挂在 USB WiFi 网卡上，
魔术包无效 -> 只能靠 RTC 自唤醒或物理按键。

## 3. 步骤

### 3.1 s0 本机体检（Henry 一条命令）
    bash probe-s0-power.sh

### 3.2 BIOS（B85M-D2V，需物理操作）
- Wake on LAN = Enabled
- ErP Ready = Disabled（否则网卡待机断电，WoL 无效）
- Resume by PCI-E / PME = Enabled

### 3.3 系统侧武装
    ethtool -s eth0 wol g
持久化：/etc/systemd/system/s0-wol.service，Type=oneshot，
ExecStart=/bin/sh -c "/sbin/ethtool -s eth0 wol g || true"，WantedBy=multi-user.target

### 3.4 唤醒（常开机器上执行）
    bash send-wol.sh <s0 的 MAC> eth0

### 3.5 定时自唤醒（不依赖任何人醒着）
    rtcwake -m hibernate -t <epoch>
或 systemd-logind IdleAction=hibernate + IdleTimeout（s0 有活跃服务，需配 Inhibitor）。

## 4. 唤醒后验收
- tailnet 上 s0 重新出现
- openbot.service、nginx、openbot-serve-sync.timer 回 active
- https://s0.bombay-char.ts.net:8445/app 出登录页
- CI -> s0 的 tailscale ssh 恢复

## 5. 备注
CI 侧对 s0 的调用今夜全部失败（check mode 502），此前那些 "success" 是 `|| true` 造成的假绿。
