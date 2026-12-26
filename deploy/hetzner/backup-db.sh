#!/bin/bash
# Copia diaria de la base de AtajoLab QR en el VPS, con 14 días de retención y verificación del volcado.
#   40 3 * * *  /opt/atajolab/apps/atajolab-qr/backup-db.sh >> /opt/atajolab/apps/atajolab-qr/logs/backup.log 2>&1
# Origen: el Postgres local (atajolab-qr-db) cuando DATABASE_URL apunta a `db`; si todavía apunta a Neon, Neon.
# Es el primer nivel (mismo disco): pull-backup.sh, desde tu PC, trae la copia fuera del VPS.
# Restaurar: gunzip -c archivo.sql.gz | docker exec -i atajolab-qr-db psql -U qr -d atajolab_qr   (en una base vacía)
set -euo pipefail
cd "$(dirname "$0")"
DIR=/opt/atajolab/backups/atajolab-qr
KEEP_DAYS=14
umask 077
mkdir -p "$DIR"
out="$DIR/atajolab-qr-$(date -u +%Y%m%d-%H%M).sql.gz"
url=$(grep -E '^DATABASE_URL=' .env | head -1 | cut -d= -f2- | sed -e "s/^'//" -e "s/'$//")
if [[ "$url" == *"@db:"* ]]; then
  user=$(grep '^POSTGRES_USER=' .db.env | cut -d= -f2-); name=$(grep '^POSTGRES_DB=' .db.env | cut -d= -f2-)
  docker exec atajolab-qr-db pg_dump -U "$user" --no-owner --no-privileges "$name" | gzip > "$out.tmp"
else
  export PGDUMP_URL="$url"
  docker run --rm --network host -e PGDUMP_URL postgres:18-alpine sh -c 'pg_dump --no-owner --no-privileges "$PGDUMP_URL"' | gzip > "$out.tmp"
  unset PGDUMP_URL
fi
size=$(stat -c %s "$out.tmp")
if [ "$size" -lt 5000 ] || ! gunzip -c "$out.tmp" | tail -5 | grep -q "PostgreSQL database dump complete"; then
  rm -f "$out.tmp"; echo "$(date -u +%FT%TZ) backup FALLÓ (tamaño $size)"; exit 1
fi
mv "$out.tmp" "$out"
find "$DIR" -name 'atajolab-qr-*.sql.gz' -mtime +"$KEEP_DAYS" -delete
echo "$(date -u +%FT%TZ) backup ok $(basename "$out") ${size} bytes; copias: $(ls "$DIR"/atajolab-qr-*.sql.gz | wc -l)"
