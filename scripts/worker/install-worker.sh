#!/bin/bash
# Installs the worker of BornToShare on THIS server (another one than the server of BornToShare), as root, from the
# package made by scripts/worker/build-worker.sh (sent by scripts/worker/push-worker.sh, or copied by hand):
#   install-worker.sh [<address of the server of BornToShare>]      install or update (the address: firewall)
#   install-worker.sh remove                                         remove it (its files and its services)
# containers (the package holds the image): Podman, the service b2s-worker (podman run, read-only, no capability);
# native (the package holds the code, and the wheels of the offline kit when there is one): Python 3.14, the
#   account b2s-worker, the services b2s-worker-agent, b2s-worker-jobs and b2s-worker-scans.
# Both: /etc/borntoshare-worker (its settings and its secrets, root and the worker only), the agent in HTTPS on 8443
# open to the server of BornToShare only (firewalld). The worker reaches Valkey and the core of that server, and the
# directories and file servers (LDAP, Kerberos, SMB, WinRM): nothing else is installed.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "À lancer en root (sudo)" >&2; exit 1; }
# What this script does here, in the journal of this server too (never a password: it prints none)
install -d -m 0750 /var/log/borntoshare
exec > >(tee -a /var/log/borntoshare/install-worker.log) 2>&1
echo "== $(date -Is) install-worker ${*:-}"

ETC=/etc/borntoshare-worker
APP=/opt/borntoshare-worker
CERTS=/etc/b2s/certs   # where the worker reads the certificate of its agent and the trust for Valkey
UNITS=/etc/systemd/system
USER_NAME=b2s-worker
CONTAINER_UID=10003    # the user of the image (capsule-runner/Containerfile)
value() { grep -E "^$1=" worker.conf | tail -1 | cut -d= -f2-; }

if [ "${1:-}" = remove ]; then
  for unit in b2s-worker b2s-worker-agent b2s-worker-jobs b2s-worker-scans; do
    systemctl disable --now "$unit" 2>/dev/null || true
    rm -f "$UNITS/$unit.service"
  done
  systemctl daemon-reload
  podman rm -f b2s-worker >/dev/null 2>&1 || true
  podman rmi -f localhost/b2s-capsule-runner:latest >/dev/null 2>&1 || true
  rm -rf "$ETC" "$APP" "$CERTS"
  id "$USER_NAME" >/dev/null 2>&1 && userdel "$USER_NAME" 2>/dev/null || true
  if systemctl is-active -q firewalld; then
    firewall-cmd --permanent --list-rich-rules | { grep 'port port="8443" protocol="tcp" accept' || true; } | while read -r rule; do firewall-cmd -q --permanent --remove-rich-rule="$rule"; done
    firewall-cmd -q --reload
  fi
  echo "Worker de BornToShare retiré de ce serveur"
  exit 0
fi

MODE=$(value MODE)
MAIN_IP="${1:-$(value MAIN_IP)}"
[[ "$MODE" =~ ^(containers|native)$ ]] || { echo "worker.conf : MODE containers ou native" >&2; exit 1; }

# ---- prerequisites: said plainly before anything is changed ----
if [ "$MODE" = containers ]; then
  command -v podman >/dev/null || { echo "Podman absent : dnf install podman" >&2; exit 1; }
else
  PY=""
  for candidate in python3.14 python3; do
    if command -v "$candidate" >/dev/null && "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 14))' 2>/dev/null; then PY=$(command -v "$candidate"); break; fi
  done
  [ -n "$PY" ] || { echo "Python 3.14 absent : dnf install python3.14 python3.14-devel" >&2; exit 1; }
  if [ -d app/wheels ]; then
    # Wheels of the kit made for another EL than this server: its Kerberos ones (compiled against the Kerberos of the
    # system) replaced by those made for this EL, when the kit has them
    here=$(rpm -E %rhel 2>/dev/null || true); kit=$(cat app/wheels/EL 2>/dev/null || true)
    if [ -n "$kit" ] && [ -n "$here" ] && [ "$kit" != "$here" ]; then
      [ -d "app/wheels-el$here" ] || { echo "Le kit est pour EL $kit, ce serveur est en EL $here : kit construit sans les paquets Kerberos d'EL $here (B2S_WORKER_ELS)" >&2; exit 1; }
      cp -f "app/wheels-el$here"/*.whl app/wheels/
      echo "  paquets Kerberos pour EL $here"
    fi
    want=$(cat app/wheels/PYTHON 2>/dev/null || true)
    [ -z "$want" ] || "$PY" -c "import sys; sys.exit('%d.%d' % sys.version_info[:2] != '$want')" \
      || { echo "Les paquets du kit hors ligne sont pour Python $want : dnf install python$want" >&2; exit 1; }
  fi
  command -v kinit >/dev/null || { echo "kinit absent (Kerberos des serveurs Windows) : dnf install krb5-workstation" >&2; exit 1; }
  command -v smbcacls >/dev/null || { echo "smbcacls absent (ACL NTFS des serveurs de fichiers) : dnf install samba-client" >&2; exit 1; }
fi

# ---- settings, secrets, certificates: root and the worker only ----
if [ "$MODE" = native ] && ! id "$USER_NAME" >/dev/null 2>&1; then
  useradd --system --home-dir "$APP" --shell /sbin/nologin "$USER_NAME"
fi
OWNER=$([ "$MODE" = native ] && echo "$USER_NAME" || echo "$CONTAINER_UID")
install -d -m 0750 "$ETC" "$ETC/secrets"
install -d -m 0755 "$(dirname "$CERTS")"
install -d -m 0750 "$CERTS"
install -m 0600 worker.env "$ETC/worker.env"
for secret in secrets/*; do install -m 0400 "$secret" "$ETC/secrets/$(basename "$secret")"; done
chown -R "root:$OWNER" "$ETC/secrets" "$CERTS" 2>/dev/null || chown -R "$OWNER" "$ETC/secrets" "$CERTS"
[ "$MODE" = containers ] && chown "$OWNER" "$ETC/secrets"/* "$CERTS"
# Native: the services run as the worker account, which reads its secrets through its group (worker.env stays root's:
# systemd reads it)
if [ "$MODE" = native ]; then chgrp "$OWNER" "$ETC"; chmod 0440 "$ETC/secrets"/*; fi
install -m 0644 certs/trust.pem "$CERTS/valkey-ca.pem"
# Files of an installation of before, under the names of Redis (renamed Valkey)
rm -f "$ETC/secrets/b2s_redis_worker" "$CERTS/redis-ca.pem"
# The certificate of the agent: from the package (authority of the installation), or already on this server (PKI of
# the company: AGENT_CERT and AGENT_KEY in worker.conf)
if [ -f certs/agent.pem ]; then
  install -m 0644 certs/agent.pem "$CERTS/agent.crt"
  install -m 0440 certs/agent.key "$CERTS/agent.key"
else
  cert=$(value AGENT_CERT) key=$(value AGENT_KEY)
  [ -r "$cert" ] && [ -r "$key" ] || { echo "Certificat de l'agent introuvable sur ce serveur : $cert, $key" >&2; exit 1; }
  install -m 0644 "$cert" "$CERTS/agent.crt"
  install -m 0440 "$key" "$CERTS/agent.key"
fi
chown "root:$OWNER" "$CERTS/agent.key" 2>/dev/null || chown "$OWNER" "$CERTS/agent.key"
command -v restorecon >/dev/null && restorecon -R "$ETC" "$CERTS" 2>/dev/null || true

# ---- the worker ----
if [ "$MODE" = containers ]; then
  echo "  image du worker"
  podman load -q -i image.tar.gz >/dev/null
  cat > "$UNITS/b2s-worker.service" <<UNIT
[Unit]
Description=BornToShare : worker (annuaire, serveurs de fichiers)
After=network-online.target
Wants=network-online.target

[Service]
ExecStartPre=-/usr/bin/podman rm -f b2s-worker
ExecStart=/usr/bin/podman run --rm --name b2s-worker --read-only --tmpfs /tmp:rw,noexec,nosuid,nodev --cap-drop ALL \\
  --security-opt no-new-privileges --env-file $ETC/worker.env -v $ETC/secrets:/run/secrets:ro,Z -v $CERTS:$CERTS:ro,Z \\
  -p 8443:8443 --log-opt max-size=20mb localhost/b2s-capsule-runner:latest
ExecStop=/usr/bin/podman stop -t 30 b2s-worker
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable b2s-worker >/dev/null 2>&1
  systemctl restart b2s-worker
else
  echo "  code et environnement Python du worker"
  rm -rf "$APP.next"
  install -d "$APP.next"
  cp -r app/code/. "$APP.next/"
  "$PY" -m venv "$APP.next/venv"
  if [ -d app/wheels ]; then
    "$APP.next/venv/bin/pip" install -q --no-index --find-links app/wheels -r "$APP.next/requirements.txt" -r "$APP.next/requirements-kerberos.txt"
  else
    "$APP.next/venv/bin/pip" install -q -r "$APP.next/requirements.txt" -r "$APP.next/requirements-kerberos.txt"
  fi
  rm -rf "$APP.previous"
  [ -d "$APP" ] && mv "$APP" "$APP.previous"
  mv "$APP.next" "$APP"
  chown -R root:root "$APP"
  unit() {  # name description command
    cat > "$UNITS/$1.service" <<UNIT
[Unit]
Description=BornToShare : $2
After=network-online.target
Wants=network-online.target

[Service]
User=$USER_NAME
Group=$USER_NAME
WorkingDirectory=$APP
EnvironmentFile=$ETC/worker.env
ExecStart=$3
Restart=on-failure
RestartSec=5
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
CapabilityBoundingSet=

[Install]
WantedBy=multi-user.target
UNIT
  }
  # The environment file of the worker holds its token: readable by the worker account through systemd only
  chmod 0600 "$ETC/worker.env"
  unit b2s-worker-agent "agent du worker (HTTPS)" "$APP/venv/bin/python -m uvicorn app.main:app --host 0.0.0.0 --port 8443 --no-access-log --ssl-certfile $CERTS/agent.crt --ssl-keyfile $CERTS/agent.key"
  unit b2s-worker-jobs "travaux du worker" "$APP/venv/bin/python -m dramatiq app.jobs.tasks --queues capsule_identity capsule_provisioning capsule_acl capsule_probes"
  unit b2s-worker-scans "parcours des dossiers" "$APP/venv/bin/python -m dramatiq app.jobs.tasks --queues capsule_scans --processes 1 --threads 2"
  systemctl daemon-reload
  for u in b2s-worker-agent b2s-worker-jobs b2s-worker-scans; do systemctl enable "$u" >/dev/null 2>&1; systemctl restart "$u"; done
fi

# ---- firewall: the agent for the server of BornToShare only ----
if systemctl is-active -q firewalld; then
  if [[ "$MAIN_IP" =~ ^[0-9a-fA-F.:]+$ ]]; then
    family=ipv4; [[ "$MAIN_IP" == *:* ]] && family=ipv6
    firewall-cmd --permanent --list-rich-rules | { grep 'port port="8443" protocol="tcp" accept' || true; } | while read -r rule; do firewall-cmd -q --permanent --remove-rich-rule="$rule"; done
    firewall-cmd -q --permanent --add-rich-rule="rule family=\"$family\" source address=\"$MAIN_IP\" port port=\"8443\" protocol=\"tcp\" accept"
    firewall-cmd -q --reload
    echo "  port 8443 (agent) ouvert à $MAIN_IP seulement"
  else
    echo "  pare-feu : adresse du serveur de BornToShare inconnue, port 8443 à ouvrir à la main" >&2
  fi
fi

# ---- check: the agent answers (its queue and its jobs are checked by the core, Infrastructure › Workers) ----
for _ in $(seq 1 30); do
  if curl -fsk -o /dev/null https://127.0.0.1:8443/health 2>/dev/null; then echo "Worker de BornToShare prêt ($MODE), agent sur 8443"; exit 0; fi
  sleep 2
done
echo "L'agent du worker ne répond pas sur 8443 : journalctl -u 'b2s-worker*'" >&2
exit 1
