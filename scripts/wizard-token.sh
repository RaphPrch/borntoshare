#!/bin/bash
# make wizard: a new access token for the wizard (secrets/.wizard-token, 0600), and the links that open it. Only who
# has a link uses the wizard (it creates the databases and the first administrator); a new make wizard gives a new
# token, the stop of the wizard removes it (scripts/after-wizard.sh).
#   scripts/wizard-token.sh new     writes a new token
#   scripts/wizard-token.sh links   prints the links (this server's addresses, WIZARD_PORT of .env)
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
# The IPv4 addresses of this server a workstation may reach: every interface but the loopback and the virtual ones
# of the containers (Podman, CNI, Docker, libvirt, veth): told apart by their name, never by their range (a server of
# the company may well be in 10.88 or 10.89)
link_addresses() {
  if command -v ip >/dev/null 2>&1; then
    ip -o -4 addr show scope global 2>/dev/null | awk '{print $2, $4}' | while read -r dev cidr; do
      case "$dev" in lo|podman*|cni*|docker*|virbr*|veth*|br-*) continue ;; esac
      echo "${cidr%/*}"
    done
  else
    for address in $(hostname -I 2>/dev/null); do case "$address" in *:*|127.*) ;; *) echo "$address" ;; esac; done
  fi
}

case "${1:-}" in
  new)
    install -d -m 700 secrets
    (umask 077; random_token 40 > secrets/.wizard-token.tmp)
    mv secrets/.wizard-token.tmp secrets/.wizard-token ;;
  links)
    token=$(cat secrets/.wizard-token)
    port=$(env_value WIZARD_PORT 8080)
    hours=$(( $(env_value B2S_WIZARD_MAX_AGE 86400) / 3600 ))
    echo "Ouvrir l'installateur (lien personnel, ne pas le diffuser ; le wizard s'arrête seul sans installation au bout de $hours h) :"
    [ -s secrets/.wizard-firewall ] || echo "  (sans règle ouverte par make wizard : le port $port doit être ouvert depuis votre poste, voir docs/installation.md)"
    for address in $(link_addresses); do echo "  http://$address:$port/?token=$token"; done
    echo "  http://$(hostname -f 2>/dev/null || hostname):$port/?token=$token" ;;
  *) echo "Usage : $0 new|links" >&2; exit 1 ;;
esac
