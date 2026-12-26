#!/bin/bash
# Segundo nivel de backup: trae a tu PC las copias de QR que están en el VPS (corre en tu máquina, p. ej. con el Programador de tareas).
# Uso: deploy/hetzner/pull-backup.sh [directorio-destino]   (por defecto ~/backups/atajolab-qr)
set -euo pipefail
HOST="${HOST:-deploy@167.233.65.236}"
KEY="${SSH_KEY:-$HOME/.ssh/atajolab_prod}"
DEST="${1:-$HOME/backups/atajolab-qr}"
mkdir -p "$DEST"
rsync -a --ignore-existing -e "ssh -i $KEY -o BatchMode=yes" "$HOST:/opt/atajolab/backups/atajolab-qr/" "$DEST/" 2>/dev/null \
  || scp -i "$KEY" -o BatchMode=yes -q "$HOST:/opt/atajolab/backups/atajolab-qr/*.sql.gz" "$DEST/"
echo "copias en $DEST: $(ls "$DEST"/*.sql.gz | wc -l)"
