#!/bin/bash
# make wizard: the links that open the wizard (this server's addresses, WIZARD_PORT of .env). No token: the port is
# opened to the workstation of the administrator only (scripts/wizard-firewall.sh).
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

port=$(env_value WIZARD_PORT 8080)
hours=$(( $(env_value B2S_WIZARD_MAX_AGE 86400) / 3600 ))
echo "Ouvrir l'installateur (le wizard s'arrête seul sans installation au bout de $hours h) :"
[ -s secrets/.wizard-firewall ] || echo "  (sans règle ouverte par make wizard : le port $port doit être ouvert depuis votre poste, voir docs/installation.md)"
for address in $(link_addresses); do echo "  http://$address:$port/"; done
echo "  http://$(hostname -f 2>/dev/null || hostname):$port/"
