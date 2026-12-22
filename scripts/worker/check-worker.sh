#!/bin/bash
# The server of a worker read from this server (« Vérifier le serveur du worker » in the wizard), as
# scripts/web/check-annex.sh reads an annex web server:
#   scripts/worker/check-worker.sh <worker host> <SSH account> <containers|native> [<this server, seen from it>] [<folder>]
#   → JSON on stdout: Podman (containers) or Python 3.14, kinit and smbcacls (native), sudo, time synchronized (Kerberos), port
#   8443 free, the name of this server resolved there; with a folder (the storage of the 5S module: its inventory, its
#   lake), the free space where it is or will be, and SELinux. Also for the servers of the 5S module and its storage.
# With a password typed in the wizard (secrets/.ssh-password), scripts/remote/ssh-setup.sh first installs the key of
# the deployment on the account (and sudo without password when needed); otherwise this script only reads.
set -uo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh
HOST="${1:-}" USER_NAME="${2:-}" MODE="${3:-containers}" API="${4:-}" FOLDER="${5:-}"

answer() {
  python3 - <<'PY'
import datetime, json, os
e = lambda name: os.environ.get(name, "").strip()
out = {"checked_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
       "host": e("HOST"), "user": e("USER_NAME"), "reachable": e("REACHABLE") == "yes", "error": e("ERROR"),
       # The address the name gives on this server: the one SSH tries, and the one of the firewall rules
       "address": e("ADDRESS")}
if out["reachable"]:
    out.update({"hostname": e("R_HOSTNAME"), "memory_mb": int(e("R_MEM") or 0), "cpus": int(e("R_CPUS") or 0), "podman": e("R_PODMAN"), "python": e("R_PYTHON"), "kinit": e("R_KINIT") == "yes", "smbcacls": e("R_SMBCACLS") == "yes",
                "sudo": e("R_SUDO"), "ntp_synchronized": e("R_NTP") == "yes", "port_8443": e("R_PORT"),
                "firewalld": e("R_FIREWALLD") or "inactive", "api": e("R_API"), "addresses": e("R_ADDRESSES"),
                "selinux": e("R_SELINUX")})
    if e("FOLDER"):
        out["folder"] = {"path": e("FOLDER"), "exists": e("R_FOLDER_EXISTS") == "yes", "free_gb": int(e("R_FOLDER_GB") or 0),
                         "on": e("R_FOLDER_ON")}
print(json.dumps(out))
PY
}
fail() { ERROR="$1" REACHABLE=no HOST="$HOST" USER_NAME="$USER_NAME" ADDRESS="${ADDRESS:-}" answer; exit 0; }

[[ "$HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]] || fail "Nom ou adresse du serveur du worker invalide"
[[ "$USER_NAME" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] || fail "Compte SSH invalide"
[[ "$MODE" =~ ^(containers|native)$ ]] || fail "Mode invalide"
[ -z "$API" ] || [[ "$API" =~ ^[A-Za-z0-9.-]{1,253}$ ]] || fail "Nom de ce serveur invalide"
[ -z "$FOLDER" ] || { [[ "$FOLDER" =~ ^/[A-Za-z0-9._/-]{1,200}$ ]] && [[ "$FOLDER" != *..* ]]; } || fail "Dossier invalide"
ADDRESS=$(getent ahostsv4 "$HOST" 2>/dev/null | awk 'NR == 1 {print $1}')
[ -n "$ADDRESS" ] || fail "$HOST : nom inconnu de ce serveur (DNS ou /etc/hosts) ; donner son adresse IP"
setup=$(scripts/remote/ssh-setup.sh "$HOST" "$USER_NAME")
[[ "$setup" == ok* ]] || fail "${setup#error }"

mapfile -t OPTIONS < <(b2s_ssh_options)
remote=$(ssh "${OPTIONS[@]}" "$USER_NAME@$HOST" "bash -s -- '$API' '$FOLDER'" 2>&1 <<'REMOTE'
version_of() { "$@" 2>/dev/null | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }
echo "R_HOSTNAME=$(hostname -f 2>/dev/null || hostname)"
echo "R_MEM=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)"
echo "R_CPUS=$(nproc 2>/dev/null)"
echo "R_PODMAN=$(command -v podman >/dev/null && version_of podman --version)"
for py in python3.14 python3; do
  if command -v "$py" >/dev/null && "$py" -c 'import sys; sys.exit(sys.version_info < (3, 14))' 2>/dev/null; then echo "R_PYTHON=$(version_of "$py" --version)"; break; fi
done
command -v kinit >/dev/null && echo "R_KINIT=yes"
command -v smbcacls >/dev/null && echo "R_SMBCACLS=yes"
echo "R_SUDO=$(sudo -n true 2>/dev/null && echo nopasswd || echo password)"
[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] && echo "R_NTP=yes"
echo "R_PORT=$(ss -Hltn 'sport = :8443' 2>/dev/null | grep -q . && echo used || echo free)"
echo "R_FIREWALLD=$(systemctl is-active firewalld 2>/dev/null | head -1)"
echo "R_ADDRESSES=$(hostname -I 2>/dev/null)"
[ -n "${1:-}" ] && echo "R_API=$({ getent hosts "$1" || getent ahosts "$1"; } 2>/dev/null | awk '{print $1; exit}')"
echo "R_SELINUX=$(getenforce 2>/dev/null || echo Disabled)"
if [ -n "${2:-}" ]; then
  # The folder, or its first parent that exists: the file system it will be on
  at="$2"; [ -d "$at" ] && echo "R_FOLDER_EXISTS=yes"
  while [ ! -d "$at" ] && [ "$at" != / ]; do at=$(dirname "$at"); done
  echo "R_FOLDER_GB=$(df -Pk "$at" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}')"
  echo "R_FOLDER_ON=$(df -P "$at" 2>/dev/null | awk 'NR==2 {print $6}')"
fi
echo "R_DONE=yes"
REMOTE
)
rc=$?
if [ $rc -ne 0 ] || ! grep -q '^R_DONE=yes$' <<<"$remote"; then
  fail "Connexion SSH à $USER_NAME@$HOST impossible : $(grep -v '^R_' <<<"$remote" | tail -1 | cut -c1-200)"
fi
while IFS='=' read -r name value; do
  case "$name" in R_HOSTNAME|R_MEM|R_CPUS|R_PODMAN|R_PYTHON|R_KINIT|R_SMBCACLS|R_SUDO|R_NTP|R_PORT|R_FIREWALLD|R_ADDRESSES|R_API|R_SELINUX|R_FOLDER_EXISTS|R_FOLDER_GB|R_FOLDER_ON) export "$name=$value" ;; esac
done < <(grep -E '^R_[A-Z0-9_]+=' <<<"$remote")
REACHABLE=yes HOST="$HOST" USER_NAME="$USER_NAME" ERROR="" ADDRESS="$ADDRESS" FOLDER="$FOLDER" answer
