#!/bin/bash
# What this server offers for each way to install, read before the wizard opens (make wizard, make wizard-check):
# written to secrets/.host-check.json, shown by the step « Prérequis » of the wizard. Reads only: installs nothing, changes nothing, never prints a password.
set -uo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
install -d -m 700 secrets

version_of() { "$@" 2>/dev/null | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }
has() { command -v "$1" >/dev/null 2>&1; }

PODMAN=$(has podman && version_of podman --version)
COMPOSE=$(has podman-compose && version_of podman-compose --version)
# Containers and hybrid: Podman able to carry the services (the wizard itself never runs in a container). Docker is not
# supported (podman-docker, the docker command of Podman, is not Docker)
DOCKER=$(has docker && ! docker --version 2>/dev/null | grep -qi podman && version_of docker --version)
PODMAN_INFO=""; PODMAN_ROOTLESS=""; CGROUPS=""; NET_BACKEND=""; STORAGE=""; STORAGE_GB=""; SUBIDS=""; LINGER=""; CONTAINER_SELINUX=""
if [ -n "$PODMAN" ]; then
  if info=$(timeout 30 podman info --format '{{.Host.Security.Rootless}}|{{.Host.CgroupsVersion}}|{{.Host.NetworkBackend}}|{{.Store.GraphDriverName}}|{{.Store.GraphRoot}}' 2>/dev/null); then
    PODMAN_INFO=yes
    IFS='|' read -r PODMAN_ROOTLESS CGROUPS NET_BACKEND STORAGE graphroot <<<"$info"
    STORAGE_GB=$(df -Pk "$graphroot" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}')
  else
    PODMAN_INFO=$(timeout 30 podman info 2>&1 >/dev/null | tail -1 | cut -c1-200)
    PODMAN_INFO=${PODMAN_INFO:-podman info en échec}
  fi
  # Rootless: sub-UIDs and sub-GIDs of the account, and linger (its services stay up after its last session)
  if [ "$(id -u)" != 0 ]; then
    grep -q "^$(id -un):" /etc/subuid 2>/dev/null && grep -q "^$(id -un):" /etc/subgid 2>/dev/null && SUBIDS=yes || SUBIDS=no
    LINGER=$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || true)
  fi
  CONTAINER_SELINUX=$(rpm -q container-selinux >/dev/null 2>&1 && echo yes)
fi
# The Python of the environments of the services (with the kit: the version of its wheels), as the deployment picks it
PYTHON_BIN=$(python_for_venv 2>/dev/null || true)
PYTHON=$( [ -n "$PYTHON_BIN" ] && version_of "$PYTHON_BIN" --version )
PYTHON_ANY=$(has python3 && version_of python3 --version)
NODE=$(has node && version_of node --version)
# Native: the interface is built here with npm (the package of the nodejs:26 module, not always installed with node)
NPM=$(has npm && version_of npm --version)
HTTPD=$( (has httpd && version_of httpd -v) || true)
MOD_SSL=$( [ -e /etc/httpd/conf.modules.d/00-ssl.conf ] || [ -e /usr/lib64/httpd/modules/mod_ssl.so ] && echo yes)
# Redis, or Valkey (EL 10: the same protocol and configuration)
REDIS=$( (has redis-server && version_of redis-server --version) || (has valkey-server && version_of valkey-server --version) || true)
PG_CLIENT=$( (has pg_dump && version_of pg_dump --version) || true)
FIREWALLD=$(systemctl is-active firewalld 2>/dev/null | head -1)
SELINUX=$(getenforce 2>/dev/null || echo Disabled)
HTTPD_NET=$(getsebool httpd_can_network_connect 2>/dev/null | awk '{print $3}')
SUDO=$( [ "$(id -u)" = 0 ] && echo root || (sudo -n true 2>/dev/null && echo nopasswd) || echo password)
DISK_GB=$(df -Pk . | awk 'NR==2 {printf "%d", $4/1024/1024}')
# Memory (MB) and processors: the wizard compares them with what this server will carry
MEM_MB=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
CPUS=$(nproc 2>/dev/null)
port_free() { ! ss -Hltn "sport = :$1" 2>/dev/null | grep -q .; }
PORT_3000=$(port_free "$(grep -E '^FRONTEND_PUBLISHED_PORT=' .env 2>/dev/null | cut -d= -f2 || echo 3000)" && echo free || echo used)
PORT_443=$(port_free 443 && echo free || echo used)
SSH=$(has ssh && echo yes)
# Kerberos (AD, WinRM) refuses a clock more than 5 minutes off: the clock of this server synchronised (NTP)
NTP=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)
# The offline kit (offline/, installed by the RPM of BornToShare): Python packages, interface and Node.js inside,
# images loaded by its install.sh. With it nothing is downloaded, and the repositories below are not tried at all
KIT=""; KIT_VERSION=""; KIT_EL=""; KIT_PYTHON=""; KIT_PYTHON_FOUND=""; KIT_WEB=""; KIT_NODE=""; KIT_IMAGES=""
if offline_kit; then
  KIT=yes
  KIT_VERSION=$(cat offline/VERSION 2>/dev/null || true)
  KIT_EL=$(sed -n 's/^el=//p' offline/MANIFEST 2>/dev/null || true)
  KIT_PYTHON=$(tr -d '[:space:]' < offline/PYTHON 2>/dev/null || true)
  [ -n "$PYTHON_BIN" ] && KIT_PYTHON_FOUND=$(version_of "$PYTHON_BIN" --version)
  [ -f offline/web/build/index.js ] && KIT_WEB=yes
  [ -x offline/node/bin/node ] && KIT_NODE=$(version_of offline/node/bin/node --version)
  [ -f .env ] && prebuilt_images && KIT_IMAGES=yes
fi
# Without the kit, the deployment builds the images (base images, pip, npm): reached directly or through the proxy
reach() { [ -z "$KIT" ] && has curl && curl -s -o /dev/null --max-time 6 -w '%{http_code}' "$1" 2>/dev/null | grep -qE '^[1-4][0-9][0-9]$' && echo yes; }
NET_IMAGES=$(reach https://registry-1.docker.io/v2/)
NET_PYPI=$(reach https://pypi.org/simple/pip/)
NET_NPM=$(reach https://registry.npmjs.org/)
SECRETS_OK=$( [ -w secrets ] && echo yes)
# Its addresses: a database or an annex « elsewhere » that is in fact this server is recognised by the wizard
ADDRESSES=$(hostname -I 2>/dev/null || true)

export PODMAN COMPOSE DOCKER PODMAN_INFO PODMAN_ROOTLESS CGROUPS NET_BACKEND STORAGE STORAGE_GB SUBIDS LINGER CONTAINER_SELINUX PYTHON PYTHON_BIN PYTHON_ANY NODE NPM HTTPD MOD_SSL REDIS PG_CLIENT FIREWALLD SELINUX HTTPD_NET SUDO DISK_GB MEM_MB CPUS \
  PORT_3000 PORT_443 SSH SECRETS_OK NTP NET_IMAGES NET_PYPI NET_NPM ADDRESSES \
  KIT KIT_VERSION KIT_EL KIT_PYTHON KIT_PYTHON_FOUND KIT_WEB KIT_NODE KIT_IMAGES
# The values go through the environment, never pasted into code
python3 - <<'PY' > secrets/.host-check.json.tmp || { rm -f secrets/.host-check.json.tmp; echo "Lecture des prérequis impossible" >&2; exit 1; }
import datetime, getpass, json, os, socket
e = lambda name: os.environ.get(name, "").strip()
print(json.dumps({
    "checked_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "host": socket.getfqdn(), "user": getpass.getuser(), "addresses": e("ADDRESSES").split(),
    "podman": e("PODMAN"), "podman_compose": e("COMPOSE"), "docker": e("DOCKER"),
    "podman_info": {"ok": e("PODMAN_INFO") == "yes", "error": "" if e("PODMAN_INFO") in ("", "yes") else e("PODMAN_INFO"),
                    "rootless": e("PODMAN_ROOTLESS") == "true", "cgroups": e("CGROUPS"), "network": e("NET_BACKEND"),
                    "storage": e("STORAGE"), "storage_free_gb": int(e("STORAGE_GB") or 0),
                    "subids": {"yes": True, "no": False}.get(e("SUBIDS")), "linger": {"yes": True, "no": False}.get(e("LINGER")),
                    "container_selinux": e("CONTAINER_SELINUX") == "yes"} if e("PODMAN") else None,
    "python": e("PYTHON"), "python_bin": e("PYTHON_BIN"), "python_any": e("PYTHON_ANY"),
    "node": e("NODE"), "npm": e("NPM"), "httpd": e("HTTPD"), "mod_ssl": e("MOD_SSL") == "yes", "redis": e("REDIS"), "pg_client": e("PG_CLIENT"),
    "firewalld": e("FIREWALLD") or "inactive", "selinux": e("SELINUX"), "httpd_can_network_connect": e("HTTPD_NET"),
    "sudo": e("SUDO"), "disk_free_gb": int(e("DISK_GB") or 0), "memory_mb": int(e("MEM_MB") or 0), "cpus": int(e("CPUS") or 0), "port_frontend": e("PORT_3000"), "port_443": e("PORT_443"),
    "ssh": e("SSH") == "yes", "secrets_writable": e("SECRETS_OK") == "yes",
    "ntp_synchronized": {"yes": True, "no": False}.get(e("NTP")),
    "internet": {"images": e("NET_IMAGES") == "yes", "pypi": e("NET_PYPI") == "yes", "npm": e("NET_NPM") == "yes"},
    "offline": {"version": e("KIT_VERSION"), "el": e("KIT_EL"), "python": e("KIT_PYTHON"), "python_found": e("KIT_PYTHON_FOUND"),
                "web": e("KIT_WEB") == "yes", "node": e("KIT_NODE"), "images": e("KIT_IMAGES") == "yes"} if e("KIT") == "yes" else None,
}, indent=1))
PY
mv secrets/.host-check.json.tmp secrets/.host-check.json
chmod 600 secrets/.host-check.json
echo "Prérequis lus : secrets/.host-check.json"
