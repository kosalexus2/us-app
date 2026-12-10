#!/usr/bin/env bash
# Автообновление Us App: раз в минуту (cron) проверяет GitHub и при новом коммите пересобирает и перезапускает контейнер.
# Данные (/opt/us-app/data) и настройки (server/.env) не трогаются. CRM и другие контейнеры не затрагиваются.
set -euo pipefail
APP=/opt/us-app
cd "$APP"

# Страховка HTTPS: Caddyfile общий с CRM (fast-server) и может перезаписаться при её деплое.
# Если блока usapp.kosalexus.by нет, возвращаем его (с копией и проверкой), иначе не трогаем.
ensure_caddy_site() {
  local C CF B
  C=$(docker ps --format '{{.Names}}' | grep -i caddy | head -1) || return 0
  [ -n "$C" ] || return 0
  CF=$(docker inspect "$C" --format '{{range .Mounts}}{{if eq .Destination "/etc/caddy/Caddyfile"}}{{.Source}}{{end}}{{end}}')
  if [ -z "$CF" ]; then
    CF=$(docker inspect "$C" --format '{{range .Mounts}}{{if eq .Destination "/etc/caddy"}}{{.Source}}{{end}}{{end}}')
    [ -n "$CF" ] && CF="$CF/Caddyfile"
  fi
  [ -n "$CF" ] && [ -f "$CF" ] || return 0
  grep -q 'usapp.kosalexus.by' "$CF" && return 0
  B="$CF.bak-usapp-$(date +%s)"
  cp "$CF" "$B"
  printf '\nusapp.kosalexus.by {\n    encode gzip\n    reverse_proxy us-app:3100\n}\n' >> "$CF"
  if docker exec "$C" caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1; then
    docker exec "$C" caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1
    echo "$(date -Is) блок usapp.kosalexus.by пропал из $CF, вернул (копия $B)"
  else
    cat "$B" > "$CF"
    echo "$(date -Is) !! блок usapp не прошёл проверку Caddy, вернул $CF как было"
  fi
}
ensure_caddy_site || true

git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] && exit 0
echo "$(date -Is) найдено обновление, собираю"
git reset -q --hard origin/main
CADDY=$(docker ps --format '{{.Names}}' | grep -i caddy | head -1)
NET=$(docker inspect "$CADDY" --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' | awk '{print $1}')
docker build -f "$APP/Dockerfile.usapp" -t us-app "$APP"
docker rm -f us-app >/dev/null 2>&1 || true
docker run -d --name us-app --restart unless-stopped --network "$NET" --memory 300m \
  --env-file "$APP/server/.env" -e HOST=0.0.0.0 -e PORT=3100 -e DB_PATH=/data/us-app.db \
  -v "$APP/data:/data" us-app >/dev/null
docker image prune -f >/dev/null 2>&1 || true
docker builder prune -f --filter "until=48h" >/dev/null 2>&1 || true
echo "$(date -Is) обновлено до $(git rev-parse --short HEAD)"
