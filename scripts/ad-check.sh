#!/bin/bash
# What a server of BornToShare reaches of the directory and of the file servers (« Vérifier l'accès à l'annuaire » in
# the wizard): run here for this server (the sign-in of the users goes from it), and sent over SSH to the server of a
# worker on another server (bash -s), so self-contained: bash, getent, curl and python3 of the system only.
#   scripts/ad-check.sh <domain controller> [<file server>…]   → JSON on stdout
# For the domain controller: its name resolved here, LDAPS (636) and Kerberos (88) open, and the gap of the clocks
# (Kerberos refuses more than 5 minutes), read in the Date header of its WinRM (5985, no account needed). For each file
# server: its name resolved, SMB (445) and WinRM (5985) open. Reads only; changes nothing.
set -uo pipefail
NAME_RE='^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$'
open() { timeout 4 bash -c "</dev/tcp/$1/$2" 2>/dev/null && echo yes || echo no; }
address() { getent ahostsv4 "$1" 2>/dev/null | awk 'NR == 1 {print $1}'; }

lines=()
dc="${1:-}"
[[ "$dc" =~ $NAME_RE ]] || { echo '{"error": "Contrôleur de domaine : un nom ou une adresse"}'; exit 0; }
shift
ip=$(address "$dc")
skew=""
if [ -n "$ip" ]; then
  date_header=$(curl -s -m 5 -o /dev/null -D - "http://$ip:5985/wsman" 2>/dev/null | tr -d '\r' | sed -n 's/^[Dd]ate: //p' | head -1)
  if [ -n "$date_header" ]; then
    remote=$(date -d "$date_header" +%s 2>/dev/null) && skew=$(( $(date +%s) - remote ))
  fi
  lines+=("dc|$dc|$ip|$(open "$ip" 636)|$(open "$ip" 88)|$skew")
else
  lines+=("dc|$dc||||")
fi
for server in "$@"; do
  [[ "$server" =~ $NAME_RE ]] || continue
  ip=$(address "$server")
  if [ -n "$ip" ]; then lines+=("fs|$server|$ip|$(open "$ip" 445)|$(open "$ip" 5985)|"); else lines+=("fs|$server||||"); fi
done

printf '%s\n' "${lines[@]}" | python3 -c '
import json, socket, sys
out = {"host": socket.getfqdn(), "dc": None, "servers": []}
for line in sys.stdin.read().splitlines():
    kind, name, ip, a, b, skew = line.split("|")
    item = {"name": name, "address": ip or None}
    if kind == "dc":
        item.update({"ldaps": a == "yes", "kerberos": b == "yes", "skew_seconds": int(skew) if skew else None})
        out["dc"] = item
    else:
        item.update({"smb": a == "yes", "winrm": b == "yes"})
        out["servers"].append(item)
print(json.dumps(out))'
