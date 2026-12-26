#!/bin/bash
# Traspasa la base de AtajoLab QR de Neon al Postgres local del VPS (contenedor atajolab-qr-db). Corre en el VPS.
#   ./migrate-from-neon.sh            traspaso completo: volcado -> restauración -> verificación -> cambio de DATABASE_URL
#   SKIP_SWITCH=1 ./migrate-from-neon.sh   hace todo menos cambiar la app (ensayo)
# Garantías: no escribe nada en Neon; no restaura sobre una base local con tablas; solo cambia la app si el conteo de
# filas de CADA tabla coincide; deja el volcado final de Neon en el directorio de backups y el .env anterior como .env.pre-migracion.
# Neon NO se elimina: queda su URL en .env como NEON_DATABASE_URL (respaldo en frío y para revertir).
#   ./migrate-from-neon.sh --auto     para cron: sale en silencio si Neon sigue rechazando conexiones (cuota) o si la app ya usa la
#                                     base local; al terminar el traspaso verificado se quita a sí mismo del crontab.
# Variables para ensayar contra otros contenedores: DB_CONTAINER, DB_USER, DB_NAME, SOURCE_URL, DUMP_NETWORK.
set -euo pipefail
cd "$(dirname "$0")"
DB_CONTAINER="${DB_CONTAINER:-atajolab-qr-db}"
DB_USER="${DB_USER:-qr}"; DB_NAME="${DB_NAME:-atajolab_qr}"
DUMP_NETWORK="${DUMP_NETWORK:-host}" # host: el VPS tiene IPv6 y la red Docker no
BACKUPS=/opt/atajolab/backups/atajolab-qr
umask 077; mkdir -p "$BACKUPS"

envget() { grep -E "^$1=" .env | head -1 | cut -d= -f2- | sed -e "s/^'//" -e "s/'$//"; }
counts() { # $1 = comando que ejecuta psql (lee la consulta por stdin)
  "$@" -At <<'SQL'
select table_name || '=' || (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', table_schema, table_name), false, true, '')))[1]::text
from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE' order by 1;
SQL
}
die() { echo "!! $*" >&2; exit 1; }

if [ "${1:-}" = "--auto" ]; then
  uninstall() { crontab -l 2>/dev/null | grep -v 'migrate-from-neon.sh --auto' | crontab - || true; }
  cur=$(envget DATABASE_URL)
  case "$cur" in *"@db:"*) uninstall; exit 0;; esac
  export PROBE="$(envget NEON_DATABASE_URL)"; [ -n "$PROBE" ] || PROBE="$cur"
  docker run --rm --network host -e PROBE postgres:18-alpine sh -c 'psql "$PROBE" -Atc "select 1"' >/dev/null 2>&1 || exit 0
  echo "$(date -u +%FT%TZ) Neon responde: iniciando traspaso"
  trap '[ $? = 0 ] && uninstall' EXIT
fi

# 1) Base local lista (y vacía)
if [ ! -f .db.env ]; then
  pw=$(openssl rand -hex 24)
  printf 'POSTGRES_USER=%s\nPOSTGRES_PASSWORD=%s\nPOSTGRES_DB=%s\n' "$DB_USER" "$pw" "$DB_NAME" > .db.env
  chmod 600 .db.env
fi
docker compose up -d db >/dev/null
for i in $(seq 1 30); do [ "$(docker inspect -f '{{.State.Health.Status}}' "$DB_CONTAINER")" = healthy ] && break; sleep 2; done
[ "$(docker inspect -f '{{.State.Health.Status}}' "$DB_CONTAINER")" = healthy ] || die "$DB_CONTAINER no quedó healthy"
local_psql() { docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" "$@"; }
n=$(local_psql -At -c "select count(*) from information_schema.tables where table_schema='public'")
[ "$n" = 0 ] || die "la base local ya tiene $n tablas: no se restaura encima (revisar a mano)"

# 2) Volcado de Neon (solo lectura)
SRC="${SOURCE_URL:-$(envget NEON_DATABASE_URL)}"; [ -n "$SRC" ] || SRC="$(envget DATABASE_URL)"
case "$SRC" in postgres*://*) ;; *) die "no hay URL de origen";; esac
case "$SRC" in *"@db:"*|*"@atajolab-qr-db"*) die "DATABASE_URL ya apunta a la base local: nada que migrar";; esac
out="$BACKUPS/neon-final-$(date -u +%Y%m%d-%H%M%S).sql.gz"
export SRC
docker run --rm --network "$DUMP_NETWORK" -e SRC postgres:18-alpine sh -c 'pg_dump --no-owner --no-privileges "$SRC"' | gzip > "$out.tmp"
gunzip -c "$out.tmp" | tail -5 | grep -q "PostgreSQL database dump complete" || { rm -f "$out.tmp"; die "volcado incompleto (¿cuota de Neon?)"; }
mv "$out.tmp" "$out"; echo ">> volcado: $out ($(stat -c %s "$out") bytes)"

# 3) Restauración y verificación tabla por tabla
gunzip -c "$out" | local_psql -v ON_ERROR_STOP=1 -q >/dev/null
src_counts=$(counts docker run --rm -i --network "$DUMP_NETWORK" -e SRC postgres:18-alpine sh -c 'psql "$SRC" "$@"' _)
dst_counts=$(counts local_psql)
if [ "$src_counts" != "$dst_counts" ]; then
  echo "origen:"; echo "$src_counts"; echo "local:"; echo "$dst_counts"; die "los conteos no coinciden: la app NO se cambió"
fi
echo ">> conteos idénticos en $(echo "$src_counts" | wc -l) tablas:"; echo "$src_counts" | tr '\n' ' '; echo
[ -z "${SKIP_SWITCH:-}" ] || { echo ">> SKIP_SWITCH: la app sigue en Neon"; exit 0; }

# 4) Cambio de la app (.env anterior queda guardado)
pw=$(grep '^POSTGRES_PASSWORD=' .db.env | cut -d= -f2-)
cp -p .env ".env.pre-migracion-$(date -u +%Y%m%d-%H%M%S)"
grep -q '^NEON_DATABASE_URL=' .env || printf "NEON_DATABASE_URL='%s'\n" "$(envget DATABASE_URL)" >> .env
sed -i "s#^DATABASE_URL=.*#DATABASE_URL='postgresql://$DB_USER:$pw@db:5432/$DB_NAME'#" .env
TAG=$(cat .current) docker compose up -d --no-build --force-recreate atajolab-qr >/dev/null
for i in $(seq 1 24); do
  [ "$(docker inspect -f '{{.State.Health.Status}}' atajolab-qr)" = healthy ] && { echo ">> app healthy sobre la base local"; exit 0; }
  sleep 5
done
die "la app no quedó healthy; revertir: cp .env.pre-migracion-* .env && TAG=\$(cat .current) docker compose up -d --no-build --force-recreate atajolab-qr"
