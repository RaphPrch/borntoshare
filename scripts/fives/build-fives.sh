#!/bin/bash
# The package of the 5S module on another server (B2S_FIVES_LOCATION=remote): dist/borntoshare-fives, installed there
# by its install-fives.sh (sent by scripts/fives/push-fives.sh). Its three processes go together: fives-service (the
# API the interface and the core call), fives-scanner (the walks of the file servers) and fives-analytics (the
# inventory in DuckDB, on that server).
# It holds only what the module needs: its settings, its secrets (its SQL account, the token of its inventory, its
# service token, INTERNAL_TOKEN for the calls to the core); never the key of the stored passwords, nor the password
# of the core, nor Redis. containers and hybrid: its images; native: its code (and the wheels of the offline kit).
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

OUT=dist/borntoshare-fives
MODE="$(deploy_mode)"
API_HOST="$(env_value B2S_API_HOST)"
[ -n "$API_HOST" ] || { echo "B2S_API_HOST (ce serveur, vu du serveur du 5S) requis dans .env" >&2; exit 1; }
[ -d fives-service ] && [ -d fives-scanner ] || { echo "Module 5S absent de cette installation" >&2; exit 1; }
secret_value() { if [ "$MODE" = native ]; then as_root cat "/etc/borntoshare/secrets/$1"; else podman secret inspect --showsecret --format '{{.SecretData}}' "$1"; fi; }

rm -rf "$OUT"
(umask 077; install -d "$OUT/secrets")
cp scripts/fives/install-fives.sh "$OUT/"
secret_value b2s_db_fives > "$OUT/secrets/b2s_db_fives"
secret_value b2s_analytics_token > "$OUT/secrets/b2s_analytics_token"
printf '%s' "$(env_value B2S_TOKEN_FIVES)" > "$OUT/secrets/b2s_service_token"

TARGET_MODE=$([ "$MODE" = native ] && echo native || echo containers)
SECRETS=$([ "$TARGET_MODE" = native ] && echo /etc/borntoshare-fives/secrets || echo /run/secrets)
PORT=$(env_value B2S_FIVES_PORT 8105)
# Who may call fives-service there: the server of the interface when it is an annex; this server (the core) is added
# by scripts/fives/push-fives.sh, with its address as that server sees it
CALLERS=""
[ "$(web_location)" = annex ] && CALLERS="$(env_value B2S_WEB_IP)"
cat > "$OUT/fives.conf" <<CONF
MODE=$TARGET_MODE
PORT=$PORT
CALLERS=$CALLERS
CONF
db="FIVES_DB_HOST=$(env_value DB_HOST)
FIVES_DB_PORT=$(env_value DB_PORT 5432)
FIVES_DB_USER=$(env_value FIVES_DB_USER b2s_fives)
FIVES_DB_PASSWORD_FILE=$SECRETS/b2s_db_fives
FIVES_DB_NAME=$(env_value FIVES_DB_NAME b2s_fives)
ANALYTICS_TOKEN_FILE=$SECRETS/b2s_analytics_token"
common="TZ=Europe/Paris
LOG_LEVEL=INFO
LOG_FORMAT=$(env_value LOG_FORMAT text)
PYTHONUNBUFFERED=1
INTERNAL_TOKEN=$(env_value INTERNAL_TOKEN)
B2S_SERVICE_TOKEN_FILE=$SECRETS/b2s_service_token"
analytics_url=$([ "$TARGET_MODE" = native ] && echo "http://127.0.0.1:$(env_value B2S_ANALYTICS_PORT 8460)" || echo "http://fives-analytics:8460")
core="http://$API_HOST:$(env_value B2S_CORE_PORT 8102)"
(umask 077
 printf '%s\nB2S_CORE_URL=%s\n%s\nANALYTICS_URL=%s\n' "$common" "$core" "$db" "$analytics_url" > "$OUT/fives-service.env"
 printf '%s\nCORE_URL=%s\nSCANNER_ID=%s\n%s\nANALYTICS_URL=%s\n' "$common" "$core" "$(env_value FIVES_SCANNER_ID scanner-1)" "$db" "$analytics_url" > "$OUT/fives-scanner.env"
 printf 'TZ=Europe/Paris\nPYTHONUNBUFFERED=1\nANALYTICS_DB_PATH=%s\nANALYTICS_TOKEN_FILE=%s/b2s_analytics_token\nANALYTICS_MEMORY_LIMIT=%s\nANALYTICS_BIND=%s\nANALYTICS_PORT=8460\n' \
   "$([ "$TARGET_MODE" = native ] && echo /var/lib/borntoshare-fives/analytics/fives.duckdb || echo /data/fives.duckdb)" "$SECRETS" \
   "$(env_value ANALYTICS_MEMORY_LIMIT 2GB)" "$([ "$TARGET_MODE" = native ] && echo 127.0.0.1 || echo 0.0.0.0)" > "$OUT/fives-analytics.env")

if [ "$TARGET_MODE" = containers ]; then
  for s in fives-service fives-scanner; do podman image exists "localhost/b2s-$s:latest" || scripts/images.sh build "$s"; done
  podman save -m localhost/b2s-fives-service:latest localhost/b2s-fives-scanner:latest | gzip -1 > "$OUT/images.tar.gz"
else
  # The code of each process, as the native installation lays it out (fives-scanner reuses files of capsule-runner)
  install -d "$OUT/app/fives-service" "$OUT/app/fives-scanner/app/core" "$OUT/app/fives-scanner/app/shared" \
    "$OUT/app/fives-scanner/app/services" "$OUT/app/fives-scanner/app/actions"
  cp -r fives-service/app fives-service/requirements.txt "$OUT/app/fives-service/"
  cp fives-scanner/requirements.txt capsule-runner/requirements-kerberos.txt "$OUT/app/fives-scanner/"
  cp capsule-runner/app/core/__init__.py capsule-runner/app/core/settings.py "$OUT/app/fives-scanner/app/core/"
  cp capsule-runner/app/shared/__init__.py capsule-runner/app/shared/winrm.py capsule-runner/app/shared/winrm_exec.py \
     capsule-runner/app/shared/server_scan.py capsule-runner/app/shared/name_resolution.py capsule-runner/app/shared/samba_auth.py "$OUT/app/fives-scanner/app/shared/"
  cp capsule-runner/app/services/core_client.py capsule-runner/app/services/secret_client.py "$OUT/app/fives-scanner/app/services/"
  cp capsule-runner/app/actions/__init__.py capsule-runner/app/actions/smb.py "$OUT/app/fives-scanner/app/actions/"
  cp -r fives-scanner/scanner "$OUT/app/fives-scanner/scanner"
  cp -r shared/b2s_common "$OUT/app/fives-scanner/b2s_common"
  find "$OUT/app" -name '__pycache__' -prune -exec rm -rf {} +
  find "$OUT/app" -type d -name tests -prune -exec rm -rf {} +
  if offline_kit; then
    cp -r offline/wheels "$OUT/app/wheels"
    sed -n 's/^el=//p' offline/MANIFEST 2>/dev/null > "$OUT/app/wheels/EL"
    for other in offline/wheels-el*; do [ -d "$other" ] && cp -r "$other" "$OUT/app/"; done
  fi
fi
echo "  paquet du module 5S : $OUT ($TARGET_MODE)"
