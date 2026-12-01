#!/bin/bash
# make deploy, before the 5S module restarts: fives-analytics answers with its schema, then the inventory of MariaDB
# is copied into it ONCE (python -m app.analytics migrate: counts checked on both sides, then marked
# « analytics_migrated » in b2s_fives; a copy stopped halfway is made again at the next deploy). Once marked, the
# tables of the inventory are dropped from MariaDB (never before the mark).
# make restore (B2S_ANALYTICS_RESTORE): the inventory of the backup given back instead.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

FIVES_USER="$(env_value FIVES_DB_USER b2s_fives)"
FIVES_DB="$(env_value FIVES_DB_NAME b2s_fives)"
URL="${B2S_ANALYTICS_URL:-http://fives-analytics:8460}"
one_off() { scripts/analytics/client.sh python "$@"; }

# Up to a minute for the service to answer with its schema (a first start creates the file)
if ! one_off -c "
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

# make restore: the inventory of the backup given back, before the module restarts (then nothing to migrate)
if [ -n "${B2S_ANALYTICS_RESTORE:-}" ]; then
  echo "  inventaire 5S : restauré depuis $(basename "$B2S_ANALYTICS_RESTORE")"
  scripts/analytics/client.sh restore < "$B2S_ANALYTICS_RESTORE" >/dev/null
  exit 0
fi

migrated=$(echo "SELECT COUNT(*) FROM module_settings WHERE setting_key = 'analytics_migrated'" \
  | b2s_db b2s_db_fives "$FIVES_USER" mariadb -N "$FIVES_DB" 2>/dev/null || echo 0)
if [ "${migrated:-0}" -eq 0 ]; then
  echo "  inventaire 5S : copie de MariaDB vers DuckDB (une fois, comptages vérifiés)"
  scripts/analytics/client.sh migrate | python3 -c "
import json, sys
report = json.load(sys.stdin)
for table, item in report.items():
    if isinstance(item, dict):
        print(f\"    {table}: {item.get('status')} ({item.get('duckdb_rows')} lignes)\")
sys.exit(0 if report.get('complete') else 1)" || { echo "Copie de l'inventaire 5S incomplète : relancer make deploy (une table incomplète est recopiée)" >&2; exit 1; }
fi

# ---- once the copy is marked: the inventory leaves MariaDB (DuckDB holds it, make backup copies it) ----------------
migrated=$(echo "SELECT COUNT(*) FROM module_settings WHERE setting_key = 'analytics_migrated'" \
  | b2s_db b2s_db_fives "$FIVES_USER" mariadb -N "$FIVES_DB" 2>/dev/null || echo 0)
if [ "${migrated:-0}" -gt 0 ]; then
  MIGRATE_USER="$(env_value DB_MIGRATE_USER b2s_migrate)"
  drop_moved() {  # database tables…
    local database=$1 table rows
    shift
    for table in "$@"; do
      rows=$(echo "SELECT table_rows FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = '$table'" \
        | b2s_db b2s_db_migrate "$MIGRATE_USER" mariadb -N "$database" 2>/dev/null || true)
      [ -n "$rows" ] || continue
      echo "DROP TABLE IF EXISTS \`$table\`" | b2s_db b2s_db_migrate "$MIGRATE_USER" mariadb "$database"
      echo "  inventaire 5S : $database.$table retirée de MariaDB (~$rows lignes, dans DuckDB)"
    done
  }
  drop_moved "$FIVES_DB" content_history folder_stats folder_stats_previous score_history
  drop_moved "$(env_value FIVES_INVENTORY_DB_NAME b2s_fives_inventory)" file_inventory fingerprints print_cache
fi
