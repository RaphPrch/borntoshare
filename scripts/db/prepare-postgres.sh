#!/bin/bash
# Once, as root, on the database server (EL 9: AlmaLinux, Rocky, RHEL): a PostgreSQL 17 ALREADY INSTALLED, made ready
# for the wizard. BornToShare never downloads nor installs PostgreSQL: its server and contrib packages (the citext
# extension) come from your own repositories (PGDG mirror, Satellite…), installed by you before this script.
#   prepare-postgres.sh <address of the BornToShare server> [other addresses allowed…]
# - the cluster in UTF-8, UTC (made when it does not exist yet);
# - listens on the network, passwords in SCRAM-SHA-256 only, open to the given addresses only (pg_hba.conf and
#   firewalld), nothing else;
# - the account of the wizard, b2s_admin (CREATEDB CREATEROLE, not superuser): its password generated here, written
#   to /root/b2s_admin.pw (0600), never shown nor passed as an argument. The wizard uses it once (screen PostgreSQL),
#   then it may be disabled: ALTER ROLE b2s_admin NOLOGIN.
# Run again: nothing is lost (the data are kept, the allowed addresses added, the password left as it is).
# The same by hand: docs/installation.md, « Serveur PostgreSQL ».
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "À lancer en root sur le serveur de la base" >&2; exit 1; }
[ $# -ge 1 ] || { echo "Usage : $0 <adresse du serveur BornToShare> [autres adresses…]" >&2; exit 1; }
for address in "$@"; do
  [[ "$address" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]] || { echo "Adresse IPv4 (ou réseau /n) attendue : $address" >&2; exit 1; }
done
VERSION=17
SERVICE="postgresql-$VERSION"
DATA="/var/lib/pgsql/$VERSION/data"
ADMIN=b2s_admin
ADMIN_PW=/root/b2s_admin.pw

# ---- packages: installed beforehand, from your repositories (nothing is downloaded here) ----
for package in "postgresql$VERSION-server" "postgresql$VERSION-contrib"; do
  rpm -q "$package" >/dev/null 2>&1 ||
    { echo "$package absent : l'installer d'abord depuis vos dépôts (ce script n'installe ni ne télécharge rien)" >&2; exit 1; }
done

# ---- cluster: UTF-8, passwords hashed with SCRAM, local administration by the postgres system account ----
if [ ! -f "$DATA/PG_VERSION" ]; then
  PGSETUP_INITDB_OPTIONS="--encoding=UTF8 --locale=C.UTF-8 --auth-local=peer --auth-host=scram-sha-256" \
    "/usr/pgsql-$VERSION/bin/postgresql-$VERSION-setup" initdb
fi
# The settings of BornToShare in their own file, read last (the main file stays as installed)
install -d -m 700 -o postgres -g postgres "$DATA/conf.d"
grep -q "^include_dir = 'conf.d'" "$DATA/postgresql.conf" || echo "include_dir = 'conf.d'" >> "$DATA/postgresql.conf"
cat > "$DATA/conf.d/borntoshare.conf" <<'CONF'
# BornToShare (scripts/db/prepare-postgres.sh)
listen_addresses = '*'
password_encryption = 'scram-sha-256'
timezone = 'UTC'
log_timezone = 'UTC'
max_connections = 200
CONF
chown postgres:postgres "$DATA/conf.d/borntoshare.conf"; chmod 600 "$DATA/conf.d/borntoshare.conf"
# Who may connect from the network: the given addresses, with a password, to any database (each account can open
# only the databases the wizard grants it)
for address in "$@"; do
  [[ "$address" == */* ]] || address="$address/32"
  line="host    all    all    $address    scram-sha-256"
  grep -qxF "$line" "$DATA/pg_hba.conf" || echo "$line" >> "$DATA/pg_hba.conf"
done

systemctl enable --now "$SERVICE"
systemctl reload "$SERVICE"

# ---- firewall: 5432 for the given addresses only ----
if systemctl is-active -q firewalld; then
  for address in "$@"; do
    rule="rule family=ipv4 source address=$address port port=5432 protocol=tcp accept"
    firewall-cmd -q --permanent --query-rich-rule="$rule" || firewall-cmd -q --permanent --add-rich-rule="$rule"
    firewall-cmd -q --query-rich-rule="$rule" || firewall-cmd -q --add-rich-rule="$rule"
  done
  FIREWALL="pg_hba.conf et firewalld"
else
  FIREWALL="pg_hba.conf seulement : firewalld inactif, le port 5432 reste joignable du réseau, à filtrer par votre pare-feu"
fi

# ---- the account of the wizard: creates the databases and the accounts of BornToShare, nothing more ----
if [ ! -s "$ADMIN_PW" ]; then
  (umask 077; head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40 > "$ADMIN_PW")
fi
# The password reaches psql on its standard input (a variable of psql; printf is a builtin: never in an argument)
{ printf '\\set pw %s\n' "$(<"$ADMIN_PW")"
  cat <<SQL
SELECT format('CREATE ROLE %I LOGIN CREATEDB CREATEROLE', '$ADMIN') WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$ADMIN') \gexec
ALTER ROLE $ADMIN WITH LOGIN CREATEDB CREATEROLE PASSWORD :'pw';
SQL
} | runuser -u postgres -- psql -q -v ON_ERROR_STOP=1 -d postgres

echo "PostgreSQL $VERSION prêt : $(runuser -u postgres -- psql -At -c 'SHOW server_version' -d postgres)"
echo "- écoute sur le port 5432, ouvert à : $* ($FIREWALL)"
echo "- compte du wizard : $ADMIN, mot de passe dans $ADMIN_PW (root seulement) ; écran « Serveur PostgreSQL » du wizard"
