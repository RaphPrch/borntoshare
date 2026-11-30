#!/bin/bash
# make deploy (containers, hybrid), before the 5S module restarts: fives-analytics answers with its schema, then the
# inventory of MariaDB is copied into it ONCE (python -m app.analytics migrate: counts checked on both sides, then
# marked « analytics_migrated » in b2s_fives; a copy stopped halfway is made again at the next deploy).
# A one-off container of the module's image, with the networks, secrets and settings of fives-service.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

FIVES_USER="$(env_value FIVES_DB_USER b2s_fives)"
FIVES_DB="$(env_value FIVES_DB_NAME b2s_fives)"
URL="$(env_value B2S_ANALYTICS_URL http://fives-analytics:8460)"
CA="$(env_value B2S_ANALYTICS_CA)"

one_off() {
  podman run --rm --network b2s-app --network b2s-data \
    --secret b2s_db_fives,uid=10005,mode=0400 --secret b2s_analytics_token,uid=10005,mode=0400 \
    ${CA:+-v "$CA:/etc/b2s/analytics-ca.pem:ro,z" -e ANALYTICS_CA=/etc/b2s/analytics-ca.pem} \
    -e INTERNAL_TOKEN=deploy-one-off -e ANALYTICS_URL="$URL" -e ANALYTICS_TOKEN_FILE=/run/secrets/b2s_analytics_token \
    -e FIVES_DB_HOST="$(env_value DB_HOST)" -e FIVES_DB_PORT="$(env_value DB_PORT 3306)" -e FIVES_DB_USER="$FIVES_USER" \
    -e FIVES_DB_PASSWORD_FILE=/run/secrets/b2s_db_fives -e FIVES_DB_NAME="$FIVES_DB" \
    -e FIVES_INVENTORY_DB_NAME="$(env_value FIVES_INVENTORY_DB_NAME b2s_fives_inventory)" \
    localhost/b2s-fives-service:latest "$@"
}

# Up to a minute for the service to answer with its schema (a first start creates the file)
if ! one_off python -c "
import sys, time
from app.analytics_client import AnalyticsError, health
for _ in range(30):
    try:
        if health().get('schema_version'):
            sys.exit(0)
    except AnalyticsError:
        pass
    time.sleep(2)
sys.exit(1)"; then
  echo "fives-analytics ne répond pas à $URL : voir « podman logs fives-analytics » (ou le serveur $(env_value B2S_ANALYTICS_HOST ce serveur))" >&2
  exit 1
fi
echo "  fives-analytics : prêt ($URL)"

migrated=$(echo "SELECT COUNT(*) FROM module_settings WHERE setting_key = 'analytics_migrated'" \
  | b2s_db b2s_db_fives "$FIVES_USER" mariadb -N "$FIVES_DB" 2>/dev/null || echo 0)
if [ "${migrated:-0}" -eq 0 ]; then
  echo "  inventaire 5S : copie de MariaDB vers DuckDB (une fois, comptages vérifiés)"
  one_off python -m app.analytics migrate | python3 -c "
import json, sys
report = json.load(sys.stdin)
for table, item in report.items():
    if isinstance(item, dict):
        print(f\"    {table}: {item.get('status')} ({item.get('duckdb_rows')} lignes)\")
sys.exit(0 if report.get('complete') else 1)" || { echo "Copie de l'inventaire 5S incomplète : relancer make deploy (une table incomplète est recopiée)" >&2; exit 1; }
fi
