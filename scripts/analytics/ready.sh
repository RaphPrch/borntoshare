#!/bin/bash
# make deploy, before the 5S module restarts: fives-analytics answers with its schema (the inventory of the module is
# there only, never in PostgreSQL).
# make restore (B2S_ANALYTICS_RESTORE): the inventory of the backup given back instead.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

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

# make restore: the inventory of the backup given back, before the module restarts
if [ -n "${B2S_ANALYTICS_RESTORE:-}" ]; then
  echo "  inventaire 5S : restauré depuis $(basename "$B2S_ANALYTICS_RESTORE")"
  scripts/analytics/client.sh restore < "$B2S_ANALYTICS_RESTORE" >/dev/null
  exit 0
fi

