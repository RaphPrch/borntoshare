#!/bin/bash
# The report of the installation, for the administrator and the customer: what runs where, the ports opened and to
# whom, the accounts made, the certificates, SELinux, the journals. From .env and this server only: no secret in it.
#   scripts/install-report.sh [FILE]     Markdown on stdout, or in FILE
# Written at the end of the deployment of the wizard (scripts/after-wizard.sh) beside its journal, and downloadable from
# its last screen; « make report » writes it again at any time.
set -uo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

v() { env_value "$@"; }
MODE=$(deploy_mode)
WEB=$([ "$MODE" = containers ] && echo containers || web_location)
HERE=$(hostname -f 2>/dev/null || hostname)
VERSION=$(cat .release-version 2>/dev/null || sed -n 's/^VERSION = "\(.*\)"/\1/p' shared/b2s_common/version.py)
WORKER_REMOTE=""; worker_remote && WORKER_REMOTE=1
FIVES=""; { has_secret b2s_db_fives || [ -f /etc/borntoshare/secrets/b2s_db_fives ]; } 2>/dev/null && FIVES=1
mode_label() { case "$1" in containers) echo "tout en conteneurs (Podman)" ;; hybrid) echo "hybride (services en conteneurs, interface publiée par httpd)" ;; *) echo "sans conteneur (services systemd)" ;; esac; }

report() {
  cat <<EOF
# BornToShare : rapport d'installation

| | |
|---|---|
| Version | $VERSION |
| Type d'installation | $(mode_label "$MODE") |
| Serveur BornToShare | $HERE |
| Adresse de l'application | $(v FRONTEND_PUBLIC_ORIGIN) |
| Modules | gouvernance des accès$( [ -n "$FIVES" ] && echo ", 5S et hygiène des données") |
| Rapport du | $(date '+%Y-%m-%d %H:%M %Z') |

## Où tourne chaque composant

| Composant | Serveur | Comment |
|---|---|---|
| Authentification, core, Valkey | $HERE | $( [ "$MODE" = native ] && echo "services systemd b2s-auth, b2s-core, b2s-valkey" || echo "conteneurs auth-service, core-service, valkey") |
| Worker | $( [ -n "$WORKER_REMOTE" ] && v B2S_WORKER_HOST || echo "$HERE") | $( if [ -n "$WORKER_REMOTE" ]; then [ "$MODE" = native ] && echo "services b2s-worker-agent, -jobs, -scans, installés par SSH (compte $(v B2S_WORKER_SSH_USER))" || echo "service b2s-worker (Podman), installé par SSH (compte $(v B2S_WORKER_SSH_USER))"; else [ "$MODE" = native ] && echo "services b2s-agent, b2s-jobs, b2s-scans" || echo "conteneur capsule-runner"; fi ) |
| Interface web | $( [ "$WEB" = annex ] && v B2S_WEB_HOST || echo "$HERE") | $( [ "$WEB" = containers ] && echo "conteneur frontend-service, port $(v FRONTEND_PUBLISHED_PORT 3000)" || echo "service b2s-web derrière httpd ($(v B2S_WEB_SERVER_NAME))$( [ "$WEB" = annex ] && echo ", installé par SSH (compte $(v B2S_WEB_SSH_USER))")") |
| Bases PostgreSQL | $(v DB_HOST):$(v DB_PORT 5432) | $(v DB_NAME borntoshare), $(v LOGGING_DB_NAME borntoshare_logging)$( [ -n "$FIVES" ] && echo ", $(v FIVES_DB_NAME b2s_fives)") |
EOF
  [ -n "$FIVES" ] && echo "| Module 5S | $HERE | $( [ "$MODE" = native ] && echo "services b2s-fives, b2s-scanner" || echo "conteneurs fives-service, fives-scanner") ; inventaire $( [ -n "$(v B2S_ANALYTICS_HOST)" ] && echo "sur son serveur" || echo "avec le module") |"
  [ -n "$FIVES" ] && [ -n "$(v B2S_ANALYTICS_HOST)" ] && echo "| Inventaire 5S (DuckDB) | $(v B2S_ANALYTICS_HOST) | service b2s-fives-analytics sans conteneur, HTTPS :$(v B2S_ANALYTICS_PORT 8460), données $(v B2S_ANALYTICS_DIR /var/lib/borntoshare-fives/analytics), installé par SSH (compte $(v B2S_ANALYTICS_SSH_USER)) |"
  [ -n "$FIVES" ] && [ "$(v B2S_LAKE_LOCATION off)" = remote ] && echo "| Lac Parquet 5S | $(v B2S_LAKE_HOST) | service b2s-lake sans conteneur, export quotidien dans $(v B2S_LAKE_DIR /var/lib/borntoshare-fives/lake), installé par SSH (compte $(v B2S_LAKE_SSH_USER)) |"

  cat <<EOF

## Ports ouverts entre les serveurs

| Sur | Port | Ouvert à | Pour |
|---|---|---|---|
EOF
  if [ "$WEB" = annex ]; then
    echo "| $HERE | $(v B2S_AUTH_PORT 8101), $(v B2S_CORE_PORT 8102)$( [ -n "$FIVES" ] && echo ", $(v B2S_FIVES_PORT 8105)") | $(v B2S_WEB_IP) (annexe) | l'interface appelle l'authentification, le core$( [ -n "$FIVES" ] && echo " et le 5S") |"
  fi
  if [ -n "$WORKER_REMOTE" ]; then
    echo "| $HERE | $(v B2S_CORE_PORT 8102) | $(v B2S_WORKER_IP) (worker) | le worker appelle le core |"
    echo "| $HERE | $(valkey_port) | $(v B2S_WORKER_IP) (worker) | la file des travaux$( [ "$(v B2S_VALKEY_TLS 0)" = 1 ] && echo " (TLS)"), compte Valkey b2s_worker |"
    echo "| $(v B2S_WORKER_HOST) | 8443 | $HERE | l'agent du worker (HTTPS), surveillé par le core |"
  fi
  if [ -n "$FIVES" ] && [ -n "$(v B2S_ANALYTICS_HOST)" ]; then
    echo "| $(v B2S_ANALYTICS_HOST) | $(v B2S_ANALYTICS_PORT 8460) | le module 5S$( [ "$(v B2S_LAKE_LOCATION off)" = remote ] && echo ", $(v B2S_LAKE_IP) (lac)") | l'inventaire 5S (HTTPS, autorité de l'installation) |"
  fi
  if [ -n "$FIVES" ] && [ "$(v B2S_LAKE_LOCATION off)" = remote ]; then
    echo "| $HERE | $(v B2S_CORE_PORT 8102) | $(v B2S_LAKE_IP) (lac) | le lac lit les sites du core |"
  fi
  [ "$WEB" = containers ] || echo "| $( [ "$WEB" = annex ] && v B2S_WEB_HOST || echo "$HERE") | $( [ -n "$(v B2S_WEB_CERT)" ] && echo "443 (et 80, redirigé)" || echo "$(v B2S_WEB_HTTPS_PORT 80)") | les navigateurs | l'interface |"
  echo "| $(v DB_HOST) | $(v DB_PORT 5432) | $HERE | les bases (à ouvrir sur le serveur PostgreSQL : prepare-postgres.sh) |"

  cat <<EOF

## Comptes

| Compte | Où | Droits |
|---|---|---|
| $(v DB_MIGRATE_USER b2s_migrate) | PostgreSQL | propriétaire des bases : schéma et données (installateur, mises à jour) |
| $(v DB_USER b2s_core) | PostgreSQL | lecture et écriture sur ses tables, rien d'autre |
EOF
  [ -n "$FIVES" ] && echo "| $(v FIVES_DB_USER b2s_fives) | PostgreSQL | lecture et écriture sur les tables du module 5S |"
  [ "$MODE" = native ] && echo "| b2s, b2s-web | $HERE | comptes système des services (sans connexion) |"
  [ -n "$WORKER_REMOTE" ] && [ "$MODE" = native ] && echo "| b2s-worker | $(v B2S_WORKER_HOST) | compte système du worker (sans connexion) |"
  [ -n "$WORKER_REMOTE" ] && echo "| $(v B2S_WORKER_SSH_USER) | $(v B2S_WORKER_HOST) | compte de déploiement : clé de BornToShare, sudo sans mot de passe (/etc/sudoers.d/b2s-deploy s'il a été ajouté) |"
  [ "$WEB" = annex ] && [ "$(v B2S_WEB_PUSH ssh)" = ssh ] && echo "| $(v B2S_WEB_SSH_USER) | $(v B2S_WEB_HOST) | compte de déploiement : clé de BornToShare, sudo sans mot de passe |"
  echo "| administrateur local | application | premier compte de l'application, mot de passe provisoire changé à la première connexion |"

  cat <<EOF

Les mots de passe des comptes SQL et la clé des mots de passe enregistrés (b2s_master_key) sont des secrets de ce
serveur ($( [ "$MODE" = native ] && echo "/etc/borntoshare/secrets, 0400" || echo "secrets podman")) : à sauvegarder à part (make backup).

## Certificats, SELinux

| | |
|---|---|
| Certificats (Valkey, agent du worker) | $( [ -n "$WORKER_REMOTE" ] && { [ "$(v B2S_TLS_SOURCE ca)" = pki ] && echo "PKI de l'entreprise ($(v B2S_TLS_CA_FILE))" || echo "autorité de l'installation (analytics-certs/ca.pem)"; } || echo "sans objet (worker sur ce serveur)") |
| Interface | $( [ -n "$(v B2S_WEB_CERT)" ] && echo "HTTPS, $(v B2S_WEB_CERT)" || echo "HTTP (HTTPS : docs/installation.md, « Passer l'interface en HTTPS »)") |
| SELinux | $(getenforce 2>/dev/null || echo "?") ; réglages de BornToShare : docs/securite.md, « SELinux » |

## Journaux de l'installation

- $( [ -w /var/log/borntoshare/wizard ] && echo /var/log/borntoshare/wizard/install.log || echo "$PWD/logs/wizard/install.log") (ce serveur : wizard et déploiement)
- /var/log/borntoshare/deploy.log (ce serveur : chaque make deploy)
EOF
  [ -n "$WORKER_REMOTE" ] && echo "- /var/log/borntoshare/install-worker.log ($(v B2S_WORKER_HOST))"
  [ "$WEB" = annex ] && echo "- /var/log/borntoshare/install-web.log ($(v B2S_WEB_HOST))"
  cat <<EOF

## Ensuite

1. Ouvrir $(v FRONTEND_PUBLIC_ORIGIN) avec l'administrateur : le premier démarrage (zone, annuaire, serveurs de fichiers).
2. Sauvegarder la clé b2s_master_key et .env à part (make backup).
3. Fermer le compte d'installation de PostgreSQL : ALTER ROLE b2s_admin NOLOGIN;
EOF
}

if [ -n "${1:-}" ]; then (umask 027; report > "$1"); else report; fi
