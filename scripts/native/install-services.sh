#!/bin/bash
# Installation without container (B2S_DEPLOY_MODE=native): the services of BornToShare as systemd units, on this host.
# Run as root by scripts/deploy.sh, from the root of the repository:
#   scripts/native/install-services.sh secrets     secrets of the wizard → /etc/borntoshare/secrets (0400, user b2s)
#   scripts/native/install-services.sh services    code, Python environments, env files, units, then (re)start
#   B2S_STAGE=/some/dir …                           writes every file under that directory, starts nothing (review, tests)
#
# Layout: /opt/borntoshare/app/<service> (code + venv; <service>.previous = the rollback point),
# /etc/borntoshare/env/<service>.env (0640 root:b2s), /etc/borntoshare/secrets (0400 b2s), /var/lib/borntoshare/valkey.
# Every service listens on 127.0.0.1, except auth, core and 5S when the web interface is on an annex server
# (then on 0.0.0.0; the firewall opens them to that server only: scripts/web/firewall.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

STAGE="${B2S_STAGE:-}"
APP="$STAGE/opt/borntoshare/app"
ETC="$STAGE/etc/borntoshare"
UNITS="$STAGE/etc/systemd/system"
VAR="$STAGE/var/lib/borntoshare"
CERTS="$STAGE/etc/b2s/certs"
SECRETS="$ETC/secrets"
USER_NAME=b2s

AUTH_PORT=$(env_value B2S_AUTH_PORT 8101)
ANALYTICS_PORT=$(env_value B2S_ANALYTICS_PORT 8460)
CORE_PORT=$(env_value B2S_CORE_PORT 8102)
FIVES_PORT=$(env_value B2S_FIVES_PORT 8105)
AGENT_PORT=$(env_value B2S_AGENT_PORT 8180)
# A worker on another server (B2S_WORKER_LOCATION=remote): not installed here; Valkey and the core open to it
REMOTE_WORKER=""
if [ "$(env_value B2S_WORKER_LOCATION local)" = remote ]; then REMOTE_WORKER=1; fi
VALKEY_TLS=$(env_value B2S_VALKEY_TLS 0)
VALKEY_PORT=$(valkey_port)
API_BIND=127.0.0.1
if [ "$(web_location)" = annex ] || [ -n "$REMOTE_WORKER" ] || fives_remote || lake_remote; then API_BIND=0.0.0.0; fi

run() { if [ -n "$STAGE" ]; then echo "  (stage) $*"; else "$@"; fi; }
owner() { [ -n "$STAGE" ] || chown "$@"; }

python_bin() { python_for_venv || exit 1; }
OFFLINE=""
offline_kit && OFFLINE=1

do_secrets() {
  # Shared with the interface under httpd (b2s-web, web.env): crossed by both accounts, listed by none; each file
  # keeps its own owner
  install -d -m 0751 "$ETC"
  install -d -m 0700 "$SECRETS"
  if [ -z "$STAGE" ] && ! id "$USER_NAME" >/dev/null 2>&1; then
    useradd --system --home-dir /var/lib/borntoshare --shell /sbin/nologin "$USER_NAME"
    echo "compte système $USER_NAME créé"
  fi
  # 1. Files of the wizard (passwords of the SQL accounts)
  local file name
  for file in secrets/b2s_*; do
    [ -f "$file" ] || continue
    name=$(basename "$file")
    install -m 0400 "$file" "$SECRETS/$name"
    shred -u "$file" 2>/dev/null || rm -f "$file"
    echo "secret $name : importé de secrets/"
  done
  # 2. Generated when missing (key of the stored passwords, Valkey)
  umask 077
  if [ ! -f "$SECRETS/b2s_master_key" ]; then
    random_key > "$SECRETS/b2s_master_key"
    echo "secret b2s_master_key : généré (à sauvegarder à part : /etc/borntoshare/secrets/b2s_master_key)"
  fi
  if [ ! -f "$SECRETS/b2s_valkey" ]; then
    random_token 40 > "$SECRETS/b2s_valkey"
    echo "secret b2s_valkey : généré"
  fi
  # The Valkey account of a worker on another server: the job queue only
  if [ "$(env_value B2S_WORKER_LOCATION local)" = remote ] && [ ! -f "$SECRETS/b2s_valkey_worker" ]; then
    random_token 40 > "$SECRETS/b2s_valkey_worker"
    echo "secret b2s_valkey_worker : généré"
  fi
  # The token between the 5S module and fives-analytics (its inventory in DuckDB): with the module only
  if [ -f "$SECRETS/b2s_db_fives" ] && [ ! -f "$SECRETS/b2s_analytics_token" ]; then
    random_token 48 > "$SECRETS/b2s_analytics_token"
    echo "secret b2s_analytics_token : généré"
  fi
  for name in b2s_db_core b2s_db_migrate; do
    [ -f "$SECRETS/$name" ] || { echo "secret $name absent : lancer d'abord le wizard (make wizard)" >&2; exit 1; }
  done
  # The database tool (make deploy, make reset-admin) reads the passwords as root, from these files; no password file
  # of a PostgreSQL client any more (make backup writes a temporary one when the host has pg_dump)
  rm -f "$SECRETS"/b2s_*.cnf "$SECRETS"/b2s_*.pgpass
  # The services read their secret files as b2s
  for file in "$SECRETS"/b2s_*; do
    chmod 0400 "$file"
    owner "$USER_NAME:$USER_NAME" "$file"
  done
  owner root:root "$ETC"
  chmod 0751 "$SECRETS"
}

# The code of a service in <dir> (fives-scanner reuses files of capsule-runner, as its Containerfile does)
stage_code() {
  local svc=$1 next=$2
  rm -rf "$next"
  install -d "$next"
  case "$svc" in
    fives-scanner)
      install -d "$next/app/core" "$next/app/shared" "$next/app/services" "$next/app/actions"
      cp fives-scanner/requirements.txt capsule-runner/requirements-kerberos.txt "$next/"
      cp capsule-runner/app/core/__init__.py capsule-runner/app/core/settings.py "$next/app/core/"
      cp capsule-runner/app/shared/__init__.py capsule-runner/app/shared/winrm.py capsule-runner/app/shared/winrm_exec.py \
         capsule-runner/app/shared/server_scan.py capsule-runner/app/shared/name_resolution.py capsule-runner/app/shared/samba_auth.py "$next/app/shared/"
      cp capsule-runner/app/services/core_client.py capsule-runner/app/services/secret_client.py "$next/app/services/"
      cp capsule-runner/app/actions/__init__.py capsule-runner/app/actions/smb.py "$next/app/actions/"
      cp -r fives-scanner/scanner "$next/scanner" ;;
    capsule-runner)
      cp -r capsule-runner/app capsule-runner/requirements.txt capsule-runner/requirements-kerberos.txt "$next/" ;;
    *)
      cp -r "$svc/app" "$svc/requirements.txt" "$next/" ;;
  esac
  # b2s_common beside app/, as in the images (shared by auth, core and the worker)
  case "$svc" in auth-service|core-service|capsule-runner|fives-scanner) cp -r shared/b2s_common "$next/b2s_common" ;; esac
  find "$next" -name '__pycache__' -prune -exec rm -rf {} +
  find "$next" -type d -name tests -prune -exec rm -rf {} +
}

# The Python environment of a service: from the wheels of the offline kit when there is one (nothing downloaded: the
# Kerberos packages come built, no compiler needed), else from PyPI
venv() {
  local dir=$1 py
  if [ -n "$STAGE" ]; then echo "  (stage) venv + pip install -r requirements*.txt${OFFLINE:+ (kit hors ligne)}"; return; fi
  py=$(python_bin)
  "$py" -m venv "$dir/venv"
  pip_install "$dir/venv" -r "$dir/requirements.txt"
  if [ -f "$dir/requirements-kerberos.txt" ]; then pip_install "$dir/venv" -r "$dir/requirements-kerberos.txt"; fi
}

env_file() {  # name; lines NAME=value on stdin
  install -d -m 0750 "$ETC/env"
  (umask 027; cat > "$ETC/env/$1.env")
  chmod 0640 "$ETC/env/$1.env"
  owner "root:$USER_NAME" "$ETC/env/$1.env"
}

unit() {  # unit description command service-dir [env-name] [writable-path]
  local env_name="${5:-$4}" writable="${6:-}"
  install -d "$UNITS"
  cat > "$UNITS/$1.service" <<UNIT
[Unit]
Description=BornToShare : $2
After=network-online.target b2s-valkey.service
Wants=network-online.target
PartOf=borntoshare.target

[Service]
User=$USER_NAME
Group=$USER_NAME
WorkingDirectory=/opt/borntoshare/app/$4
EnvironmentFile=/etc/borntoshare/env/$env_name.env
ExecStart=$3
${writable:+ReadWritePaths=$writable}
Restart=on-failure
RestartSec=5
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
CapabilityBoundingSet=

[Install]
WantedBy=borntoshare.target
UNIT
}

do_services() {
  local fives="" svc services common units
  # The 5S module here, or on another server (B2S_FIVES_LOCATION=remote: installed there by scripts/fives/push-fives.sh)
  if [ -f "$SECRETS/b2s_db_fives" ] && ! fives_remote; then fives=1; fi
  # The worker here only when it is not on its own server (REMOTE_WORKER=1: installed there by scripts/worker/push-worker.sh)
  services="auth-service core-service"
  [ -n "$REMOTE_WORKER" ] || services="$services capsule-runner"
  services="$services${fives:+ fives-service fives-scanner}"
  install -d -m 0755 "$APP" "$CERTS"
  install -d -m 0750 "$VAR/valkey"
  owner "$USER_NAME:$USER_NAME" "$VAR" "$VAR/valkey"

  # Code and environments: built beside the running ones, then swapped (the running one becomes .previous)
  # The units run « venv/bin/python -m … », never the scripts of venv/bin: their first line names the .next directory
  # the environment was built in, and no longer exists once it is swapped
  for svc in $services; do
    echo "  $svc : code et environnement Python"
    stage_code "$svc" "$APP/$svc.next"
    venv "$APP/$svc.next"
  done
  # Certificates (agent, private authorities), read in /etc/b2s/certs as in the containers
  for file in capsule-runner/certs/*.pem capsule-runner/certs/*.crt capsule-runner/certs/*.key; do
    [ -f "$file" ] && install -m 0644 "$file" "$CERTS/"
  done
  if [ -f "$CERTS/agent.key" ]; then chmod 0440 "$CERTS/agent.key"; owner "root:$USER_NAME" "$CERTS/agent.key"; fi

  # Environment of each service: what podman-compose.yml gives its container, with the local addresses
  common="TZ=Europe/Paris
LOG_LEVEL=INFO
LOG_FORMAT=$(env_value LOG_FORMAT text)
INTERNAL_TOKEN=$(env_value INTERNAL_TOKEN)
PYTHONUNBUFFERED=1"
  env_file auth-service <<ENV
$common
PRINCIPAL_SIGNING_KEY=$(env_value PRINCIPAL_SIGNING_KEY)
B2S_SERVICE_TOKEN=$(env_value B2S_TOKEN_AUTH)
SESSION_STORE_BACKEND=valkey
VALKEY_HOST=127.0.0.1
VALKEY_DB=1
VALKEY_PASSWORD_FILE=/etc/borntoshare/secrets/b2s_valkey
CORE_URL=http://127.0.0.1:$CORE_PORT
ENV
  env_file core-service <<ENV
$common
B2S_SECRET_MASTER_KEY_FILE=/etc/borntoshare/secrets/b2s_master_key
B2S_TOKEN_FRONTEND=$(env_value B2S_TOKEN_FRONTEND)
B2S_TOKEN_AUTH=$(env_value B2S_TOKEN_AUTH)
B2S_TOKEN_CAPSULE=$(env_value B2S_TOKEN_CAPSULE)
B2S_TOKEN_FIVES=$(env_value B2S_TOKEN_FIVES)
PRINCIPAL_SIGNING_KEY=$(env_value PRINCIPAL_SIGNING_KEY)
DB_HOST=$(env_value DB_HOST)
DB_PORT=$(env_value DB_PORT 5432)
DB_NAME=$(env_value DB_NAME borntoshare)
DB_USER=$(env_value DB_USER b2s_core)
DB_PASSWORD_FILE=/etc/borntoshare/secrets/b2s_db_core
LOGGING_DB_NAME=$(env_value LOGGING_DB_NAME borntoshare_logging)
DB_MIGRATE_USER=$(env_value DB_MIGRATE_USER b2s_migrate)
${REMOTE_WORKER:+B2S_LOCAL_WORKER_HOST=$(env_value B2S_WORKER_HOST)}
CAPSULE_BROKER_URL=redis://127.0.0.1:6379/2
VALKEY_PASSWORD_FILE=/etc/borntoshare/secrets/b2s_valkey
B2S_AUTH_URL=http://127.0.0.1:$AUTH_PORT
B2S_FIVES_URL=$(if fives_remote; then echo "http://$(env_value B2S_FIVES_HOST):$FIVES_PORT"; else echo "http://127.0.0.1:$FIVES_PORT"; fi)
FRONTEND_PUBLIC_ORIGIN=$(env_value FRONTEND_PUBLIC_ORIGIN)
B2S_DEPLOY_MODE=native
B2S_WEB_LOCATION=$(env_value B2S_WEB_LOCATION local)
B2S_WEB_SERVER_NAME=$(env_value B2S_WEB_SERVER_NAME)
B2S_WEB_HOST=$(env_value B2S_WEB_HOST)
B2S_DEPLOYED_AT=$(env_value B2S_DEPLOYED_AT)
ENV
  env_file capsule-runner <<ENV
$common
CAPSULE_BROKER_URL=redis://127.0.0.1:6379/2
VALKEY_PASSWORD_FILE=/etc/borntoshare/secrets/b2s_valkey
RUNNER_MAX_SCOPE=$(env_value RUNNER_MAX_SCOPE write)
B2S_SERVICE_TOKEN=$(env_value B2S_TOKEN_CAPSULE)
CORE_URL=http://127.0.0.1:$CORE_PORT
ENV
  if [ -n "$fives" ]; then
    local fives_env
    fives_env="FIVES_DB_HOST=$(env_value DB_HOST)
FIVES_DB_PORT=$(env_value DB_PORT 5432)
FIVES_DB_USER=$(env_value FIVES_DB_USER b2s_fives)
FIVES_DB_PASSWORD_FILE=/etc/borntoshare/secrets/b2s_db_fives
FIVES_DB_NAME=$(env_value FIVES_DB_NAME b2s_fives)
FIVES_INVENTORY_DB_NAME=$(env_value FIVES_INVENTORY_DB_NAME b2s_fives_inventory)
ANALYTICS_URL=$(if analytics_remote; then echo "https://$(env_value B2S_ANALYTICS_HOST):$ANALYTICS_PORT"; else echo "http://127.0.0.1:$ANALYTICS_PORT"; fi)
ANALYTICS_TOKEN_FILE=/etc/borntoshare/secrets/b2s_analytics_token
ANALYTICS_CA=$(if analytics_remote; then echo /etc/borntoshare/secrets/b2s_analytics_ca; fi)"
    env_file fives-service <<ENV
$common
B2S_CORE_URL=http://127.0.0.1:$CORE_PORT
B2S_SERVICE_TOKEN=$(env_value B2S_TOKEN_FIVES)
$fives_env
ENV
    env_file fives-scanner <<ENV
$common
CORE_URL=http://127.0.0.1:$CORE_PORT
SCANNER_ID=$(env_value FIVES_SCANNER_ID scanner-1)
B2S_SERVICE_TOKEN=$(env_value B2S_TOKEN_FIVES)
$fives_env
ENV
    # The inventory in DuckDB on this host when it has no server of its own (B2S_ANALYTICS_HOST)
    if [ -z "$(env_value B2S_ANALYTICS_HOST)" ]; then
      install -d -m 0750 "$VAR/analytics"
      owner "$USER_NAME:$USER_NAME" "$VAR/analytics"
      env_file fives-analytics <<ENV
TZ=Europe/Paris
PYTHONUNBUFFERED=1
ANALYTICS_DB_PATH=/var/lib/borntoshare/analytics/fives.duckdb
ANALYTICS_TOKEN_FILE=/etc/borntoshare/secrets/b2s_analytics_token
ANALYTICS_BIND=127.0.0.1
ANALYTICS_PORT=$ANALYTICS_PORT
ENV
    fi
  fi

  # Valkey of the system, its own instance (its password in a file only b2s reads)
  if [ -z "$REMOTE_WORKER" ]; then
    (umask 077; printf 'bind 127.0.0.1\nport 6379\nprotected-mode yes\nrequirepass %s\ndir /var/lib/borntoshare/valkey\nappendonly yes\nappendfsync everysec\n' \
      "$(cat "$SECRETS/b2s_valkey")" > "$ETC/valkey.conf")
  else
    # A worker on another server: Valkey on the network (scripts/firewall.sh opens B2S_VALKEY_PORT to the worker only),
    # the worker with its own account (the job queue only; KEYS for dramatiq's cleanup of stopped workers: the names of
    # the sessions hold only a digest of their id), in TLS with B2S_VALKEY_TLS=1 (scripts/worker/certs.sh)
    (umask 077
     printf 'user default on >%s ~* &* +@all\nuser b2s_worker on >%s ~dramatiq ~dramatiq:* &* +@all -@admin -@dangerous +keys\n' \
       "$(cat "$SECRETS/b2s_valkey")" "$(cat "$SECRETS/b2s_valkey_worker")" > "$ETC/valkey.users.acl"
     # The services of this server stay on 6379 (127.0.0.1); the worker uses 6379 too, or the TLS port B2S_VALKEY_PORT
     printf 'bind 0.0.0.0\nport 6379\nprotected-mode yes\naclfile /etc/borntoshare/valkey.users.acl\ndir /var/lib/borntoshare/valkey\nappendonly yes\nappendfsync everysec\n' > "$ETC/valkey.conf")
    if [ "$VALKEY_TLS" = 1 ]; then
      install -d -m 0750 "$ETC/valkey-tls"
      install -m 0444 worker-certs/valkey.pem "$ETC/valkey-tls/valkey.pem"
      install -m 0400 worker-certs/valkey.key "$ETC/valkey-tls/valkey.key"
      install -m 0444 worker-certs/trust.pem "$ETC/valkey-tls/ca.pem"
      owner -R "root:$USER_NAME" "$ETC/valkey-tls"
      owner "$USER_NAME" "$ETC/valkey-tls/valkey.key"
      printf 'tls-port %s\ntls-cert-file %s\ntls-key-file %s\ntls-ca-cert-file %s\ntls-auth-clients no\n' "$VALKEY_PORT" \
        /etc/borntoshare/valkey-tls/valkey.pem /etc/borntoshare/valkey-tls/valkey.key /etc/borntoshare/valkey-tls/ca.pem >> "$ETC/valkey.conf"
    fi
    chmod 0400 "$ETC/valkey.users.acl"
    owner "$USER_NAME:$USER_NAME" "$ETC/valkey.users.acl"
  fi
  chmod 0400 "$ETC/valkey.conf"
  owner "$USER_NAME:$USER_NAME" "$ETC/valkey.conf"

  # Units: one per process, grouped by borntoshare.target (systemctl restart borntoshare.target)
  install -d "$UNITS"
  cat > "$UNITS/borntoshare.target" <<UNIT
[Unit]
Description=BornToShare : tous les services

[Install]
WantedBy=multi-user.target
UNIT
  cat > "$UNITS/b2s-valkey.service" <<UNIT
[Unit]
Description=BornToShare : Valkey (file des travaux, sessions)
PartOf=borntoshare.target

[Service]
User=$USER_NAME
Group=$USER_NAME
ExecStart=$(command -v valkey-server || echo /usr/bin/valkey-server) /etc/borntoshare/valkey.conf
Restart=on-failure
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ReadWritePaths=/var/lib/borntoshare/valkey

[Install]
WantedBy=borntoshare.target
UNIT
  local bin=/opt/borntoshare/app
  unit b2s-auth "authentification" "$bin/auth-service/venv/bin/python -m uvicorn app.main:app --host $API_BIND --port $AUTH_PORT" auth-service
  unit b2s-core "API" "$bin/core-service/venv/bin/python -m uvicorn app.main:app --host $API_BIND --port $CORE_PORT" core-service
  # The worker: its agent (declared in Infrastructure › Workers as 127.0.0.1:$AGENT_PORT) and its two job queues; on
  # another server, installed there (scripts/worker/push-worker.sh): its units of before are stopped here
  units="b2s-valkey b2s-auth b2s-core"
  if [ -n "$REMOTE_WORKER" ]; then
    for u in b2s-agent b2s-jobs b2s-scans; do
      run systemctl disable --now "$u" 2>/dev/null || true
      rm -f "$UNITS/$u.service"
      run systemctl reset-failed "$u" 2>/dev/null || true
    done
  elif [ -f "$CERTS/agent.crt" ] && [ -f "$CERTS/agent.key" ]; then
    unit b2s-agent "agent du worker (HTTPS)" "$bin/capsule-runner/venv/bin/python -m uvicorn app.main:app --host 127.0.0.1 --port $AGENT_PORT --no-access-log --ssl-certfile /etc/b2s/certs/agent.crt --ssl-keyfile /etc/b2s/certs/agent.key" capsule-runner
  else
    unit b2s-agent "agent du worker" "$bin/capsule-runner/venv/bin/python -m uvicorn app.main:app --host 127.0.0.1 --port $AGENT_PORT --no-access-log" capsule-runner
  fi
  if [ -z "$REMOTE_WORKER" ]; then
    unit b2s-jobs "travaux du worker" "$bin/capsule-runner/venv/bin/python -m dramatiq app.jobs.tasks --queues capsule_identity capsule_provisioning capsule_acl capsule_probes" capsule-runner
    unit b2s-scans "parcours des dossiers" "$bin/capsule-runner/venv/bin/python -m dramatiq app.jobs.tasks --queues capsule_scans --processes 1 --threads 2" capsule-runner
    units="$units b2s-agent b2s-jobs b2s-scans"
  fi
  if [ -n "$fives" ]; then
    if [ -z "$(env_value B2S_ANALYTICS_HOST)" ]; then
      unit b2s-analytics "inventaire 5S (DuckDB)" "$bin/fives-service/venv/bin/python -m app.analytics serve" fives-service fives-analytics /var/lib/borntoshare/analytics
      units="$units b2s-analytics"
    fi
    unit b2s-fives "module 5S" "$bin/fives-service/venv/bin/python -m uvicorn app.main:app --host $API_BIND --port $FIVES_PORT" fives-service
    unit b2s-scanner "scanner du module 5S" "$bin/fives-scanner/venv/bin/python -m scanner" fives-scanner
    units="$units b2s-fives b2s-scanner"
  fi

  # Swap: the running code becomes the rollback point, then restart
  for svc in $services; do
    if [ -d "$APP/$svc" ]; then rm -rf "$APP/$svc.previous"; mv "$APP/$svc" "$APP/$svc.previous"; fi
    mv "$APP/$svc.next" "$APP/$svc"
  done
  # SELinux: valkey-server runs confined (redis_t, the type of the policy of the system). Their data directory gets the type they may write,
  # and the TLS port of a worker on another server the type of a Valkey port (6379 has it already)
  if [ -z "$STAGE" ] && command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled; then
    semanage fcontext -a -t redis_var_lib_t '/var/lib/borntoshare/valkey(/.*)?' 2>/dev/null ||
      semanage fcontext -m -t redis_var_lib_t '/var/lib/borntoshare/valkey(/.*)?' 2>/dev/null || true
    restorecon -R /var/lib/borntoshare/valkey
    if [ -n "$REMOTE_WORKER" ] && [ "$VALKEY_TLS" = 1 ]; then
      semanage port -a -t redis_port_t -p tcp "$VALKEY_PORT" 2>/dev/null ||
        semanage port -m -t redis_port_t -p tcp "$VALKEY_PORT" 2>/dev/null || true
    fi
    echo "  SELinux : données de Valkey (redis_var_lib_t)${REMOTE_WORKER:+, port $VALKEY_PORT (redis_port_t)}"
  fi
  run systemctl daemon-reload
  # shellcheck disable=SC2086
  run systemctl enable borntoshare.target $units
  # shellcheck disable=SC2086
  run systemctl restart $units
  # The target itself too: « systemctl restart borntoshare.target » (rollback, documentation) acts on its units
  run systemctl start borntoshare.target
  echo "  unités : $units"
}

case "${1:-}" in
  secrets) do_secrets ;;
  services) do_services ;;
  *) echo "usage: $0 secrets|services" >&2; exit 2 ;;
esac
