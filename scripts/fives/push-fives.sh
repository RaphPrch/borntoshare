#!/bin/bash
# Sends the 5S module (dist/borntoshare-fives, scripts/fives/build-fives.sh) to its server and installs it there: SSH
# with the key of the deployment (installed by the wizard from a password typed once), the account
# B2S_FIVES_SSH_USER running sudo without password. The package goes to a private temporary directory there (0700),
# removed after the installation: it holds the secrets of the module.
#   scripts/fives/push-fives.sh            install or update
#   scripts/fives/push-fives.sh remove     remove the module from its server (make uninstall)
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

HOST=$(env_value B2S_FIVES_HOST)
USER_NAME=$(env_value B2S_FIVES_SSH_USER)
[ -n "$HOST" ] && [ -n "$USER_NAME" ] || { echo "B2S_FIVES_HOST et B2S_FIVES_SSH_USER requis dans .env" >&2; exit 1; }
[ -f "$(b2s_ssh_key)" ] || { echo "Clé SSH $(b2s_ssh_key) introuvable : « Vérifier le serveur du module 5S » dans le wizard (make wizard)" >&2; exit 1; }
mapfile -t OPTIONS < <(b2s_ssh_options)
SSH=(ssh "${OPTIONS[@]}" "$USER_NAME@$HOST")

if [ "${1:-}" = remove ]; then
  "${SSH[@]}" "sudo -n bash -s -- remove" < scripts/fives/install-fives.sh
  exit 0
fi
[ -d dist/borntoshare-fives ] || { echo "dist/borntoshare-fives absent : scripts/fives/build-fives.sh d'abord" >&2; exit 1; }

# This server, as that one sees it: its firewall opens the module to it (and to the annex, already in fives.conf)
main_ip=$("${SSH[@]}" 'echo "${SSH_CONNECTION%% *}"')
[[ "$main_ip" =~ ^[0-9a-fA-F.:]+$ ]] && sed -i "s/^CALLERS=/CALLERS=$main_ip /" dist/borntoshare-fives/fives.conf
remote=$("${SSH[@]}" 'mktemp -d /tmp/b2s-fives.XXXXXX')
[[ "$remote" =~ ^/tmp/b2s-fives\.[A-Za-z0-9]+$ ]] || { echo "Répertoire temporaire inattendu sur $HOST" >&2; exit 1; }
echo "  envoi vers $USER_NAME@$HOST:$remote"
tar -C dist/borntoshare-fives -cf - . | "${SSH[@]}" "tar -xf - -C '$remote'"
"${SSH[@]}" "sudo -n '$remote/install-fives.sh'; rc=\$?; rm -rf '$remote'; exit \$rc"
