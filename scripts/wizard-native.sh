#!/bin/bash
# The wizard without container (from the RPM, a host without podman, WIZARD=native or WIZARD=binary make wizard):
# the single executable dist/b2s-wizard with WIZARD=binary (make wizard-binary: no Python needed), otherwise its own
# Python environment in .wizard-venv (from the offline kit when there is one: offline/wheels). On WIZARD_PORT, the
# secrets of the accounts in secrets/ as with the container; scripts/after-wizard.sh follows it by its process
# (B2S_WIZARD_PID).
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

# The single executable only when asked (WIZARD=binary make wizard): one built earlier may hold an older wizard
BINARY=""
if [ "${B2S_WIZARD_BINARY:-}" = 1 ]; then
  [ -x dist/b2s-wizard ] || { echo "dist/b2s-wizard absent : make wizard-binary d'abord" >&2; exit 1; }
  BINARY="$PWD/dist/b2s-wizard"
fi
# Its Python environment (.wizard-venv): from the wheels of the offline kit when there is one (nothing downloaded)
if [ -z "$BINARY" ]; then
  ensure_wizard_venv || { echo "ou le binaire : make wizard-binary" >&2; exit 1; }
fi

# The fields of the wizard start from .env (names only, never a password)
for name in DB_HOST DB_PORT DB_NAME DB_USER DB_MIGRATE_USER LOGGING_DB_NAME FIVES_DB_NAME FIVES_INVENTORY_DB_NAME FIVES_DB_USER \
  FRONTEND_PUBLIC_ORIGIN FRONTEND_PUBLISHED_PORT B2S_DEPLOY_MODE B2S_WEB_LOCATION B2S_WEB_SERVER_NAME B2S_WEB_HTTPS_PORT B2S_WEB_CERT B2S_WEB_KEY \
  B2S_WEB_HOST B2S_WEB_IP B2S_API_HOST B2S_AUTH_PORT B2S_CORE_PORT B2S_FIVES_PORT B2S_WEB_PUSH B2S_WEB_SSH_USER B2S_WEB_SSH_KEY \
  B2S_FIVES_LOCATION B2S_FIVES_HOST B2S_FIVES_IP B2S_FIVES_SSH_USER B2S_CORE_LOCATION B2S_CORE_HOST B2S_CORE_IP B2S_CORE_SSH_USER B2S_WORKER_LOCATION B2S_WORKER_HOST B2S_WORKER_IP B2S_WORKER_SSH_USER B2S_ANALYTICS_HOST B2S_ANALYTICS_IP B2S_ANALYTICS_SSH_USER B2S_ANALYTICS_DIR B2S_LAKE_LOCATION B2S_LAKE_HOST B2S_LAKE_IP B2S_LAKE_SSH_USER B2S_LAKE_DIR B2S_VALKEY_TLS B2S_TLS_SOURCE B2S_TLS_CA_FILE B2S_WORKER_TLS_CERT B2S_WORKER_TLS_KEY B2S_VALKEY_TLS_CERT B2S_VALKEY_TLS_KEY; do
  value=$(env_value "$name")
  if [ -n "$value" ]; then export "$name=$value"; fi
done
PORT=$(env_value WIZARD_PORT 8080)
export SECRETS_DIR="$PWD/secrets"
if [ -n "$BINARY" ]; then
  WIZARD_PORT="$PORT" setsid -f "$BINARY" > secrets/.wizard.log 2>&1 < /dev/null
  sleep 3
  pgrep -f "^$BINARY" | head -1 > secrets/.wizard.pid
  echo "Wizard démarré (binaire, processus $(cat secrets/.wizard.pid)), port $PORT."
  exit 0
fi
cd wizard-ui
setsid -f ../.wizard-venv/bin/uvicorn backend.app.main:app --host 0.0.0.0 --port "$PORT" > ../secrets/.wizard.log 2>&1 < /dev/null
sleep 2
pgrep -f "uvicorn backend.app.main:app --host 0.0.0.0 --port $PORT" | head -1 > ../secrets/.wizard.pid
echo "Wizard démarré sans conteneur (processus $(cat ../secrets/.wizard.pid)), port $PORT."
