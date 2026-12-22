#!/bin/bash
# The ports of this server open to the other servers of BornToShare only (firewalld rich rules, permanent). Run as root
# by scripts/deploy.sh. Rules of an earlier address are removed.
#   annex web server (B2S_WEB_LOCATION=annex, B2S_WEB_IP): auth, core (and 5S);
#   worker on another server (B2S_WORKER_LOCATION=remote, B2S_WORKER_IP): core and Valkey (TLS port with B2S_VALKEY_TLS=1);
#   5S module and its Parquet lake on other servers (B2S_FIVES_IP, B2S_LAKE_IP): core.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

declare -A allowed   # port → addresses
add() {  # address ports…
  local ip=$1 port
  shift
  [[ "$ip" =~ ^[0-9a-fA-F.:]+$ ]] || { echo "Adresse absente ou invalide dans .env : « $ip »" >&2; exit 1; }
  # The annex and the worker may be the same server: one rule per address and port
  for port in "$@"; do [[ " ${allowed[$port]:-} " == *" $ip "* ]] || allowed[$port]="${allowed[$port]:-} $ip"; done
}
if [ "$(web_location)" = annex ]; then
  ports=("$(env_value B2S_AUTH_PORT 8101)" "$(env_value B2S_CORE_PORT 8102)")
  if has_secret b2s_db_fives; then ports+=("$(env_value B2S_FIVES_PORT 8105)"); fi
  add "$(env_value B2S_WEB_IP)" "${ports[@]}"
fi
# The 5S module on another server: it calls the core
if fives_remote; then add "$(env_value B2S_FIVES_IP)" "$(env_value B2S_CORE_PORT 8102)"; fi
# The Parquet lake of the module on its own server: it reads the sites from the core
if lake_remote; then add "$(env_value B2S_LAKE_IP)" "$(env_value B2S_CORE_PORT 8102)"; fi
if worker_remote; then
  add "$(env_value B2S_WORKER_IP)" "$(env_value B2S_CORE_PORT 8102)" "$(valkey_port)"
fi
[ ${#allowed[@]} -gt 0 ] || exit 0

if ! systemctl is-active -q firewalld; then
  for port in "${!allowed[@]}"; do
    echo "  firewalld inactif : le port $port est ouvert à tous. À filtrer sur le pare-feu du réseau (seul${allowed[$port]})." >&2
  done
  exit 0
fi
for port in "${!allowed[@]}"; do
  # Earlier rules of BornToShare on this port (another address)
  firewall-cmd --permanent --list-rich-rules | { grep -E "port port=\"$port\" protocol=\"tcp\" accept" || true; } | while read -r rule; do
    firewall-cmd -q --permanent --remove-rich-rule="$rule"
  done
  for ip in ${allowed[$port]}; do
    family=ipv4
    [[ "$ip" == *:* ]] && family=ipv6
    firewall-cmd -q --permanent --add-rich-rule="rule family=\"$family\" source address=\"$ip\" port port=\"$port\" protocol=\"tcp\" accept"
  done
  echo "  port $port ouvert à${allowed[$port]} seulement"
done
firewall-cmd -q --reload
