#!/usr/bin/env bash
# MinIO all-in-one installer for Ubuntu 24.04 LTS
# - asks you for the admin username/password and the ERPNext key
# - asks how MinIO will be reached:
#     1) Cloudflare Tunnel   2) Public IP   3) Local network / Tailscale only
# - asks which server to build from source:
#     1) Original MinIO, latest code (archived, console = file browser only)
#     2) Original MinIO, April 2025 (archived, full console, old security issues)
#     3) PGSTY Silo, maintained MinIO fork with full console (recommended)
#   + installs mc (+ cloudflared in Cloudflare mode).
#   Re-run the script to update/rebuild or switch.
# - runs MinIO as a systemd service
# - creates bucket "erp-backups" with 7-day auto-delete
# - creates a limited ERPNext key that can only use that bucket
# - sets up the firewall to match the mode you chose
# - prints all logins + next steps at the end
#   (logins also saved to /root/minio-credentials.txt)
#
# Usage:  sudo bash install-minio.sh

# started with "sh install-minio.sh"? re-run with bash
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi

set -euo pipefail

# Source repos for the three choices
ORIG_REPO="https://github.com/nazmulfx/minio_orginal.git"
ORIG_LATEST_REF="master"
ORIG_LATEST_DATE="2026-02-12"                       # archived, won't change
ORIG_UI_REF="RELEASE.2025-04-22T22-12-26Z"
ORIG_UI_DATE="2025-04-22"
SILO_REPO="https://github.com/Orbit-Software-Limited/minio_pgsty.git"

# Advanced: skip the menu and build any repo/ref yourself, e.g.
#   REPO_URL=https://github.com/you/fork.git REPO_REF=main bash install-minio.sh
USER_REPO_URL="${REPO_URL:-}"
USER_REPO_REF="${REPO_REF:-}"
REPO_URL="$USER_REPO_URL"
REPO_REF="$USER_REPO_REF"
SRC_DIR="/opt/minio-src"

BUCKET="erp-backups"
EXPIRE_DAYS=7
DATA_DIR="/srv/minio/data"
CRED_FILE="/root/minio-credentials.txt"
ENV_FILE="/etc/default/minio"

[[ $EUID -eq 0 ]] || { echo "Please run with sudo: sudo bash $0"; exit 1; }

# ---------- run inside tmux, so a dropped SSH connection can't kill the install ----------
# (skip with: NO_TMUX=1 bash install-minio.sh)
TMUX_SESSION="minio-install"
SELF="$(readlink -f "$0" 2>/dev/null || true)"
if [[ -z "${TMUX:-}" && -z "${NO_TMUX:-}" && -t 0 && -f "$SELF" ]]; then
  if ! command -v tmux >/dev/null; then
    echo "Installing tmux..."
    apt-get install -y -qq tmux >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq tmux >/dev/null 2>&1; } || true
  fi
  if command -v tmux >/dev/null; then
    if tmux has-session -t "$TMUX_SESSION" 2>/dev/null; then
      echo "The installer is already running. Reconnecting to it..."
      sleep 1
      exec tmux attach -t "$TMUX_SESSION"
    fi
    echo "Starting the installer inside tmux (it keeps running even if your SSH connection drops)."
    echo "If you get disconnected: SSH back in and run this script again, or: tmux attach -t $TMUX_SESSION"
    sleep 3
    exec tmux new-session -s "$TMUX_SESSION" \
      "REPO_URL=$(printf %q "$USER_REPO_URL") REPO_REF=$(printf %q "$USER_REPO_REF") bash $(printf %q "$SELF"); echo; read -rp 'Finished. Press Enter to close this window... ' _"
  else
    echo "Couldn't install tmux, running without it."
  fi
fi

# ---------- input helpers ----------
OK_NAME='^[A-Za-z0-9._-]+$'
OK_PASS='^[A-Za-z0-9@%+=:,./_!^~*-]+$'
OK_HOST='^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$'
OK_IP='^[0-9A-Fa-f:.]+(/[0-9]{1,3})?$'

ask_name() {   # $1 = prompt, $2 = min length, $3 = default (optional)
  local v
  echo "  (allowed: letters, numbers and . _ -  | at least $2 characters)" >&2
  while true; do
    read -rp "$1" v
    [[ -z "$v" && -n "${3:-}" ]] && v="$3"
    if [[ ${#v} -ge $2 && "$v" =~ $OK_NAME ]]; then echo "$v"; return; fi
    echo "  Needs at least $2 characters: letters, numbers, . _ -" >&2
  done
}

ask_pass() {   # $1 = prompt, $2 = min length, $3 = "auto" to allow Enter = generate
  local p1 p2
  echo "  (allowed: letters, numbers and @ % + = : , . / _ ! ^ ~ * -  | no spaces | at least $2 characters)" >&2
  echo "  (the password stays hidden while you type)" >&2
  while true; do
    read -rsp "$1" p1; echo >&2
    if [[ -z "$p1" && "${3:-}" == "auto" ]]; then
      openssl rand -hex 20; return
    fi
    if [[ ${#p1} -lt $2 ]]; then
      echo "  Too short, needs at least $2 characters" >&2; continue
    fi
    if ! [[ "$p1" =~ $OK_PASS ]]; then
      echo "  Allowed: letters, numbers and @ % + = : , . / _ ! ^ ~ * -  (no spaces)" >&2; continue
    fi
    read -rsp "  Type it again to confirm: " p2; echo >&2
    if [[ "$p1" == "$p2" ]]; then echo "$p1"; return; fi
    echo "  Passwords don't match, try again" >&2
  done
}

ask_host() {   # $1 = prompt, $2 = default (optional)
  local v shown=""
  [[ -n "${2:-}" ]] && shown=" [Enter for: $2]"
  while true; do
    read -rp "$1$shown: " v
    v="${v#https://}"; v="${v#http://}"; v="${v%/}"
    [[ -z "$v" ]] && v="${2:-}"
    v="${v#https://}"
    if [[ "$v" =~ $OK_HOST ]]; then echo "${v,,}"; return; fi
    echo "  That doesn't look like a hostname. Example: s3.example.com" >&2
  done
}

ask_yes_no() { # $1 = prompt, $2 = default y|n
  local v
  read -rp "$1" v
  v="${v:-$2}"
  [[ "${v,,}" == y* ]]
}

# ---------- firewall helpers ----------
ufw_active() { command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; }

ssh_ports() {  # every port SSH is on, including the one you're connected through right now
  local p=""
  mkdir -p /run/sshd 2>/dev/null || true
  p="$(sshd -T 2>/dev/null | awk '/^port /{print $2}' || true)"
  [[ -n "${SSH_CONNECTION:-}" ]] && p="$p $(awk '{print $4}' <<<"$SSH_CONNECTION")"
  p="$(tr ' ' '\n' <<<"$p" | grep -E '^[0-9]+$' | sort -un | tr '\n' ' ' || true)"
  p="${p% }"
  echo "${p:-22}"
}

other_ports() {  # other services listening on public interfaces (not SSH, not MinIO)
  local ssh=" $(ssh_ports) " port
  ss -Htln 2>/dev/null | awk '{print $4}' | grep -vE '^(127\.|\[::1\]|::1)' \
    | sed -E 's/.*:([0-9]+)$/\1/' | grep -E '^[0-9]+$' | sort -un \
    | while read -r port; do
        [[ "$ssh" == *" $port "* || "$port" == 9000 || "$port" == 9001 ]] || printf '%s ' "$port"
      done || true
}

# ---------- ask everything first ----------
echo
echo "=== MinIO setup ==="
if [[ -n "${TMUX:-}" ]]; then
  echo "(Running inside tmux. Safe to lose your SSH connection."
  echo " Come back with: tmux attach -t ${TMUX_SESSION})"
fi
echo

# ---------- step 1: which server? ----------
INSTALLED_VER=""
INSTALLED_DATE=""
if [[ -x /usr/local/bin/minio ]]; then
  INSTALLED_VER="$(/usr/local/bin/minio --version 2>/dev/null | head -1 || true)"
  INSTALLED_DATE="$(grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' <<<"$INSTALLED_VER" | head -1 || true)"
fi
HAS_DATA="n"
[[ -d "$DATA_DIR/.minio.sys" ]] && HAS_DATA="y"

VERSION_NAME="Custom: ${REPO_URL:-} ${REPO_REF:-}"
WIPE_DATA="n"
if [[ -z "$REPO_URL" ]]; then
  cat <<'EOF'
-- Step 1: Which MinIO do you want to install? --

  1) Original MinIO - latest code
       + The newest code MinIO ever released for free
       - ARCHIVED: MinIO no longer maintains it, so no more fixes, ever
       - Web console is only a FILE BROWSER: no users, access keys,
         policies or auto-delete rules in the UI (you'd manage those
         with the 'mc' command)

  2) Original MinIO - older version WITH FULL UI (April 2025)
       + Full web console: users, access keys, policies, auto-delete
       - OLD CODE: has known security issues fixed after April 2025
       - ARCHIVED: will never get those fixes
       Good for: learning and practice only, not real company data

  3) PGSTY Silo - maintained fork of MinIO  << RECOMMENDED
       + Full web console, like option 2
       + Actively maintained: regular security and bug fixes
       + Same settings, same S3 API: works with mc, ERPNext, any S3 tool
       Good for: real use

EOF
  [[ -n "$INSTALLED_VER" ]] && echo "  Currently installed: ${INSTALLED_VER}" && echo
  while true; do
    read -rp "Choose 1, 2 or 3 [Enter for: 3]: " VCHOICE
    VCHOICE="${VCHOICE:-3}"
    case "$VCHOICE" in
      1) REPO_URL="$ORIG_REPO"; REPO_REF="$ORIG_LATEST_REF"; TARGET_DATE="$ORIG_LATEST_DATE"
         VERSION_NAME="Original MinIO (latest, archived)"; break ;;
      2) REPO_URL="$ORIG_REPO"; REPO_REF="$ORIG_UI_REF"; TARGET_DATE="$ORIG_UI_DATE"
         VERSION_NAME="Original MinIO (April 2025, full UI, archived)"; break ;;
      3) REPO_URL="$SILO_REPO"; REPO_REF=""; TARGET_DATE="9999-12-31"
         VERSION_NAME="PGSTY Silo (maintained fork)"; break ;;
      *) echo "  Please type 1, 2 or 3" ;;
    esac
  done
  echo "  -> ${VERSION_NAME}"

  # Going BACK to an older version on existing data is risky: warn and let the user decide
  if [[ "$HAS_DATA" == "y" && -n "$INSTALLED_DATE" && "$TARGET_DATE" < "$INSTALLED_DATE" ]]; then
    echo
    echo "  WARNING: this is OLDER than what's installed now."
    echo "    installed: ${INSTALLED_VER}"
    echo "    choosing:  ${VERSION_NAME}"
    echo "  MinIO doesn't support going back to an older version. Your existing"
    echo "  buckets and files may fail to load, or MinIO may not start at all."
    echo
    echo "  What do you want to do?"
    echo "    wipe  = delete ALL buckets and files and start fresh (can't be undone)"
    echo "    keep  = keep the data and try anyway (at your own risk)"
    echo "    Enter = cancel, change nothing"
    read -rp "  Type wipe, keep, or press Enter: " DG
    case "${DG,,}" in
      wipe) WIPE_DATA="y"; echo "  OK, all MinIO data will be deleted before installing." ;;
      keep) echo "  OK, keeping the data." ;;
      *)    echo "Cancelled. Nothing was changed."; exit 0 ;;
    esac
  fi
  echo
else
  echo "Using custom source: ${REPO_URL} ${REPO_REF:-(newest release tag)}"
  echo
fi

KEEP_ADMIN="n"
if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  if [[ -n "${MINIO_ROOT_USER:-}" && -n "${MINIO_ROOT_PASSWORD:-}" ]]; then
    read -rp "MinIO is already configured (admin user: ${MINIO_ROOT_USER}). Keep this login? [Y/n] " ans
    [[ "${ans,,}" == "n" ]] || KEEP_ADMIN="y"
  fi
fi

if [[ "$KEEP_ADMIN" == "y" ]]; then
  ADMIN_USER="$MINIO_ROOT_USER"
  ADMIN_PASS="$MINIO_ROOT_PASSWORD"
else
  echo "-- Admin login (for the web console) --"
  ADMIN_USER="$(ask_name 'Admin username (min 3 chars): ' 3)"
  ADMIN_PASS="$(ask_pass 'Admin password (min 8 chars): ' 8)"
fi

echo
echo "-- ERPNext backup key (goes into ERPNext S3 Backup Settings) --"
OLD_ERP_USER=""; OLD_ERP_PASS=""
if [[ -f "$CRED_FILE" ]]; then
  OLD_ERP_USER="$(sed -n 's/^Access Key ID: *//p' "$CRED_FILE" | head -1)"
  OLD_ERP_PASS="$(sed -n 's/^Secret Key: *//p' "$CRED_FILE" | head -1)"
fi
if [[ -n "$OLD_ERP_USER" && -n "$OLD_ERP_PASS" ]] \
   && ask_yes_no "Keep the existing ERPNext key '${OLD_ERP_USER}'? (ERPNext keeps working, nothing to change there) [Y/n] " y; then
  ERP_USER="$OLD_ERP_USER"
  ERP_PASS="$OLD_ERP_PASS"
else
  ERP_USER="$(ask_name 'Access key ID [press Enter for: erpnext]: ' 3 erpnext)"
  ERP_PASS="$(ask_pass 'Secret key (min 8 chars, or press Enter to auto-generate): ' 8 auto)"
fi

if [[ "$ERP_USER" == "$ADMIN_USER" ]]; then
  echo "The ERPNext access key can't be the same as the admin username. Run the script again."; exit 1
fi

echo
echo "-- How will MinIO be reached? --"
echo "  1) Cloudflare Tunnel  - server has no public IP, or you want HTTPS through Cloudflare"
echo "  2) Public IP          - rented server with its own public IP (no tunnel)"
echo "  3) Local network / Tailscale only - nothing exposed to the internet"
while true; do
  read -rp "Choose 1, 2 or 3: " MODE
  [[ "$MODE" =~ ^[123]$ ]] && break
  echo "  Please type 1, 2 or 3"
done

API_HOST=""; CON_HOST=""; CF_TOKEN=""
ALLOW_IPS=""; PUBLIC_CONSOLE="n"

if [[ "$MODE" == "1" ]]; then
  echo
  echo "  You need two hostnames on your domain:"
  echo "    1) API hostname     -> used by ERPNext   (e.g. s3.example.com)"
  echo "    2) Console hostname -> web login page    (e.g. minio.example.com)"
  API_HOST="$(ask_host '  API hostname' "${MINIO_SERVER_URL:-}")"
  while true; do
    CON_HOST="$(ask_host '  Console hostname' "${MINIO_BROWSER_REDIRECT_URL:-}")"
    [[ "$CON_HOST" != "$API_HOST" ]] && break
    echo "  The two hostnames must be different." >&2
  done
  echo
  echo "  Tunnel token: needed to connect this server to Cloudflare."
  echo "  Where to get it:"
  echo "    1. Open https://one.dash.cloudflare.com"
  echo "    2. Networks -> Tunnels -> Create a tunnel -> Cloudflared"
  echo "    3. Name it (e.g. minio-server) -> Save"
  echo "    4. Choose 'Debian' and copy the install command shown"
  echo "       (pasting the whole command is fine, the script picks out the token)"
  echo "  Press Enter to skip if cloudflared is already running on THIS server."
  read -rsp "  Paste token or command (hidden): " CF_TOKEN; echo
  CF_TOKEN="${CF_TOKEN##* }"   # keep only the last word = the token
  echo "  (Don't click 'Next' in Cloudflare yet. The script tells you what to add at the end.)"

fi

# ---- firewall decision (modes 2 and 3) ----
FW_ENABLE="n"; KEEP_PORTS=""
if [[ "$MODE" == "2" || "$MODE" == "3" ]]; then
  if ufw_active; then
    FW_ENABLE="y"   # already on: the script only adds MinIO rules
  else
    echo
    echo "  -- Firewall --"
    echo "  The firewall (UFW) is OFF on this server."
    if [[ "$MODE" == "2" ]]; then
      echo "  Without it, MinIO's port 9000 is open to the whole internet."
    else
      echo "  If this server has a public IP, MinIO would be reachable from the internet."
    fi
    echo "  Turning it on blocks every port except SSH ($(ssh_ports)) and the MinIO rules."
    OP="$(other_ports)"; OP="${OP% }"
    if [[ -n "$OP" ]]; then
      echo "  These other services are listening right now and would be BLOCKED: ${OP}"
      echo "  (for example a website on 80/443)"
    fi
    if ask_yes_no "  Turn the firewall on? [Y/n] " y; then
      FW_ENABLE="y"
      if [[ -n "$OP" ]] && ask_yes_no "  Keep those ports (${OP}) open too? [Y/n] " y; then
        KEEP_PORTS="$OP"
      fi
    fi
  fi
fi

if [[ "$MODE" == "2" ]]; then
  if [[ "$FW_ENABLE" == "y" ]]; then
    echo
    echo "  Which IPs may use the S3 API (port 9000)? e.g. your ERPNext server's public IP."
    echo "  Separate several with spaces. Press Enter to allow everyone (less safe)."
    while true; do
      read -rp "  Allowed IPs: " ALLOW_IPS
      bad=""
      for ip in $ALLOW_IPS; do [[ "$ip" =~ $OK_IP ]] || bad="$ip"; done
      [[ -z "$bad" ]] && break
      echo "  '$bad' doesn't look like an IP address. Example: 203.0.113.5" >&2
    done
  fi
  echo
  echo "  The web console (port 9001) is safest when NOT open to the internet."
  echo "  You can still open it from your PC through an SSH tunnel."
  if ask_yes_no "  Open the web console to the internet anyway? [y/N] " n; then
    PUBLIC_CONSOLE="y"
  fi
fi

echo
echo "Got it. Installing now..."
echo

# ---------- install ----------
echo "==> Detecting CPU architecture"
case "$(uname -m)" in
  x86_64)  ARCH="amd64" ;;
  aarch64) ARCH="arm64" ;;
  *) echo "Unsupported architecture: $(uname -m)"; exit 1 ;;
esac
echo "    $ARCH"

echo "==> Installing required packages"
apt-get update -qq
apt-get install -y -qq wget curl openssl git make >/dev/null

# ---- server source: newest release tag of your repo (or REPO_REF) ----
if [[ -z "$REPO_REF" ]]; then
  REPO_REF="$(git ls-remote --tags --refs "$REPO_URL" 'RELEASE.*' 2>/dev/null \
              | awk -F/ '{print $3}' | sort | tail -1 || true)"
  [[ -z "$REPO_REF" ]] && REPO_REF="main"
fi
echo "==> Getting source from ${REPO_URL}"
echo "    version: ${REPO_REF}"
if [[ ! -d "$SRC_DIR/.git" ]]; then
  rm -rf "$SRC_DIR"
  git init -q "$SRC_DIR"
  git -C "$SRC_DIR" remote add origin "$REPO_URL"
fi
git -C "$SRC_DIR" remote set-url origin "$REPO_URL"
git -C "$SRC_DIR" fetch -q --depth 1 origin "$REPO_REF"
git -C "$SRC_DIR" reset -q --hard FETCH_HEAD
echo "    commit $(git -C "$SRC_DIR" log -1 --format='%h  %s')"

# ---- Go: whatever version the source's go.mod asks for ----
export PATH="/usr/local/go/bin:/root/go/bin:$PATH"
REQ_GO="$(awk '/^go [0-9]/{print $2; exit}' "$SRC_DIR/go.mod")"   # e.g. 1.27.3
ver_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]; }   # $1 >= $2 ?
NEED_GO="y"
if command -v go >/dev/null; then
  HAVE_GO="$(cd / && GOTOOLCHAIN=local go env GOVERSION 2>/dev/null || true)"
  HAVE_GO="${HAVE_GO#go}"
  [[ -n "$HAVE_GO" ]] && ver_ge "$HAVE_GO" "$REQ_GO" && NEED_GO="n"
fi
if [[ "$NEED_GO" == "y" ]]; then
  echo "    needs Go ${REQ_GO}"
  echo "==> Installing Go"
  GO_VER="$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -1)"
  GO_TGZ="$(mktemp --suffix=.tar.gz)"
  wget -q -O "$GO_TGZ" "https://go.dev/dl/${GO_VER}.linux-${ARCH}.tar.gz"
  rm -rf /usr/local/go
  tar -C /usr/local -xzf "$GO_TGZ"
  rm -f "$GO_TGZ"
  echo "    $(cd / && go version)"
fi

# ---- extra memory for the build on small servers ----
MEM_MB="$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)"
SWAP_MB="$(awk '/SwapTotal/{print int($2/1024)}' /proc/meminfo)"
if (( MEM_MB + SWAP_MB < 6000 )) && [[ ! -f /swapfile ]]; then
  echo "==> Adding 2GB swap so the build doesn't run out of memory"
  if fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile; then
    grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  else
    rm -f /swapfile
    echo "    Couldn't add swap, continuing anyway"
  fi
fi

echo "==> Building the server (takes about 5-15 minutes, please wait)"
(
  cd "$SRC_DIR"
  LDFLAGS="$(go run buildscripts/gen-ldflags.go)"
  CGO_ENABLED=0 go build -tags kqueue -trimpath -ldflags "$LDFLAGS" -o "$SRC_DIR/minio.new" .
)
install -m 755 "$SRC_DIR/minio.new" /usr/local/bin/minio
rm -f "$SRC_DIR/minio.new"
echo "    Built: $(/usr/local/bin/minio --version | head -1)"

# ---- mc client: build from source, fall back to download ----
if command -v mc >/dev/null; then
  echo "==> mc client already installed"
else
  echo "==> Installing mc client (a few more minutes)"
  if ! GOBIN=/usr/local/bin go install github.com/minio/mc@latest 2>/dev/null; then
    echo "    Building mc failed, downloading it instead"
    wget -q -O /usr/local/bin/mc "https://dl.min.io/client/mc/release/linux-${ARCH}/mc"
    chmod +x /usr/local/bin/mc
  fi
fi

if [[ "$WIPE_DATA" == "y" ]]; then
  echo "==> Deleting old MinIO data (as you chose)"
  systemctl stop minio 2>/dev/null || true
  rm -rf "${DATA_DIR:?}"/* "${DATA_DIR:?}"/.minio.sys
fi

echo "==> Creating system user and data folder"
id minio-user &>/dev/null || useradd -r -s /usr/sbin/nologin minio-user
mkdir -p "$DATA_DIR"
chown -R minio-user:minio-user /srv/minio

echo "==> Writing config"
# Only listen where it's needed:
#  - Cloudflare mode: localhost only (cloudflared connects locally)
#  - Public IP mode:  API on all interfaces, console localhost-only unless you chose to open it
#  - Local mode:      both on all interfaces (firewall limits to LAN/Tailscale)
case "$MODE" in
  1) LISTEN_OPTS="--address 127.0.0.1:9000 --console-address 127.0.0.1:9001" ;;
  2) if [[ "$PUBLIC_CONSOLE" == "y" ]]; then
       LISTEN_OPTS="--address :9000 --console-address :9001"
     else
       LISTEN_OPTS="--address :9000 --console-address 127.0.0.1:9001"
     fi ;;
  3) LISTEN_OPTS="--address :9000 --console-address :9001" ;;
esac
# values in single quotes: read literally by both systemd and bash
cat > "$ENV_FILE" <<EOF
MINIO_ROOT_USER='${ADMIN_USER}'
MINIO_ROOT_PASSWORD='${ADMIN_PASS}'
MINIO_VOLUMES='${DATA_DIR}'
MINIO_OPTS='${LISTEN_OPTS}'
EOF
if [[ "$MODE" == "1" ]]; then
  cat >> "$ENV_FILE" <<EOF
MINIO_SERVER_URL='https://${API_HOST}'
MINIO_BROWSER_REDIRECT_URL='https://${CON_HOST}'
EOF
fi
chmod 600 "$ENV_FILE"

echo "==> Creating systemd service"
cat > /etc/systemd/system/minio.service <<'EOF'
[Unit]
Description=MinIO Object Storage
After=network-online.target
Wants=network-online.target

[Service]
User=minio-user
Group=minio-user
EnvironmentFile=/etc/default/minio
ExecStart=/usr/local/bin/minio server $MINIO_OPTS $MINIO_VOLUMES
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now minio
systemctl restart minio

echo "==> Waiting for MinIO to start"
for i in {1..60}; do
  curl -sf http://127.0.0.1:9000/minio/health/live >/dev/null && break
  sleep 1
  [[ $i -eq 60 ]] && { echo "MinIO did not start. Check: journalctl -u minio -n 50"; exit 1; }
done
echo "    MinIO is up"

echo "==> Setting up bucket and auto-delete rule"
mc alias set local http://127.0.0.1:9000 "$ADMIN_USER" "$ADMIN_PASS" >/dev/null
mc mb --ignore-existing "local/${BUCKET}" >/dev/null
if ! mc ilm rule ls "local/${BUCKET}" 2>/dev/null | grep -qi expir; then
  mc ilm rule add --expire-days "$EXPIRE_DAYS" "local/${BUCKET}" >/dev/null
fi
echo "    Bucket '${BUCKET}' deletes files older than ${EXPIRE_DAYS} days"

echo "==> ERPNext access key"
if mc admin policy info local erpnext-backup >/dev/null 2>&1; then
  echo "    Policy 'erpnext-backup' already exists, keeping it (your own changes stay)"
else
POLICY_FILE="$(mktemp)"
cat > "$POLICY_FILE" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow",
      "Action": ["s3:ListAllMyBuckets", "s3:GetBucketLocation"],
      "Resource": ["arn:aws:s3:::*"] },
    { "Effect": "Allow",
      "Action": ["s3:*"],
      "Resource": ["arn:aws:s3:::${BUCKET}", "arn:aws:s3:::${BUCKET}/*"] }
  ]
}
EOF
mc admin policy create local erpnext-backup "$POLICY_FILE" >/dev/null 2>&1 || true
rm -f "$POLICY_FILE"
fi
# "user add" creates the key, or updates its secret if it already exists
mc admin user add local "$ERP_USER" "$ERP_PASS" >/dev/null
mc admin policy attach local erpnext-backup --user "$ERP_USER" >/dev/null 2>&1 || true
if mc admin user info local "$ERP_USER" 2>/dev/null | grep -q erpnext-backup; then
  echo "    Key '${ERP_USER}' is ready (policy: erpnext-backup)"
else
  echo "    WARNING: couldn't give '${ERP_USER}' access to the bucket."
  echo "    Fix with: mc admin policy attach local erpnext-backup --user ${ERP_USER}"
fi

TUNNEL_OK="n"
if [[ "$MODE" == "1" ]]; then
  if [[ -n "$CF_TOKEN" ]]; then
    echo "==> Installing Cloudflare Tunnel (cloudflared)"
    if ! command -v cloudflared >/dev/null; then
      DEB="$(mktemp --suffix=.deb)"
      wget -q -O "$DEB" "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${ARCH}.deb"
      dpkg -i "$DEB" >/dev/null
      rm -f "$DEB"
    fi
    if systemctl list-unit-files 2>/dev/null | grep -q '^cloudflared.service'; then
      echo "    cloudflared service already exists on this server, leaving it as is"
      TUNNEL_OK="y"
    elif cloudflared service install "$CF_TOKEN" >/dev/null 2>&1; then
      echo "    Tunnel connected"
      TUNNEL_OK="y"
    else
      echo "    Couldn't connect the tunnel. The token may be wrong."
      echo "    Fix it later with:  cloudflared service install <TOKEN>"
    fi
  elif systemctl is-active --quiet cloudflared 2>/dev/null; then
    TUNNEL_OK="y"
  fi
fi

echo "==> Firewall"
case "$MODE" in
  1)
    echo "    Cloudflare mode: MinIO only listens on localhost, so 9000/9001 can't be reached from outside"
    if ! { command -v ufw >/dev/null && ufw status | grep -q "Status: active"; }; then
      echo "    TIP: turn on the firewall:  ufw allow OpenSSH && ufw enable"
    fi
    ;;
  2|3)
    if [[ "$FW_ENABLE" == "y" ]]; then
      command -v ufw >/dev/null || apt-get install -y -qq ufw >/dev/null
      # SSH first, on every port it really uses, so you never get locked out
      SSH_PORTS="$(ssh_ports)"
      for p in $SSH_PORTS; do ufw allow "${p}/tcp" >/dev/null; done
      for p in $KEEP_PORTS; do ufw allow "${p}/tcp" >/dev/null; done
      if [[ "$MODE" == "2" ]]; then
        if [[ -n "$ALLOW_IPS" ]]; then
          for ip in $ALLOW_IPS; do ufw allow from "$ip" to any port 9000 proto tcp >/dev/null; done
          echo "    Port 9000 (S3 API) open only for: $ALLOW_IPS"
        else
          ufw allow 9000/tcp >/dev/null
          echo "    Port 9000 (S3 API) open to everyone"
        fi
        if [[ "$PUBLIC_CONSOLE" == "y" ]]; then
          ufw allow 9001/tcp >/dev/null
          echo "    Port 9001 (console) open to everyone"
        else
          echo "    Port 9001 (console) local only, use an SSH tunnel"
        fi
      else
        for NET in 192.168.0.0/16 10.0.0.0/8 172.16.0.0/12 100.64.0.0/10; do
          ufw allow from "$NET" to any port 9000,9001 proto tcp >/dev/null
        done
        echo "    Ports 9000/9001 open for local network + Tailscale only"
      fi
      [[ -n "$KEEP_PORTS" ]] && echo "    Also kept open: ${KEEP_PORTS}"
      ufw_active || ufw --force enable >/dev/null
      echo "    SSH kept open on port(s): ${SSH_PORTS}"
      echo "    Firewall is ON"
    else
      echo "    Firewall left OFF (as you chose)."
      if [[ "$MODE" == "2" ]]; then
        echo "    WARNING: port 9000 is reachable from the whole internet."
      else
        echo "    WARNING: if this server has a public IP, MinIO is reachable from the internet."
      fi
    fi
    ;;
esac

case "$MODE" in
  1)
    CONSOLE_URL="https://${CON_HOST}"
    S3_URL="https://${API_HOST}"
    ;;
  2)
    IP="$(curl -s --max-time 5 https://api.ipify.org || true)"
    [[ -z "$IP" ]] && IP="$(hostname -I | awk '{print $1}')"
    S3_URL="http://${IP}:9000"
    if [[ "$PUBLIC_CONSOLE" == "y" ]]; then
      CONSOLE_URL="http://${IP}:9001"
    else
      CONSOLE_URL="http://localhost:9001  (through SSH tunnel, see below)"
    fi
    ;;
  3)
    IP="$(tailscale ip -4 2>/dev/null | head -1 || true)"
    [[ -z "$IP" ]] && IP="$(hostname -I | awk '{print $1}')"
    CONSOLE_URL="http://${IP}:9001"
    S3_URL="http://${IP}:9000"
    ;;
esac

cat > "$CRED_FILE" <<EOF
===== MinIO credentials ($(date)) =====

Installed:     ${VERSION_NAME}
               $(/usr/local/bin/minio --version 2>/dev/null | head -1)

Web console:   ${CONSOLE_URL}
S3 endpoint:   ${S3_URL}

-- Admin login (web console) --
Username:      ${ADMIN_USER}
Password:      ${ADMIN_PASS}

-- ERPNext S3 Backup Settings --
Endpoint URL:  ${S3_URL}
Bucket:        ${BUCKET}
Access Key ID: ${ERP_USER}
Secret Key:    ${ERP_PASS}

Old backups auto-delete after ${EXPIRE_DAYS} days.
EOF
chmod 600 "$CRED_FILE"

echo
echo "All done!"
echo
cat "$CRED_FILE"
echo
echo "Saved to ${CRED_FILE} (only root can read it)."

if [[ "${VCHOICE:-}" == "1" ]]; then
  echo
  echo "Note: with this version the web console is only a file browser."
  echo "Manage keys and auto-delete rules with mc, for example:"
  echo "  mc admin user add local <access-key> <secret-key>"
  echo "  mc ilm rule add --expire-days 7 local/<bucket>"
fi

if [[ "$MODE" == "1" ]]; then
  cat <<EOF

=================== LAST STEP: in Cloudflare ===================
$( [[ "$TUNNEL_OK" == "y" ]] || echo "
0. Connect the tunnel first (it isn't connected yet):
     cloudflared service install <TOKEN>
   Get the token from: Networks -> Tunnels -> your tunnel -> Configure
" )
1. Open https://one.dash.cloudflare.com -> Networks -> Tunnels
   Your tunnel should show as HEALTHY. Click it -> Configure.

2. Open the "Public Hostname" tab
   (newer dashboards call it "Published application routes")
   and click "Add a public hostname".

3. First hostname (API, for ERPNext):
     Subdomain + Domain:  ${API_HOST}
     Service Type:        HTTP
     URL:                 localhost:9000
   Save.

4. Second hostname (web console):
     Subdomain + Domain:  ${CON_HOST}
     Service Type:        HTTP
     URL:                 localhost:9001
   Save.

5. Protect the console (recommended):
     Zero Trust -> Access -> Applications -> Add an application
     -> Self-hosted -> Domain: ${CON_HOST}
     -> Policy: Allow, Include "Emails" = your email -> Save
   Do NOT add Access to ${API_HOST}, or ERPNext can't upload.

6. Test it:
     Open https://${CON_HOST} and log in as: ${ADMIN_USER}
     Then from any computer:
       curl -I https://${API_HOST}/minio/health/live
     "HTTP/2 200" means the API is reachable.
=================================================================
EOF
elif [[ "$MODE" == "2" ]]; then
  echo
  echo "=================== NEXT STEPS ==================="
  if [[ "$PUBLIC_CONSOLE" != "y" ]]; then
    echo "Open the web console from your PC:"
    echo "  1. On your PC run:   ssh -L 9001:localhost:9001 root@${IP}"
    echo "  2. Keep that window open, then browse to: http://localhost:9001"
    echo
  fi
  echo "Test the API from your ERPNext server:"
  echo "  curl -I http://${IP}:9000/minio/health/live"
  echo "  \"HTTP/1.1 200 OK\" means it's reachable."
  echo
  echo "Note: this mode uses plain HTTP, so keys and backups travel unencrypted."
  echo "Limit port 9000 to your ERPNext server's IP, or add a domain + HTTPS later."
  echo "=================================================="
fi