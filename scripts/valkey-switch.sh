#!/bin/bash
# Once, by make deploy: an installation of before, under the names of Redis, takes those of Valkey. Its job queue and
# sessions start empty (nothing is carried over: Valkey does not read the files of Redis 8, sessions to open again);
# its passwords and certificates are made again by the deployment, the remote worker gets them with its package.
# Nothing happens when nothing of before is there.
set -uo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

said=""
say() { [ -n "$said" ] || echo "Valkey : reprise d'une installation sous les noms de Redis"; said=1; echo "  $1"; }
gone() { say "$1 retiré"; }
gone_f() { say "$1 retirée"; }

# .env: the keys of before (a password of the very first installations is made again), and the comments copied from
# .env.example then
if grep -qE '^(B2S_REDIS_|REDIS_PASSWORD=)' .env 2>/dev/null; then
  sed -i -e 's/^B2S_REDIS_/B2S_VALKEY_/' -e '/^REDIS_PASSWORD=/d' .env
  say ".env : clés B2S_REDIS_* renommées B2S_VALKEY_*"
fi
if grep -qiE '^#.*redis' .env 2>/dev/null; then
  sed -i -e '/^#/{s/B2S_REDIS_/B2S_VALKEY_/g;s/b2s_redis/b2s_valkey/g;s/Redis/Valkey/g}' .env
  say ".env : commentaires mis à jour"
fi
# The certificate of before for the worker (scripts/worker/certs.sh makes the new one) and the secrets kept in files
for file in worker-certs/redis.pem worker-certs/redis.key secrets/b2s_redis secrets/b2s_redis_worker; do
  [ -e "$file" ] && rm -f "$file" && gone "$file"
done

if [ "$(deploy_mode)" = native ]; then
  if [ -e /etc/systemd/system/b2s-redis.service ]; then
    as_root systemctl disable --now b2s-redis.service >/dev/null 2>&1 || true
    as_root rm -f /etc/systemd/system/b2s-redis.service
    as_root systemctl daemon-reload
    gone_f "unité b2s-redis"
  fi
  for path in /etc/borntoshare/redis.conf /etc/borntoshare/redis.users.acl /etc/borntoshare/redis-tls \
    /etc/borntoshare/secrets/b2s_redis /etc/borntoshare/secrets/b2s_redis_worker /var/lib/borntoshare/redis; do
    as_root test -e "$path" && as_root rm -rf "$path" && gone "$path"
  done
  if command -v semanage >/dev/null 2>&1 && as_root semanage fcontext -l 2>/dev/null | grep -qF '/var/lib/borntoshare/redis(/.*)?'; then
    as_root semanage fcontext -d '/var/lib/borntoshare/redis(/.*)?' 2>/dev/null && gone "type SELinux de /var/lib/borntoshare/redis"
  fi
else
  if podman container exists redis; then
    podman rm -f -t 30 redis >/dev/null && gone "conteneur redis"
  fi
  podman volume exists b2s-redis-data && podman volume rm b2s-redis-data >/dev/null && gone "volume b2s-redis-data"
  for secret in b2s_redis b2s_redis_worker b2s_redis_tls_cert b2s_redis_tls_key b2s_redis_tls_ca; do
    podman secret exists "$secret" && podman secret rm "$secret" >/dev/null && gone "secret $secret"
  done
fi
exit 0
