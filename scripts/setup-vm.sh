#!/usr/bin/env bash
# VM bootstrap script — installs Docker CE + Compose plugin
# Used as GCP startup-script metadata, idempotent across reboots
set -euo pipefail

LOG_FILE="/var/log/vm-setup.log"
exec > >(tee -a "$LOG_FILE") 2>&1

echo "=== VM Setup started at $(date -u) ==="

if command -v docker &>/dev/null && docker compose version &>/dev/null; then
    echo "Docker already installed, skipping."
    exit 0
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get upgrade -y

apt-get install -y ca-certificates curl gnupg lsb-release

# docker GPG key
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | \
    gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg

echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
  https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | \
  tee /etc/apt/sources.list.d/docker.list > /dev/null

apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io \
    docker-buildx-plugin docker-compose-plugin

systemctl enable docker
systemctl start docker

DEPLOY_USER="${DEPLOY_USER:-deploy}"
if id "$DEPLOY_USER" &>/dev/null; then
    usermod -aG docker "$DEPLOY_USER"
fi

cat > /etc/docker/daemon.json <<'EOF'
{
    "log-driver": "json-file",
    "log-opts": { "max-size": "10m", "max-file": "3" },
    "default-ulimits": {
        "nofile": { "Name": "nofile", "Hard": 65536, "Soft": 65536 }
    },
    "live-restore": true,
    "storage-driver": "overlay2"
}
EOF

systemctl restart docker

apt-get install -y htop jq net-tools git

docker --version
docker compose version
echo "=== VM Setup completed at $(date -u) ==="
