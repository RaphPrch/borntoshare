#!/bin/bash
# The nightly backup (scripts/backup.sh) by a systemd timer, for the account that runs BornToShare:
#   scripts/backup-schedule.sh install [--at 02:30] [--keep 14] [--passphrase /root/b2s-backup.pass]
#   scripts/backup-schedule.sh status | run | remove
# Run as root: a system timer (/etc/systemd/system). Otherwise: a timer of the user (~/.config/systemd/user), which
# needs « loginctl enable-linger <user> » to run without a session. A missed night (server off) runs at the next start.
# The backups go to backups/<date>; --keep removes the oldest complete ones; --passphrase encrypts the secrets and the
# configuration (to copy the backup off this server, which this script does not do).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
NAME=b2s-backup
AT=02:30; KEEP=14; PASSPHRASE=""

if [ "$(id -u)" -eq 0 ]; then UNITS=/etc/systemd/system; CTL=(systemctl); else UNITS="$HOME/.config/systemd/user"; CTL=(systemctl --user); fi

usage() { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

install() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --at) AT="$2"; shift 2 ;;
      --keep) KEEP="$2"; shift 2 ;;
      --passphrase) PASSPHRASE="$2"; shift 2 ;;
      *) usage 1 ;;
    esac
  done
  [[ "$AT" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { echo "Heure invalide : $AT (HH:MM)" >&2; exit 1; }
  [[ "$KEEP" =~ ^[0-9]+$ ]] && [ "$KEEP" -ge 1 ] || { echo "--keep : un nombre de sauvegardes (au moins 1)" >&2; exit 1; }
  if [ -n "$PASSPHRASE" ]; then
    PASSPHRASE="$(readlink -f "$PASSPHRASE")"
    [ -s "$PASSPHRASE" ] || { echo "Phrase de passe introuvable ou vide : $PASSPHRASE" >&2; exit 1; }
  fi
  if [ "$(id -u)" -ne 0 ] && [ "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null)" != yes ]; then
    echo "Attention : sans « loginctl enable-linger $(id -un) » (root), le timer ne tourne que pendant une session ouverte." >&2
  fi
  mkdir -p "$UNITS"
  cat > "$UNITS/$NAME.service" <<UNIT
[Unit]
Description=BornToShare : sauvegarde (scripts/backup.sh)

[Service]
Type=oneshot
WorkingDirectory=$ROOT
Environment=B2S_BACKUP_KEEP=$KEEP
${PASSPHRASE:+Environment=B2S_BACKUP_PASSPHRASE_FILE=$PASSPHRASE}
ExecStart=$ROOT/scripts/backup.sh
Nice=10
IOSchedulingClass=idle
UNIT
  cat > "$UNITS/$NAME.timer" <<UNIT
[Unit]
Description=BornToShare : sauvegarde chaque nuit

[Timer]
OnCalendar=*-*-* $AT:00
RandomizedDelaySec=10min
Persistent=true

[Install]
WantedBy=timers.target
UNIT
  "${CTL[@]}" daemon-reload
  "${CTL[@]}" enable --now "$NAME.timer"
  echo "Sauvegarde planifiée chaque nuit à $AT, $KEEP gardée(s)${PASSPHRASE:+, secrets chiffrés} : $UNITS/$NAME.timer"
  status
}

status() {
  "${CTL[@]}" list-timers "$NAME.timer" --no-pager || true
  "${CTL[@]}" status "$NAME.service" --no-pager -n 5 2>/dev/null | sed -n '1,12p' || true
}

case "${1:-}" in
  install) shift; install "$@" ;;
  status) status ;;
  run) "${CTL[@]}" start "$NAME.service"; status ;;
  remove)
    "${CTL[@]}" disable --now "$NAME.timer" 2>/dev/null || true
    rm -f "$UNITS/$NAME.service" "$UNITS/$NAME.timer"
    "${CTL[@]}" daemon-reload
    echo "Sauvegarde planifiée retirée (les sauvegardes faites restent dans backups/)" ;;
  -h|--help|"") usage ;;
  *) usage 1 ;;
esac
