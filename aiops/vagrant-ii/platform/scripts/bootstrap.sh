#!/usr/bin/env bash
# bootstrap.sh <role>   (env: LAB_ENV)  - runs as root inside the guest
set -euo pipefail
ROLE="${1:?usage: bootstrap.sh <role>}"
export DEBIAN_FRONTEND=noninteractive
echo "[bootstrap] $(hostname) role=${ROLE} env=${LAB_ENV:-unset}"
apt-get update -qq
apt-get install -y -qq jq tzdata >/dev/null
mkdir -p /etc/aiops
cat > /etc/aiops/node.env <<NODEENV
NODE_NAME=$(hostname)
NODE_ROLE=${ROLE}
LAB_ENV=${LAB_ENV:-unset}
PROVISIONED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
NODEENV
echo "[bootstrap] wrote /etc/aiops/node.env"
