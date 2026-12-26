#!/bin/bash
# Crea 2 GB de swap persistente en el VPS (no hay swap hoy y la suma de límites de los contenedores supera la RAM).
# Necesita root. Desde tu PC:  ssh -t deploy@167.233.65.236 'sudo bash -s' < deploy/hetzner/add-swap.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "correr con sudo" >&2; exit 1; }
if swapon --show | grep -q /swapfile; then echo "swap ya activo"; exit 0; fi
fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048
chmod 600 /swapfile
mkswap /swapfile >/dev/null
swapon /swapfile
grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
# Poco swap: solo como colchón ante picos, no para uso normal.
echo 'vm.swappiness=10' > /etc/sysctl.d/99-swappiness.conf; sysctl -q -p /etc/sysctl.d/99-swappiness.conf
swapon --show; free -m | sed -n 1,3p
