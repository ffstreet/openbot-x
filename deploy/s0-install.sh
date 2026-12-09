#!/bin/bash
# Deploy openbot-x as a native Linux server on this computer (no Docker) and
# share its port with the tailnet through Tailscale serve.
#
#   sudo bash deploy/s0-install.sh
#
# It checks the machine, installs the build tools and Bun, builds the Linux
# AppImage from ffstreet/openbot-x, installs it as the openbot.service systemd
# service with scripts/hosting/openbot-server-setup, and then shares the local
# API port with the tailnet.
#
# After it finishes, sign the server in to the account:
#   sudo openbot login --name openbot-s0
#
# Settings, read from the environment:
#   OPENBOT_SRC           checkout path             (default /opt/openbot-x/src)
#   OPENBOT_SERVICE_USER  user that runs the service (default openbot)
#   OPENBOT_NAME          server name in the account (default openbot-s0)
#   OPENBOT_BRANCH        branch to install         (default main)
#   OPENBOT_SKIP_BUILD=1  reuse the AppImage already in $OPENBOT_SRC/dist
#   OPENBOT_SKIP_SERVE=1  do not touch tailscale serve
set -euo pipefail

REPO_URL=${REPO_URL:-https://github.com/ffstreet/openbot-x.git}
BRANCH=${OPENBOT_BRANCH:-main}
SRC=${OPENBOT_SRC:-/opt/openbot-x/src}
SERVICE_USER=${OPENBOT_SERVICE_USER:-openbot}
SERVER_NAME=${OPENBOT_NAME:-openbot-s0}
BUN_VERSION=${BUN_VERSION:-1.4.2}
WORK=${WORK:-/var/tmp/openbot-x-install}

log()  { printf '\n== %s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || fail "Run this with sudo."
[ -d /run/systemd/system ] || fail "OpenBot needs systemd."
command -v apt-get >/dev/null || fail "This script installs Debian or Ubuntu packages."
case "$(uname -m)" in x86_64) ;; *) fail "This script builds the x64 Linux package." ;; esac

free_gb=$(df -Pk / | awk 'NR == 2 { print int($4 / 1048576) }')
[ "${free_gb:-0}" -ge 8 ] || fail "This needs 8 GB free on /, found ${free_gb} GB."

export DEBIAN_FRONTEND=noninteractive
log "Installing the build tools"
apt-get -o DPkg::Lock::Timeout=600 update
apt-get -o DPkg::Lock::Timeout=600 install -y --no-install-recommends \
  ca-certificates curl git build-essential python3 file xz-utils

log "Installing Bun ${BUN_VERSION}"
export BUN_INSTALL=/usr/local/bun
export PATH="$BUN_INSTALL/bin:$PATH"
if ! command -v bun >/dev/null; then
  curl -fsSL https://bun.sh/install | bash -s "bun-v${BUN_VERSION}"
  export PATH="$BUN_INSTALL/bin:$PATH"
fi
command -v bun >/dev/null || fail "Bun is not on PATH."
bun --version

log "Checking out ${REPO_URL} (${BRANCH})"
mkdir -p "$(dirname "$SRC")"
if [ -d "$SRC/.git" ]; then
  git -C "$SRC" fetch --depth 1 origin "$BRANCH"
  git -C "$SRC" checkout -q FETCH_HEAD
else
  git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$SRC"
fi
cd "$SRC"

if [ "${OPENBOT_SKIP_BUILD:-0}" = 1 ]; then
  log "OPENBOT_SKIP_BUILD=1, using the AppImage in $SRC/dist"
else
  log "Installing the dependencies (bun install --frozen-lockfile)"
  bun install --frozen-lockfile
  log "Building the Linux AppImage, this takes a while"
  bun run dist:linux
fi

appimage=$(ls -1 "$SRC"/dist/OpenBot-*-x86_64.AppImage 2>/dev/null | head -n 1 || true)
[ -n "$appimage" ] || fail "No AppImage in $SRC/dist. Run again without OPENBOT_SKIP_BUILD=1."

log "Installing $(basename "$appimage") as openbot.service"
rm -rf "$WORK"
mkdir -p "$WORK"
cd "$WORK"
"$appimage" --appimage-extract
[ -x "$WORK/squashfs-root/openbot" ] || fail "The AppImage has no openbot executable."
"$SRC/scripts/hosting/openbot-server-setup" "$SERVICE_USER" "$WORK/squashfs-root"

log "Waiting for the local API"
port=""
for _ in $(seq 1 60); do
  for candidate in $(ss -lntpH 2>/dev/null | awk '/openbot/ { n = split($4, a, ":"); print a[n] }' | sort -u); do
    if curl -sS --max-time 3 -o /dev/null "http://127.0.0.1:${candidate}/api/status" 2>/dev/null; then
      port="$candidate"
      break
    fi
  done
  [ -n "$port" ] && break
  sleep 5
done
if [ -z "$port" ]; then
  printf 'The API port was not found. Check: sudo openbot status; sudo ss -lntp | grep openbot\n' >&2
fi

if [ -n "$port" ] && [ "${OPENBOT_SKIP_SERVE:-0}" != 1 ]; then
  log "Sharing 127.0.0.1:${port} with the tailnet (tailscale serve)"
  if ! tailscale serve --bg "http://127.0.0.1:${port}" 2>/dev/null; then
    if ! tailscale serve --bg --http=80 "http://127.0.0.1:${port}" 2>/dev/null; then
      printf 'tailscale serve failed. Run it by hand: tailscale serve --bg http://127.0.0.1:%s\n' "$port" >&2
    fi
  fi
  tailscale serve status || true
fi

log "Done"
cat <<EOF
Service:  sudo systemctl status openbot.service
Logs:     sudo openbot logs
Sign in:  sudo openbot login --name ${SERVER_NAME}
EOF
