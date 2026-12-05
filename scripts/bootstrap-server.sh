#!/usr/bin/env bash
# Bootstrap a fresh Ubuntu/Debian server for VoxBento production deployments (#1475).
#
#   sudo scripts/bootstrap-server.sh [--swap-size 4G] [--with-rtmps]
#
# Idempotent: safe to re-run. Installs Docker Engine + Compose plugin, Caddy,
# configures UFW firewall rules, creates a swapfile if none exists, enables
# Docker JSON log rotation, and prepares /var/backups/voxbento.
set -euo pipefail

SWAP_SIZE="4G"
WITH_RTMPS=0

usage() {
  sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --swap-size) SWAP_SIZE="$2"; shift 2 ;;
    --with-rtmps) WITH_RTMPS=1; shift ;;
    -h|--help) usage 0 ;;
    *) echo "Unknown option: $1" >&2; usage 1 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: Run as root (e.g. sudo $0)" >&2
  exit 1
fi

step() { printf '\n==> %s\n' "$*"; }

step "Installing base packages"
apt-get update -qq
apt-get install -y -qq ca-certificates curl gnupg lsb-release ufw sqlite3 debian-keyring debian-archive-keyring apt-transport-https

step "Installing Docker Engine and Compose plugin"
if ! command -v docker >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  . /etc/os-release
  curl -fsSL "https://download.docker.com/linux/${ID}/gpg" | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${ID} ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -qq
  apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker

step "Configuring Docker log rotation"
mkdir -p /etc/docker
if [ ! -f /etc/docker/daemon.json ]; then
  cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "50m",
    "max-file": "5"
  }
}
EOF
  systemctl reload docker || systemctl restart docker
fi

step "Installing Caddy"
if ! command -v caddy >/dev/null 2>&1; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -qq
  apt-get install -y -qq caddy
fi
mkdir -p /etc/caddy/voxbento-routes
systemctl enable --now caddy

step "Configuring UFW firewall"
ufw allow 22/tcp comment 'SSH'
ufw allow 80/tcp comment 'HTTP (Caddy ACME/redirect)'
ufw allow 443/tcp comment 'HTTPS (Caddy)'
ufw allow 8189/udp comment 'MediaMTX WebRTC ICE/UDP'
ufw allow 10000/udp comment 'Jitsi JVB media'
if [ "$WITH_RTMPS" -eq 1 ]; then
  ufw allow 1936/tcp comment 'MediaMTX RTMPS ingest'
fi
ufw --force enable

step "Configuring swap ($SWAP_SIZE)"
if ! swapon --show | grep -q '/'; then
  fallocate -l "$SWAP_SIZE" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  if ! grep -q '^/swapfile ' /etc/fstab; then
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi
  sysctl -w vm.swappiness=10 >/dev/null
  if ! grep -q '^vm.swappiness=' /etc/sysctl.conf; then
    echo 'vm.swappiness=10' >> /etc/sysctl.conf
  fi
fi

step "Creating backup directory"
mkdir -p /var/backups/voxbento
chmod 750 /var/backups/voxbento

step "Bootstrap complete"
echo "Next steps:"
echo "  1. Clone repo to /home/ubuntu/voxbento and create .env"
echo "  2. Add user to docker group if needed: usermod -aG docker ubuntu"
echo "  3. Trigger the GitHub Actions 'Deploy to Production' workflow"
