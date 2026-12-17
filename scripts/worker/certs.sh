#!/bin/bash
# The certificates of a worker on another server (B2S_WORKER_LOCATION=remote), run by scripts/deploy.sh on this server.
# Two sources (B2S_TLS_SOURCE):
#   ca   (default) the private authority of this installation signs them (scripts/lib.sh: b2s_ca, b2s_cert);
#   pki  the PKI of the company (AD CS or another): the files are given, checked here, never made.
# What it prepares, in worker-certs/ (0700):
#   valkey.pem, valkey.key   Valkey in TLS (B2S_VALKEY_TLS=1): its name seen by the worker (B2S_API_HOST) and the addresses
#                          of this server; in pki, B2S_VALKEY_TLS_CERT and B2S_VALKEY_TLS_KEY (files on this server);
#   trust.pem              what the worker trusts for Valkey, and the core for the agent: the authority of this
#                          installation, or the chain of the company (B2S_TLS_CA_FILE);
#   agent.pem, agent.key   the agent of the worker (HTTPS 8443), in ca only: in pki its certificate and key are on
#                          the worker server (B2S_WORKER_TLS_CERT, B2S_WORKER_TLS_KEY), as for an annex web server.
# In containers and hybrid, Valkey gets its certificate as podman secrets (b2s_valkey_tls_*); the core trusts the agent
# through capsule-runner/certs/agent-ca.pem (mounted on /etc/b2s/certs).
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

DIR=worker-certs
SOURCE="$(env_value B2S_TLS_SOURCE ca)"
API_HOST="$(env_value B2S_API_HOST)"
WORKER_HOST="$(env_value B2S_WORKER_HOST)"
WORKER_IP="$(env_value B2S_WORKER_IP)"
[ -n "$API_HOST" ] && [ -n "$WORKER_HOST" ] || { echo "B2S_API_HOST et B2S_WORKER_HOST requis dans .env" >&2; exit 1; }
(umask 077; install -d -m 0700 "$DIR")

# A file given by the company: readable here (as root when it is not), a certificate that its key opens, not expired,
# valid for the name the other server uses
given() {  # certificate key name label
  local cert=$1 key=$2 name=$3 label=$4
  [ -n "$cert" ] && [ -n "$key" ] || { echo "$label : certificat et clé requis (B2S_TLS_SOURCE=pki)" >&2; return 1; }
  as_root cat "$cert" > "$DIR/$label.pem" || { echo "$label : $cert illisible" >&2; return 1; }
  (umask 077; as_root cat "$key" > "$DIR/$label.key") || { echo "$label : $key illisible" >&2; return 1; }
  [ "$(openssl x509 -in "$DIR/$label.pem" -noout -pubkey 2>/dev/null | sha256sum)" = "$(openssl pkey -in "$DIR/$label.key" -pubout 2>/dev/null | sha256sum)" ] \
    || { echo "$label : la clé n'est pas celle du certificat" >&2; return 1; }
  openssl x509 -in "$DIR/$label.pem" -noout -checkend 0 >/dev/null || { echo "$label : certificat expiré" >&2; return 1; }
  openssl x509 -in "$DIR/$label.pem" -noout -checkhost "$name" 2>/dev/null | grep -q "does match" \
    || openssl x509 -in "$DIR/$label.pem" -noout -checkip "$name" 2>/dev/null | grep -q "does match" \
    || { echo "$label : le certificat ne couvre pas $name" >&2; return 1; }
  openssl verify -CAfile "$DIR/trust.pem" "$DIR/$label.pem" >/dev/null 2>&1 \
    || { echo "$label : certificat non signé par la chaîne B2S_TLS_CA_FILE" >&2; return 1; }
  chmod 0644 "$DIR/$label.pem"
}

if [ "$SOURCE" = pki ]; then
  CA_FILE="$(env_value B2S_TLS_CA_FILE)"
  [ -n "$CA_FILE" ] && as_root cat "$CA_FILE" > "$DIR/trust.pem" || { echo "B2S_TLS_CA_FILE : la chaîne de l'autorité de l'entreprise, requise (B2S_TLS_SOURCE=pki)" >&2; exit 1; }
  if [ "$(env_value B2S_VALKEY_TLS 0)" = 1 ]; then
    given "$(env_value B2S_VALKEY_TLS_CERT)" "$(env_value B2S_VALKEY_TLS_KEY)" "$API_HOST" valkey
    echo "  Valkey : certificat de l'entreprise, pour $API_HOST"
  fi
else
  b2s_ca
  cp "$B2S_CA_DIR/ca.pem" "$DIR/trust.pem"
  if [ "$(env_value B2S_VALKEY_TLS 0)" = 1 ]; then
    sans=("$(b2s_san "$API_HOST")")
    for address in $(hostname -I 2>/dev/null); do [[ "$address" == *:* ]] || sans+=("IP:$address"); done
    b2s_cert "$DIR" valkey "$API_HOST" "${sans[@]}"
  fi
  sans=("$(b2s_san "$WORKER_HOST")")
  [ -z "$WORKER_IP" ] || [ "$WORKER_IP" = "$WORKER_HOST" ] || sans+=("IP:$WORKER_IP")
  b2s_cert "$DIR" agent "$WORKER_HOST" "${sans[@]}"
fi
chmod 0644 "$DIR/trust.pem"

# The core trusts the agent of the worker with it (check_agent: /etc/b2s/certs/agent-ca.pem)
install -d capsule-runner/certs
cp "$DIR/trust.pem" capsule-runner/certs/agent-ca.pem
chmod 0644 capsule-runner/certs/agent-ca.pem

# Containers and hybrid: Valkey reads its certificate as podman secrets (podman-compose.worker-tls.yml)
if [ "$(deploy_mode)" != native ] && [ "$(env_value B2S_VALKEY_TLS 0)" = 1 ]; then
  cat "$DIR/valkey.pem" | podman secret create --replace b2s_valkey_tls_cert - >/dev/null
  cat "$DIR/valkey.key" | podman secret create --replace b2s_valkey_tls_key - >/dev/null
  cat "$DIR/trust.pem" | podman secret create --replace b2s_valkey_tls_ca - >/dev/null
fi
echo "  certificats du worker prêts ($SOURCE)"
