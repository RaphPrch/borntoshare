#!/bin/bash
# The annex web server read from this server, as scripts/host-check.sh reads this one: what it offers to publish the
# interface (Node.js 26+, httpd, mod_ssl, sudo without password for the SSH account, SELinux, firewalld, port 443).
#   scripts/web/check-annex.sh <annex host> <SSH account>   → JSON on stdout
#     [<published name> <certificate> <its key> <IP of the annex> <this server, seen from the annex>]
#   the second part (screen « Réseau entre serveurs »): certificate and key there, together, valid for the published
#   name and not expired; the IP given is one of the annex; the annex resolves the name of this server.
# SSH with the key of the deployment (b2s_ssh_key), the same options as scripts/web/push-web.sh. With a password typed
# in the wizard (secrets/.ssh-password), scripts/remote/ssh-setup.sh first installs that key on the account (and sudo
# without password when needed); otherwise this script only reads: it changes nothing on the annex.
set -uo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh
HOST="${1:-}" USER_NAME="${2:-}"
NAME="${3:-}" CERT="${4:-}" CERT_KEY="${5:-}" IP="${6:-}" API="${7:-}"
KEY="$(b2s_ssh_key)"

# The answer, as JSON: the values go through the environment, never pasted into code
answer() {
  python3 - <<'PY'
import datetime, json, os
e = lambda name: os.environ.get(name, "").strip()
out = {"checked_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
       "host": e("HOST"), "user": e("USER_NAME"), "reachable": e("REACHABLE") == "yes", "error": e("ERROR"),
       # The address the name gives on this server: the one SSH tries, and the one of the firewall rules
       "address": e("ADDRESS")}
if out["reachable"]:
    out.update({"hostname": e("R_HOSTNAME"), "memory_mb": int(e("R_MEM") or 0), "cpus": int(e("R_CPUS") or 0), "node": e("R_NODE"), "httpd": e("R_HTTPD"), "mod_ssl": e("R_MOD_SSL") == "yes",
                "sudo": e("R_SUDO"), "selinux": e("R_SELINUX") or "Disabled", "httpd_can_network_connect": e("R_HTTPD_NET"),
                "firewalld": e("R_FIREWALLD") or "inactive", "port_443": e("R_PORT_443")})
    if e("NAME"):
        out["network"] = {"cert": e("R_CERT"), "key": e("R_KEY"), "pair": e("R_PAIR") == "yes", "name": e("R_CERT_NAME") == "yes",
                          "valid": e("R_CERT_VALID") == "yes", "expires": e("R_CERT_END"), "ip": e("R_IP") == "yes",
                          "addresses": e("R_ADDRESSES"), "api": e("R_API")}
print(json.dumps(out))
PY
}
fail() { ERROR="$1" REACHABLE=no HOST="$HOST" USER_NAME="$USER_NAME" ADDRESS="${ADDRESS:-}" answer; exit 0; }

[[ "$HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]] || fail "Nom ou adresse du serveur annexe invalide"
[[ "$USER_NAME" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] && [ "$USER_NAME" != root ] || fail "Compte SSH invalide (root refusé)"
command -v ssh >/dev/null || fail "Client SSH absent sur ce serveur (dnf install openssh-clients)"
ADDRESS=$(getent ahostsv4 "$HOST" 2>/dev/null | awk 'NR == 1 {print $1}')
[ -n "$ADDRESS" ] || fail "$HOST : nom inconnu de ce serveur (DNS ou /etc/hosts) ; donner son adresse IP"
# The access, from the password typed once (then removed), or the key already there
setup=$(scripts/remote/ssh-setup.sh "$HOST" "$USER_NAME")
[[ "$setup" == ok* ]] || fail "${setup#error }"
[ -f "$KEY" ] || fail "Clé SSH $KEY introuvable sur ce serveur"
# The second part: only checked values reach the command line of the annex
if [ -n "$NAME" ]; then
  [[ "$NAME" =~ ^[A-Za-z0-9.-]{1,253}$ && "$API" =~ ^[A-Za-z0-9.-]{1,253}$ ]] || fail "Nom publié ou nom de ce serveur invalide"
  # Without certificate (HTTP, HTTPS set later): nothing to read there
  if [ -n "$CERT$CERT_KEY" ]; then
    [[ "$CERT" =~ ^/[A-Za-z0-9._/-]{1,250}$ && "$CERT_KEY" =~ ^/[A-Za-z0-9._/-]{1,250}$ ]] || fail "Chemin du certificat ou de la clé invalide"
  fi
  [[ "$IP" =~ ^[0-9a-fA-F.:]{3,45}$ ]] || fail "Adresse IP invalide"
fi

# On the annex: KEY=VALUE lines only
mapfile -t OPTIONS < <(b2s_ssh_options)
remote=$(ssh "${OPTIONS[@]}" "$USER_NAME@$HOST" \
  "bash -s -- '$NAME' '$CERT' '$CERT_KEY' '$IP' '$API'" 2>&1 <<'REMOTE'
version_of() { "$@" 2>/dev/null | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }
has() { command -v "$1" >/dev/null 2>&1; }
echo "R_HOSTNAME=$(hostname -f 2>/dev/null || hostname)"
echo "R_MEM=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)"
echo "R_CPUS=$(nproc 2>/dev/null)"
echo "R_NODE=$(has node && version_of node --version)"
echo "R_HTTPD=$( (has httpd && version_of httpd -v) || ( [ -x /usr/sbin/httpd ] && version_of /usr/sbin/httpd -v) )"
echo "R_MOD_SSL=$( [ -e /etc/httpd/conf.modules.d/00-ssl.conf ] && echo yes)"
echo "R_SUDO=$(sudo -n true 2>/dev/null && echo nopasswd || echo password)"
echo "R_SELINUX=$(getenforce 2>/dev/null || echo Disabled)"
echo "R_HTTPD_NET=$(getsebool httpd_can_network_connect 2>/dev/null | awk '{print $3}')"
echo "R_FIREWALLD=$(systemctl is-active firewalld 2>/dev/null | head -1)"
echo "R_PORT_443=$(ss -Hltn 'sport = :443' 2>/dev/null | grep -q . && echo used || echo free)"
if [ -n "${1:-}" ] && [ -z "${2:-}" ]; then
  echo "R_CERT=none"; echo "R_KEY=none"
fi
if [ -n "${1:-}" ] && [ -n "${2:-}" ]; then
  # The key is often readable by root only: read through sudo -n (asked of the SSH account anyway)
  as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo -n "$@"; fi; }
  echo "R_CERT=$(as_root test -r "$2" 2>/dev/null && echo present || echo absent)"
  echo "R_KEY=$(as_root test -r "$3" 2>/dev/null && echo present || echo absent)"
  cert_pub=$(as_root openssl x509 -in "$2" -noout -pubkey 2>/dev/null | sha256sum)
  key_pub=$(as_root openssl pkey -in "$3" -pubout 2>/dev/null | sha256sum)
  [ -n "$cert_pub" ] && [ "$cert_pub" = "$key_pub" ] && [ "$cert_pub" != "$(printf '' | sha256sum)" ] && echo "R_PAIR=yes"
  as_root openssl x509 -in "$2" -noout -checkhost "$1" 2>/dev/null | grep -q "does match" && echo "R_CERT_NAME=yes"
  as_root openssl x509 -in "$2" -noout -checkend 0 >/dev/null 2>&1 && echo "R_CERT_VALID=yes"
  echo "R_CERT_END=$(as_root openssl x509 -in "$2" -noout -enddate 2>/dev/null | cut -d= -f2)"
fi
if [ -n "${1:-}" ]; then
  addresses=$(hostname -I 2>/dev/null)
  echo "R_ADDRESSES=$addresses"
  case " $addresses " in *" $4 "*) echo "R_IP=yes" ;; esac
  echo "R_API=$(getent hosts "$5" 2>/dev/null | awk '{print $1; exit}')"
fi
echo "R_DONE=yes"
REMOTE
)
rc=$?
if [ $rc -ne 0 ] || ! grep -q '^R_DONE=yes$' <<<"$remote"; then
  fail "Connexion SSH à $USER_NAME@$HOST impossible : $(grep -v '^R_' <<<"$remote" | tail -1 | cut -c1-200)"
fi
while IFS='=' read -r name value; do
  case "$name" in R_HOSTNAME|R_MEM|R_CPUS|R_NODE|R_HTTPD|R_MOD_SSL|R_SUDO|R_SELINUX|R_HTTPD_NET|R_FIREWALLD|R_PORT_443|R_CERT|R_KEY|R_PAIR|R_CERT_NAME|R_CERT_VALID|R_CERT_END|R_ADDRESSES|R_IP|R_API)
    export "$name=$value" ;; esac
done < <(grep -E '^R_[A-Z0-9_]+=' <<<"$remote")
REACHABLE=yes HOST="$HOST" USER_NAME="$USER_NAME" ERROR="" NAME="$NAME" ADDRESS="$ADDRESS" answer
