#!/bin/bash
# Copia diaria de la base de AtajoLab QR (Postgres local, contenedor atajolab-qr-db) en el VPS, con 14 días de retención.
#   40 3 * * *  /opt/atajolab/apps/atajolab-qr/backup-db.sh >> /opt/atajolab/apps/atajolab-qr/logs/backup.log 2>&1
# pg_dump corre dentro del contenedor de la base (red interna, sin credenciales en la línea de comandos).
# Restaurar: gunzip -c archivo.sql.gz | docker exec -i atajolab-qr-db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
set -euo pipefail
DIR=/opt/atajolab/backups/atajolab-qr
KEEP_DAYS=14
umask 077
mkdir -p "$DIR"
out="$DIR/atajolab-qr-$(date -u +%Y%m%d-%H%M).sql.gz"
docker exec atajolab-qr-db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner --no-privileges' | gzip > "$out.tmp"
size=$(stat -c %s "$out.tmp")
if [ "$size" -lt 1000 ] || ! gunzip -c "$out.tmp" | tail -5 | grep -q "PostgreSQL database dump complete"; then
  rm -f "$out.tmp"; echo "$(date -u +%FT%TZ) backup FALLÓ (tamaño $size)"; exit 1
fi
mv "$out.tmp" "$out"
find "$DIR" -name 'atajolab-qr-*.sql.gz' -mtime +"$KEEP_DAYS" -delete
echo "$(date -u +%FT%TZ) backup ok $(basename "$out") ${size} bytes; copias: $(ls "$DIR"/atajolab-qr-*.sql.gz | wc -l)"
