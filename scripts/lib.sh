# Shared by the scripts of this directory (sourced, run from the root of the repository).

# The value of .env, or the default when the line is absent or empty: env_value NAME [DEFAULT]
env_value() {
  local value
  value="$(grep -E "^$1=" .env | tail -1 | cut -d= -f2- | sed 's/^"//; s/"$//' || true)"
  printf '%s' "${value:-${2:-}}"
}

has_secret() {
  if [ "$(deploy_mode)" = native ]; then as_root test -f "$NATIVE_SECRETS/$1"; return; fi
  podman secret inspect "$1" >/dev/null 2>&1
}

# A PostgreSQL client tool (psql, pg_dump) with the account USER, whose password is the podman secret SECRET:
# mounted in the client container, read there; it is never in an argument nor in the environment of the host.
#   b2s_db SECRET USER TOOL [arguments…] [DATABASE]     (stdin and stdout are the tool's)
b2s_db() {
  local secret=$1 user=$2 tool=$3
  shift 3
  # Without container: the client of the host, its password in a root-only password file (never an argument)
  if [ "$(deploy_mode)" = native ]; then
    as_root env PGPASSFILE="$NATIVE_SECRETS/$secret.pgpass" PGTZ=UTC \
      "$tool" -w -h "$(env_value DB_HOST)" -p "$(env_value DB_PORT 5432)" -U "$user" "$@"
    return
  fi

  # B2S_DB_NETWORK: network of the client container, when the server is a container (tests); the host's otherwise
  podman run --rm -i ${B2S_DB_NETWORK:+--network "$B2S_DB_NETWORK"} --secret "$secret" -e PGTZ=UTC docker.io/library/postgres:17 sh -c \
    'PGPASSWORD="$(cat "/run/secrets/$0")" exec "$@"' "$secret" \
    "$tool" -w -h "$(env_value DB_HOST)" -p "$(env_value DB_PORT 5432)" -U "$user" "$@"
}

# How this installation runs (the wizard writes it): containers | hybrid | native
deploy_mode() { env_value B2S_DEPLOY_MODE containers; }
# Where the web interface runs, hybrid and native: local | annex
web_location() { env_value B2S_WEB_LOCATION local; }

# A command as root: directly, or with sudo when it needs no password. Otherwise says the command to run and stops
# (exit 3): the deployment goes on with make deploy once it is done.
as_root() {
  if [ "$(id -u)" = 0 ]; then "$@"; return; fi
  if sudo -n true 2>/dev/null; then sudo -n "$@"; return; fi
  echo "Cette phase demande root : lancer « sudo $* » sur ce serveur, puis make deploy." >&2
  exit 3
}

# Installation without container: the secrets are files of /etc/borntoshare/secrets (0400, user b2s)
NATIVE_SECRETS=/etc/borntoshare/secrets

# The token of each service (H4: core-service names its callers by them), in .env like INTERNAL_TOKEN: made when
# missing, never replaced. Before them, core-service accepts the shared token (an installation from before).
ensure_service_tokens() {
  local name made=""
  for name in B2S_TOKEN_FRONTEND B2S_TOKEN_AUTH B2S_TOKEN_CAPSULE B2S_TOKEN_FIVES; do
    [ -n "$(env_value "$name")" ] && continue
    printf '%s=%s\n' "$name" "$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 48)" >> .env
    made="$made $name"
  done
  [ -n "$made" ] && echo "jetons des services créés dans .env :$made"
  return 0
}
