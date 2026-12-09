#!/bin/bash
# The offline bundle installed and checked on an EL host WITHOUT network, as a customer installs it
# (docs/hors-ligne.md). The same steps for the CI (.github/workflows/offline-bundle.yml) and the install lab
# (testing/install-lab/lab.sh run offline): run as root on that host.
#   smoke.sh install BUNDLE.tar.gz DB_HOST   no network nor Node.js, npm, compiler, PostgreSQL client; bundle unpacked,
#                                            install.sh --mode native, b2s-ctl init (SMOKE_LOCAL_DB=1: PostgreSQL
#                                            already on this host, its client allowed)
#   smoke.sh check                           the kit from the installation: prerequisites, the Python environments of
#                                            every service and of the wizard without index, Kerberos, the interface
#   smoke.sh all BUNDLE.tar.gz DB_HOST       both
#   smoke.sh images BUNDLE.tar.gz            the bundle « with images » (containers and hybrid modes): its archive
#                                            loaded into an empty Podman storage, every image listed present and
#                                            started WITHOUT network (code and Python packages, interface, Redis);
#                                            as any account of rootless Podman, on the machine that built it too
set -euo pipefail

step() { echo "== $*"; }

do_install() {
  local bundle=${1:?BUNDLE.tar.gz} db_host=${2:?DB_HOST} dir
  step "aucun accès réseau"
  if curl -s -o /dev/null --max-time 5 https://pypi.org/simple/; then echo "cet hôte joint Internet : il ne doit pas" >&2; exit 1; fi
  # SMOKE_LOCAL_DB=1: PostgreSQL installed on this same host beforehand (its client with it), as on a single server
  local tool tools="node npm gcc pg_dump psql"
  [ "${SMOKE_LOCAL_DB:-}" != 1 ] || tools="node npm gcc"
  step "rien d'autre que les paquets de la distribution : ni Node.js, ni npm, ni compilateur$([ "${SMOKE_LOCAL_DB:-}" = 1 ] && echo " (PostgreSQL sur ce serveur)" || echo ", ni client PostgreSQL")"
  for tool in $tools; do
    if command -v "$tool" >/dev/null; then echo "$tool présent : l'hôte d'essai doit en être dépourvu" >&2; exit 1; fi
  done
  step "bundle : $(basename "$bundle")"
  dir=$(mktemp -d /root/bundle.XXXX)
  tar -xzf "$bundle" -C "$dir"
  cd "$dir"/borntoshare-*-offline*
  # The system packages come from the image of the host (no repository is reachable): the RPM from the bundle alone
  ./install.sh --mode native --no-system-packages
  step "b2s-ctl init"
  b2s-ctl init --db-host "$db_host"
  b2s-ctl version
}

do_check() {
  local home svc
  home=$(b2s-ctl home)
  cd "$home"
  step "prérequis lus par le wizard"
  scripts/host-check.sh
  jq -e '.offline.python_found != "" and .offline.web and (.offline.node | length > 0)' secrets/.host-check.json >/dev/null
  jq -c .offline secrets/.host-check.json
  # shellcheck source=/dev/null
  . scripts/lib.sh
  step "environnement du wizard et outil de base de données, depuis le kit"
  ensure_wizard_venv
  PYTHONPATH=wizard-ui .wizard-venv/bin/python -m backend.app.db_tool --help >/dev/null
  for svc in auth-service core-service capsule-runner; do
    step "$svc : environnement depuis le kit, sans index"
    rm -rf "/tmp/b2s-venv-$svc"
    "$(python_for_venv)" -m venv "/tmp/b2s-venv-$svc"
    pip_install "/tmp/b2s-venv-$svc" -r "$svc/requirements.txt"
    [ ! -f "$svc/requirements-kerberos.txt" ] || pip_install "/tmp/b2s-venv-$svc" -r "$svc/requirements-kerberos.txt"
  done
  /tmp/b2s-venv-capsule-runner/bin/python -c 'import gssapi, krb5; print("Kerberos du worker : ok")'
  step "interface et Node.js du kit"
  offline/node/bin/node -e 'require("fs").accessSync("offline/web/build/index.js"); console.log("interface : ok", process.version)'
  rm -rf /tmp/b2s-venv-*
}

do_images() {
  local bundle=${1:?BUNDLE.tar.gz} dir store archive image
  local -a check
  dir=$(mktemp -d)
  store=$(mktemp -d)
  # The storage holds files of the user namespace of Podman: removed from inside it. The paths are written into the
  # trap now: it runs at the exit of the script, when the locals of this function are gone
  # shellcheck disable=SC2064
  trap "podman unshare rm -rf $(printf '%q %q' "$store" "$dir") 2>/dev/null || true" EXIT
  tar -xzf "$bundle" -C "$dir"
  cd "$dir"/borntoshare-*-offline-images
  step "bundle intact"
  sha256sum --quiet -c SHA256SUMS
  archive=$(ls images/borntoshare-images-*.tar 2>/dev/null | head -1 || true)
  { [ -n "$archive" ] && [ -s images/IMAGES ]; } || { echo "ce bundle n'a pas d'images (images/IMAGES)" >&2; exit 1; }
  # A storage of its own, empty: only what the archive brings, never the images built on this machine
  pm() { podman --root "$store/root" --runroot "$store/run" --storage-driver vfs "$@"; }
  step "chargement : $(basename "$archive")"
  pm load -q -i "$archive" >/dev/null
  while IFS= read -r image; do
    [ -n "$image" ] || continue
    pm image exists "$image" || { echo "$image absente de l'archive" >&2; exit 1; }
    case "$image" in
      */b2s-frontend-service:*) check=(node -e 'require("fs").accessSync("build/index.js"); console.log("interface", process.version)') ;;
      */b2s-capsule-runner:*) check=(sh -ec 'python -m pip check >/dev/null; python -c "import app, b2s_common, gssapi, krb5"; echo "code, paquets et Kerberos"') ;;
      */b2s-wizard-ui:*) check=(sh -ec 'python -m pip check >/dev/null; python -c "import backend.app"; echo "code et paquets"') ;;
      */b2s-auth-service:*|*/b2s-core-service:*) check=(sh -ec 'python -m pip check >/dev/null; python -c "import app, b2s_common"; echo "code et paquets"') ;;
      */b2s-*) check=(sh -ec 'python -m pip check >/dev/null; echo "paquets"') ;;
      */redis:*) check=(redis-server --version) ;;
      *) echo "$image : image inattendue dans le bundle" >&2; exit 1 ;;
    esac
    step "$image, sans réseau"
    pm run --rm --network none --entrypoint '' "$image" "${check[@]}"
  done < images/IMAGES
}

case "${1:-}" in
  install) shift; do_install "$@" ;;
  check) do_check ;;
  all) shift; do_install "$@"; do_check ;;
  images) shift; do_images "$@" ;;
  *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
