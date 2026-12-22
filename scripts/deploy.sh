#!/bin/bash
# Deploys the working copy on this host, the way the wizard chose (B2S_DEPLOY_MODE in .env):
#   containers  every service and the web interface in Podman (the default, installations from before)
#   hybrid      the services in Podman; the web interface a Node.js service behind httpd, here or on an annex server
#   native      every service a systemd unit (scripts/native/install-services.sh); the interface behind httpd
# Phases: secrets, database packs (idempotent), rollback point, services, worker on another server, web interface,
# firewall, check. Their list is printed first (« PHASES: … ») and each one as « N/T name »: the last
# screen of the wizard follows them. A phase that needs root without sudo says the command to run, then make deploy.
#   make deploy
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
TS=$(date +%Y%m%d-%H%M%S)
# Its output in the journal of the deployments of this server too (/var/log/borntoshare/deploy.log)
b2s_log_open deploy
b2s_log "== make deploy ($(id -un))"
exec > >(tee -a "$B2S_LOG") 2>&1
MODE=$(deploy_mode)
case "$MODE" in containers|hybrid|native) ;; *) echo "B2S_DEPLOY_MODE inconnu : $MODE (containers, hybrid, native)" >&2; exit 1 ;; esac
WEB=""
[ "$MODE" != containers ] && WEB=$(web_location)
# A worker on another server (B2S_WORKER_LOCATION=remote): installed there by SSH, not here; Valkey and the core open to it
REMOTE_WORKER=""
worker_remote && REMOTE_WORKER=1
# The 5S module on another server (B2S_FIVES_LOCATION=remote): its packs played from here, its services there
REMOTE_FIVES=""
# The module is installed when its SQL account has a password: a secret already imported, or the file the wizard just
# wrote in secrets/ (a first deployment: the step « secrets » imports it below)
fives_installed() { has_secret b2s_db_fives 2>/dev/null || [ -f secrets/b2s_db_fives ]; }
fives_remote && fives_installed && REMOTE_FIVES=1
# The storage of the module on servers of their own, without container (scripts/fives/, roles analytics and lake): its
# inventory in DuckDB (B2S_ANALYTICS_HOST), its Parquet lake in a local folder (B2S_LAKE_LOCATION=remote)
REMOTE_ANALYTICS=""; REMOTE_LAKE=""
if fives_installed; then
  analytics_remote && REMOTE_ANALYTICS=1
  lake_remote && REMOTE_LAKE=1
fi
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

PHASES=(secrets database rollback)
[ -n "$REMOTE_ANALYTICS" ] && PHASES+=("analytics")
PHASES+=("services")
{ [ "$WEB" = annex ] || [ -n "$REMOTE_WORKER" ] || [ -n "$REMOTE_FIVES" ] || [ -n "$REMOTE_LAKE" ]; } && PHASES+=("firewall")
[ -n "$REMOTE_WORKER" ] && PHASES+=("worker")
[ -n "$REMOTE_FIVES" ] && PHASES+=("fives")
[ -n "$REMOTE_LAKE" ] && PHASES+=("lake")
[ -n "$WEB" ] && PHASES+=("web")
PHASES+=("check")
LABEL_secrets="Secrets"; LABEL_database="Paquets SQL"; LABEL_rollback="Point de retour"; LABEL_services="Services"
LABEL_worker="Worker"; LABEL_fives="Module 5S"; LABEL_analytics="Inventaire 5S"; LABEL_lake="Lac Parquet 5S"; LABEL_web="Interface web"; LABEL_firewall="Pare-feu"; LABEL_check="Vérification"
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
# An installation of before under the names of Redis: those of Valkey, once (nothing kept of its queue)
scripts/valkey-switch.sh
ensure_service_tokens
if [ "$MODE" = native ]; then as_root scripts/native/install-services.sh secrets; else scripts/secrets.sh; fi

SERVICES="core-service capsule-runner auth-service"
[ "$MODE" = containers ] && SERVICES="core-service frontend-service capsule-runner auth-service"
COMPOSE="podman-compose -f podman-compose.yml"
[ "$MODE" = hybrid ] && COMPOSE="$COMPOSE -f podman-compose.hybrid.yml"
if [ -n "$REMOTE_WORKER" ]; then
  SERVICES="${SERVICES/ capsule-runner/}"
  # Valkey with the account of the worker, published (TLS with B2S_VALKEY_TLS=1); the core published in containers
  COMPOSE="$COMPOSE -f podman-compose.worker.yml"
  [ "$(env_value B2S_VALKEY_TLS 0)" = 1 ] && COMPOSE="$COMPOSE -f podman-compose.worker-tls.yml"
  [ "$MODE" = containers ] && COMPOSE="$COMPOSE -f podman-compose.worker-core.yml"
  export B2S_VALKEY_TLS B2S_VALKEY_PORT B2S_VALKEY_INNER_PORT B2S_LOCAL_WORKER_HOST
  B2S_VALKEY_TLS="$(env_value B2S_VALKEY_TLS 0)"
  B2S_VALKEY_PORT="$(valkey_port)"
  B2S_VALKEY_INNER_PORT=$([ "$B2S_VALKEY_TLS" = 1 ] && echo 6380 || echo 6379)
  B2S_LOCAL_WORKER_HOST="$(env_value B2S_WORKER_HOST)"
  # Its certificates (authority of this installation, or the PKI of the company): before Valkey reads them
  scripts/worker/certs.sh
fi
FIVES=""
ANALYTICS_HOST=""
if [ -n "$REMOTE_FIVES" ]; then
  # The interface and the core call the module on its server; the core is published for it (as for a remote worker)
  export B2S_FIVES_URL="http://$(env_value B2S_FIVES_HOST):$(env_value B2S_FIVES_PORT 8105)"
  [ "$MODE" = containers ] && [ -z "$REMOTE_WORKER" ] && COMPOSE="$COMPOSE -f podman-compose.worker-core.yml"
elif has_secret b2s_db_fives; then
  # The lake on its own server calls the core: the core published for it (filtered by scripts/web/firewall.sh)
  [ -n "$REMOTE_LAKE" ] && [ "$MODE" = containers ] && [ -z "$REMOTE_WORKER" ] && COMPOSE="$COMPOSE -f podman-compose.worker-core.yml"
  FIVES=1
  SERVICES="$SERVICES fives-service fives-scanner"
  COMPOSE="${COMPOSE/podman-compose /podman-compose --profile fives }"
  # The inventory of the module in DuckDB (fives-analytics): on this server, or on a server of its own
  # (B2S_ANALYTICS_HOST, installed over SSH by scripts/fives/push-fives.sh analytics, without container)
  ANALYTICS_HOST="$(env_value B2S_ANALYTICS_HOST)"
  if [ -n "$ANALYTICS_HOST" ]; then
    # Read by podman-compose.yml and scripts/analytics/ready.sh: HTTPS, checked with the authority of this installation
    export B2S_ANALYTICS_URL="https://$ANALYTICS_HOST:$(env_value B2S_ANALYTICS_PORT 8460)"
    export B2S_ANALYTICS_CA_IN_CONTAINER=/run/secrets/b2s_analytics_ca
  else
    COMPOSE="${COMPOSE/--profile fives /--profile fives --profile fives-analytics-local }"
  fi
fi
# The compose files and variables of this deployment, for make up/down/ps/logs (scripts/stack.sh): no secret
if [ "$MODE" != native ]; then
  { printf 'COMPOSE=%q\n' "$COMPOSE"
    for v in B2S_VALKEY_TLS B2S_VALKEY_PORT B2S_VALKEY_INNER_PORT B2S_LOCAL_WORKER_HOST B2S_FIVES_URL B2S_ANALYTICS_URL B2S_ANALYTICS_CA_IN_CONTAINER; do
      [ -z "${!v:-}" ] || printf 'export %s=%q\n' "$v" "${!v}"
    done; } > .deploy-compose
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
if [ -n "$FIVES$REMOTE_FIVES" ]; then
  b2s_dbtool b2s_db_migrate "$MIGRATE_USER" packs "$(env_value FIVES_DB_NAME b2s_fives)" fives
fi
# The components of the health check (Observability › Health) are seeded with the addresses of the containers: out of
# containers, the worker checks them where they are. Only a row still on its seeded address changes (one an
# administrator changed is kept).
if [ "$MODE" != containers ]; then
  sql_text() { printf "'%s'" "${1//\'/\'\'}"; }
  health_target() {  # component seeded new
    printf "UPDATE infra_services SET target = %s WHERE component_key = %s AND is_builtin = 1 AND target = %s;\n" \
      "$(sql_text "$3")" "$(sql_text "$1")" "$(sql_text "$2")"
  }
  {
    # The interface: Node.js behind httpd, reached as the users reach it unless the worker is on this very server
    if [ "$MODE" = native ] && [ "$WEB" = local ] && [ -z "$REMOTE_WORKER" ]; then
      health_target web http://frontend-service:3000/login http://127.0.0.1:3000/login
    else
      health_target web http://frontend-service:3000/login "$(env_value FRONTEND_PUBLIC_ORIGIN)/login"
    fi
    if [ "$MODE" = native ]; then
      api=127.0.0.1; [ -n "$REMOTE_WORKER" ] && api=$(env_value B2S_API_HOST 127.0.0.1)
      health_target auth http://auth-service:8000/health "http://$api:$(env_value B2S_AUTH_PORT 8101)/health"
      health_target core http://core-service:8000/health "http://$api:$(env_value B2S_CORE_PORT 8102)/health"
      health_target valkey valkey:6379 "$api:$( [ -n "$REMOTE_WORKER" ] && valkey_port || echo 6379)"
    fi
  } | b2s_dbtool b2s_db_migrate "$MIGRATE_USER" scalar "$(env_value DB_NAME borntoshare)" >/dev/null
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

# ---- the inventory of the 5S module on a server of its own (before the module starts: it reads it) ----------------
if [ -n "$REMOTE_ANALYTICS" ]; then
  phase analytics "$(env_value B2S_ANALYTICS_HOST)"
  scripts/fives/build-fives.sh analytics
  scripts/fives/push-fives.sh analytics
  # The containers of the module here check its certificate with the authority of this installation
  if [ "$MODE" = native ]; then as_root install -m 0400 -o b2s -g b2s "$B2S_CA_DIR/ca.pem" /etc/borntoshare/secrets/b2s_analytics_ca
  else podman secret create --replace b2s_analytics_ca - < "$B2S_CA_DIR/ca.pem" >/dev/null; fi
  # The package holds the secrets of the inventory
  rm -rf dist/borntoshare-analytics
fi

# ---- services -----------------------------------------------------------------------------------------------------
if [ "$MODE" = native ]; then
  phase services "unités systemd"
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
  { [ "$WEB" = annex ] || [ -n "$REMOTE_WORKER" ] || [ -n "$REMOTE_FIVES" ] || [ -n "$REMOTE_LAKE" ]; } && export B2S_API_BIND=0.0.0.0
  # Built the one way of scripts/images.sh (the same as the offline kit and the lab)
  prebuilt_images || scripts/images.sh build $SERVICES
  # The job queue is not rebuilt, but nothing works without it (recreated: its password is a secret, its data a volume)
  $COMPOSE up -d --force-recreate --no-deps valkey
  # fives-analytics before the module (it reads and writes its inventory there)
  if [ -n "$FIVES" ]; then
    [ -n "$ANALYTICS_HOST" ] || $COMPOSE up -d --force-recreate --no-deps fives-analytics
    scripts/analytics/ready.sh "$COMPOSE"
  fi
  $COMPOSE up -d --force-recreate --no-deps $SERVICES
  # The worker of this server, from an installation of before, stops: the one of the other server takes its jobs
  if [ -n "$REMOTE_WORKER" ] && podman container exists capsule-runner; then
    podman rm -f capsule-runner >/dev/null && echo "  conteneur capsule-runner retiré : le worker est sur $(env_value B2S_WORKER_HOST)"
  fi
  # Hybrid: the container of the interface of an earlier installation in containers is stopped (httpd replaces it)
  if [ "$MODE" = hybrid ] && podman container exists frontend-service; then
    podman stop frontend-service >/dev/null && echo "  conteneur frontend-service arrêté : l'interface passe par httpd"
  fi
fi

# ---- ports of this server open to the other servers: before them, which check the core and Valkey as they install
if [ "$WEB" = annex ] || [ -n "$REMOTE_WORKER" ] || [ -n "$REMOTE_FIVES" ] || [ -n "$REMOTE_LAKE" ]; then
  phase firewall "ports ouverts à $( { [ "$WEB" = annex ] && env_value B2S_WEB_IP; [ -n "$REMOTE_WORKER" ] && echo " $(env_value B2S_WORKER_IP)"; [ -n "$REMOTE_FIVES" ] && echo " $(env_value B2S_FIVES_IP)"; [ -n "$REMOTE_LAKE" ] && echo " $(env_value B2S_LAKE_IP)"; } | xargs)"
  as_root scripts/web/firewall.sh
fi

# ---- worker on another server -----------------------------------------------------------------------------------------
if [ -n "$REMOTE_WORKER" ]; then
  phase worker "$(env_value B2S_WORKER_HOST)"
  # The image of the worker is built here (containers, hybrid) as for the other services: never on its server
  [ "$MODE" = native ] || prebuilt_images || scripts/images.sh build capsule-runner
  scripts/worker/build-worker.sh
  scripts/worker/push-worker.sh
  # The package holds the secrets of the worker
  rm -rf dist/borntoshare-worker
fi

# ---- the 5S module on another server --------------------------------------------------------------------------------
if [ -n "$REMOTE_FIVES" ]; then
  phase fives "$(env_value B2S_FIVES_HOST)"
  if [ "$MODE" != native ] && ! prebuilt_images; then scripts/images.sh build fives-service fives-scanner; fi
  scripts/fives/build-fives.sh
  scripts/fives/push-fives.sh
  # The package holds the secrets of the module
  rm -rf dist/borntoshare-fives
fi

# ---- the Parquet lake of the 5S module on a server of its own (after the module: its tables and the core) ----------
if [ -n "$REMOTE_LAKE" ]; then
  phase lake "$(env_value B2S_LAKE_HOST) : $(env_value B2S_LAKE_DIR /var/lib/borntoshare-fives/lake)"
  scripts/fives/build-fives.sh lake
  scripts/fives/push-fives.sh lake
  rm -rf dist/borntoshare-lake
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

phase check "$MODE"
wait_healthy
[ "$MODE" != native ] && { podman image prune -f >/dev/null 2>&1 || true; }

# Started again at boot (containers, hybrid): Podman has no daemon, podman-restart.service starts the containers of
# « restart: unless-stopped »; rootless, the account also needs linger (its services without an open session).
# Native: borntoshare.target, enabled by scripts/native/install-services.sh.
if [ "$MODE" != native ]; then
  if [ "$(id -u)" = 0 ]; then
    systemctl enable podman-restart.service >/dev/null 2>&1 || echo "Attention : podman-restart.service non activé, les services ne redémarreront pas avec le serveur" >&2
  else
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    systemctl --user enable podman-restart.service >/dev/null 2>&1 || echo "Attention : podman-restart.service non activé (systemctl --user enable podman-restart.service), les services ne redémarreront pas avec le serveur" >&2
    if [ "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null)" != yes ]; then
      sudo -n loginctl enable-linger "$(id -un)" 2>/dev/null ||
        echo "Attention : sans « sudo loginctl enable-linger $(id -un) », les services ne redémarrent pas avec le serveur" >&2
    fi
  fi
fi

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
$COMPOSE up -d --no-deps valkey
$COMPOSE up -d --force-recreate --no-deps $SERVICES
ROLLBACK
fi
