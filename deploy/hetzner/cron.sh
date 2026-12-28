#!/bin/bash
# Tareas programadas de AtajoLab QR en el VPS. Se ejecuta con el crontab del usuario `deploy`:
#   */2 * * * *  /opt/atajolab/apps/atajolab-qr/cron.sh dispatch >> /opt/atajolab/apps/atajolab-qr/logs/cron.log 2>&1
#   17  * * * *  /opt/atajolab/apps/atajolab-qr/cron.sh cleanup  >> /opt/atajolab/apps/atajolab-qr/logs/cron.log 2>&1
#   */5 * * * *  /opt/atajolab/apps/atajolab-qr/cron.sh watch    >> /opt/atajolab/apps/atajolab-qr/logs/cron.log 2>&1
#   40  3 * * *  /opt/atajolab/apps/atajolab-qr/backup-db.sh        >> /opt/atajolab/apps/atajolab-qr/logs/backup.log 2>&1
# Los secretos nunca están en el crontab: se leen del entorno del contenedor. `flock` evita que dos
# ejecuciones de la misma tarea se pisen; el servidor, además, reclama cada notificación de forma atómica.
set -u
C=atajolab-qr
task="${1:-}"
lock="/tmp/atajolab-qr-$task.lock"

call() { # $1 = ruta, $2 = variable con el secreto
  docker exec "$C" node -e "
    const t = process.env.$2;
    if (!t) { console.log(new Date().toISOString(), '$1', 'sin-secreto'); process.exit(1); }
    fetch('http://127.0.0.1:3000$1', { method: 'POST', headers: { authorization: 'Bearer ' + t }, signal: AbortSignal.timeout(55000) })
      .then(async (r) => { console.log(new Date().toISOString(), '$1', r.status, (await r.text()).slice(0, 200)); process.exit(r.ok ? 0 : 1); })
      .catch((e) => { console.log(new Date().toISOString(), '$1', 'error', e.message); process.exit(1); });"
}

case "$task" in
  dispatch) exec flock -n "$lock" bash -c "$(declare -f call); C=$C; call /api/mail/dispatch MAIL_DISPATCH_SECRET" ;;
  cleanup)  exec flock -n "$lock" bash -c "$(declare -f call); C=$C; call /api/studio/assets/cleanup STUDIO_CLEANUP_SECRET" ;;
  watch)
    status=$(docker inspect -f '{{.State.Health.Status}}' "$C" 2>/dev/null || echo missing)
    now=$(date +%s)
    # Aviso a ALERT_WEBHOOK_URL (si la app lo tiene) como máximo una vez por hora y por clave.
    alert() { # $1 = clave, $2 = mensaje
      echo "$(date -u +%FT%TZ) watch: $2"
      stamp="/tmp/atajolab-qr-alert-$1"
      [ -z "$(find "$stamp" -mmin -60 2>/dev/null)" ] || return 0
      touch "$stamp"
      docker exec -e MSG="AtajoLab VPS: $2" "$C" node -e "
        const u = process.env.ALERT_WEBHOOK_URL; if (!u) process.exit(0);
        fetch(u, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ text: process.env.MSG, content: process.env.MSG }), signal: AbortSignal.timeout(10000) }).catch(() => {});" 2>/dev/null || true
    }
    if [ "$status" = "unhealthy" ]; then
      body=$(docker exec "$C" node -e "fetch('http://127.0.0.1:3000/api/health').then(async r => console.log(await r.text())).catch(e => console.log('sin-respuesta'))" 2>/dev/null || echo sin-respuesta)
      if echo "$body" | grep -q '"database":"unavailable"'; then
        # Reiniciar no arregla una base caída (cuota, red, mantenimiento): solo avisar.
        alert db-down "$C responde pero la base de datos no está disponible; no se reinicia"
      else
        # Proceso colgado: reiniciar, pero como máximo 3 veces por hora.
        log=/tmp/atajolab-qr-restarts
        recent=$(awk -v n="$now" 'n - $1 < 3600' "$log" 2>/dev/null)
        if [ "$(echo -n "$recent" | grep -c .)" -ge 3 ]; then
          alert restart-limit "$C sigue unhealthy tras 3 reinicios en la última hora; no se reinicia más"
        else
          { echo "$recent"; echo "$now"; } | grep . > "$log"
          echo "$(date -u +%FT%TZ) watch: $C unhealthy sin causa de base, restarting"
          docker restart "$C" >/dev/null
        fi
      fi
    fi
    # Un alias repetido en la red compartida hace que Caddy resuelva el contenedor equivocado (así cayó Agendia).
    dups=$(for c in $(docker network inspect agendia-edge -f '{{range .Containers}}{{.Name}} {{end}}'); do
      docker inspect -f '{{range (index .NetworkSettings.Networks "agendia-edge").Aliases}}{{println .}}{{end}}' "$c" | sort -u | grep .
    done | sort | uniq -d | tr '
' ' ')
    [ -z "$dups" ] || alert edge-alias "alias duplicado en agendia-edge: $dups"
    # El backup diario debe tener menos de 26 h.
    if [ -z "$(find /opt/atajolab/backups/atajolab-qr -name 'atajolab-qr-*.sql.gz' -mmin -1560 2>/dev/null | head -1)" ] && [ -f /opt/atajolab/apps/atajolab-qr/logs/.backup-armed ]; then
      alert backup-old "no hay un backup de QR de las últimas 26 h"
    fi
    ;;
  *) echo "uso: cron.sh dispatch|cleanup|watch" >&2; exit 2 ;;
esac
