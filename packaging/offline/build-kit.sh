#!/bin/bash
# Builds the offline bundle of BornToShare, on a machine WITH Internet and Podman (the CI: .github/workflows/
# offline-bundle.yml). The server that installs it needs no Internet: only the repositories of its distribution (DVD,
# Satellite, local mirror) for what the system provides (Python, Redis, httpd, Podman…). PostgreSQL is never in it.
#
#   packaging/offline/build-kit.sh [--images] [--sign KEY_ID]
#     B2S_VERSION=1.2.0 B2S_RELEASE=1   the version of the RPM (default: the tag vX.Y.Z of HEAD, else 0.<date>, release
#                                       1.git<commit>)
#     NODE_VERSION=26.x.y               the Node.js of the interface (default: the latest 26.x, its checksum verified)
#     B2S_EL=9                          the distribution the kit is for (AlmaLinux image of the build: same glibc,
#                                       same Python B2S_PYTHON)
#
# Steps, all in containers of the distribution (nothing installed on the build machine):
#   1. the release: the files of HEAD (git archive), without the tests and the CI; the 5S module when its directories
#      are in the working copy (private repository: never in a public build)
#   2. offline/wheels: the Python packages of every service, of the wizard and of podman-compose, built as wheels for
#      Python B2S_PYTHON (gssapi and krb5 compiled here: the server needs no compiler)
#   3. offline/web and offline/node: the interface built with npm, and the Node.js runtime that serves it
#   4. the RPM (packaging/rpm/borntoshare.spec), signed with --sign
#   5. --images: the images of every service (the same Containerfiles as make deploy) and Redis, in one podman save
#   6. the bundle: dist/borntoshare-<version>-el<N>-x86_64-offline[-images].tar.gz = repo/ (RPM + repodata),
#      images/ (with --images), install.sh, SHA256SUMS (+ SHA256SUMS.asc and the public key with --sign)
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT=$PWD

IMAGES=""; SIGN=""
while [ $# -gt 0 ]; do
  case "$1" in
    --images) IMAGES=1; shift ;;
    --sign) SIGN=$2; shift 2 ;;
    *) echo "Option inconnue : $1 (--images, --sign KEY_ID)" >&2; exit 1 ;;
  esac
done

EL="${B2S_EL:-9}"
PYTHON="${B2S_PYTHON:-3.12}"
BUILD_IMAGE="docker.io/library/almalinux:$EL"
COMMIT=$(git rev-parse --short=12 HEAD)
TAG=$(git describe --tags --exact-match 2>/dev/null || true)
if [ -n "${B2S_VERSION:-}" ]; then
  VERSION=$B2S_VERSION; RELEASE="${B2S_RELEASE:-1}"
elif [[ "$TAG" =~ ^v([0-9]+(\.[0-9]+)*)$ ]]; then
  VERSION=${BASH_REMATCH[1]}; RELEASE="${B2S_RELEASE:-1}"
else
  VERSION="0.$(date -u +%Y%m%d)"; RELEASE="${B2S_RELEASE:-1.git$COMMIT}"
fi
[[ "$VERSION" =~ ^[0-9A-Za-z.+~_]+$ && "$RELEASE" =~ ^[0-9A-Za-z.+~_]+$ ]] || { echo "Version RPM invalide : $VERSION-$RELEASE" >&2; exit 1; }
NAME="borntoshare-$VERSION"
BUNDLE="borntoshare-$VERSION-$RELEASE-el$EL-x86_64-offline${IMAGES:+-images}"
WORK="$ROOT/build/offline"
echo "== BornToShare $VERSION-$RELEASE (commit $COMMIT), EL $EL, Python $PYTHON"

rm -rf "$WORK"
mkdir -p "$WORK/$NAME" "$WORK/out" "$ROOT/dist"

# ---- 1. the release ----------------------------------------------------------------------------------------------
git archive --format=tar HEAD | tar -xf - -C "$WORK/$NAME"
rm -rf "$WORK/$NAME/testing" "$WORK/$NAME/.github"
for private in fives-service fives-scanner; do
  if [ -d "$private" ]; then
    echo "   module 5S : $private (dépôt privé, présent dans la copie de travail)"
    tar -C "$ROOT" --exclude='__pycache__' --exclude='tests' -cf - "$private" | tar -xf - -C "$WORK/$NAME"
  fi
done
if [ -d wizard-ui/backend/app/sql/fives ] && [ ! -d "$WORK/$NAME/wizard-ui/backend/app/sql/fives" ]; then
  cp -r wizard-ui/backend/app/sql/fives "$WORK/$NAME/wizard-ui/backend/app/sql/fives"
fi
KIT="$WORK/$NAME/offline"
mkdir -p "$KIT/wheels" "$KIT/web" "$KIT/node"
echo "$VERSION-$RELEASE" > "$KIT/VERSION"
echo "$PYTHON" > "$KIT/PYTHON"

# ---- 2 and 3. wheels, interface, Node.js: in the distribution the kit is for -------------------------------------
echo "== paquets Python (wheels pour Python $PYTHON), interface et Node.js"
podman run --rm -v "$WORK/$NAME:/kit:z" -e PYTHON="$PYTHON" -e NODE_VERSION="${NODE_VERSION:-}" "$BUILD_IMAGE" bash -ec '
  dnf -y -q install "python$PYTHON" "python$PYTHON-pip" "python$PYTHON-devel" gcc krb5-devel xz tar findutils >/dev/null
  cd /kit
  # Every requirements file of the release, the Kerberos ones included, and the tools of the containers mode
  reqs=$(ls */requirements.txt capsule-runner/requirements-kerberos.txt packaging/offline/tools-requirements.txt 2>/dev/null | grep -v "^frontend-service/")
  args=(); for r in $reqs; do args+=(-r "$r"); done
  "python$PYTHON" -m pip wheel -q --disable-pip-version-check --wheel-dir offline/wheels "${args[@]}"
  # Proof that every environment installs from the wheels alone, without an index (as on the server)
  for r in $reqs; do
    "python$PYTHON" -m venv /tmp/check && /tmp/check/bin/pip install -q --disable-pip-version-check --no-index --find-links offline/wheels -r "$r"
    rm -rf /tmp/check
  done
  ls offline/wheels | sort > offline/WHEELS

  # Node.js: the official build for linux-x64, its checksum verified against SHASUMS256.txt
  base=https://nodejs.org/dist
  if [ -n "$NODE_VERSION" ]; then dir="v$NODE_VERSION"; else dir=latest-v26.x; fi
  curl -fsSL "$base/$dir/SHASUMS256.txt" -o /tmp/SHASUMS256.txt
  file=$(grep -oE "node-v[0-9.]+-linux-x64\.tar\.xz" /tmp/SHASUMS256.txt | head -1)
  curl -fsSL "$base/$dir/$file" -o "/tmp/$file"
  (cd /tmp && grep " $file\$" SHASUMS256.txt | sha256sum -c -)
  tar -xJf "/tmp/$file" -C /tmp
  src=/tmp/${file%.tar.xz}
  install -D -m 0755 "$src/bin/node" offline/node/bin/node
  install -m 0644 "$src/LICENSE" offline/node/LICENSE
  offline/node/bin/node --version > offline/NODE

  # The interface: built as in its image (npm ci, npm run build), only build/ and package.json kept
  export PATH="$src/bin:$PATH"
  cp -r frontend-service /tmp/frontend
  (cd /tmp/frontend && npm ci --no-fund --no-audit >/dev/null && npm run build >/dev/null)
  cp -r /tmp/frontend/build offline/web/build
  cp /tmp/frontend/package.json offline/web/package.json
'
{
  echo "version=$VERSION-$RELEASE"
  echo "commit=$COMMIT"
  echo "el=$EL"
  echo "python=$PYTHON"
  echo "node=$(cat "$KIT/NODE")"
  echo "wheels=$(wc -l < "$KIT/WHEELS")"
  echo "built=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$KIT/MANIFEST"
cat "$KIT/MANIFEST"

# ---- 4. the RPM --------------------------------------------------------------------------------------------------
echo "== RPM"
tar -C "$WORK" -czf "$WORK/out/$NAME.tar.gz" "$NAME"
podman run --rm -v "$WORK/out:/out:z" -v "$ROOT/packaging/rpm:/spec:ro,z" "$BUILD_IMAGE" bash -ec "
  dnf -y -q install rpm-build createrepo_c >/dev/null
  rpmbuild -bb --define '_topdir /tmp/rpm' --define '_sourcedir /out' --define 'b2s_version $VERSION' \
    --define 'b2s_release $RELEASE' --define 'b2s_python $PYTHON' /spec/borntoshare.spec >/dev/null
  mkdir -p /out/repo && cp /tmp/rpm/RPMS/x86_64/*.rpm /out/repo/
"
mkdir -p "$WORK/$BUNDLE/repo"
mv "$WORK"/out/repo/*.rpm "$WORK/$BUNDLE/repo/"
if [ -n "$SIGN" ]; then
  echo "== signature de l'RPM ($SIGN)"
  gpg --batch --yes --armor --export "$SIGN" > "$WORK/$BUNDLE/RPM-GPG-KEY-borntoshare"
  command -v rpmsign >/dev/null || { echo "rpmsign absent (paquet rpm-sign) : signature impossible" >&2; exit 1; }
  rpmsign --define "_gpg_name $SIGN" --addsign "$WORK/$BUNDLE"/repo/*.rpm
fi
podman run --rm -v "$WORK/$BUNDLE/repo:/repo:z" "$BUILD_IMAGE" bash -ec 'dnf -y -q install createrepo_c >/dev/null && createrepo_c -q /repo'

# ---- 5. the images (containers and hybrid) -----------------------------------------------------------------------
if [ -n "$IMAGES" ]; then
  echo "== images"
  services="auth-service core-service capsule-runner frontend-service wizard-ui"
  for private in fives-service; do [ -d "$WORK/$NAME/$private" ] && services="$services $private"; done
  list=()
  for svc in $services; do
    podman build -q -t "localhost/b2s-$svc:latest" "$WORK/$NAME/$svc" >/dev/null
    list+=("localhost/b2s-$svc:latest")
  done
  if [ -d "$WORK/$NAME/fives-scanner" ]; then
    podman build -q -t localhost/b2s-fives-scanner:latest -f "$WORK/$NAME/fives-scanner/Containerfile" "$WORK/$NAME" >/dev/null
    list+=(localhost/b2s-fives-scanner:latest)
  fi
  redis=$(grep -oE 'docker\.io/library/redis:[0-9.]+' podman-compose.yml | head -1)
  podman pull -q "$redis" >/dev/null
  list+=("$redis")
  mkdir -p "$WORK/$BUNDLE/images"
  podman save -q -m --format docker-archive -o "$WORK/$BUNDLE/images/borntoshare-images-$VERSION-$RELEASE.tar" "${list[@]}"
  printf '%s\n' "${list[@]}" > "$WORK/$BUNDLE/images/IMAGES"
fi

# ---- 6. the bundle -----------------------------------------------------------------------------------------------
echo "== bundle"
install -m 0755 packaging/offline/install.sh "$WORK/$BUNDLE/install.sh"
cp "$KIT/MANIFEST" "$WORK/$BUNDLE/MANIFEST"
(cd "$WORK/$BUNDLE" && find . -type f ! -name SHA256SUMS ! -name SHA256SUMS.asc -printf '%P\n' | sort | xargs -d '\n' sha256sum > SHA256SUMS)
if [ -n "$SIGN" ]; then gpg --batch --yes --local-user "$SIGN" --armor --detach-sign -o "$WORK/$BUNDLE/SHA256SUMS.asc" "$WORK/$BUNDLE/SHA256SUMS"; fi
tar -C "$WORK" -czf "$ROOT/dist/$BUNDLE.tar.gz" "$BUNDLE"
(cd "$ROOT/dist" && sha256sum "$BUNDLE.tar.gz" > "$BUNDLE.tar.gz.sha256")
echo "Bundle : dist/$BUNDLE.tar.gz ($(du -h "$ROOT/dist/$BUNDLE.tar.gz" | cut -f1))"
