#!/bin/bash
# make wizard: a new access token for the wizard (secrets/.wizard-token, 0600), and the links that open it. Only who
# has a link uses the wizard (it creates the databases and the first administrator); a new make wizard gives a new
# token, the stop of the wizard removes it (scripts/after-wizard.sh).
#   scripts/wizard-token.sh new     writes a new token
#   scripts/wizard-token.sh links   prints the links (this server's addresses, WIZARD_PORT of .env)
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
case "${1:-}" in
  new)
    install -d -m 700 secrets
    (umask 077; head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40 > secrets/.wizard-token.tmp)
    mv secrets/.wizard-token.tmp secrets/.wizard-token ;;
  links)
    token=$(cat secrets/.wizard-token)
    port=$(env_value WIZARD_PORT 8080)
    echo "Ouvrir l'installateur (lien personnel, ne pas le diffuser) :"
    for address in $(hostname -I 2>/dev/null) ; do
      case "$address" in *:*|127.*|10.88.*|10.89.*) continue ;; esac   # IPv6, loopback, Podman networks
      echo "  http://$address:$port/?token=$token"
    done
    echo "  http://$(hostname -f 2>/dev/null || hostname):$port/?token=$token" ;;
  *) echo "Usage : $0 new|links" >&2; exit 1 ;;
esac
