#!/usr/bin/env bash
# s0 resume: bring the USB WiFi NIC back.
# In S3 the USB port loses power, so after resume rtl8192cu may not enumerate:
# the machine is alive but unreachable on tailnet and on the LAN.
# Wait for the interface, and if it still has no address reload the driver
# and restart NetworkManager. Log to /var/log/s0-resume-net.log.
set -uo pipefail

LOG=/var/log/s0-resume-net.log
IFACE=wlx04a1516b3598
MOD=rtl8192cu

log() { printf '%s [s0-resume-net] %s\n' "$(date -Is)" "$*" >> "$LOG"; }

log "resume: start repairing $IFACE"

for i in $(seq 1 30); do
  if ip link show dev "$IFACE" >/dev/null 2>&1; then
    log "after ${i}s: $IFACE is present"
    break
  fi
  sleep 1
done

if ip -4 addr show dev "$IFACE" 2>/dev/null | grep -q 'inet '; then
  log "$IFACE already has an IPv4 address, no reload needed"
  ip -brief addr show dev "$IFACE" 2>&1 | sed 's/^/  /' >> "$LOG"
  exit 0
fi

log "$IFACE has no IPv4 address: reload $MOD and restart NetworkManager"
modprobe -r "$MOD" 2>>"$LOG" || true
sleep 2
modprobe "$MOD" 2>>"$LOG" || true
systemctl restart NetworkManager 2>>"$LOG" || true
sleep 5
ip -brief addr show 2>&1 | sed 's/^/  /' >> "$LOG"
log "repair finished"
