#!/bin/bash
# « python -m app.analytics <command> » of the 5S module in the environment of fives-service, stdin and stdout passed:
# a one-off container of its image (containers, hybrid), or its Python environment (native, as root).
#   scripts/analytics/client.sh snapshot > inventory.tar    scripts/analytics/client.sh restore < inventory.tar
#   scripts/analytics/client.sh migrate                     scripts/analytics/client.sh python -c "…"
# Where fives-analytics is: B2S_ANALYTICS_URL / B2S_ANALYTICS_CA_IN_CONTAINER (set by make deploy), or .env.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

if [ "$(deploy_mode)" = native ]; then
  if [ "${1:-}" = python ]; then shift; else set -- -m app.analytics "$@"; fi
  exec sudo -n sh -c 'set -a; . /etc/borntoshare/env/fives-service.env; set +a; cd /opt/borntoshare/app/fives-service && exec venv/bin/python "$@"' sh "$@"
fi

HOST="$(env_value B2S_ANALYTICS_HOST)"
URL="${B2S_ANALYTICS_URL:-}"
CA="${B2S_ANALYTICS_CA_IN_CONTAINER:-}"
if [ -z "$URL" ]; then
  if [ -n "$HOST" ]; then URL="https://$HOST:$(env_value B2S_ANALYTICS_PORT 8460)"; CA=/run/secrets/b2s_analytics_ca; else URL=http://fives-analytics:8460; fi
fi
[ "${1:-}" = python ] || set -- python -m app.analytics "$@"
exec podman run --rm -i --network b2s-app --network b2s-data \
  --secret b2s_db_fives,uid=10005,mode=0400 --secret b2s_analytics_token,uid=10005,mode=0400 \
  --secret b2s_analytics_ca,uid=10005,mode=0444 ${CA:+-e ANALYTICS_CA="$CA"} \
  -e INTERNAL_TOKEN=one-off -e ANALYTICS_URL="$URL" -e ANALYTICS_TOKEN_FILE=/run/secrets/b2s_analytics_token \
  -e FIVES_DB_HOST="$(env_value DB_HOST)" -e FIVES_DB_PORT="$(env_value DB_PORT 3306)" -e FIVES_DB_USER="$(env_value FIVES_DB_USER b2s_fives)" \
  -e FIVES_DB_PASSWORD_FILE=/run/secrets/b2s_db_fives -e FIVES_DB_NAME="$(env_value FIVES_DB_NAME b2s_fives)" \
  -e FIVES_INVENTORY_DB_NAME="$(env_value FIVES_INVENTORY_DB_NAME b2s_fives_inventory)" \
  localhost/b2s-fives-service:latest "$@"
