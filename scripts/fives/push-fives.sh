#!/bin/bash
# Sends a package of the 5S module (dist/borntoshare-<role>, scripts/fives/build-fives.sh) to its server and installs
# it there: SSH with the key of the deployment (installed by the wizard from a password typed once), the account of
# that server running sudo without password. The package goes to a private temporary directory there (0700), removed
# after the installation: it holds the secrets of the module.
#   scripts/fives/push-fives.sh [fives|analytics|lake]          install or update (fives: the module, B2S_FIVES_HOST;
#                                                               analytics: its inventory, B2S_ANALYTICS_HOST; lake: its
#                                                               Parquet lake, B2S_LAKE_HOST)
#   scripts/fives/push-fives.sh [fives|analytics|lake] remove   remove that part from its server (make uninstall)
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

ROLE=fives
[[ "${1:-}" =~ ^(fives|analytics|lake)$ ]] && { ROLE=$1; shift; }
case "$ROLE" in
  fives) HOST=$(env_value B2S_FIVES_HOST); USER_NAME=$(env_value B2S_FIVES_SSH_USER); WHAT="du module 5S"; UNITS="b2s-fives-analytics b2s-fives b2s-fives-scanner" ;;
  analytics) HOST=$(env_value B2S_ANALYTICS_HOST); USER_NAME=$(env_value B2S_ANALYTICS_SSH_USER); WHAT="de l'inventaire 5S"; UNITS="b2s-fives-analytics" ;;
  lake) HOST=$(env_value B2S_LAKE_HOST); USER_NAME=$(env_value B2S_LAKE_SSH_USER); WHAT="du lac Parquet"; UNITS="b2s-lake" ;;
esac
[ -n "$HOST" ] && [ -n "$USER_NAME" ] || { echo "Serveur et compte SSH $WHAT requis dans .env" >&2; exit 1; }
[ -f "$(b2s_ssh_key)" ] || { echo "Clé SSH $(b2s_ssh_key) introuvable : « Vérifier le serveur $WHAT » dans le wizard (make wizard)" >&2; exit 1; }
mapfile -t OPTIONS < <(b2s_ssh_options)
SSH=(ssh "${OPTIONS[@]}" "$USER_NAME@$HOST")

if [ "${1:-}" = remove ]; then
  # shellcheck disable=SC2086
  "${SSH[@]}" "sudo -n bash -s -- remove $UNITS" < scripts/fives/install-fives.sh
  exit 0
fi
PKG=dist/borntoshare-$ROLE
[ -d "$PKG" ] || { echo "$PKG absent : scripts/fives/build-fives.sh $ROLE d'abord" >&2; exit 1; }

# This server, as that one sees it: its firewall opens the role to it when it calls it (the module, with the core)
if grep -qx 'SELF_CALLER=yes' "$PKG/fives.conf"; then
  main_ip=$("${SSH[@]}" 'echo "${SSH_CONNECTION%% *}"')
  [[ "$main_ip" =~ ^[0-9a-fA-F.:]+$ ]] && sed -i "s/^CALLERS=/CALLERS=$main_ip /" "$PKG/fives.conf"
fi
remote=$("${SSH[@]}" 'mktemp -d /tmp/b2s-fives.XXXXXX')
[[ "$remote" =~ ^/tmp/b2s-fives\.[A-Za-z0-9]+$ ]] || { echo "Répertoire temporaire inattendu sur $HOST" >&2; exit 1; }
echo "  envoi vers $USER_NAME@$HOST:$remote"
tar -C "$PKG" -cf - . | "${SSH[@]}" "tar -xf - -C '$remote'"
"${SSH[@]}" "sudo -n '$remote/install-fives.sh'; rc=\$?; rm -rf '$remote'; exit \$rc"
