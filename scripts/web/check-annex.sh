#!/bin/bash
# The annex web server read from this server, as scripts/host-check.sh reads this one: what it offers to publish the
# interface (Node.js 26+, httpd, mod_ssl, sudo without password for the SSH account, SELinux, firewalld, port 443).
#   scripts/web/check-annex.sh <annex host> <SSH account> <key on this server>   → JSON on stdout
# SSH with the key of the deployment only (never a password), the same options as scripts/web/push-web.sh. Reads
# only: installs nothing, changes nothing on the annex.
set -uo pipefail
HOST="${1:-}" USER_NAME="${2:-}" KEY="${3:-}"
KEY="${KEY/#\~/$HOME}"

# The answer, as JSON: the values go through the environment, never pasted into code
answer() {
  python3 - <<'PY'
import datetime, json, os
e = lambda name: os.environ.get(name, "").strip()
out = {"checked_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
       "host": e("HOST"), "user": e("USER_NAME"), "reachable": e("REACHABLE") == "yes", "error": e("ERROR")}
if out["reachable"]:
    out.update({"hostname": e("R_HOSTNAME"), "node": e("R_NODE"), "httpd": e("R_HTTPD"), "mod_ssl": e("R_MOD_SSL") == "yes",
                "sudo": e("R_SUDO"), "selinux": e("R_SELINUX") or "Disabled", "httpd_can_network_connect": e("R_HTTPD_NET"),
                "firewalld": e("R_FIREWALLD") or "inactive", "port_443": e("R_PORT_443")})
print(json.dumps(out))
PY
}
fail() { ERROR="$1" REACHABLE=no HOST="$HOST" USER_NAME="$USER_NAME" answer; exit 0; }

[[ "$HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]] || fail "Nom ou adresse du serveur annexe invalide"
[[ "$USER_NAME" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] && [ "$USER_NAME" != root ] || fail "Compte SSH invalide (root refusé)"
command -v ssh >/dev/null || fail "Client SSH absent sur ce serveur (dnf install openssh-clients)"
[ -f "$KEY" ] || fail "Clé SSH $KEY introuvable sur ce serveur"

# On the annex: KEY=VALUE lines only
remote=$(ssh -i "$KEY" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "$USER_NAME@$HOST" 'bash -s' 2>&1 <<'REMOTE'
version_of() { "$@" 2>/dev/null | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }
has() { command -v "$1" >/dev/null 2>&1; }
echo "R_HOSTNAME=$(hostname -f 2>/dev/null || hostname)"
echo "R_NODE=$(has node && version_of node --version)"
echo "R_HTTPD=$( (has httpd && version_of httpd -v) || ( [ -x /usr/sbin/httpd ] && version_of /usr/sbin/httpd -v) )"
echo "R_MOD_SSL=$( [ -e /etc/httpd/conf.modules.d/00-ssl.conf ] && echo yes)"
echo "R_SUDO=$(sudo -n true 2>/dev/null && echo nopasswd || echo password)"
echo "R_SELINUX=$(getenforce 2>/dev/null || echo Disabled)"
echo "R_HTTPD_NET=$(getsebool httpd_can_network_connect 2>/dev/null | awk '{print $3}')"
echo "R_FIREWALLD=$(systemctl is-active firewalld 2>/dev/null | head -1)"
echo "R_PORT_443=$(ss -Hltn 'sport = :443' 2>/dev/null | grep -q . && echo used || echo free)"
echo "R_DONE=yes"
REMOTE
)
rc=$?
if [ $rc -ne 0 ] || ! grep -q '^R_DONE=yes$' <<<"$remote"; then
  fail "Connexion SSH à $USER_NAME@$HOST impossible : $(grep -v '^R_' <<<"$remote" | tail -1 | cut -c1-200)"
fi
while IFS='=' read -r name value; do
  case "$name" in R_HOSTNAME|R_NODE|R_HTTPD|R_MOD_SSL|R_SUDO|R_SELINUX|R_HTTPD_NET|R_FIREWALLD|R_PORT_443) export "$name=$value" ;; esac
done < <(grep -E '^R_[A-Z0-9_]+=' <<<"$remote")
REACHABLE=yes HOST="$HOST" USER_NAME="$USER_NAME" ERROR="" answer
