#!/bin/bash
# Installs a part of the 5S module of BornToShare on THIS server (another one than the server of BornToShare), as root,
# from the package made by scripts/fives/build-fives.sh (sent by scripts/fives/push-fives.sh), its role in fives.conf:
#   fives      the module: b2s-fives (API), b2s-fives-scanner and, unless it has a server of its own,
#              b2s-fives-analytics. containers: Podman (podman run, read-only, no capability) on the network b2s-fives;
#              native: Python 3.12+ and kinit.
#   analytics  the inventory in DuckDB alone, without container, in HTTPS on its port.
#   lake       the Parquet lake alone, without container: b2s-lake exports every day into a local folder.
#   install-fives.sh                install or update
#   install-fives.sh remove [UNIT…] remove these units (every unit of the module when none)
# The data folder of the role (DATA of fives.conf) is made with its owner and its SELinux label, after a check of its
# free space (MIN_FREE_GB). The port of the role is open (firewalld) to its callers only (CALLERS).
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
UNITS_DIR=/etc/systemd/system
USER_NAME=b2s-fives
EVERY_UNIT="b2s-fives-analytics b2s-fives b2s-fives-scanner b2s-lake"
value() { grep -E "^$1=" fives.conf | tail -1 | cut -d= -f2-; }

firewall_rules_removed() {
  systemctl is-active -q firewalld || return 0
  firewall-cmd --permanent --list-rich-rules | grep "port port=\"$1\" protocol=\"tcp\" accept" | while read -r rule; do firewall-cmd -q --permanent --remove-rich-rule="$rule"; done
}

if [ "${1:-}" = remove ]; then
  shift
  units="${*:-$EVERY_UNIT}"
  for unit in $units; do
    [[ " $EVERY_UNIT " == *" $unit "* ]] || continue
    systemctl disable --now "$unit" 2>/dev/null || true; rm -f "$UNITS_DIR/$unit.service"
  done
  systemctl daemon-reload
  podman rm -f fives-analytics fives-service fives-scanner >/dev/null 2>&1 || true
  # Settings, code and account go with the last part of the module on this server; the data stay
  left=$(for unit in $EVERY_UNIT; do [ -f "$UNITS_DIR/$unit.service" ] && echo "$unit"; done)
  if [ -z "$left" ]; then
    podman network rm b2s-fives >/dev/null 2>&1 || true
    rm -rf "$ETC" "$APP"
    id "$USER_NAME" >/dev/null 2>&1 && userdel "$USER_NAME" 2>/dev/null || true
  fi
  echo "  les données du 5S restent sur ce serveur ($VAR, ou le dossier choisi à l'installation : à retirer à la main)"
  [ -f fives.conf ] && [ -n "$(value PORT)" ] && firewall_rules_removed "$(value PORT)" && firewall-cmd -q --reload 2>/dev/null || true
  echo "Module 5S retiré de ce serveur ($units)"
  exit 0
fi

ROLE=$(value ROLE) MODE=$(value MODE) PORT=$(value PORT) CALLERS=$(value CALLERS) UNITS=$(value UNITS)
DATA=$(value DATA) MIN_FREE_GB=$(value MIN_FREE_GB)
ROLE=${ROLE:-fives} DATA=${DATA:-$VAR} MIN_FREE_GB=${MIN_FREE_GB:-5} UNITS=${UNITS:-b2s-fives-analytics b2s-fives b2s-fives-scanner}
[[ "$ROLE" =~ ^(fives|analytics|lake)$ ]] || { echo "fives.conf : ROLE fives, analytics ou lake" >&2; exit 1; }
[[ "$MODE" =~ ^(containers|native)$ ]] || { echo "fives.conf : MODE containers ou native" >&2; exit 1; }
[ -z "$PORT" ] || [[ "$PORT" =~ ^[0-9]+$ ]] || { echo "fives.conf : PORT" >&2; exit 1; }
[[ "$DATA" =~ ^/[A-Za-z0-9._/-]{1,200}$ && "$DATA" != *..* && "$DATA" != / ]] || { echo "fives.conf : DATA, un dossier absolu" >&2; exit 1; }
[[ "$MIN_FREE_GB" =~ ^[0-9]+$ ]] || { echo "fives.conf : MIN_FREE_GB" >&2; exit 1; }
for unit in $UNITS; do [[ " $EVERY_UNIT " == *" $unit "* ]] || { echo "fives.conf : unité inconnue $unit" >&2; exit 1; }; done

# ---- prerequisites, said before anything changes ----
if [ "$MODE" = containers ]; then
  command -v podman >/dev/null || { echo "Podman absent : dnf install podman" >&2; exit 1; }
else
  PY=""
  for candidate in python3.14 python3.13 python3.12; do command -v "$candidate" >/dev/null && { PY=$(command -v "$candidate"); break; }; done
  if [ -f app/wheels/PYTHON ]; then want=$(cat app/wheels/PYTHON); PY=$(command -v "python$want" || true); fi
  [ -n "$PY" ] || { echo "Python ${want:-3.12} absent : dnf install python3.12 (EL 10 : python3)" >&2; exit 1; }
  if [ "$ROLE" = fives ]; then
    command -v kinit >/dev/null || { echo "kinit absent (Kerberos des serveurs Windows) : dnf install krb5-workstation" >&2; exit 1; }
  fi
fi
# The free space where the data go (the folder, or its first parent that exists)
at="$DATA"; while [ ! -d "$at" ] && [ "$at" != / ]; do at=$(dirname "$at"); done
free_gb=$(df -Pk "$at" | awk 'NR==2 {printf "%d", $4/1024/1024}')
[ "${free_gb:-0}" -ge "$MIN_FREE_GB" ] || { echo "Espace libre insuffisant pour $DATA : ${free_gb:-0} Go sur $(df -P "$at" | awk 'NR==2 {print $6}'), $MIN_FREE_GB Go au moins" >&2; exit 1; }
echo "  données : $DATA (${free_gb} Go libres)"

# ---- settings, secrets and data: root and the module only ----
if [ "$MODE" = native ] && ! id "$USER_NAME" >/dev/null 2>&1; then useradd --system --home-dir "$VAR" --shell /sbin/nologin "$USER_NAME"; fi
install -d -m 0750 "$ETC" "$ETC/secrets" "$VAR" "$DATA"
[ "$ROLE" = fives ] && install -d -m 0750 "$DATA/analytics"
for f in *.env; do install -m 0600 "$f" "$ETC/$f"; done
for secret in secrets/*; do install -m 0400 "$secret" "$ETC/secrets/$(basename "$secret")"; done
if [ "$MODE" = native ]; then
  # The account of the module goes through $ETC to its secrets (the .env files there stay root's: systemd reads them)
  chown "root:$USER_NAME" "$ETC"
  chown -R "root:$USER_NAME" "$ETC/secrets"; chown "$USER_NAME" "$ETC/secrets"/*; chown -R "$USER_NAME:$USER_NAME" "$VAR" "$DATA"
else
  # The users of the images: 10005 (fives-service, fives-analytics), 10006 (fives-scanner); the secrets readable by both
  chmod 0444 "$ETC/secrets"/*; chmod 0755 "$ETC/secrets"; chown -R 10005:10005 "$DATA/analytics"
fi
# SELinux: the data folder as variable data (var_lib_t), also outside /var/lib (a disk of its own mounted elsewhere)
if [ "$(getenforce 2>/dev/null || echo Disabled)" != Disabled ] && [[ "$DATA" != /var/lib/* ]]; then
  if command -v semanage >/dev/null; then
    semanage fcontext -l | grep -qF "$DATA(/.*)?" || semanage fcontext -a -t var_lib_t "$DATA(/.*)?"
  else
    echo "  semanage absent (dnf install policycoreutils-python-utils) : étiquette SELinux de $DATA laissée telle quelle" >&2
  fi
fi
command -v restorecon >/dev/null && restorecon -R "$ETC" "$VAR" "$DATA" 2>/dev/null || true

unit() {  # name description start [after]
  cat > "$UNITS_DIR/$1.service" <<UNIT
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
# The inventory with the module (not on a server of its own): the module starts after it
after_analytics=$([[ " $UNITS " == *" b2s-fives-analytics "* ]] && [ "$ROLE" = fives ] && echo b2s-fives-analytics.service || true)

if [ "$MODE" = containers ]; then
  echo "  images du module 5S"
  podman load -q -i images.tar.gz >/dev/null
  podman network exists b2s-fives || podman network create b2s-fives >/dev/null
  run="/usr/bin/podman run --rm --network b2s-fives --read-only --tmpfs /tmp:rw,noexec,nosuid,nodev --cap-drop ALL --security-opt no-new-privileges --log-opt max-size=20mb -v $ETC/secrets:/run/secrets:ro,Z"
  if [ -n "$after_analytics" ]; then
    unit b2s-fives-analytics "inventaire 5S (DuckDB)" "ExecStartPre=-/usr/bin/podman rm -f fives-analytics
ExecStart=$run --name fives-analytics --env-file $ETC/fives-analytics.env -v $DATA/analytics:/data:Z localhost/b2s-fives-service:latest python -m app.analytics serve
ExecStop=/usr/bin/podman stop -t 30 fives-analytics"
  fi
  unit b2s-fives "module 5S" "ExecStartPre=-/usr/bin/podman rm -f fives-service
ExecStart=$run --name fives-service --env-file $ETC/fives-service.env -p $PORT:8000 localhost/b2s-fives-service:latest
ExecStop=/usr/bin/podman stop -t 30 fives-service" "$after_analytics"
  unit b2s-fives-scanner "scanner du module 5S" "ExecStartPre=-/usr/bin/podman rm -f fives-scanner
ExecStart=$run --name fives-scanner --env-file $ETC/fives-scanner.env localhost/b2s-fives-scanner:latest
ExecStop=/usr/bin/podman stop -t 60 fives-scanner" "$after_analytics"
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
  for s in app/fives-service app/fives-scanner; do
    [ -d "$s" ] || continue
    s=$(basename "$s")
    cp -r "app/$s" "$APP.next/$s"
    "$PY" -m venv "$APP.next/$s/venv"
    reqs=(-r "$APP.next/$s/requirements.txt"); [ -f "$APP.next/$s/requirements-kerberos.txt" ] && reqs+=(-r "$APP.next/$s/requirements-kerberos.txt")
    if [ -d app/wheels ]; then "$APP.next/$s/venv/bin/pip" install -q --no-index --find-links app/wheels "${reqs[@]}"
    else "$APP.next/$s/venv/bin/pip" install -q "${reqs[@]}"; fi
  done
  rm -rf "$APP.previous"; [ -d "$APP" ] && mv "$APP" "$APP.previous"; mv "$APP.next" "$APP"; chown -R root:root "$APP"
  writable=$([ "$DATA" = "$VAR" ] || [[ "$DATA" == "$VAR"/* ]] && echo "$VAR" || echo "$VAR $DATA")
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
ReadWritePaths=$writable
CapabilityBoundingSet=" "${6:-}"
  }
  for u in $UNITS; do
    case "$u" in
      b2s-fives-analytics) native b2s-fives-analytics "inventaire 5S (DuckDB)" fives-service "-m app.analytics serve" fives-analytics ;;
      b2s-fives) native b2s-fives "module 5S" fives-service "-m uvicorn app.main:app --host 0.0.0.0 --port $PORT" fives-service "$after_analytics" ;;
      b2s-fives-scanner) native b2s-fives-scanner "scanner du module 5S" fives-scanner "-m scanner" fives-scanner "$after_analytics" ;;
      b2s-lake) native b2s-lake "lac Parquet du 5S (export quotidien)" fives-service "-m app.lake worker" fives-lake ;;
    esac
  done
fi
systemctl daemon-reload
for u in $UNITS; do systemctl enable "$u" >/dev/null 2>&1; systemctl restart "$u"; done

# ---- firewall: the port of the role for its callers only ----
if [ -n "$PORT" ] && systemctl is-active -q firewalld; then
  firewall_rules_removed "$PORT"
  for ip in $CALLERS; do
    [[ "$ip" =~ ^[0-9a-fA-F.:]+$ ]] || continue
    family=ipv4; [[ "$ip" == *:* ]] && family=ipv6
    firewall-cmd -q --permanent --add-rich-rule="rule family=\"$family\" source address=\"$ip\" port port=\"$PORT\" protocol=\"tcp\" accept"
  done
  firewall-cmd -q --reload
  echo "  port $PORT ($ROLE) ouvert à ${CALLERS:-personne} seulement"
fi

case "$ROLE" in
  fives) url="http://127.0.0.1:$PORT/health" ;;
  analytics) url="https://127.0.0.1:$PORT/health" ;;   # its own certificate: only that it answers, here
  lake) url="" ;;
esac
for _ in $(seq 1 40); do
  if [ -n "$url" ]; then
    if curl -fsk -o /dev/null "$url" 2>/dev/null; then echo "5S ($ROLE) prêt ($MODE), port $PORT"; exit 0; fi
  else
    sleep 5
    if systemctl is-active -q b2s-lake; then echo "Lac Parquet du 5S prêt : export quotidien dans $DATA"; exit 0; fi
  fi
  sleep 3
done
echo "Le 5S ($ROLE) ne répond pas : journalctl -u 'b2s-fives*' -u b2s-lake" >&2
exit 1
