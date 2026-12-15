#!/bin/bash
# The port of the wizard opened to the workstation of the administrator only, for the time of the installation:
#   scripts/wizard-firewall.sh open     by make wizard: the address of WIZARD_FROM, else the one this SSH session
#                                       comes from (SSH_CONNECTION); a rule of firewalld for now only (not --permanent)
#   scripts/wizard-firewall.sh close    when the wizard stops (installation done, 24 h, make wizard-down)
# The rule opened is written in secrets/.wizard-firewall, so that close removes that one and nothing else. Without
# firewalld, without root (sudo without password) or without a known address: nothing is changed, the command to
# run is said.
set -uo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

STATE=secrets/.wizard-firewall
PORT=$(env_value WIZARD_PORT 8080)
firewalld() { systemctl is-active -q firewalld 2>/dev/null; }
root_ok() { [ "$(id -u)" = 0 ] || sudo -n true 2>/dev/null; }

case "${1:-}" in
  open)
    firewalld || exit 0
    from="${WIZARD_FROM:-${SSH_CONNECTION%% *}}"
    if ! [[ "$from" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]]; then
      echo "  (le port $PORT n'est pas ouvert : adresse de votre poste inconnue ; WIZARD_FROM=<adresse> make wizard, ou :"
      echo "   sudo firewall-cmd --add-rich-rule='rule family=ipv4 source address=<poste>/32 port port=$PORT protocol=tcp accept')"
      exit 0
    fi
    [[ "$from" == */* ]] || from="$from/32"
    rule="rule family=ipv4 source address=$from port port=$PORT protocol=tcp accept"
    root_ok || { echo "  (port $PORT à ouvrir en root : sudo firewall-cmd --add-rich-rule='$rule')"; exit 0; }
    as_root firewall-cmd -q --add-rich-rule="$rule" && printf '%s\n' "$rule" > "$STATE"
    echo "  port $PORT du wizard ouvert à $from seulement, jusqu'à son arrêt"
    b2s_log_open wizard/install; b2s_log "pare-feu : port $PORT ouvert à $from (règle temporaire)" ;;
  close)
    [ -s "$STATE" ] || exit 0
    rule=$(cat "$STATE")
    if firewalld && root_ok; then as_root firewall-cmd -q --remove-rich-rule="$rule" 2>/dev/null || true; fi
    rm -f "$STATE"
    b2s_log_open wizard/install; b2s_log "pare-feu : port du wizard refermé" ;;
  *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
