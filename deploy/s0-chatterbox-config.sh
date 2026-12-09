#!/usr/bin/env bash
# 把 s0 上 OpenBot 桌面端（宿主机）的 Voice Server 指向本地 Chatterbox。
# 偏好文件位置：app.getPath("userData")/voice-server.json
# 结构：{"version":1,"server":{"address":...,"routes":{dictation,speech,transcriptionModel,speechModel,voice}}}
set -euo pipefail

ADDR="${ADDR:-http://127.0.0.1:8010/v1}"
MODEL="${MODEL:-chatterbox-tts-v3}"
VOICE="${VOICE:-$MODEL}"
SVC_USER="${SVC_USER:-openbot}"
HOME_DIR="$(getent passwd "$SVC_USER" | cut -d: -f6)"
[ -n "$HOME_DIR" ] || HOME_DIR="/var/lib/$SVC_USER"

# 先靠已有的偏好文件定位真正的 userData 目录，找不到再用默认路径
CONF_DIR=""
FOUND="$(find "$HOME_DIR" -maxdepth 5 -name 'voice-preference.json' -print -quit 2>/dev/null || true)"
if [ -n "$FOUND" ]; then
  CONF_DIR="$(dirname "$FOUND")"
else
  for d in "$HOME_DIR/.config/OpenBot" "$HOME_DIR/.config/openbot"; do
    if [ -d "$d" ]; then CONF_DIR="$d"; break; fi
  done
  [ -n "$CONF_DIR" ] || CONF_DIR="$HOME_DIR/.config/OpenBot"
fi
CONF="$CONF_DIR/voice-server.json"

mkdir -p "$CONF_DIR"
if [ -f "$CONF" ]; then
  cp -a "$CONF" "$CONF.bak.$(date +%s)"
  echo "==> 已备份原文件到 $CONF.bak.*"
fi

cat > "$CONF" <<JSON
{
  "version": 1,
  "server": {
    "address": "$ADDR",
    "routes": {
      "dictation": false,
      "speech": true,
      "transcriptionModel": null,
      "speechModel": "$MODEL",
      "voice": "$VOICE"
    }
  }
}
JSON
chown -R "$SVC_USER" "$CONF_DIR" 2>/dev/null || true
chmod 0644 "$CONF"

echo "==> 已写入 $CONF"
cat "$CONF"

echo "==> 重启 OpenBot 桌面端服务，让它重新加载偏好"
systemctl restart openbot.service
sleep 15
systemctl --no-pager --lines=15 status openbot.service || true
echo "==> 完成：OpenBot 的 Voice Server 地址 = $ADDR"