#!/bin/bash
# The packages of the 5S module on other servers, installed there by their install-fives.sh (sent by
# scripts/fives/push-fives.sh):
#   scripts/fives/build-fives.sh [fives]   dist/borntoshare-fives (B2S_FIVES_LOCATION=remote): fives-service (the API
#                                          the interface and the core call), fives-scanner (the walks of the file
#                                          servers) and, unless it has a server of its own, fives-analytics
#   scripts/fives/build-fives.sh analytics dist/borntoshare-analytics (B2S_ANALYTICS_HOST): the inventory in DuckDB on
#                                          a server of its own, without container, HTTPS (authority of this installation)
#   scripts/fives/build-fives.sh lake      dist/borntoshare-lake (B2S_LAKE_LOCATION=remote): the Parquet lake (the daily
#                                          export, python -m app.lake worker) in a local folder of its server, without
#                                          container
# Each holds only what its processes need: their settings, their secrets (the SQL account of the module, the token of
# its inventory, its service token, INTERNAL_TOKEN for the calls to the core); never the key of the stored passwords,
# nor the password of the core, nor Valkey. containers and hybrid: the images of the module (fives only); native, and
# always for analytics and lake: its code (and the wheels of the offline kit).
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

ROLE="${1:-fives}"
[[ "$ROLE" =~ ^(fives|analytics|lake)$ ]] || { echo "Rôle : fives, analytics ou lake" >&2; exit 1; }
OUT=dist/borntoshare-$ROLE
MODE="$(deploy_mode)"
API_HOST="$(env_value B2S_API_HOST)"
[ "$ROLE" = analytics ] || [ -n "$API_HOST" ] || { echo "B2S_API_HOST (ce serveur, vu des autres serveurs) requis dans .env" >&2; exit 1; }
[ -d fives-service ] && [ -d fives-scanner ] || { echo "Module 5S absent de cette installation" >&2; exit 1; }
secret_value() { if [ "$MODE" = native ]; then as_root cat "/etc/borntoshare/secrets/$1"; else podman secret inspect --showsecret --format '{{.SecretData}}' "$1"; fi; }

ANALYTICS_PORT=$(env_value B2S_ANALYTICS_PORT 8460)
ANALYTICS_HOST=$(env_value B2S_ANALYTICS_HOST)
ANALYTICS_IP=$(env_value B2S_ANALYTICS_IP)
# Where the data of the role go on its server, and the free space it needs there at least (checked by install-fives.sh)
case "$ROLE" in
  fives) DATA=/var/lib/borntoshare-fives; MIN_GB=5 ;;
  analytics) DATA=$(env_value B2S_ANALYTICS_DIR /var/lib/borntoshare-fives/analytics); MIN_GB=$(env_value B2S_ANALYTICS_MIN_FREE_GB 10) ;;
  lake) DATA=$(env_value B2S_LAKE_DIR /var/lib/borntoshare-fives/lake); MIN_GB=$(env_value B2S_LAKE_MIN_FREE_GB 20) ;;
esac
[[ "$DATA" =~ ^/[A-Za-z0-9._/-]{1,200}$ && "$DATA" != *..* ]] || { echo "Dossier de données invalide : $DATA" >&2; exit 1; }
[ "$ROLE" != lake ] || [ -n "$ANALYTICS_HOST" ] || { echo "Le lac Parquet lit l'inventaire sur son serveur : B2S_ANALYTICS_HOST requis" >&2; exit 1; }

rm -rf "$OUT"
(umask 077; install -d "$OUT/secrets")
cp scripts/fives/install-fives.sh "$OUT/"

TARGET_MODE=$([ "$MODE" = native ] || [ "$ROLE" != fives ] && echo native || echo containers)
SECRETS=$([ "$TARGET_MODE" = native ] && echo /etc/borntoshare-fives/secrets || echo /run/secrets)
# The inventory on a server of its own: HTTPS checked with the authority of this installation (analytics-certs)
analytics_url=$([ "$TARGET_MODE" = native ] && echo "http://127.0.0.1:$ANALYTICS_PORT" || echo "http://fives-analytics:8460")
analytics_ca=""
if [ -n "$ANALYTICS_HOST" ]; then
  analytics_url="https://$ANALYTICS_HOST:$ANALYTICS_PORT"
  b2s_ca >/dev/null || exit 1
  cp "$B2S_CA_DIR/ca.pem" "$OUT/secrets/b2s_analytics_ca"
  analytics_ca="ANALYTICS_CA=$SECRETS/b2s_analytics_ca"
fi
secret_value b2s_analytics_token > "$OUT/secrets/b2s_analytics_token"
if [ "$ROLE" != analytics ]; then
  secret_value b2s_db_fives > "$OUT/secrets/b2s_db_fives"
  printf '%s' "$(env_value B2S_TOKEN_FIVES)" > "$OUT/secrets/b2s_service_token"
fi

# Who may call the role there (firewalld): fives-service, the server of the interface when it is an annex; the
# inventory, the servers of the module and of the lake. This server is added by scripts/fives/push-fives.sh, with its
# address as that server sees it (the module with the core), unless the module has its own server
PORT=""; CALLERS=""
case "$ROLE" in
  fives) PORT=$(env_value B2S_FIVES_PORT 8105); [ "$(web_location)" = annex ] && CALLERS="$(env_value B2S_WEB_IP)" ;;
  analytics) PORT=$ANALYTICS_PORT
    fives_remote && CALLERS="$(env_value B2S_FIVES_IP)"
    lake_remote && CALLERS="${CALLERS:+$CALLERS }$(env_value B2S_LAKE_IP)" ;;
esac
SELF_CALLER=$([ "$ROLE" = analytics ] && fives_remote && echo no || echo yes)
[ "$ROLE" = lake ] && SELF_CALLER=no
UNITS=""
case "$ROLE" in
  fives) UNITS="b2s-fives b2s-fives-scanner"; [ -n "$ANALYTICS_HOST" ] || UNITS="b2s-fives-analytics $UNITS" ;;
  analytics) UNITS="b2s-fives-analytics" ;;
  lake) UNITS="b2s-lake" ;;
esac
cat > "$OUT/fives.conf" <<CONF
ROLE=$ROLE
MODE=$TARGET_MODE
PORT=$PORT
CALLERS=$CALLERS
SELF_CALLER=$SELF_CALLER
UNITS=$UNITS
DATA=$DATA
MIN_FREE_GB=$MIN_GB
CONF
db="FIVES_DB_HOST=$(env_value DB_HOST)
FIVES_DB_PORT=$(env_value DB_PORT 5432)
FIVES_DB_USER=$(env_value FIVES_DB_USER b2s_fives)
FIVES_DB_PASSWORD_FILE=$SECRETS/b2s_db_fives
FIVES_DB_NAME=$(env_value FIVES_DB_NAME b2s_fives)
ANALYTICS_TOKEN_FILE=$SECRETS/b2s_analytics_token${analytics_ca:+
$analytics_ca}"
common="TZ=Europe/Paris
LOG_LEVEL=INFO
LOG_FORMAT=$(env_value LOG_FORMAT text)
PYTHONUNBUFFERED=1
INTERNAL_TOKEN=$(env_value INTERNAL_TOKEN)
B2S_SERVICE_TOKEN_FILE=$SECRETS/b2s_service_token"
core="http://$API_HOST:$(env_value B2S_CORE_PORT 8102)"
(umask 077
 case "$ROLE" in
   fives)
     printf '%s\nB2S_CORE_URL=%s\n%s\nANALYTICS_URL=%s\n' "$common" "$core" "$db" "$analytics_url" > "$OUT/fives-service.env"
     printf '%s\nCORE_URL=%s\nSCANNER_ID=%s\n%s\nANALYTICS_URL=%s\n' "$common" "$core" "$(env_value FIVES_SCANNER_ID scanner-1)" "$db" "$analytics_url" > "$OUT/fives-scanner.env"
     if [ -z "$ANALYTICS_HOST" ]; then
       printf 'TZ=Europe/Paris\nPYTHONUNBUFFERED=1\nANALYTICS_DB_PATH=%s\nANALYTICS_TOKEN_FILE=%s/b2s_analytics_token\nANALYTICS_MEMORY_LIMIT=%s\nANALYTICS_BIND=%s\nANALYTICS_PORT=8460\n' \
         "$([ "$TARGET_MODE" = native ] && echo "$DATA/analytics/fives.duckdb" || echo /data/fives.duckdb)" "$SECRETS" \
         "$(env_value ANALYTICS_MEMORY_LIMIT 2GB)" "$([ "$TARGET_MODE" = native ] && echo 127.0.0.1 || echo 0.0.0.0)" > "$OUT/fives-analytics.env"
     fi ;;
   analytics)
     # Its certificate: the name and the address of its server (the module and the lake reach it by its name)
     b2s_cert "$B2S_CA_DIR" server "$ANALYTICS_HOST" "$(b2s_san "$ANALYTICS_HOST")" ${ANALYTICS_IP:+"IP:$ANALYTICS_IP"} >/dev/null || exit 1
     cp "$B2S_CA_DIR/server.key" "$OUT/secrets/b2s_analytics_tls_key"
     cp "$B2S_CA_DIR/server.pem" "$OUT/secrets/b2s_analytics_tls_cert"
     printf 'TZ=Europe/Paris\nPYTHONUNBUFFERED=1\nANALYTICS_DB_PATH=%s/fives.duckdb\nANALYTICS_TOKEN_FILE=%s/b2s_analytics_token\nANALYTICS_MEMORY_LIMIT=%s\nANALYTICS_BIND=0.0.0.0\nANALYTICS_PORT=%s\nANALYTICS_TLS_CERT=%s/b2s_analytics_tls_cert\nANALYTICS_TLS_KEY=%s/b2s_analytics_tls_key\n' \
       "$DATA" "$SECRETS" "$(env_value ANALYTICS_MEMORY_LIMIT 2GB)" "$ANALYTICS_PORT" "$SECRETS" "$SECRETS" > "$OUT/fives-analytics.env" ;;
   lake)
     printf '%s\nB2S_CORE_URL=%s\n%s\nANALYTICS_URL=%s\nB2S_LAKE_URI=file://%s\nB2S_LAKE_HOUR=%s\nB2S_LAKE_KEEP_DAYS=%s\n' "$common" "$core" "$db" "$analytics_url" \
       "$DATA" "$(env_value B2S_LAKE_HOUR 7)" "$(env_value B2S_LAKE_KEEP_DAYS 400)" > "$OUT/fives-lake.env" ;;
 esac)

if [ "$TARGET_MODE" = containers ]; then
  for s in fives-service fives-scanner; do podman image exists "localhost/b2s-$s:latest" || scripts/images.sh build "$s"; done
  podman save -m localhost/b2s-fives-service:latest localhost/b2s-fives-scanner:latest | gzip -1 > "$OUT/images.tar.gz"
else
  # The code of each process, as the native installation lays it out (fives-scanner reuses files of capsule-runner);
  # the inventory and the lake run the code of fives-service
  install -d "$OUT/app/fives-service"
  cp -r fives-service/app fives-service/requirements.txt "$OUT/app/fives-service/"
  if [ "$ROLE" = fives ]; then
    install -d "$OUT/app/fives-scanner/app/core" "$OUT/app/fives-scanner/app/shared" "$OUT/app/fives-scanner/app/services" "$OUT/app/fives-scanner/app/actions"
    cp fives-scanner/requirements.txt capsule-runner/requirements-kerberos.txt "$OUT/app/fives-scanner/"
    cp capsule-runner/app/core/__init__.py capsule-runner/app/core/settings.py "$OUT/app/fives-scanner/app/core/"
    cp capsule-runner/app/shared/__init__.py capsule-runner/app/shared/winrm.py capsule-runner/app/shared/winrm_exec.py \
       capsule-runner/app/shared/server_scan.py capsule-runner/app/shared/name_resolution.py capsule-runner/app/shared/samba_auth.py "$OUT/app/fives-scanner/app/shared/"
    cp capsule-runner/app/services/core_client.py capsule-runner/app/services/secret_client.py "$OUT/app/fives-scanner/app/services/"
    cp capsule-runner/app/actions/__init__.py capsule-runner/app/actions/smb.py "$OUT/app/fives-scanner/app/actions/"
    cp -r fives-scanner/scanner "$OUT/app/fives-scanner/scanner"
    cp -r shared/b2s_common "$OUT/app/fives-scanner/b2s_common"
  fi
  find "$OUT/app" -name '__pycache__' -prune -exec rm -rf {} +
  find "$OUT/app" -type d -name tests -prune -exec rm -rf {} +
  if offline_kit; then
    cp -r offline/wheels "$OUT/app/wheels"
    sed -n 's/^el=//p' offline/MANIFEST 2>/dev/null > "$OUT/app/wheels/EL"
    for other in offline/wheels-el*; do [ -d "$other" ] && cp -r "$other" "$OUT/app/"; done
  fi
fi
echo "  paquet $ROLE du module 5S : $OUT ($TARGET_MODE)"
