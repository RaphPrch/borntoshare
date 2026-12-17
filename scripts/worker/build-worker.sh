#!/bin/bash
# The package of a worker on another server (B2S_WORKER_LOCATION=remote): dist/borntoshare-worker, installed there by
# its install-worker.sh (sent by scripts/worker/push-worker.sh). Made by scripts/deploy.sh after scripts/worker/certs.sh.
# It holds only what the worker needs: its settings, its secrets (the Valkey account of the job queue, the token of
# the worker, INTERNAL_TOKEN for the calls to the core and the proof of its agent), the trust for Valkey and the
# certificate of its agent; never the key of the stored passwords, nor the passwords of the databases.
# containers and hybrid: the image of the worker; native: its code (and the wheels of the offline kit when there is one).
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

OUT=dist/borntoshare-worker
MODE="$(deploy_mode)"
API_HOST="$(env_value B2S_API_HOST)"
TLS="$(env_value B2S_VALKEY_TLS 0)"
VALKEY_PORT="$(valkey_port)"
[ -n "$API_HOST" ] || { echo "B2S_API_HOST (ce serveur, vu du worker) requis dans .env" >&2; exit 1; }
[ -s worker-certs/trust.pem ] || { echo "worker-certs absent : scripts/worker/certs.sh d'abord" >&2; exit 1; }

secret_value() {  # name: the podman secret, or the file of the installation without container
  if [ "$MODE" = native ]; then as_root cat "/etc/borntoshare/secrets/$1"; else podman secret inspect --showsecret --format '{{.SecretData}}' "$1"; fi
}

rm -rf "$OUT"
(umask 077; install -d "$OUT/secrets" "$OUT/certs")
cp scripts/worker/install-worker.sh "$OUT/"
secret_value b2s_valkey_worker > "$OUT/secrets/b2s_valkey_worker"
printf '%s' "$(env_value B2S_TOKEN_CAPSULE)" > "$OUT/secrets/b2s_service_token"
cp worker-certs/trust.pem "$OUT/certs/trust.pem"
if [ "$(env_value B2S_TLS_SOURCE ca)" != pki ]; then
  cp worker-certs/agent.pem "$OUT/certs/agent.pem"
  (umask 077; cp worker-certs/agent.key "$OUT/certs/agent.key")
fi

TARGET_MODE=$([ "$MODE" = native ] && echo native || echo containers)
SECRETS=$([ "$TARGET_MODE" = native ] && echo /etc/borntoshare-worker/secrets || echo /run/secrets)
SCHEME=$([ "$TLS" = 1 ] && echo rediss || echo redis)   # the scheme of the protocol, read by Dramatiq
QUERY=$([ "$TLS" = 1 ] && echo "?ssl_ca_certs=/etc/b2s/certs/valkey-ca.pem" || true)
cat > "$OUT/worker.conf" <<CONF
MODE=$TARGET_MODE
AGENT_CERT=$(env_value B2S_WORKER_TLS_CERT)
AGENT_KEY=$(env_value B2S_WORKER_TLS_KEY)
CONF
# Its environment: no password in it, but INTERNAL_TOKEN (read from the environment by the worker); 0600 there
(umask 077; cat > "$OUT/worker.env" <<ENV
TZ=Europe/Paris
LOG_LEVEL=INFO
LOG_FORMAT=$(env_value LOG_FORMAT text)
INTERNAL_TOKEN=$(env_value INTERNAL_TOKEN)
B2S_SERVICE_TOKEN_FILE=$SECRETS/b2s_service_token
B2S_WORKER_NAME=$(env_value B2S_WORKER_HOST)
CAPSULE_BROKER_URL=$SCHEME://$API_HOST:$VALKEY_PORT/2$QUERY
VALKEY_USERNAME=b2s_worker
VALKEY_PASSWORD_FILE=$SECRETS/b2s_valkey_worker
CORE_URL=http://$API_HOST:$(env_value B2S_CORE_PORT 8102)
RUNNER_MAX_SCOPE=$(env_value RUNNER_MAX_SCOPE write)
ENV
)

if [ "$TARGET_MODE" = containers ]; then
  podman image exists localhost/b2s-capsule-runner:latest || scripts/images.sh build capsule-runner
  podman save localhost/b2s-capsule-runner:latest | gzip -1 > "$OUT/image.tar.gz"
else
  install -d "$OUT/app/code"
  cp -r capsule-runner/app capsule-runner/requirements.txt capsule-runner/requirements-kerberos.txt "$OUT/app/code/"
  cp -r shared/b2s_common "$OUT/app/code/b2s_common"
  find "$OUT/app/code" -name '__pycache__' -prune -exec rm -rf {} +
  find "$OUT/app/code" -type d -name tests -prune -exec rm -rf {} +
  if offline_kit; then
    cp -r offline/wheels "$OUT/app/wheels"
    [ -f offline/PYTHON ] && cp offline/PYTHON "$OUT/app/wheels/PYTHON"
    # The EL of these wheels, and the Kerberos wheels built for the other EL versions (a worker on such a server)
    sed -n 's/^el=//p' offline/MANIFEST 2>/dev/null > "$OUT/app/wheels/EL"
    for other in offline/wheels-el*; do [ -d "$other" ] && cp -r "$other" "$OUT/app/"; done
  fi
fi
echo "  paquet du worker : $OUT ($TARGET_MODE)"
