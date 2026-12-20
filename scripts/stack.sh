#!/bin/bash
# make up | down | ps | logs [service] in containers and hybrid: with the compose files and variables of the last
# make deploy (.deploy-compose: hybrid, remote worker, 5S module…), otherwise podman-compose.yml alone.
# Without container, the Makefile uses systemd instead (borntoshare.target).
set -euo pipefail
cd "$(dirname "$0")/.."
COMPOSE="podman-compose -f podman-compose.yml"
# shellcheck source=/dev/null
[ -f .deploy-compose ] && . ./.deploy-compose
action=${1:-}; shift || true
case "$action" in
  up) scripts/images.sh build; $COMPOSE up -d ;;
  down) $COMPOSE down ;;
  ps) $COMPOSE ps ;;
  logs) $COMPOSE logs -f --tail=200 "$@" ;;
  *) echo "stack.sh up|down|ps|logs [service]" >&2; exit 1 ;;
esac
