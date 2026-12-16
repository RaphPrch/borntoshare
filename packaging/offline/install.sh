#!/bin/bash
# Installs BornToShare from its offline bundle, on a server WITHOUT Internet (run as root, from the unpacked bundle).
# Nothing is downloaded: the RPM comes from repo/ beside this script; what the system provides (Python, Redis, httpd,
# Podman…) comes from the repositories already configured on the server (DVD, Satellite, local mirror). PostgreSQL is
# never installed: the database is external, already installed and configured.
#
#   ./install.sh --mode native|containers|hybrid [options]
#     --mode MODE          the way BornToShare will run (the wizard asks it again): decides the system packages
#     --gpg-key FILE       the public key of the publisher, received through another channel: SHA256SUMS.asc and the
#                          signature of the RPM are verified with it (without it, only the checksums are)
#     --no-system-packages the system packages are not installed here (installed by you beforehand)
#     --upgrade            an installation already there: the new RPM, then « b2s-ctl upgrade » to run as its account
#     --check              verifies the bundle and says what would be done, changes nothing
# The steps of the account that runs BornToShare (root in native; in containers or hybrid, the account of rootless
# Podman) are printed at the end: b2s-ctl init, b2s-ctl load-images, b2s-ctl setup.
set -euo pipefail
cd "$(dirname "$0")"
BUNDLE=$PWD

MODE=""; GPG_KEY=""; SYSTEM=1; UPGRADE=""; CHECK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --mode|--gpg-key) [ $# -ge 2 ] || { echo "$1 attend une valeur (--help)" >&2; exit 1; }
      if [ "$1" = --mode ]; then MODE=$2; else GPG_KEY=$2; fi; shift 2 ;;
    --no-system-packages) SYSTEM=""; shift ;;
    --upgrade) UPGRADE=1; shift ;;
    --check) CHECK=1; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "Option inconnue : $1 (--help)" >&2; exit 1 ;;
  esac
done
case "$MODE" in native|containers|hybrid) ;; "") [ -n "$UPGRADE" ] || { echo "--mode native|containers|hybrid attendu" >&2; exit 1; } ;; *) echo "Mode inconnu : $MODE" >&2; exit 1 ;; esac
[ "$(id -u)" = 0 ] || [ -n "$CHECK" ] || { echo "À lancer en root (sudo ./install.sh …)" >&2; exit 1; }
say() { echo "== $*"; }
act() { if [ -n "$CHECK" ]; then echo "   (à faire) $*"; else "$@"; fi; }

# ---- the bundle: intact, and from its publisher when the key is given ----
say "vérification du bundle"
[ -f SHA256SUMS ] || { echo "SHA256SUMS absent : bundle incomplet" >&2; exit 1; }
sha256sum --quiet -c SHA256SUMS || { echo "Bundle altéré : une empreinte de SHA256SUMS ne correspond plus" >&2; exit 1; }
# « || true »: under set -e a failed substitution would stop the script before the message that explains it
RPM=$(ls repo/borntoshare-*.rpm 2>/dev/null | head -1 || true)
[ -n "$RPM" ] || { echo "Aucun RPM dans repo/ : bundle incomplet" >&2; exit 1; }
[ -f MANIFEST ] || { echo "MANIFEST absent : bundle incomplet" >&2; exit 1; }
VERSION=$(sed -n 's/^version=//p' MANIFEST || true)
PYTHON=$(sed -n 's/^python=//p' MANIFEST || true)
EL=$(sed -n 's/^el=//p' MANIFEST || true)
GPGCHECK=0
if [ -n "$GPG_KEY" ]; then
  [ -f "$GPG_KEY" ] || { echo "Clé $GPG_KEY introuvable" >&2; exit 1; }
  [ -f SHA256SUMS.asc ] || { echo "SHA256SUMS.asc absent : ce bundle n'est pas signé" >&2; exit 1; }
  command -v gpg >/dev/null || { echo "gpg absent (paquet gnupg2) : signature invérifiable" >&2; exit 1; }
  ring=$(mktemp -d)
  gpg --homedir "$ring" --batch --quiet --import "$GPG_KEY"
  gpg --homedir "$ring" --batch --quiet --verify SHA256SUMS.asc SHA256SUMS ||
    { rm -rf "$ring"; echo "Signature de SHA256SUMS invalide pour cette clé" >&2; exit 1; }
  rm -rf "$ring"
  act rpm --import "$GPG_KEY"
  GPGCHECK=1
  echo "   signé par la clé donnée : intact et authentique"
else
  echo "   intact (empreintes) ; --gpg-key <clé publique reçue à part> pour vérifier aussi l'éditeur"
fi
echo "   BornToShare $VERSION, EL $EL, Python $PYTHON"
if [ -r /etc/os-release ] && [ -n "$EL" ]; then
  host=$(. /etc/os-release && echo "$ID ${ID_LIKE:-} ${VERSION_ID%%.*}")
  case " $host " in
    *" rhel "*|*" centos "*|*" fedora "*) ;;
    *) echo "Ce bundle est fait pour Enterprise Linux $EL (RHEL, AlmaLinux, Rocky) ; ce serveur : $host" >&2; exit 1 ;;
  esac
  [ "${host##* }" = "$EL" ] || { echo "Ce bundle est fait pour EL $EL, ce serveur est en EL ${host##* }" >&2; exit 1; }
fi

# ---- system packages, from the repositories of this server (never from Internet by this script) ----
PACKAGES=""
# The names of the distribution: EL 10 has no « redis » (Valkey, the same protocol and configuration) and its Python
# 3.12 is « python3 » (EL 9: « python3.12 » beside the 3.9 of the system)
PY_PACKAGE="python$PYTHON"; REDIS_PACKAGE=redis
if [ "${EL:-}" = 10 ]; then
  REDIS_PACKAGE=valkey
  [ "$PYTHON" = 3.12 ] && PY_PACKAGE=python3
fi
case "$MODE" in
  native) PACKAGES="$PY_PACKAGE $REDIS_PACKAGE httpd mod_ssl libatomic krb5-workstation samba-client policycoreutils-python-utils" ;;
  containers) PACKAGES="podman" ;;
  hybrid) PACKAGES="podman httpd mod_ssl policycoreutils-python-utils" ;;
esac
# podman-compose is not in the base repositories of EL: from the wheels of the kit, with the Python of the kit
if [ "$MODE" = containers ] || [ "$MODE" = hybrid ]; then
  command -v podman-compose >/dev/null 2>&1 || PACKAGES="$PACKAGES $PY_PACKAGE"
fi
# Unreachable repositories (an Internet one left enabled) are skipped instead of failing the whole transaction
DNF=(dnf -y --setopt=skip_if_unavailable=True)
LOCAL_REPO=(--repofrompath="borntoshare-offline,file://$BUNDLE/repo" --setopt="borntoshare-offline.gpgcheck=$GPGCHECK")
# Without the system packages, the RPM comes from the bundle alone: its requirements must already be installed (dnf
# says which are missing), and no other repository is even read
[ -n "$SYSTEM" ] || LOCAL_REPO+=(--disablerepo='*' --enablerepo=borntoshare-offline)
if [ -n "$SYSTEM" ] && [ -n "$PACKAGES" ]; then
  say "paquets du système ($MODE) : $PACKAGES"
  # shellcheck disable=SC2086
  act "${DNF[@]}" install $PACKAGES ||
    { echo "Paquets du système introuvables dans les dépôts de ce serveur : configurer le dépôt de la distribution (DVD, Satellite), ou --no-system-packages s'ils sont déjà là" >&2; exit 1; }
fi

# ---- the RPM of BornToShare, from repo/ ----
if [ -n "$UPGRADE" ] || rpm -q borntoshare >/dev/null 2>&1; then
  say "mise à jour de BornToShare : $(basename "$RPM")"
  act "${DNF[@]}" "${LOCAL_REPO[@]}" upgrade borntoshare
else
  say "installation de BornToShare : $(basename "$RPM")"
  act "${DNF[@]}" "${LOCAL_REPO[@]}" install borntoshare
fi

# ---- podman-compose from the kit, when the system has none ----
if { [ "$MODE" = containers ] || [ "$MODE" = hybrid ]; } && ! command -v podman-compose >/dev/null 2>&1; then
  say "podman-compose du kit : /opt/borntoshare/tools/podman-compose"
  act "python$PYTHON" -m venv /opt/borntoshare/tools/podman-compose
  act /opt/borntoshare/tools/podman-compose/bin/pip install -q --disable-pip-version-check --no-index \
    --find-links /usr/share/borntoshare/offline/wheels -r /usr/share/borntoshare/packaging/offline/tools-requirements.txt
  act ln -sfn /opt/borntoshare/tools/podman-compose/bin/podman-compose /usr/local/bin/podman-compose
fi

# ---- what is left to the account that runs BornToShare ----
IMAGES=$(ls "$BUNDLE"/images/borntoshare-images-*.tar 2>/dev/null | head -1 || true)
echo ""
if [ -n "$CHECK" ]; then echo "Vérification seulement : rien n'a été installé."; exit 0; fi
if [ -n "$UPGRADE" ]; then
  echo "BornToShare $VERSION installé. Avec le compte qui le fait tourner :"
  [ -z "$IMAGES" ] || [ "$MODE" = native ] || echo "  b2s-ctl load-images $IMAGES"
  echo "  b2s-ctl upgrade"
  exit 0
fi
echo "BornToShare $VERSION installé. Ensuite, avec le compte qui le fera tourner (root en natif ; en conteneurs ou"
echo "hybride, le compte de Podman rootless) :"
if [ "$MODE" = native ]; then
  echo "  b2s-ctl init --db-host <serveur PostgreSQL>"
else
  echo "  b2s-ctl init --home <dossier de ce compte> --db-host <serveur PostgreSQL>"
  if [ -n "$IMAGES" ]; then echo "  b2s-ctl load-images $IMAGES"; else echo "  (ce bundle n'a pas d'images : prendre celui « avec images » pour le mode $MODE)"; fi
fi
echo "  b2s-ctl setup        # le wizard : ouvrir le lien affiché"
