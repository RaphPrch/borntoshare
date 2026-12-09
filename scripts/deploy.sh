#!/bin/bash
# Deploys the working copy on this host, the way the wizard chose (B2S_DEPLOY_MODE in .env):
#   containers  every service and the web interface in Podman (the default, installations from before)
#   hybrid      the services in Podman; the web interface a Node.js service behind httpd, here or on an annex server
#   native      every service a systemd unit (scripts/native/install-services.sh); the interface behind httpd
# Phases: secrets, database packs (idempotent), rollback point, services, web interface, firewall, settings of the
# wizard (e-mail, syslog), check. Their list is printed first (« PHASES: … ») and each one as « N/T name »: the last
# screen of the wizard follows them. A phase that needs root without sudo says the command to run, then make deploy.
#   make deploy
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
TS=$(date +%Y%m%d-%H%M%S)
MODE=$(deploy_mode)
case "$MODE" in containers|hybrid|native) ;; *) echo "B2S_DEPLOY_MODE inconnu : $MODE (containers, hybrid, native)" >&2; exit 1 ;; esac
WEB=""
[ "$MODE" != containers ] && WEB=$(web_location)
# The date of this deployment, shown on Advanced Settings › Installation (given to core-service with .env)
set_env B2S_DEPLOYED_AT "$(date -u +%Y-%m-%dT%H:%M:%SZ)" .env
# httpd publishes the interface: its public address follows .env (HTTP by default, HTTPS once B2S_WEB_CERT and
# B2S_WEB_KEY are given), written before anything reads it (the interface: its ORIGIN, cookies, CSRF)
if [ -n "$WEB" ]; then
  ORIGIN=$(web_origin) || exit 1
  if [ "$(env_value FRONTEND_PUBLIC_ORIGIN)" != "$ORIGIN" ]; then
    set_env FRONTEND_PUBLIC_ORIGIN "$ORIGIN" .env
    echo "Adresse publique de l'interface : $ORIGIN"
  fi
fi

PHASES=(secrets database rollback services)
[ -n "$WEB" ] && PHASES+=("web")
[ "$WEB" = annex ] && PHASES+=("firewall")
[ -f secrets/.post-install.json ] && PHASES+=("settings")
PHASES+=("check")
LABEL_secrets="Secrets"; LABEL_database="Paquets SQL"; LABEL_rollback="Point de retour"; LABEL_services="Services"
LABEL_web="Interface web"; LABEL_firewall="Pare-feu"; LABEL_settings="Messagerie et syslog"; LABEL_check="Vérification"
labels=(); for p in "${PHASES[@]}"; do v="LABEL_$p"; labels+=("${!v}"); done
(IFS='|'; echo "PHASES: ${labels[*]}")
phase() {  # phase key detail
  local i
  for i in "${!PHASES[@]}"; do [ "${PHASES[$i]}" = "$1" ] && break; done
  local v="LABEL_$1"
  echo "$((i + 1))/${#PHASES[@]} ${!v}${2:+ : $2}"
}

# ---- secrets --------------------------------------------------------------------------------------------------
phase secrets "$MODE"
ensure_service_tokens
if [ "$MODE" = native ]; then as_root scripts/native/install-services.sh secrets; else scripts/secrets.sh; fi

SERVICES="core-service capsule-runner auth-service"
[ "$MODE" = containers ] && SERVICES="core-service frontend-service capsule-runner auth-service"
COMPOSE="podman-compose -f podman-compose.yml"
[ "$MODE" = hybrid ] && COMPOSE="$COMPOSE -f podman-compose.hybrid.yml"
FIVES=""
ANALYTICS_HOST=""
if has_secret b2s_db_fives; then
  FIVES=1
  SERVICES="$SERVICES fives-service fives-scanner"
  COMPOSE="${COMPOSE/podman-compose /podman-compose --profile fives }"
  # The inventory of the module in DuckDB (fives-analytics): on this server, or on the database server
  # (B2S_ANALYTICS_HOST, pushed over SSH by scripts/analytics/push.sh)
  ANALYTICS_HOST="$(env_value B2S_ANALYTICS_HOST)"
  if [ -n "$ANALYTICS_HOST" ]; then
    # Read by podman-compose.yml and scripts/analytics/ready.sh: HTTPS, checked with the authority of this installation
    export B2S_ANALYTICS_URL="https://$ANALYTICS_HOST:$(env_value B2S_ANALYTICS_PORT 8460)"
    export B2S_ANALYTICS_CA_IN_CONTAINER=/run/secrets/b2s_analytics_ca
  else
    COMPOSE="${COMPOSE/--profile fives /--profile fives --profile fives-analytics-local }"
  fi
fi
# A 5S measure running would be cut by the restart (its walk is lost, its result may not reach the core): wait
# for it, or FORCE=1 make deploy (the scanner queues the interrupted measure again at its start)
if [ -n "$FIVES" ] && [ "${FORCE:-0}" != "1" ]; then
  running=$(echo "SELECT COUNT(*) FROM scan_runs WHERE status = 'running'" \
    | b2s_dbtool b2s_db_fives "$(env_value FIVES_DB_USER b2s_fives)" scalar "$(env_value FIVES_DB_NAME b2s_fives)" 2>/dev/null || echo 0)
  if [ "${running:-0}" -gt 0 ]; then
    echo "Une mesure 5S est en cours ($running) : le déploiement la couperait. Attendez sa fin, ou relancez avec FORCE=1 make deploy." >&2
    exit 2
  fi
fi

# ---- database packs ---------------------------------------------------------------------------------------------
# Schema changes with the migration account only (the accounts of the services only read and write). Every pack is
# idempotent: all of them are replayed, one transaction per database, by the database tool of the wizard
# (wizard-ui/backend/app/db_tool.py: the same files, in the same order as the wizard; no PostgreSQL client needed)
MIGRATE_USER="$(env_value DB_MIGRATE_USER b2s_migrate)"
phase database "compte $MIGRATE_USER${FIVES:+, module 5S}"
b2s_dbtool b2s_db_migrate "$MIGRATE_USER" packs "$(env_value DB_NAME borntoshare)" main
b2s_dbtool b2s_db_migrate "$MIGRATE_USER" packs "$(env_value LOGGING_DB_NAME borntoshare_logging)" logging
if [ -n "$FIVES" ]; then
  b2s_dbtool b2s_db_migrate "$MIGRATE_USER" packs "$(env_value FIVES_DB_NAME b2s_fives)" fives
fi

# ---- rollback point ---------------------------------------------------------------------------------------------
if [ "$MODE" = native ]; then
  phase rollback "le code en service devient /opt/borntoshare/app/<service>.previous"
else
  phase rollback "rollback-$TS"
  for s in $SERVICES; do
    podman tag "localhost/b2s-$s:latest" "localhost/b2s-$s:rollback-$TS" 2>/dev/null || echo "  (no image yet for $s)"
  done
  # Only the last 3 rollback points of each service are kept (each deploy left one more: 25 GB of images after 170)
  KEEP_ROLLBACKS=${KEEP_ROLLBACKS:-3}
  for s in $SERVICES; do
    # « podman untag IMAGE NAME »: only this name goes (« podman untag NAME » alone removes every name of the image,
    # :latest too when it is the same image)
    { podman images --format '{{.Repository}}:{{.Tag}}' | grep "^localhost/b2s-$s:rollback-" || true; } | sort -u -r | tail -n +$((KEEP_ROLLBACKS + 1)) |
      while read -r old; do podman untag "$old" "$old" >/dev/null 2>&1 || true; done
  done
fi

# ---- services -----------------------------------------------------------------------------------------------------
if [ "$MODE" = native ]; then
  phase services "unités systemd"
  # fives-analytics on the database server, pushed before the units start (here: the unit b2s-analytics)
  if [ -n "$FIVES" ] && [ -n "$ANALYTICS_HOST" ]; then scripts/analytics/push.sh; fi
  as_root scripts/native/install-services.sh services
  # fives-analytics ready, its inventory given back by make restore (the module waits for it at its start)
  if [ -n "$FIVES" ]; then scripts/analytics/ready.sh; fi
else
  # The images of the offline kit (B2S_PREBUILT_IMAGES=1, b2s-ctl load-images): used as they are, never built
  # here (a build pulls base images and downloads packages)
  if prebuilt_images; then
    phase services "images du kit hors ligne + recreate: $SERVICES"
    for s in $SERVICES; do
      podman image exists "localhost/b2s-$s:latest" || { echo "Image localhost/b2s-$s:latest absente : b2s-ctl load-images <images du kit hors ligne>" >&2; exit 1; }
    done
  else
    phase services "build + recreate: $SERVICES"
  fi
  # The ports of the services: on this host only, or open to the annex web server (then filtered by the firewall)
  export B2S_API_BIND=127.0.0.1
  [ "$WEB" = annex ] && export B2S_API_BIND=0.0.0.0
  # Built the one way of scripts/images.sh (the same as the offline kit and the lab)
  prebuilt_images || scripts/images.sh build $SERVICES
  # The job queue is not rebuilt, but nothing works without it (recreated: its password is a secret, its data a volume)
  $COMPOSE up -d --force-recreate --no-deps redis
  # fives-analytics before the module (it reads and writes its inventory there)
  if [ -n "$FIVES" ]; then
    if [ -z "$ANALYTICS_HOST" ]; then
      $COMPOSE up -d --force-recreate --no-deps fives-analytics
    else
      scripts/analytics/push.sh
    fi
    scripts/analytics/ready.sh "$COMPOSE"
  fi
  $COMPOSE up -d --force-recreate --no-deps $SERVICES
  # Hybrid: the container of the interface of an earlier installation in containers is stopped (httpd replaces it)
  if [ "$MODE" = hybrid ] && podman container exists frontend-service; then
    podman stop frontend-service >/dev/null && echo "  conteneur frontend-service arrêté : l'interface passe par httpd"
  fi
fi

# ---- web interface (hybrid, native) -------------------------------------------------------------------------------
if [ -n "$WEB" ]; then
  phase web "$([ "$WEB" = annex ] && echo "serveur annexe $(env_value B2S_WEB_HOST)" || echo "ce serveur")"
  scripts/web/build-web.sh
  if [ "$WEB" = local ]; then
    as_root dist/borntoshare-web/install-web.sh
  elif [ "$(env_value B2S_WEB_PUSH ssh)" = ssh ]; then
    scripts/web/push-web.sh
  else
    echo "  à installer sur $(env_value B2S_WEB_HOST) : copier dist/borntoshare-web.tar.gz, puis tar -xzf borntoshare-web.tar.gz && sudo borntoshare-web/install-web.sh"
  fi
  # The package holds the token of the services: kept only when it must be copied by hand
  if [ "$WEB" = local ] || [ "$(env_value B2S_WEB_PUSH ssh)" = ssh ]; then rm -rf dist/borntoshare-web; fi
fi
if [ "$WEB" = annex ]; then
  phase firewall "ports des services ouverts à $(env_value B2S_WEB_IP)"
  as_root scripts/web/firewall.sh
fi

# ---- check -------------------------------------------------------------------------------------------------------
wait_healthy() {
  if [ "$MODE" = native ]; then
    local port
    for port in "$(env_value B2S_AUTH_PORT 8101)" "$(env_value B2S_CORE_PORT 8102)"; do
      wait_http "http://127.0.0.1:$port/health" || { echo "Le service du port $port ne répond pas : journalctl -u 'b2s-*'" >&2; return 1; }
    done
    systemctl --no-pager --plain list-units 'b2s-*' | grep -E '^b2s-' || true
    return 0
  fi
  local pattern unhealthy
  pattern="^($(echo "$SERVICES" | tr ' ' '|')) "
  for _ in $(seq 1 40); do
    sleep 5
    unhealthy=$(podman ps --format '{{.Names}} {{.Status}}' | grep -E "$pattern" | grep -vc "(healthy)" || true)
    [ "$unhealthy" = "0" ] && break
  done
  podman ps --format '{{.Names}}  {{.Status}}' | grep -E "$pattern"
  [ "$unhealthy" = "0" ] || { echo "Des services ne sont pas sains : make logs" >&2; return 1; }
}

if [ -f secrets/.post-install.json ]; then
  wait_healthy
  phase settings "enregistrés par le core"
  scripts/post-install.sh
fi

phase check "$MODE"
wait_healthy
[ "$MODE" != native ] && { podman image prune -f >/dev/null 2>&1 || true; }

if [ "$MODE" = native ]; then
  cat <<ROLLBACK

Rollback:
  for d in /opt/borntoshare/app/*.previous; do sudo rm -rf "\${d%.previous}" && sudo mv "\$d" "\${d%.previous}"; done
  sudo systemctl restart borntoshare.target
ROLLBACK
else
  cat <<ROLLBACK

Rollback:
  for s in $SERVICES; do podman tag localhost/b2s-\$s:rollback-$TS localhost/b2s-\$s:latest; done
  # The job queue is not rebuilt, but nothing works without it
$COMPOSE up -d --no-deps redis
$COMPOSE up -d --force-recreate --no-deps $SERVICES
ROLLBACK
fi
