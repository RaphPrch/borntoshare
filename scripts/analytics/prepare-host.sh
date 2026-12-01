#!/bin/bash
# Once, as root, on the server that keeps the 5S inventory in DuckDB (the database server): the account make deploy
# uses to run the fives-analytics container there, without sudo (rootless Podman, its own systemd units).
#   prepare-host.sh "<public key of make deploy>" <address of the BornToShare server> [port, 8460]
# Then, on the BornToShare server, in .env: B2S_ANALYTICS_HOST, B2S_ANALYTICS_SSH_USER=b2s-deploy,
# B2S_ANALYTICS_SSH_KEY (docs/module-5s.md).
set -euo pipefail
KEY="${1:?clé publique de make deploy (contenu du fichier .pub)}"
APP="${2:?adresse IP du serveur BornToShare}"
PORT="${3:-8460}"
USER_NAME=b2s-deploy
[ "$(id -u)" -eq 0 ] || { echo "À lancer en root sur le serveur de la base" >&2; exit 1; }
[[ "$KEY" == ssh-ed25519\ * || "$KEY" == ssh-rsa\ * ]] || { echo "Clé publique SSH attendue (ssh-ed25519 …)" >&2; exit 1; }
[[ "$APP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "Adresse IPv4 attendue pour le serveur BornToShare : $APP" >&2; exit 1; }

command -v podman >/dev/null || dnf install -y podman
# The account: rootless Podman (subuid/subgid given by useradd), its units run without a session (linger)
id "$USER_NAME" >/dev/null 2>&1 || useradd -m -s /bin/bash -c "BornToShare : analyse 5S (DuckDB)" "$USER_NAME"
grep -q "^$USER_NAME:" /etc/subuid || usermod --add-subuids 200000-265535 --add-subgids 200000-265535 "$USER_NAME"
loginctl enable-linger "$USER_NAME"
HOME_DIR="$(getent passwd "$USER_NAME" | cut -d: -f6)"
install -d -m 700 -o "$USER_NAME" -g "$USER_NAME" "$HOME_DIR/.ssh"
touch "$HOME_DIR/.ssh/authorized_keys"
grep -qxF "$KEY" "$HOME_DIR/.ssh/authorized_keys" || echo "$KEY" >> "$HOME_DIR/.ssh/authorized_keys"
chown "$USER_NAME:$USER_NAME" "$HOME_DIR/.ssh/authorized_keys"; chmod 600 "$HOME_DIR/.ssh/authorized_keys"
restorecon -R "$HOME_DIR/.ssh" 2>/dev/null || true

# The port of the service, open to the BornToShare server only (no reload: it would drop the rules of root Podman)
if systemctl is-active -q firewalld; then
  RULE="rule family=ipv4 source address=$APP port port=$PORT protocol=tcp accept"
  firewall-cmd -q --query-rich-rule="$RULE" || firewall-cmd -q --add-rich-rule="$RULE"
  firewall-cmd -q --permanent --query-rich-rule="$RULE" || firewall-cmd -q --permanent --add-rich-rule="$RULE"
fi
echo "Prêt : $USER_NAME (Podman sans root, linger), port $PORT ouvert à $APP seulement."
