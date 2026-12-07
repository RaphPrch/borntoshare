#!/bin/bash
# Lost password of a local account. The first administrator of a 5S-only installation is often the only one:
# it gets a temporary password, typed here (never shown, never on the command line), to change at its next sign-in.
# On the server only, with the migration account (secret b2s_db_migrate).
#   make reset-admin                 the account « admin »
#   make reset-admin ACCOUNT=jdupont another local account
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

ACCOUNT="${1:-admin}"
if ! [[ "$ACCOUNT" =~ ^[A-Za-z0-9._@-]{1,190}$ ]]; then
  echo "Invalid account name: $ACCOUNT" >&2
  exit 1
fi
read -rsp "Temporary password for $ACCOUNT: " first; echo
read -rsp "Again: " second; echo
if [ "$first" != "$second" ]; then
  echo "The two passwords differ: nothing changed." >&2
  exit 1
fi

# The database tool of the wizard (every way to install, no PostgreSQL client): the rules of the wizard, the hash as
# core-service writes it (bcrypt, 12 rounds), the account active again. The password goes through stdin only.
changed="$(printf '%s' "$first" | b2s_dbtool b2s_db_migrate "$(env_value DB_MIGRATE_USER b2s_migrate)" \
  reset-password "$(env_value DB_NAME borntoshare)" "$ACCOUNT")"
unset first second

if [ "${changed:-0}" -gt 0 ]; then
  echo "Done: $ACCOUNT signs in with this temporary password, then chooses its own before anything else."
else
  echo "No local account named $ACCOUNT: nothing changed." >&2
  exit 1
fi
