#!/bin/bash
# The images of BornToShare: built ONE way for every use (make deploy, make wizard, the web interface outside its
# container, the offline kit, the install lab), from the same Containerfiles and contexts as podman-compose.yml.
#   scripts/images.sh list                    the images of the product (services, wizard, Redis), one per line
#   scripts/images.sh build [SERVICE…]        localhost/b2s-<service>:latest built from this copy (every one when none)
#   scripts/images.sh save FILE [IMAGE…]      one archive of the images (podman save), every one when none
#   scripts/images.sh web DIR                 the built interface (build/ and package.json) copied out of its image
# B2S_SOURCE=<dir>: another copy of the code to build from (the lab builds an earlier version this way).
# The 5S module (fives-service, fives-scanner) is part of it when its directories are in the copy.
set -euo pipefail
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "${B2S_SOURCE:-$SCRIPTS/..}" && pwd)"

services() {
  echo auth-service core-service capsule-runner frontend-service wizard-ui
  [ -d "$SRC/fives-service" ] && echo fives-service
  [ -d "$SRC/fives-scanner" ] && echo fives-scanner
  return 0
}
redis_image() { grep -oE 'docker\.io/library/redis:[0-9.]+' "$SRC/podman-compose.yml" | head -1; }
image_of() { echo "localhost/b2s-$1:latest"; }

build_one() {
  local svc=$1
  [ -f "$SRC/$svc/Containerfile" ] || { echo "Pas de Containerfile pour $svc dans $SRC" >&2; return 1; }
  echo "  image $(image_of "$svc")"
  case "$svc" in
    # Built from the root (podman-compose.yml: context « . », filtered by the .containerignore of the root): they take
    # b2s_common (shared/), or files of capsule-runner for fives-scanner
    auth-service|core-service|capsule-runner|fives-scanner)
      podman build -q -t "$(image_of "$svc")" -f "$SRC/$svc/Containerfile" "$SRC" >/dev/null ;;
    *) podman build -q -t "$(image_of "$svc")" "$SRC/$svc" >/dev/null ;;
  esac
}

case "${1:-}" in
  list)
    for svc in $(services); do image_of "$svc"; done
    redis_image ;;
  build)
    shift
    if [ $# -eq 0 ]; then set -- $(services); fi
    for svc in "$@"; do build_one "$svc"; done ;;
  save)
    file=${2:?save FILE [IMAGE…]}
    shift 2
    if [ $# -eq 0 ]; then
      mapfile -t images < <("$0" list)
      podman image exists "$(redis_image)" || podman pull -q "$(redis_image)" >/dev/null
    else
      images=("$@")
    fi
    rm -f "$file"
    podman save -q -m --format docker-archive -o "$file" "${images[@]}"
    printf '%s\n' "${images[@]}" ;;
  web)
    dir=${2:?web DIR}
    cid=$(podman create "$(image_of frontend-service)")
    trap 'podman rm -f "$cid" >/dev/null 2>&1 || true' EXIT
    install -d "$dir"
    rm -rf "$dir/build"
    podman cp "$cid:/app/build" "$dir/build"
    podman cp "$cid:/app/package.json" "$dir/package.json" ;;
  *)
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    exit 1 ;;
esac
