#!/usr/bin/env bash
# Runs INSIDE the Ubuntu 24.04 guest, as root, while building the golden image.
# Lean on purpose: workflows bring Node, uv and the rest through setup-* steps.
set -euo pipefail

RUNNER_VERSION=2.339.1
RUNNER_SHA256=e281e58381a03c67a5f4387b0323ac57c879e24872a46e14570b1ef0690f49d0
RUNNER_USER="admin"
RUNNER_DIR=/opt/actions-runner

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y upgrade
apt-get install -y --no-install-recommends \
  ca-certificates curl git jq unzip zip xz-utils build-essential \
  python3 python3-venv python3-pip \
  docker.io docker-buildx docker-compose-v2
systemctl enable docker
usermod -aG docker "$RUNNER_USER"

tarball="actions-runner-linux-arm64-${RUNNER_VERSION}.tar.gz"
curl -fsSL -o "/tmp/${tarball}" \
  "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/${tarball}"
echo "${RUNNER_SHA256}  /tmp/${tarball}" | sha256sum -c -
mkdir -p "$RUNNER_DIR"
tar -xzf "/tmp/${tarball}" -C "$RUNNER_DIR"
rm -f "/tmp/${tarball}"
"$RUNNER_DIR/bin/installdependencies.sh"
chown -R "$RUNNER_USER:$RUNNER_USER" "$RUNNER_DIR"

apt-get clean
rm -rf /var/lib/apt/lists/*
echo "guest-provision done: runner ${RUNNER_VERSION}"
