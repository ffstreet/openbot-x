#!/usr/bin/env bash
# s0 侧只读诊断：定位 SR/客户端访问 https://s0.bombay-char.ts.net:8445/app 的失败点
set -uo pipefail

echo "===== 1. tailscale status ====="
tailscale status 2>&1 | head -40 || true

echo
echo "===== 2. serve 配置 ====="
tailscale serve status 2>&1 | head -30 || true

echo
echo "===== 3. 本机 tailscale 地址 ====="
tailscale ip -4 2>&1 || true

echo
echo "===== 4. 对 SR 节点 ping（100.115.82.77 / 100.117.27.4） ====="
for ip in 100.115.82.77 100.117.27.4; do
  echo "--- ping $ip"
  timeout 20 tailscale ping -c 2 --timeout 8s "$ip" 2>&1 | head -10 || true
done

echo
echo "===== 5. 8445 端口本地连通 ====="
echo "--- nginx 监听"
ss -ltnp 2>/dev/null | grep -E ':(8801|8445|8444)\b' || true
echo "--- 本地直连 nginx"
curl -sS -o /dev/null -w 'nginx_local=%{http_code}\n' --max-time 8 http://127.0.0.1:8801/app 2>&1 || true
echo "--- 本地经 tailscale serve 8445 取证书"
timeout 15 openssl s_client -connect 127.0.0.1:8445 -servername s0.bombay-char.ts.net </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates 2>&1 | head -10 || true

echo
echo "===== 6. nginx access/error 最近记录 ====="
tail -n 15 /var/log/nginx/access.log 2>&1 || true
echo "--- error"
tail -n 15 /var/log/nginx/error.log 2>&1 || true

echo
echo "===== 7. tailscaled 服务 ====="
systemctl is-active tailscaled 2>&1 || true
journalctl -u tailscaled --since '-30 min' --no-pager 2>&1 | tail -25 || true