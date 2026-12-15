#!/bin/bash
# The server of BornToShare read from the server of the wizard, when they are two (B2S_CORE_LOCATION=remote: the wizard
# runs on a workstation or a pilot server and installs authentication, core and Redis on another one):
#   scripts/remote/check-core.sh <server> <SSH account>      → JSON on stdout, with the keys of scripts/host-check.sh
# With a password typed in the wizard (secrets/.ssh-password), scripts/remote/ssh-setup.sh first installs the key of
# the deployment on the account (and sudo without password when needed); otherwise this script only reads.
set -uo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh
HOST="${1:-}" USER_NAME="${2:-}"

answer() {
  python3 - <<'PY'
import datetime, json, os
e = lambda name: os.environ.get(name, "").strip()
out = {"checked_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
       "host": e("HOST"), "user": e("USER_NAME"), "reachable": e("REACHABLE") == "yes", "error": e("ERROR"), "address": e("ADDRESS")}
if out["reachable"]:
    out.update({"hostname": e("R_HOSTNAME"), "addresses": e("R_ADDRESSES").split(), "podman": e("R_PODMAN"), "podman_compose": e("R_COMPOSE"),
                "python": (e("R_PYTHONS").split() or [""])[0], "pythons": e("R_PYTHONS").split(), "node": e("R_NODE"), "httpd": e("R_HTTPD"), "mod_ssl": e("R_MOD_SSL") == "yes", "redis": e("R_REDIS"),
                "firewalld": e("R_FIREWALLD") or "inactive", "selinux": e("R_SELINUX") or "Disabled", "httpd_can_network_connect": e("R_HTTPD_NET"),
                "sudo": e("R_SUDO"), "disk_free_gb": int(e("R_DISK") or 0), "memory_mb": int(e("R_MEM") or 0), "cpus": int(e("R_CPUS") or 0),
                "port_frontend": e("R_PORT_3000"), "port_443": e("R_PORT_443"), "ntp_synchronized": {"yes": True, "no": False}.get(e("R_NTP")),
                "el": e("R_EL"), "kinit": e("R_KINIT") == "yes"})
print(json.dumps(out))
PY
}
fail() { ERROR="$1" REACHABLE=no HOST="$HOST" USER_NAME="$USER_NAME" ADDRESS="${ADDRESS:-}" answer; exit 0; }

[[ "$HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]] || fail "Nom ou adresse du serveur BornToShare invalide"
[[ "$USER_NAME" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] && [ "$USER_NAME" != root ] || fail "Compte SSH invalide (root refusé)"
ADDRESS=$(getent ahostsv4 "$HOST" 2>/dev/null | awk 'NR == 1 {print $1}')
[ -n "$ADDRESS" ] || fail "$HOST : nom inconnu de ce serveur (DNS ou /etc/hosts) ; donner son adresse IP"
setup=$(scripts/remote/ssh-setup.sh "$HOST" "$USER_NAME")
[[ "$setup" == ok* ]] || fail "${setup#error }"

mapfile -t OPTIONS < <(b2s_ssh_options)
remote=$(ssh "${OPTIONS[@]}" "$USER_NAME@$HOST" "bash -s" 2>&1 <<'REMOTE'
version_of() { "$@" 2>/dev/null | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }
has() { command -v "$1" >/dev/null 2>&1; }
port_free() { ! ss -Hltn "sport = :$1" 2>/dev/null | grep -q .; }
echo "R_HOSTNAME=$(hostname -f 2>/dev/null || hostname)"
echo "R_ADDRESSES=$(hostname -I 2>/dev/null)"
echo "R_EL=$(rpm -E %rhel 2>/dev/null)"
echo "R_PODMAN=$(has podman && version_of podman --version)"
echo "R_COMPOSE=$(has podman-compose && version_of podman-compose --version)"
# Every Python 3.12+ there: the offline kit needs the one its wheels were built for
pys=""; for py in python3.14 python3.13 python3.12; do has "$py" && pys="$pys $(version_of "$py" --version)"; done
echo "R_PYTHONS=${pys# }"
echo "R_NODE=$(has node && version_of node --version)"
echo "R_HTTPD=$( (has httpd && version_of httpd -v) || ([ -x /usr/sbin/httpd ] && version_of /usr/sbin/httpd -v) )"
[ -e /etc/httpd/conf.modules.d/00-ssl.conf ] || [ -e /usr/lib64/httpd/modules/mod_ssl.so ] && echo "R_MOD_SSL=yes"
echo "R_REDIS=$( (has redis-server && version_of redis-server --version) || (has valkey-server && version_of valkey-server --version) )"
has kinit && echo "R_KINIT=yes"
echo "R_FIREWALLD=$(systemctl is-active firewalld 2>/dev/null | head -1)"
echo "R_SELINUX=$(getenforce 2>/dev/null || echo Disabled)"
echo "R_HTTPD_NET=$(getsebool httpd_can_network_connect 2>/dev/null | awk '{print $3}')"
echo "R_SUDO=$(sudo -n true 2>/dev/null && echo nopasswd || echo password)"
echo "R_DISK=$(df -Pk /opt 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}')"
echo "R_MEM=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)"
echo "R_CPUS=$(nproc 2>/dev/null)"
echo "R_PORT_3000=$(port_free 3000 && echo free || echo used)"
echo "R_PORT_443=$(port_free 443 && echo free || echo used)"
echo "R_NTP=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)"
echo "R_DONE=yes"
REMOTE
)
rc=$?
if [ $rc -ne 0 ] || ! grep -q '^R_DONE=yes$' <<<"$remote"; then
  fail "Connexion SSH à $USER_NAME@$HOST impossible : $(grep -v '^R_' <<<"$remote" | tail -1 | cut -c1-200)"
fi
while IFS='=' read -r name value; do
  case "$name" in R_HOSTNAME|R_ADDRESSES|R_EL|R_PODMAN|R_COMPOSE|R_PYTHONS|R_NODE|R_HTTPD|R_MOD_SSL|R_REDIS|R_KINIT|R_FIREWALLD|R_SELINUX|R_HTTPD_NET|R_SUDO|R_DISK|R_MEM|R_CPUS|R_PORT_3000|R_PORT_443|R_NTP)
    export "$name=$value" ;; esac
done < <(grep -E '^R_[A-Z0-9_]+=' <<<"$remote")
REACHABLE=yes HOST="$HOST" USER_NAME="$USER_NAME" ERROR="" ADDRESS="$ADDRESS" answer
