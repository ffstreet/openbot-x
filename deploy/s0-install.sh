#!/bin/bash
# Deploy openbot-x as a native Linux server on this computer (no Docker) and
# share its local API port with the tailnet through Tailscale serve.
#
#   sudo bash deploy/s0-install.sh
#
# It builds the Linux AppImage from ffstreet/openbot-x, installs it as the
# openbot.service systemd service with the hosting files that ship inside that
# build (the same installer the official scripts/install-server.sh uses), and
# shares the local API port with the tailnet.
#
# It never signs in. After it finishes, sign the server in to the account:
#   sudo openbot login --name openbot-s0
#
# Settings, read from the environment:
#   OPENBOT_SRC           checkout path             (default /opt/openbot-x/src)
#   OPENBOT_SERVICE_USER  user that runs the service (default openbot)
#   OPENBOT_NAME          server name in the account (default openbot-s0)
#   OPENBOT_BRANCH        branch to install         (default main)
#   OPENBOT_SKIP_BUILD=1  reuse the AppImage already in $OPENBOT_SRC/dist
#   OPENBOT_SKIP_SERVE=1  do not touch tailscale serve
#   OPENBOT_SERVE_HTTPS_PORT  https port for the share (default 8444, then 443)
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

REPO_URL=${REPO_URL:-https://github.com/ffstreet/openbot-x.git}
BRANCH=${OPENBOT_BRANCH:-main}
SRC=${OPENBOT_SRC:-/opt/openbot-x/src}
SERVICE_USER=${OPENBOT_SERVICE_USER:-openbot}
SERVER_NAME=${OPENBOT_NAME:-openbot-s0}
BUN_VERSION=${BUN_VERSION:-1.4.2}
WORK=${WORK:-/var/tmp/openbot-x-build}
SERVE_HTTPS_PORT=${OPENBOT_SERVE_HTTPS_PORT:-8444}

log()  { printf '\n== %s  %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || fail "Run this with sudo."
[ -d /run/systemd/system ] || fail "OpenBot needs systemd."
command -v apt-get >/dev/null || fail "This script installs Debian or Ubuntu packages."
case "$(uname -m)" in x86_64) ;; *) fail "This script builds the x64 Linux package." ;; esac

free_gb=$(df -Pk / | awk 'NR == 2 { print int($4 / 1048576) }')
[ "${free_gb:-0}" -ge 10 ] || fail "This needs 10 GB free on /, found ${free_gb} GB."
printf 'Free space on /: %s GB\n' "${free_gb}"

log "Installing the build tools"
apt-get -o DPkg::Lock::Timeout=600 update
apt-get -o DPkg::Lock::Timeout=600 install -y --no-install-recommends \
  ca-certificates curl git build-essential python3 file xz-utils zstd rsync unzip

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
  git -C "$SRC" remote set-url origin "$REPO_URL" >/dev/null 2>&1 || true
  git -C "$SRC" fetch --depth 1 origin "$BRANCH"
  git -C "$SRC" checkout -q FETCH_HEAD
else
  git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$SRC"
fi
cd "$SRC"

if [ "${OPENBOT_SKIP_BUILD:-0}" = 1 ]; then
  log "OPENBOT_SKIP_BUILD=1, using the AppImage in $SRC/dist"
else
  log "Installing the dependencies"
  bun install --frozen-lockfile || bun install
  log "Building the Linux AppImage, this takes 30 to 60 minutes"
  if ! bun run dist:linux; then
    printf '\nThe full build failed. Trying electron-builder without the runtime steps.\n' >&2
    bun run build
    ./node_modules/.bin/electron-builder --linux AppImage --x64 --publish never
  fi
fi

appimage=""
for candidate in "$SRC"/dist/OpenBot-*.AppImage; do
  [ -f "$candidate" ] || continue
  case "$candidate" in *-arm64.AppImage) continue ;; esac
  appimage=$candidate
  break
done
[ -n "$appimage" ] || fail "No x64 AppImage in $SRC/dist. Run again without OPENBOT_SKIP_BUILD=1."
log "Using $(basename "$appimage")"

log "What already listens on this computer"
ss -lntp 2>/dev/null || true

log "Unpacking the AppImage"
rm -rf "$WORK"
mkdir -p "$WORK"
chmod 0700 "$appimage"
( cd "$WORK" && "$appimage" --appimage-extract >/dev/null )
release="$WORK/squashfs-root"
[ -d "$release" ] || fail "The AppImage did not unpack."

if [ ! -x "$release/openbot" ]; then
  found=""
  for candidate in "$release"/*; do
    if [ -f "$candidate" ] && [ -x "$candidate" ]; then
      case "$(basename "$candidate")" in
        OpenBot|openbot|openbot-linux) found=$candidate; break ;;
      esac
    fi
  done
  [ -n "$found" ] || fail "The AppImage has no openbot executable."
  ln -s "$(basename "$found")" "$release/openbot"
  log "Linked openbot to $(basename "$found")"
fi
[ -e "$release/chrome-sandbox" ] || fail "The AppImage has no chrome-sandbox."

version=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$SRC/package.json" | head -n 1)
for entry in "$release"/*.desktop; do
  [ -f "$entry" ] || continue
  if ! grep -q '^X-AppImage-Version=' "$entry"; then
    printf 'X-AppImage-Version=%s\n' "$version" >> "$entry"
    log "Added X-AppImage-Version=${version} to $(basename "$entry")"
  fi
done

hosting="$release/resources/hosting"
[ -f "$hosting/openbot-server-setup" ] || fail "The build has no resources/hosting/openbot-server-setup."
for file in packages.txt optional-packages.txt openbot-hosted.apparmor openbot-boat-pre-stop \
  openbot-hosted-server openbot-hosted-env openbot-hosted-update openbot-hosted-keyring openbot \
  openbot.service openbot-update.service openbot-update.timer openbot-update-apply.service \
  openbot-update-request.path openbot-update-request.service; do
  [ -f "$hosting/$file" ] || fail "The build has no hosting file $file."
done

log "Installing the server (systemd unit openbot.service)"
bash "$hosting/openbot-server-setup" "$SERVICE_USER" "$release"

log "Waiting for openbot.service"
for _ in $(seq 1 60); do
  if [ "$(systemctl is-active openbot.service 2>/dev/null || true)" = active ]; then
    break
  fi
  sleep 5
done
systemctl is-active openbot.service || true
systemctl status openbot.service --no-pager -n 15 || true

service_pids() {
  local cg
  cg=$(systemctl show -p ControlGroup --value openbot.service 2>/dev/null || true)
  [ -n "$cg" ] || return 0
  if [ -d "/sys/fs/cgroup$cg" ]; then
    find "/sys/fs/cgroup$cg" -name cgroup.procs -type f -exec cat {} + 2>/dev/null | sort -u || true
  else
    for entry in /proc/[0-9]*; do
      if grep -qs "$cg" "$entry/cgroup" 2>/dev/null; then
        basename "$entry"
      fi
    done
  fi
}

port=""
pids=$(service_pids)
if [ -n "$pids" ]; then
  while read -r line; do
    owners=$(printf '%s\n' "$line" | grep -o 'pid=[0-9]\+' | cut -d= -f2 | sort -u || true)
    [ -n "$owners" ] || continue
    mine=0
    for owner in $owners; do
      if printf '%s\n' "$pids" | grep -qx "$owner"; then
        mine=1
        break
      fi
    done
    if [ "$mine" != 1 ]; then
      continue
    fi
    candidate=$(printf '%s\n' "$line" | awk '{print $4}' | sed 's/.*://')
    for path in / /api/status /api/health /health; do
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:${candidate}${path}" 2>/dev/null || echo 000)
      if [ -n "$code" ] && [ "$code" != 000 ]; then
        port=$candidate
        break
      fi
    done
    if [ -n "$port" ]; then
      break
    fi
  done < <(ss -lntpH 2>/dev/null || true)
fi

if [ -z "$port" ]; then
  printf 'The API port was not found. Check: systemctl status openbot.service; openbot status; ss -lntp\n' >&2
  ss -lntp 2>/dev/null || true
  openbot status 2>&1 | head -n 20 || true
fi

url=""
if [ -n "$port" ] && [ "${OPENBOT_SKIP_SERVE:-0}" != 1 ]; then
  log "Sharing 127.0.0.1:${port} with the tailnet (tailscale serve)"
  echo "--- tailscale serve status, before"
  tailscale serve status 2>&1 || true
  shared=""
  for https_port in "$SERVE_HTTPS_PORT" 443; do
    if tailscale serve --bg --https="$https_port" "http://127.0.0.1:${port}" >/dev/null 2>&1; then
      shared=$https_port
      break
    fi
  done
  if [ -z "$shared" ]; then
    if tailscale serve --bg "http://127.0.0.1:${port}" >/dev/null 2>&1; then
      shared=443
    fi
  fi
  if [ -z "$shared" ]; then
    if tailscale serve --bg --http=80 "http://127.0.0.1:${port}" >/dev/null 2>&1; then
      shared=80
    fi
  fi
  echo "--- tailscale serve status, after"
  tailscale serve status 2>&1 || true
  if [ -z "$shared" ]; then
    printf 'tailscale serve did not start. Run it by hand:\n  tailscale serve --bg --https=%s http://127.0.0.1:%s\n' "$SERVE_HTTPS_PORT" "$port" >&2
  else
    dns=$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("Self",{}).get("DNSName","").rstrip("."))' 2>/dev/null || true)
    ip4=$(tailscale ip -4 2>/dev/null | head -n 1 || true)
    if [ -n "$dns" ]; then
      url="https://${dns}:${shared}/"
    elif [ -n "$ip4" ]; then
      url="http://${ip4}:${shared}/"
    fi
    if [ -n "$url" ]; then
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null || echo 000)
      printf 'The shared URL answered with HTTP %s\n' "$code"
    fi
  fi
fi

cat <<EOF

Summary
  service    openbot.service: $(systemctl is-active openbot.service 2>/dev/null || echo unknown)
  api port   127.0.0.1:${port:-not found}
  tailnet    ${url:-not shared}
  signed in  no. Run: sudo openbot login --name ${SERVER_NAME}
  status     sudo openbot status
  logs       sudo openbot logs
EOF