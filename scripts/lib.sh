# Shared by the scripts of this directory (sourced, run from the root of the repository).

# The value of .env, or the default when the line is absent or empty: env_value NAME [DEFAULT]
env_value() {
  local value
  value="$(grep -E "^$1=" .env | tail -1 | cut -d= -f2- | sed 's/^"//; s/"$//' || true)"
  printf '%s' "${value:-${2:-}}"
}

# The SSH key of the deployment to the other servers (the annex web server): made on this server and installed there by
# scripts/remote/ssh-setup.sh, from a password typed once in the wizard. B2S_WEB_SSH_KEY (an earlier .env) still wins.
b2s_ssh_key() {
  local key
  key="$(env_value B2S_WEB_SSH_KEY "$PWD/secrets/ssh/b2s_deploy_ed25519")"
  printf '%s' "${key/#\~/$HOME}"
}
# The options of every SSH connection of the deployment: the key only, never a password prompt
b2s_ssh_options() { printf '%s\n' -i "$(b2s_ssh_key)" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10; }

# Writes NAME=value in .env (or another file): the line replaced, or added. Values of the scripts only (no « | »)
#   set_env NAME VALUE [FILE]
set_env() {
  local file=${3:-.env}
  if grep -qE "^$1=" "$file"; then
    sed -i "s|^$1=.*|$1=$2|" "$file"
  else
    printf '%s=%s\n' "$1" "$2" >> "$file"
  fi
}

# A random token of letters and digits (passwords, service tokens): random_token [LENGTH, 40 by default]
random_token() { head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "${1:-40}"; }
# A 256-bit key in base64 (b2s_master_key: the AES-GCM key of the stored passwords)
random_key() { head -c 32 /dev/urandom | base64 | tr -d '\n'; }

# The private authority of this installation (analytics-certs/ca.pem and ca.key: made once, backed up with .env by
# make backup), and the certificates it signs for the servers of BornToShare: fives-analytics on the database server,
# Valkey and the agent of a worker on another server
#   b2s_ca                          the authority, made when missing
#   b2s_cert DIR NAME CN SAN…      DIR/NAME.pem and DIR/NAME.key (SAN: DNS:name or IP:address), made again when one
#                                   of the SAN is missing or when it ends within 30 days
B2S_CA_DIR=analytics-certs
b2s_ca() {
  (umask 077; install -d -m 0700 "$B2S_CA_DIR")
  # An authority of an earlier version, without the extensions a strict verifier asks: made again (its certificates
  # follow, b2s_cert checks that they come from the authority of now)
  if [ -s "$B2S_CA_DIR/ca.pem" ] && ! openssl x509 -in "$B2S_CA_DIR/ca.pem" -noout -ext keyUsage 2>/dev/null | grep -q "Certificate Sign"; then
    rm -f "$B2S_CA_DIR/ca.key" "$B2S_CA_DIR/ca.srl"
    echo "  autorité privée refaite : elle n'avait pas les extensions demandées par les vérifications strictes"
  fi
  if [ ! -s "$B2S_CA_DIR/ca.key" ]; then
    # The extensions a strict verifier asks of an authority (Python 3.13+, VERIFY_X509_STRICT)
    (umask 077; openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -subj "/CN=BornToShare CA" \
      -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
      -addext "subjectKeyIdentifier=hash" -keyout "$B2S_CA_DIR/ca.key" -out "$B2S_CA_DIR/ca.pem" 2>/dev/null) || { echo "Autorité privée : création impossible" >&2; return 1; }
    echo "  autorité privée créée : $B2S_CA_DIR/ca.pem (sauvegardée avec .env par make backup)"
  fi
  chmod 0644 "$B2S_CA_DIR/ca.pem"
}
b2s_cert() {
  local dir=$1 name=$2 cn=$3 san
  shift 3
  b2s_ca || return 1
  (umask 077; install -d -m 0700 "$dir")
  local fresh=1
  if [ -s "$dir/$name.pem" ] && openssl x509 -in "$dir/$name.pem" -noout -checkend $((30 * 86400)) >/dev/null 2>&1 \
     && openssl verify -x509_strict -CAfile "$B2S_CA_DIR/ca.pem" "$dir/$name.pem" >/dev/null 2>&1; then
    fresh=0
    local have
    have="$(openssl x509 -in "$dir/$name.pem" -noout -ext subjectAltName 2>/dev/null | tr -d ' ' | sed 's/IPAddress:/IP:/g')"
    for san in "$@"; do grep -qF "$san" <<<"$have" || fresh=1; done
  fi
  [ "$fresh" = 1 ] || return 0
  (umask 077
   openssl req -newkey rsa:3072 -nodes -subj "/CN=$cn" -keyout "$dir/$name.key" -out "$dir/$name.csr" 2>/dev/null &&
   printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\nbasicConstraints=CA:FALSE\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid,issuer\n' \
     "$(IFS=,; echo "$*")" > "$dir/$name.ext" &&
   openssl x509 -req -in "$dir/$name.csr" -CA "$B2S_CA_DIR/ca.pem" -CAkey "$B2S_CA_DIR/ca.key" -CAcreateserial -days 825 \
     -extfile "$dir/$name.ext" -out "$dir/$name.pem" 2>/dev/null) || { echo "Certificat $dir/$name.pem : création impossible" >&2; return 1; }
  rm -f "$dir/$name.csr" "$dir/$name.ext"
  chmod 0644 "$dir/$name.pem"
  echo "  certificat $dir/$name.pem ($*)"
}
# SAN of a name or an address: IP:… for an address, DNS:… for a name
b2s_san() { if [[ "$1" =~ ^[0-9.]+$ || "$1" == *:* ]]; then echo "IP:$1"; else echo "DNS:$1"; fi; }

# Waits for an URL to answer (2xx): wait_http URL [TRIES, 40] [SECONDS between, 3] [curl options…]
wait_http() {
  local url=$1 tries=${2:-40} pause=${3:-3} _
  shift $(( $# < 3 ? $# : 3 ))
  for _ in $(seq 1 "$tries"); do
    curl -sf -o /dev/null "$@" "$url" && return 0
    sleep "$pause"
  done
  return 1
}

has_secret() {
  if [ "$(deploy_mode)" = native ]; then as_root test -f "$NATIVE_SECRETS/$1"; return; fi
  podman secret inspect "$1" >/dev/null 2>&1
}

# ---- the database (always external: BornToShare never downloads nor installs PostgreSQL) -------------------------
# The work of the scripts on it (SQL packs, a count, a temporary password) goes through the database tool of the
# wizard (wizard-ui/backend/app/db_tool.py), in Python, from the environment of the wizard on the host in every mode
# (the wizard is never a container): no psql, no image of PostgreSQL.
#   b2s_dbtool SECRET USER COMMAND [arguments…]     (stdin and stdout are the tool's)
# SECRET: the file of /etc/borntoshare/secrets (native) or the podman secret (containers, hybrid: copied for the time
# of the tool into a temporary file, 0600) of USER's password, read by the tool from a file, never an argument nor the
# environment. The SQL packs are those of this copy.
b2s_dbtool() {
  local secret=$1 user=$2 runner pass status=0
  shift 2
  local args=(--host "$(env_value DB_HOST)" --port "$(env_value DB_PORT 5432)" --user "$user")
  runner=$(wizard_python) || return 1
  if [ "$(deploy_mode)" = native ]; then
    # shellcheck disable=SC2086
    as_root env PYTHONPATH="$PWD/wizard-ui" PYTHONDONTWRITEBYTECODE=1 $runner "${args[@]}" \
      --password-file "$NATIVE_SECRETS/$secret" --sql-dir "$PWD/wizard-ui/backend/app/sql" "$@"
    return
  fi
  pass=$(mktemp)
  chmod 600 "$pass"
  podman secret inspect --showsecret --format '{{.SecretData}}' "$secret" > "$pass" ||
    { echo "Secret podman $secret introuvable (make deploy le crée)" >&2; shred -u "$pass" 2>/dev/null || rm -f "$pass"; return 1; }
  # shellcheck disable=SC2086
  env PYTHONPATH="$PWD/wizard-ui" PYTHONDONTWRITEBYTECODE=1 $runner "${args[@]}" \
    --password-file "$pass" --sql-dir "$PWD/wizard-ui/backend/app/sql" "$@" || status=$?
  shred -u "$pass" 2>/dev/null || rm -f "$pass"
  return $status
}

# The Python of the database tool on the host (every mode): the environment of the wizard (.wizard-venv, made here
# when missing: from the wheels of the offline kit when there is one, never PyPI then), or its single executable when
# asked (B2S_WIZARD=binary in .env) or when this server has no Python for it. Not by default: one built earlier may
# hold an older tool (as scripts/wizard-native.sh)
wizard_python() {
  if [ -x dist/b2s-wizard ] && { [ "$(env_value B2S_WIZARD)" = binary ] || ! python_for_venv >/dev/null 2>&1; }; then
    echo "$PWD/dist/b2s-wizard db"; return
  fi
  ensure_wizard_venv >&2 || return 1
  echo "$PWD/.wizard-venv/bin/python -m backend.app.db_tool"
}
ensure_wizard_venv() {
  local py
  py=$(python_for_venv) || return 1
  # Kept while it runs on the Python of the kit (a kit for another version: made again)
  if [ -x .wizard-venv/bin/python ] && .wizard-venv/bin/python -c 'import psycopg2, bcrypt, fastapi' 2>/dev/null; then
    [ "$(.wizard-venv/bin/python -c 'import sys; print(sys.version_info[:2])')" = "$("$py" -c 'import sys; print(sys.version_info[:2])')" ] && return 0
    rm -rf .wizard-venv
  fi
  "$py" -m venv .wizard-venv
  pip_install .wizard-venv -r wizard-ui/requirements.txt
}

# Python 3.14 or later for the environments of the services; with the offline kit, the version its wheels were built
# for (offline/PYTHON, e.g. 3.14): a wheel built for another version does not install
python_for_venv() {
  local candidate wanted=""
  [ -f offline/PYTHON ] && wanted=$(tr -d '[:space:]' < offline/PYTHON)
  if [ -n "$wanted" ]; then
    for candidate in "${B2S_PYTHON:-}" "python$wanted"; do
      [ -n "$candidate" ] && command -v "$candidate" >/dev/null 2>&1 &&
        [ "$("$candidate" -c 'import sys; print("%d.%d" % sys.version_info[:2])')" = "$wanted" ] && { echo "$candidate"; return; }
    done
    echo "Python $wanted introuvable : les paquets Python du kit hors ligne sont faits pour lui (dnf install python$wanted, depuis le dépôt de la distribution)." >&2
    return 1
  fi
  for candidate in "${B2S_PYTHON:-}" python3.14; do
    [ -n "$candidate" ] && command -v "$candidate" >/dev/null 2>&1 &&
      "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 14) else 1)' && { echo "$candidate"; return; }
  done
  echo "Python 3.14 introuvable (dnf install python3.14 python3.14-devel) ; B2S_PYTHON=<chemin> pour un autre." >&2
  return 1
}

# pip install into a venv: from the wheels of the offline kit only when there is one (nothing downloaded), else PyPI
#   pip_install VENV_DIR pip-arguments…
pip_install() {
  local dir=$1
  shift
  if offline_kit; then
    "$dir/bin/pip" install -q --disable-pip-version-check --no-index --find-links "$PWD/offline/wheels" "$@"
  else
    "$dir/bin/pip" install -q --disable-pip-version-check "$@"
  fi
}

# ---- the offline kit (offline/, made by packaging/offline/build-kit.sh, installed by the RPM) ----------------------
#   offline/wheels/   the Python packages of every service and of the wizard, for offline/PYTHON
#   offline/web/      the web interface already built (SvelteKit adapter-node: build/ + package.json)
#   offline/node/     the Node.js runtime of the interface (bin/node)
#   offline/VERSION   the version of BornToShare of the kit
# With it, nothing is downloaded: no PyPI, no npm, no image registry.
offline_kit() { [ -d offline/wheels ]; }
# The images were loaded from the kit (b2s-ctl load-images): never built here, never pulled
prebuilt_images() { [ "$(env_value B2S_PREBUILT_IMAGES 0)" = 1 ]; }

# A PostgreSQL client of this host (pg_dump, psql), for the backups and restores of the databases only. It is never
# installed nor downloaded by BornToShare: when it is absent or older than the server (pg_dump refuses a newer
# server), the databases are saved by the backups of the PostgreSQL server itself.
#   pg_host_tool TOOL     prints its path when it is there and recent enough for the server, else fails with the reason
pg_host_tool() {
  local tool=$1 path server client
  path=$(command -v "$tool" 2>/dev/null || true)
  # The PGDG layout too (/usr/pgsql-<version>/bin, not in PATH): the most recent one
  [ -n "$path" ] || path=$(ls -1 /usr/pgsql-*/bin/"$tool" 2>/dev/null | sort -V | tail -1)
  [ -n "$path" ] || { echo "$tool absent de ce serveur" >&2; return 1; }
  server=$(b2s_dbtool b2s_db_migrate "$(env_value DB_MIGRATE_USER b2s_migrate)" server-version "$(env_value DB_NAME borntoshare)" 2>/dev/null | tail -1)
  client=$("$path" --version | grep -oE '[0-9]+' | head -1)
  [ -n "$server" ] || { echo "version du serveur PostgreSQL illisible" >&2; return 1; }
  if [ "$client" -lt $((server / 10000)) ]; then
    echo "$tool $client est plus ancien que le serveur PostgreSQL $((server / 10000))" >&2
    return 1
  fi
  echo "$path"
}
# A tool of the host with the account USER, its password (secret SECRET) in a temporary password file (0600), never
# an argument nor the environment; removed when the tool ends
#   b2s_pg SECRET USER TOOL_PATH [arguments…] [DATABASE]
b2s_pg() {
  local secret=$1 user=$2 tool=$3 pass status=0
  shift 3
  pass=$(mktemp)
  chmod 600 "$pass"
  if [ "$(deploy_mode)" = native ]; then
    as_root cat "$NATIVE_SECRETS/$secret" | tr -d '\n' | sed 's/[\\:]/\\&/g; s/^/*:*:*:*:/' > "$pass"
  else
    podman secret inspect --showsecret --format '{{.SecretData}}' "$secret" | tr -d '\n' | sed 's/[\\:]/\\&/g; s/^/*:*:*:*:/' > "$pass"
  fi
  echo >> "$pass"
  PGPASSFILE="$pass" PGTZ=UTC "$tool" -w -h "$(env_value DB_HOST)" -p "$(env_value DB_PORT 5432)" -U "$user" "$@" || status=$?
  shred -u "$pass" 2>/dev/null || rm -f "$pass"
  return $status
}

# How this installation runs (the wizard writes it): containers | hybrid | native
deploy_mode() { env_value B2S_DEPLOY_MODE containers; }
# A worker on another server (B2S_WORKER_LOCATION=remote): the port of Valkey it reaches, TLS (6380) or not (6379)
worker_remote() { [ "$(env_value B2S_WORKER_LOCATION local)" = remote ]; }
# The 5S module on another server (B2S_FIVES_LOCATION=remote): installed there by SSH, not here
fives_remote() { [ "$(env_value B2S_FIVES_LOCATION local)" = remote ]; }
# The storage of the 5S module on servers of their own, without container (scripts/fives/, role analytics or lake):
# the inventory in DuckDB (B2S_ANALYTICS_HOST) and the Parquet lake in a local folder (B2S_LAKE_LOCATION=remote)
analytics_remote() { [ -n "$(env_value B2S_ANALYTICS_HOST)" ]; }
lake_remote() { [ "$(env_value B2S_LAKE_LOCATION off)" = remote ]; }
valkey_port() { if [ "$(env_value B2S_VALKEY_TLS 0)" = 1 ]; then env_value B2S_VALKEY_PORT 6380; else echo 6379; fi; }
# Where the web interface runs, hybrid and native: local | annex
web_location() { env_value B2S_WEB_LOCATION local; }
# The public address of the interface published by httpd (hybrid, native), from .env: HTTP without certificate (the
# default, port 80), HTTPS with B2S_WEB_CERT and B2S_WEB_KEY (port 443). Going to HTTPS later: both in .env, then
# make deploy (scripts/deploy.sh writes FRONTEND_PUBLIC_ORIGIN from here). Fails with the reason on a half setting.
web_origin() {
  local name cert key port scheme standard
  name=$(env_value B2S_WEB_SERVER_NAME); cert=$(env_value B2S_WEB_CERT); key=$(env_value B2S_WEB_KEY)
  [ -n "$name" ] || { echo "B2S_WEB_SERVER_NAME absent de .env" >&2; return 1; }
  if [ -n "$cert" ] && [ -n "$key" ]; then scheme=https; standard=443
  elif [ -z "$cert" ] && [ -z "$key" ]; then scheme=http; standard=80
  else echo "B2S_WEB_CERT et B2S_WEB_KEY : les deux pour HTTPS, ou aucun pour HTTP" >&2; return 1; fi
  port=$(env_value B2S_WEB_HTTPS_PORT "$standard")
  [[ "$port" =~ ^[0-9]+$ ]] || { echo "B2S_WEB_HTTPS_PORT invalide : $port" >&2; return 1; }
  # A certificate added to an installation in HTTP: the port of HTTP becomes the one of HTTPS
  if [ "$scheme" = https ] && [ "$port" = 80 ]; then
    echo "B2S_WEB_HTTPS_PORT=80 avec un certificat : 443 pour HTTPS (ou un autre port)" >&2; return 1
  fi
  echo "$scheme://$name$([ "$port" = "$standard" ] || echo ":$port")"
}

# A command as root: directly, or with sudo when it needs no password. Otherwise says the command to run and stops
# (exit 3): the deployment goes on with make deploy once it is done.
as_root() {
  if [ "$(id -u)" = 0 ]; then "$@"; return; fi
  if sudo -n true 2>/dev/null; then sudo -n "$@"; return; fi
  echo "Cette phase demande root : lancer « sudo $* » sur ce serveur, puis make deploy." >&2
  exit 3
}

# The journal of the installation on this server: /var/log/borntoshare/<NAME>.log, its directory made by root (sudo
# without password) and given to the account that installs; else logs/<NAME>.log in the installation directory.
#   b2s_log_open NAME     sets B2S_LOG (0640)           b2s_log TEXT…    one dated line
# Nothing secret goes in it: the scripts never print a password, the links of the wizard are masked (b2s_log_masked)
b2s_log_open() {
  local file="/var/log/borntoshare/$1.log" dir owner
  dir=$(dirname "$file"); owner="$(id -un):$(id -gn)"
  if [ ! -w "$dir" ]; then
    if [ "$(id -u)" = 0 ]; then install -d -m 0750 "$dir"
    elif sudo -n true 2>/dev/null; then sudo -n install -d -m 0750 -o "${owner%:*}" -g "${owner#*:}" "$dir"; fi
  fi
  if [ -w "$dir" ] || { [ -e "$file" ] && [ -w "$file" ]; }; then B2S_LOG=$file
  else B2S_LOG="$PWD/logs/$1.log"; install -d -m 0750 "$(dirname "$B2S_LOG")"; fi
  touch "$B2S_LOG" && chmod 0640 "$B2S_LOG"
}
b2s_log() { [ -z "${B2S_LOG:-}" ] || printf '%s %s\n' "$(date -Is)" "$*" >> "$B2S_LOG"; }
# A text into the journal with the token of a link of the wizard masked (its access log names it once)
b2s_log_masked() { [ -z "${B2S_LOG:-}" ] || sed -E 's/(token=)[A-Za-z0-9]+/\1***/g' >> "$B2S_LOG"; }

# Installation without container: the secrets are files of /etc/borntoshare/secrets (0400, user b2s)
NATIVE_SECRETS=/etc/borntoshare/secrets

# The token of each service (H4: core-service names its callers by them), in .env like INTERNAL_TOKEN: made when
# missing, never replaced. Before them, core-service accepts the shared token (an installation from before).
ensure_service_tokens() {
  local name made=""
  for name in B2S_TOKEN_FRONTEND B2S_TOKEN_AUTH B2S_TOKEN_CAPSULE B2S_TOKEN_FIVES; do
    [ -n "$(env_value "$name")" ] && continue
    printf '%s=%s\n' "$name" "$(random_token 48)" >> .env
    made="$made $name"
  done
  [ -n "$made" ] && echo "jetons des services créés dans .env :$made"
  return 0
}
