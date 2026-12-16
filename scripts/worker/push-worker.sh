#!/bin/bash
# Sends the worker (dist/borntoshare-worker, scripts/worker/build-worker.sh) to its server and installs it there: SSH
# with the key of the deployment (installed by the wizard from a password typed once), the account
# B2S_WORKER_SSH_USER running sudo without password. The package goes to a private temporary directory there (0700),
# removed after the installation: it holds the secrets of the worker.
#   scripts/worker/push-worker.sh            install or update
#   scripts/worker/push-worker.sh remove     remove the worker from its server (make uninstall)
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

HOST=$(env_value B2S_WORKER_HOST)
USER_NAME=$(env_value B2S_WORKER_SSH_USER)
[ -n "$HOST" ] && [ -n "$USER_NAME" ] || { echo "B2S_WORKER_HOST et B2S_WORKER_SSH_USER requis dans .env" >&2; exit 1; }
[ -f "$(b2s_ssh_key)" ] || { echo "Clé SSH $(b2s_ssh_key) introuvable : « Vérifier le serveur du worker » dans le wizard (make wizard)" >&2; exit 1; }
mapfile -t OPTIONS < <(b2s_ssh_options)
SSH=(ssh "${OPTIONS[@]}" "$USER_NAME@$HOST")

if [ "${1:-}" = remove ]; then
  "${SSH[@]}" "sudo -n bash -s -- remove" < scripts/worker/install-worker.sh
  exit 0
fi
[ -d dist/borntoshare-worker ] || { echo "dist/borntoshare-worker absent : scripts/worker/build-worker.sh d'abord" >&2; exit 1; }

# The address of this server as the worker sees it: its firewall opens the agent to it only
main_ip=$("${SSH[@]}" 'echo "${SSH_CONNECTION%% *}"')
[[ "$main_ip" =~ ^[0-9a-fA-F.:]+$ ]] || main_ip=""
remote=$("${SSH[@]}" 'mktemp -d /tmp/b2s-worker.XXXXXX')
[[ "$remote" =~ ^/tmp/b2s-worker\.[A-Za-z0-9]+$ ]] || { echo "Répertoire temporaire inattendu sur $HOST" >&2; exit 1; }
echo "  envoi vers $USER_NAME@$HOST:$remote"
tar -C dist/borntoshare-worker -cf - . | "${SSH[@]}" "tar -xf - -C '$remote'"
"${SSH[@]}" "sudo -n '$remote/install-worker.sh' '$main_ip'; rc=\$?; rm -rf '$remote'; exit \$rc"
