#!/bin/bash
# make deploy, when B2S_ANALYTICS_HOST is set: fives-analytics (the inventory of the 5S module in DuckDB) on the
# database server, run by the account B2S_ANALYTICS_SSH_USER (scripts/analytics/prepare-host.sh): rootless Podman,
# a Quadlet unit of that account (restarts with the server), HTTPS with a private authority of this installation.
#   1. the authority (once) and the certificate of the server (its address in the SAN), in analytics-certs/
#   2. the image of the module sent when it changed (compared by id), never through a registry
#   3. token, key and certificate as Podman secrets of that account (given on stdin, never in an argument)
#   4. the unit written, the service restarted, then /health over HTTPS checked with the authority
# Never asks for a password: SSH with a key only (BatchMode).
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

HOST="$(env_value B2S_ANALYTICS_HOST)"
USER_NAME="$(env_value B2S_ANALYTICS_SSH_USER b2s-deploy)"
KEY="$(env_value B2S_ANALYTICS_SSH_KEY "$HOME/.ssh/b2s_analytics_ed25519")"
KEY="${KEY/#\~/$HOME}"
PORT="$(env_value B2S_ANALYTICS_PORT 8460)"
MEMORY="$(env_value ANALYTICS_MEMORY_LIMIT 2GB)"
IMAGE=localhost/b2s-fives-service:latest
CERTS=analytics-certs
[ -n "$HOST" ] || { echo "B2S_ANALYTICS_HOST absent de .env" >&2; exit 1; }
[ -r "$KEY" ] || { echo "Clé SSH introuvable : $KEY (B2S_ANALYTICS_SSH_KEY)" >&2; exit 1; }
SSH=(ssh -i "$KEY" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "$USER_NAME@$HOST")
remote() { "${SSH[@]}" "$@"; }

echo "  fives-analytics : serveur $HOST (compte $USER_NAME)"
remote true || { echo "Connexion SSH impossible à $USER_NAME@$HOST : scripts/analytics/prepare-host.sh a-t-il été lancé sur ce serveur ?" >&2; exit 1; }
remote 'command -v podman >/dev/null' || { echo "Podman absent sur $HOST (scripts/analytics/prepare-host.sh)" >&2; exit 1; }

# ---- 1. TLS: the authority of this installation, the certificate of the server --------------------------------------
umask 077
install -d -m 0700 "$CERTS"
if [ ! -s "$CERTS/ca.key" ]; then
  openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -subj "/CN=BornToShare fives-analytics CA" \
    -keyout "$CERTS/ca.key" -out "$CERTS/ca.pem" 2>/dev/null
  echo "  autorité privée créée : $CERTS/ca.pem (sauvegardée avec .env par make backup)"
fi
if [[ "$HOST" =~ ^[0-9.]+$ ]]; then SAN="IP:$HOST"; else SAN="DNS:$HOST"; fi
if [ ! -s "$CERTS/server.pem" ] || ! openssl x509 -in "$CERTS/server.pem" -noout -ext subjectAltName 2>/dev/null | grep -q "${SAN#*:}" \
   || ! openssl x509 -in "$CERTS/server.pem" -noout -checkend $((30 * 86400)) >/dev/null; then
  openssl req -newkey rsa:3072 -nodes -subj "/CN=$HOST" -keyout "$CERTS/server.key" -out "$CERTS/server.csr" 2>/dev/null
  printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\n' "$SAN" > "$CERTS/server.ext"
  openssl x509 -req -in "$CERTS/server.csr" -CA "$CERTS/ca.pem" -CAkey "$CERTS/ca.key" -CAcreateserial -days 825 \
    -extfile "$CERTS/server.ext" -out "$CERTS/server.pem" 2>/dev/null
  rm -f "$CERTS/server.csr" "$CERTS/server.ext"
  echo "  certificat du serveur ($SAN) : $CERTS/server.pem"
fi
chmod 0644 "$CERTS/ca.pem" "$CERTS/server.pem"
umask 022
# The containers of the module check the server with this authority (secret b2s_analytics_ca, ANALYTICS_CA)
cat "$CERTS/ca.pem" | podman secret create --replace b2s_analytics_ca - >/dev/null

# ---- 2. the image, when it changed -----------------------------------------------------------------------------------
local_id="$(podman image inspect --format '{{.Id}}' "$IMAGE")"
remote_id="$(remote "podman image inspect --format '{{.Id}}' $IMAGE 2>/dev/null || true")"
if [ "$local_id" != "$remote_id" ]; then
  echo "  image du module envoyée ($(podman image inspect --format '{{.Size}}' "$IMAGE" | awk '{printf "%d Mo", $1/1048576}'))"
  podman save "$IMAGE" | gzip -1 | remote 'gunzip | podman load -q >/dev/null'
fi

# ---- 3. secrets of that account (stdin, never an argument) -----------------------------------------------------------
podman secret inspect --showsecret --format '{{.SecretData}}' b2s_analytics_token | remote 'podman secret create --replace b2s_analytics_token - >/dev/null'
remote 'podman secret create --replace b2s_analytics_tls_key - >/dev/null' < "$CERTS/server.key"
remote 'podman secret create --replace b2s_analytics_tls_cert - >/dev/null' < "$CERTS/server.pem"

# ---- 4. the Quadlet unit, restart, health over HTTPS ----------------------------------------------------------------
remote "mkdir -p ~/.config/containers/systemd && cat > ~/.config/containers/systemd/fives-analytics.container" <<UNIT
# Written by make deploy of BornToShare (scripts/analytics/push.sh): do not edit here
[Unit]
Description=BornToShare : inventaire 5S (DuckDB)

[Container]
ContainerName=fives-analytics
Image=$IMAGE
Exec=python -m app.analytics serve
Volume=b2s-fives-analytics:/data:U
PublishPort=$PORT:8460
Secret=b2s_analytics_token,uid=10005,mode=0400
Secret=b2s_analytics_tls_key,uid=10005,mode=0400
Secret=b2s_analytics_tls_cert,uid=10005,mode=0444
Environment=ANALYTICS_DB_PATH=/data/fives.duckdb ANALYTICS_TOKEN_FILE=/run/secrets/b2s_analytics_token
Environment=ANALYTICS_TLS_CERT=/run/secrets/b2s_analytics_tls_cert ANALYTICS_TLS_KEY=/run/secrets/b2s_analytics_tls_key
Environment=ANALYTICS_MEMORY_LIMIT=$MEMORY TZ=Europe/Paris
ReadOnly=true
Tmpfs=/tmp:rw,noexec,nosuid,nodev
DropCapability=ALL
NoNewPrivileges=true

[Service]
Restart=always
TimeoutStartSec=120

[Install]
WantedBy=default.target
UNIT
remote 'systemctl --user daemon-reload && systemctl --user restart fives-analytics.service'
for _ in $(seq 1 30); do
  if curl -sf --cacert "$CERTS/ca.pem" "https://$HOST:$PORT/health" >/dev/null; then
    echo "  fives-analytics : https://$HOST:$PORT en service (certificat vérifié)"
    exit 0
  fi
  sleep 2
done
echo "fives-analytics ne répond pas sur https://$HOST:$PORT : « journalctl --user -u fives-analytics » sur $HOST (compte $USER_NAME), pare-feu (port $PORT)" >&2
exit 1
