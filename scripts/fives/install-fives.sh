#!/bin/bash
# Installs the 5S module of BornToShare on THIS server (another one than the server of BornToShare), as root, from the
# package made by scripts/fives/build-fives.sh (sent by scripts/fives/push-fives.sh):
#   install-fives.sh                install or update        install-fives.sh remove    remove it
# containers: Podman, the services b2s-fives-analytics, b2s-fives and b2s-fives-scanner (podman run, read-only, no
#   capability) on their own network b2s-fives; native: Python 3.12+, the account b2s-fives, the same three services.
# fives-service listens on the port of fives.conf, open (firewalld) to the server of BornToShare and to the server of
# the interface only; the inventory (fives-analytics) stays on this server, reached by the module alone.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "À lancer en root (sudo)" >&2; exit 1; }
# What this script does here, in the journal of this server too (never a password: it prints none)
install -d -m 0750 /var/log/borntoshare
exec > >(tee -a /var/log/borntoshare/install-fives.log) 2>&1
echo "== $(date -Is) install-fives ${*:-}"

ETC=/etc/borntoshare-fives
APP=/opt/borntoshare-fives
VAR=/var/lib/borntoshare-fives
UNITS=/etc/systemd/system
USER_NAME=b2s-fives
UNITS_ALL="b2s-fives-analytics b2s-fives b2s-fives-scanner"
value() { grep -E "^$1=" fives.conf | tail -1 | cut -d= -f2-; }

firewall_rules_removed() {
  systemctl is-active -q firewalld || return 0
  firewall-cmd --permanent --list-rich-rules | grep "port port=\"$1\" protocol=\"tcp\" accept" | while read -r rule; do firewall-cmd -q --permanent --remove-rich-rule="$rule"; done
}

if [ "${1:-}" = remove ]; then
  for unit in $UNITS_ALL; do systemctl disable --now "$unit" 2>/dev/null || true; rm -f "$UNITS/$unit.service"; done
  systemctl daemon-reload
  podman rm -f fives-analytics fives-service fives-scanner >/dev/null 2>&1 || true
  podman network rm b2s-fives >/dev/null 2>&1 || true
  rm -rf "$ETC" "$APP"
  echo "  l'inventaire du 5S reste dans $VAR (à retirer à la main : rm -rf $VAR)"
  id "$USER_NAME" >/dev/null 2>&1 && userdel "$USER_NAME" 2>/dev/null || true
  [ -f fives.conf ] && firewall_rules_removed "$(value PORT)" && firewall-cmd -q --reload 2>/dev/null || true
  echo "Module 5S retiré de ce serveur"
  exit 0
fi

MODE=$(value MODE) PORT=$(value PORT) CALLERS=$(value CALLERS)
[[ "$MODE" =~ ^(containers|native)$ ]] || { echo "fives.conf : MODE containers ou native" >&2; exit 1; }
[[ "$PORT" =~ ^[0-9]+$ ]] || { echo "fives.conf : PORT" >&2; exit 1; }

# ---- prerequisites, said before anything changes ----
if [ "$MODE" = containers ]; then
  command -v podman >/dev/null || { echo "Podman absent : dnf install podman" >&2; exit 1; }
else
  PY=""
  for candidate in python3.14 python3.13 python3.12; do command -v "$candidate" >/dev/null && { PY=$(command -v "$candidate"); break; }; done
  if [ -f app/wheels/PYTHON ]; then want=$(cat app/wheels/PYTHON); PY=$(command -v "python$want" || true); fi
  [ -n "$PY" ] || { echo "Python ${want:-3.12} absent : dnf install python3.12 (EL 10 : python3)" >&2; exit 1; }
  command -v kinit >/dev/null || { echo "kinit absent (Kerberos des serveurs Windows) : dnf install krb5-workstation" >&2; exit 1; }
fi

# ---- settings and secrets: root and the module only ----
if [ "$MODE" = native ] && ! id "$USER_NAME" >/dev/null 2>&1; then useradd --system --home-dir "$VAR" --shell /sbin/nologin "$USER_NAME"; fi
install -d -m 0750 "$ETC" "$ETC/secrets" "$VAR" "$VAR/analytics"
for f in fives-service fives-scanner fives-analytics; do install -m 0600 "$f.env" "$ETC/$f.env"; done
for secret in secrets/*; do install -m 0400 "$secret" "$ETC/secrets/$(basename "$secret")"; done
if [ "$MODE" = native ]; then
  chown -R "root:$USER_NAME" "$ETC/secrets"; chown "$USER_NAME" "$ETC/secrets"/*; chown -R "$USER_NAME:$USER_NAME" "$VAR"
else
  # The users of the images: 10005 (fives-service, fives-analytics), 10006 (fives-scanner); the secrets readable by both
  chmod 0444 "$ETC/secrets"/*; chmod 0755 "$ETC/secrets"; chown -R 10005:10005 "$VAR/analytics"
fi
command -v restorecon >/dev/null && restorecon -R "$ETC" "$VAR" 2>/dev/null || true

unit() {  # name description start [stop]
  cat > "$UNITS/$1.service" <<UNIT
[Unit]
Description=BornToShare : $2
After=network-online.target${4:+ $4}
Wants=network-online.target

[Service]
$3
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT
}

if [ "$MODE" = containers ]; then
  echo "  images du module 5S"
  podman load -q -i images.tar.gz >/dev/null
  podman network exists b2s-fives || podman network create b2s-fives >/dev/null
  run="/usr/bin/podman run --rm --network b2s-fives --read-only --tmpfs /tmp:rw,noexec,nosuid,nodev --cap-drop ALL --security-opt no-new-privileges --log-opt max-size=20mb -v $ETC/secrets:/run/secrets:ro,Z"
  unit b2s-fives-analytics "inventaire 5S (DuckDB)" "ExecStartPre=-/usr/bin/podman rm -f fives-analytics
ExecStart=$run --name fives-analytics --env-file $ETC/fives-analytics.env -v $VAR/analytics:/data:Z localhost/b2s-fives-service:latest python -m app.analytics serve
ExecStop=/usr/bin/podman stop -t 30 fives-analytics"
  unit b2s-fives "module 5S" "ExecStartPre=-/usr/bin/podman rm -f fives-service
ExecStart=$run --name fives-service --env-file $ETC/fives-service.env -p $PORT:8000 localhost/b2s-fives-service:latest
ExecStop=/usr/bin/podman stop -t 30 fives-service" b2s-fives-analytics.service
  unit b2s-fives-scanner "scanner du module 5S" "ExecStartPre=-/usr/bin/podman rm -f fives-scanner
ExecStart=$run --name fives-scanner --env-file $ETC/fives-scanner.env localhost/b2s-fives-scanner:latest
ExecStop=/usr/bin/podman stop -t 60 fives-scanner" b2s-fives-analytics.service
else
  echo "  code et environnements Python du module 5S"
  if [ -d app/wheels ]; then
    here=$(rpm -E %rhel 2>/dev/null || true); kit=$(cat app/wheels/EL 2>/dev/null || true)
    if [ -n "$kit" ] && [ -n "$here" ] && [ "$kit" != "$here" ]; then
      [ -d "app/wheels-el$here" ] || { echo "Le kit est pour EL $kit, ce serveur est en EL $here : paquets Kerberos d'EL $here absents" >&2; exit 1; }
      cp -f "app/wheels-el$here"/*.whl app/wheels/
    fi
  fi
  rm -rf "$APP.next"; install -d "$APP.next"
  for s in fives-service fives-scanner; do
    cp -r "app/$s" "$APP.next/$s"
    "$PY" -m venv "$APP.next/$s/venv"
    reqs=(-r "$APP.next/$s/requirements.txt"); [ -f "$APP.next/$s/requirements-kerberos.txt" ] && reqs+=(-r "$APP.next/$s/requirements-kerberos.txt")
    if [ -d app/wheels ]; then "$APP.next/$s/venv/bin/pip" install -q --no-index --find-links app/wheels "${reqs[@]}"
    else "$APP.next/$s/venv/bin/pip" install -q "${reqs[@]}"; fi
  done
  rm -rf "$APP.previous"; [ -d "$APP" ] && mv "$APP" "$APP.previous"; mv "$APP.next" "$APP"; chown -R root:root "$APP"
  native() {  # unit description dir command env [after]
    unit "$1" "$2" "User=$USER_NAME
Group=$USER_NAME
WorkingDirectory=$APP/$3
EnvironmentFile=$ETC/$5.env
ExecStart=$APP/$3/venv/bin/python $4
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=$VAR
CapabilityBoundingSet=" "${6:-}"
  }
  native b2s-fives-analytics "inventaire 5S (DuckDB)" fives-service "-m app.analytics serve" fives-analytics
  native b2s-fives "module 5S" fives-service "-m uvicorn app.main:app --host 0.0.0.0 --port $PORT" fives-service b2s-fives-analytics.service
  native b2s-fives-scanner "scanner du module 5S" fives-scanner "-m scanner" fives-scanner b2s-fives-analytics.service
fi
systemctl daemon-reload
for u in $UNITS_ALL; do systemctl enable "$u" >/dev/null 2>&1; systemctl restart "$u"; done

# ---- firewall: fives-service for the server of BornToShare and the server of the interface only ----
if systemctl is-active -q firewalld; then
  firewall_rules_removed "$PORT"
  for ip in $CALLERS; do
    [[ "$ip" =~ ^[0-9a-fA-F.:]+$ ]] || continue
    family=ipv4; [[ "$ip" == *:* ]] && family=ipv6
    firewall-cmd -q --permanent --add-rich-rule="rule family=\"$family\" source address=\"$ip\" port port=\"$PORT\" protocol=\"tcp\" accept"
  done
  firewall-cmd -q --reload
  echo "  port $PORT (module 5S) ouvert à ${CALLERS:-personne} seulement"
fi

for _ in $(seq 1 40); do
  if curl -fs -o /dev/null "http://127.0.0.1:$PORT/health" 2>/dev/null; then echo "Module 5S prêt ($MODE), port $PORT"; exit 0; fi
  sleep 3
done
echo "Le module 5S ne répond pas sur $PORT : journalctl -u 'b2s-fives*'" >&2
exit 1
