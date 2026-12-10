#!/usr/bin/env bash
# 在 s0 上安装睡眠循环（systemd timer + RTC 闹钟自醒）。
# 用法：bash deploy/s0-power/install-sleep-cycle.sh
# 注意：只安装不立即睡；要立刻试一轮请跑 s0-sleep-cycle.sh --wake-in 5
set -uo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
TAG="s0-sleep-cycle"

log() { printf '%s [%s] %s\n' "$(date -Is)" "$TAG" "$*"; }

[ "$(id -u)" = "0" ] || { log "需要 root"; exit 1; }

log "安装 s0-sleep-cycle.sh -> /usr/local/sbin/"
install -Dm755 "$SRC_DIR/s0-sleep-cycle.sh" /usr/local/sbin/s0-sleep-cycle.sh

mkdir -p /etc/s0
ENV=/etc/s0/sleep-cycle.env
if [ -f "$ENV" ]; then
  log "保留已有配置 $ENV"
  cp -a "$ENV" "$ENV.bak.$(date +%s)"
else
  log "写入默认配置 $ENV"
  install -Dm644 "$SRC_DIR/sleep-cycle.env.example" "$ENV"
fi

SLEEP_AT="$(sed -n 's/^SLEEP_AT=//p' "$ENV" | tail -n1)"
SLEEP_AT="${SLEEP_AT:-02:00}"
WAKE_AT="$(sed -n 's/^WAKE_AT=//p' "$ENV" | tail -n1)"
WAKE_AT="${WAKE_AT:-07:30}"

log "安装 systemd unit"
install -Dm644 "$SRC_DIR/s0-sleep-cycle.service" /etc/systemd/system/s0-sleep-cycle.service
cat > /etc/systemd/system/s0-sleep-cycle.timer <<EOF
[Unit]
Description=s0 定时休眠（到点睡，RTC 闹钟到点自醒）

[Timer]
OnCalendar=*-*-* ${SLEEP_AT}
Persistent=true
Unit=s0-sleep-cycle.service

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now s0-sleep-cycle.timer
log "定时器已启用：睡 $SLEEP_AT，醒 $WAKE_AT"
systemctl list-timers s0-sleep-cycle.timer --no-pager || true
log "当前状态："
bash /usr/local/sbin/s0-sleep-cycle.sh --status
log "完成。要实测一轮就执行：bash /usr/local/sbin/s0-sleep-cycle.sh --wake-in 5"
