#!/bin/bash
# Install lab: plays a real installation of BornToShare (wizard, then scripts/deploy.sh) on simulated hosts, each a
# container with its own hostname, address and Podman, on an isolated network with no Internet access. Test only:
# nothing here is part of an installation.
#
#   testing/install-lab/lab.sh images              lab images + archive of the product images under test
#   testing/install-lab/lab.sh run containers      one scenario: up, install, checks, clean, report
#   testing/install-lab/lab.sh run hybrid
#   testing/install-lab/lab.sh down <scenario>     removes what a scenario created (after an interruption)
#   testing/install-lab/lab.sh report              summary of the runs (Markdown)
#   B2S_LAB_DRIVE=api …                             the wizard by its API instead of its screens
#   B2S_LAB_SKIP_BUILD=1 …                          the :latest product images as they are (no build from the code)
#   B2S_LAB_KEEP=1 …                                the hosts stay up after the checks (diagnosis), then lab.sh down
#
# Scenarios
#   containers  lab-db (PostgreSQL) + lab-app (every service and the interface in Podman)
#   hybrid      lab-db + lab-app (services in Podman, ports open to the annex) + lab-web (annex web server: systemd,
#               httpd, Node.js; the interface is pushed to it over SSH with a key made for this run)
#   offline     lab-db + lab-app WITHOUT Internet: the offline bundle (packaging/offline/build-kit.sh, or
#               B2S_LAB_BUNDLE=<bundle .tar.gz>) installed by its install.sh, b2s-ctl init, then the wizard and the
#               checks of native; no Node.js, npm, compiler nor PostgreSQL client on the host
#   worker-native  as « worker », without container: lab-app and lab-worker run systemd services (Python, kinit)
#   fives-remote   lab-db + lab-app (services in Podman) + lab-fives (the 5S module on its server: Podman, sshd, an
#               account with a password only); the module and its license as for « fives »
#   fives-storage  as « native » with the 5S module, its inventory on lab-duck and its Parquet lake on lab-lake (each
#               without container, reached over SSH with an account that has a password only; data folders of their own)
#   core        lab-db + lab-pilot (the wizard only, without container) + lab-app (the server of BornToShare, without
#               container, reached over SSH with an account that has a password only): « Vérifier le serveur
#               BornToShare » with that password, the installation prepared on lab-pilot, sent and deployed on lab-app
#   worker      lab-db + lab-app (services in Podman) + lab-worker (the worker on another server: systemd, sshd,
#               Podman; an account with a password only, sudo asking for it): « Vérifier le serveur du worker » with
#               that password, then the deployment pushes the worker there; Redis in TLS with its own account
#   allinone    ONE server WITHOUT Internet for everything: PostgreSQL 17 installed on lab-app beforehand (PGDG
#               packages), prepared by scripts/db/prepare-postgres.sh of the RPM, then the bundle as « offline »,
#               the wizard on localhost and the checks of native
#
# After the installation, the first start (/setup) is played as an administrator does it (zone, directory and file
# server left for later) up to the dashboard; B2S_LAB_FIRST_SETUP=0 stops at the first sign-in.
#
# Everything of a run lives in $B2S_LAB_CACHE/runs/<date>-<scenario> (default ~/.cache/b2s-install-lab): the
# report, the generated configuration (secrets masked), the logs. The passwords of a run are test values made for
# it, in 0600 files, removed with the run's hosts.
set -Eeuo pipefail
# A scenario stopped by set -e says where: a run of « hybrid » was cut at its start twice, without any message
trap 'echo "== arrêt : ligne $LINENO, commande : $BASH_COMMAND (code $?)" >&2' ERR
LAB="$(cd "$(dirname "$0")" && pwd)"
REPO="$(git -C "$LAB" rev-parse --show-toplevel)"
CACHE="${B2S_LAB_CACHE:-$HOME/.cache/b2s-install-lab}"
PRODUCT_IMAGES=(localhost/b2s-core-service:latest localhost/b2s-auth-service:latest localhost/b2s-capsule-runner:latest
  localhost/b2s-frontend-service:latest docker.io/library/redis:8.10 docker.io/library/postgres:17)
CONTROLLER_IMAGE="${B2S_LAB_CONTROLLER_IMAGE:-localhost/b2s-pw:latest}"
# Scenario « fives »: the licensed 5S module (its code beside this one, gitignored here: fives-service, fives-scanner,
# wizard-ui/backend/app/sql/fives) and its lab license (B2S_LAB_LICENSE, a file; the key of the CORP lab by default)
FIVES_IMAGES=(localhost/b2s-fives-service:latest localhost/b2s-fives-scanner:latest)
LAB_LICENSE="${B2S_LAB_LICENSE:-$HOME/.b2s-license/license_corp.txt}"

say() { printf '\n== %s\n' "$*"; }

# ---- images ---------------------------------------------------------------------------------------------------------
images() {
  mkdir -p "$CACHE"
  podman image exists localhost/b2s-lab-app-host || podman build -q -t localhost/b2s-lab-app-host -f "$LAB/Containerfile.app-host" "$LAB"
  podman image exists localhost/b2s-lab-web-host || podman build -q -t localhost/b2s-lab-web-host -f "$LAB/Containerfile.web-host" "$LAB"
  podman image exists localhost/b2s-lab-worker-host || podman build -q -t localhost/b2s-lab-worker-host -f "$LAB/Containerfile.worker-host" "$LAB"
  podman image exists localhost/b2s-lab-native-host || podman build -q -t localhost/b2s-lab-native-host -f "$LAB/Containerfile.native-host" "$LAB"
  podman image exists localhost/b2s-lab-offline-host || podman build -q -t localhost/b2s-lab-offline-host -f "$LAB/Containerfile.offline-host" "$LAB"
  podman image exists "$CONTROLLER_IMAGE" || podman build -q -t "$CONTROLLER_IMAGE" -f "$LAB/Containerfile.controller" "$LAB"
  # The product images are built from this working copy first (B2S_LAB_SKIP_BUILD=1: the :latest images as they are),
  # otherwise an old image would be tested with new scripts
  if [ "${B2S_LAB_SKIP_BUILD:-0}" != 1 ]; then
    say "construction des images produit depuis le code"
    # The one way the product builds its images (scripts/images.sh: make deploy and the offline kit too)
    "$REPO/scripts/images.sh" build core-service auth-service capsule-runner frontend-service >/dev/null
    if [ "${LAB_FIVES:-}" = 1 ]; then "$REPO/scripts/images.sh" build fives-service fives-scanner >/dev/null; fi
  fi
  # The wizard runs on the host (never in a container), in its own Python environment: the simulated hosts of
  # containers and hybrid have no Internet, so its packages come from a wheelhouse made here for their Python, once
  # per requirements file (pip of the simulated host told by /etc/pip.conf, as an offline kit would)
  local wheels="$CACHE/wizard-wheels-$(sha256sum "$REPO/wizard-ui/requirements.txt" | cut -c1-12)"
  if [ ! -d "$wheels" ]; then
    say "paquets Python du wizard pour les hôtes sans Internet"
    install -d "$wheels.tmp"
    podman run --rm -v "$REPO/wizard-ui/requirements.txt:/r.txt:ro,z" -v "$wheels.tmp:/w:z" localhost/b2s-lab-app-host \
      sh -ec 'python3 -m venv /tmp/v && /tmp/v/bin/pip download -q --disable-pip-version-check -d /w -r /r.txt' >/dev/null
    mv "$wheels.tmp" "$wheels"
  fi
  WIZARD_WHEELS=$wheels
  # The images the product takes as they are (Redis, and PostgreSQL for lab-db): pulled when this machine has none
  # (a fresh one, a CI runner)
  local image
  for image in docker.io/library/redis:8.10 docker.io/library/postgres:17; do
    podman image exists "$image" || podman pull -q "$image" >/dev/null
  done
  # The product images under test, saved once per set of image ids (the archive is reloaded in each simulated host)
  local ids
  [ "${LAB_FIVES:-}" = 1 ] && PRODUCT_IMAGES+=("${FIVES_IMAGES[@]}")
  ids=$(podman image inspect --format '{{.Id}}' "${PRODUCT_IMAGES[@]}" | sha256sum | cut -c1-16)
  if [ "$(cat "$CACHE/product-images.id" 2>/dev/null)" != "$ids" ]; then
    say "archive des images produit ($ids)"
    rm -f "$CACHE/product-images.tar"
    podman save -m -o "$CACHE/product-images.tar" "${PRODUCT_IMAGES[@]}"
    echo "$ids" > "$CACHE/product-images.id"
  fi
}

# The images of the version an upgrade starts from (B2S_LAB_FROM, main by default), built from its code and archived
# apart; the :latest images are then built again from this working copy (images)
images_from() {
  local src="$CACHE/from-src" ref="${B2S_LAB_FROM:-main}"
  say "images de la version de départ ($ref, $(git -C "$REPO" rev-parse --short "$ref"))"
  rm -rf "$src" && mkdir -p "$src"
  git -C "$REPO" archive "$ref" | tar -x -C "$src"
  # The script of this copy, on the code of the starting version
  B2S_SOURCE="$src" "$REPO/scripts/images.sh" build core-service auth-service capsule-runner frontend-service >/dev/null
  rm -f "$CACHE/product-images-from.tar"
  podman save -m -o "$CACHE/product-images-from.tar" "${PRODUCT_IMAGES[@]}"
  echo "$ref $(git -C "$REPO" rev-parse --short "$ref")" > "$CACHE/product-images-from.ref"
  rm -f "$CACHE/product-images.id"   # the :latest images are those of the old version now: archived again by images
}

# ---- one scenario ---------------------------------------------------------------------------------------------------
setup_scenario() {
  SCEN="$1"
  # TOPO: the hosts of the scenario; « faults » breaks a hybrid installation one way at a time
  case "$SCEN" in containers) NET_N=31; TOPO=containers ;; hybrid) NET_N=32; TOPO=hybrid ;; faults) NET_N=33; TOPO=hybrid ;;
    native) NET_N=34; TOPO=native ;; restore) NET_N=35; TOPO=containers ;; upgrade) NET_N=36; TOPO=containers ;;
    fives) NET_N=37; TOPO=containers ;; offline) NET_N=38; TOPO=offline ;; allinone) NET_N=39; TOPO=offline ;;
    worker) NET_N=40; TOPO=containers ;;
    core) NET_N=41; TOPO=native ;;
    worker-native) NET_N=42; TOPO=native ;;
    fives-remote) NET_N=43; TOPO=containers ;;
    fives-storage) NET_N=44; TOPO=native ;;
    *) echo "scénario inconnu : $SCEN (containers, hybrid, faults, native, restore, upgrade, fives, offline, allinone, worker, worker-native, fives-remote, fives-storage, core)" >&2; exit 1 ;; esac
  # WORKER: the worker on its own host, lab-worker
  WORKER=""; case "$SCEN" in worker|worker-native) WORKER=1 ;; esac
  # The image of the worker server: Podman for the worker in a container, the native host (Python, kinit) without
  WORKER_IMAGE=localhost/b2s-lab-worker-host; [ "$SCEN" = worker-native ] && WORKER_IMAGE=localhost/b2s-lab-native-host
  # FIVES_REMOTE: the 5S module on its own host, lab-fives (an image with Podman and sshd, as a worker server)
  FIVES_REMOTE=""; [ "$SCEN" = fives-remote ] && FIVES_REMOTE=1
  # STORAGE: the inventory of the module on lab-duck, its Parquet lake on lab-lake (native hosts: Python, sshd)
  STORAGE=""; [ "$SCEN" = fives-storage ] && STORAGE=1
  # CORE: the wizard on lab-pilot, the server of BornToShare (lab-app) installed from it over SSH
  CORE=""; [ "$SCEN" = core ] && CORE=1
  # DB_LOCAL: PostgreSQL on lab-app itself (allinone), reached there by localhost; else on its own host, lab-db
  DB_LOCAL=""; DB_HOST_NAME=lab-db
  [ "$SCEN" = allinone ] && { DB_LOCAL=1; DB_HOST_NAME=localhost; }
  # The interface published by httpd on lab-app: HTTPS with the certificate of the lab; allinone keeps the default of
  # the wizard, HTTP without certificate (HTTPS set later)
  WEB_URL=https://lab-app
  [ "$SCEN" = allinone ] && WEB_URL=http://lab-app
  P="b2s-lab-$SCEN"
  NET="$P"
  SUBNET="10.89.$NET_N.0/24"
  IP_DB="10.89.$NET_N.5"; IP_APP="10.89.$NET_N.10"; IP_WEB="10.89.$NET_N.20"; IP_WORKER="10.89.$NET_N.30"; IP_PILOT="10.89.$NET_N.15"; IP_FIVES="10.89.$NET_N.40"
  IP_DUCK="10.89.$NET_N.50"; IP_LAKE="10.89.$NET_N.52"
}

# Appends a step to the steps file of the run: step NAME OK(0|1) SECONDS DETAIL
step() {
  python3 - "$RUN/steps.json" "$1" "$2" "$3" "$4" <<'PY'
import json, sys
path, name, ok, seconds, detail = sys.argv[1:]
try:
    steps = json.load(open(path))
except (OSError, ValueError):
    steps = []
steps.append({"step": name, "ok": ok == "0", "seconds": float(seconds), "detail": detail[:900], "by": "lab"})
json.dump(steps, open(path, "w"), indent=2, ensure_ascii=False)
PY
  if [ "$2" = 0 ]; then echo "OK  $1 · ${4:0:160}"; else echo "KO  $1 · ${4:0:160}"; fi
}

# check NAME COMMAND…: runs it, records ok/ko, its duration and the last lines of its output
check() {
  local name="$1" started out rc
  shift
  started=$SECONDS
  set +e
  out=$("$@" 2>&1)
  rc=$?
  set -e
  step "$name" "$rc" "$((SECONDS - started))" "$(echo "$out" | tail -8)"
  return 0
}

# The directory of the installation on lab-app: the copy of the code, or the one of b2s-ctl init (offline)
APP_DIR=/srv/borntoshare
app() { podman exec -w "$APP_DIR" "$P-app" "$@"; }
# The tools of the PostgreSQL server as its administrator (a local connection on its host): lab-db, or lab-app itself
# when everything is on one server (the postgres system account, the PGDG layout)
db_psql() { if [ -n "$DB_LOCAL" ]; then podman exec -i -u postgres "$P-app" /usr/pgsql-17/bin/psql "$@"; else podman exec -i "$P-db" psql -U postgres "$@"; fi; }
db_pg_dump() { if [ -n "$DB_LOCAL" ]; then podman exec -u postgres "$P-app" /usr/pgsql-17/bin/pg_dump "$@"; else podman exec "$P-db" pg_dump -U postgres "$@"; fi; }
# SQL on the PostgreSQL server as its administrator: db_sql DATABASE STATEMENT…
db_sql() { local database=$1; shift; db_psql -At -v ON_ERROR_STOP=1 -d "$database" -c "$*" </dev/null; }
db_tables() { db_sql "$1" "SELECT COUNT(*) FROM pg_tables WHERE schemaname = 'public'"; }
# The local administrator still there (its data kept): fails when it is not
db_admin_kept() { local n; n=$(db_sql borntoshare "SELECT COUNT(*) FROM identities WHERE username = 'admin'"); echo "administrateurs : $n"; [ "$n" = 1 ]; }
db_installed() { echo "borntoshare : $(db_tables borntoshare) tables, borntoshare_logs : $(db_tables borntoshare_logs) tables"; db_admin_kept; }
# No database nor table of the former inventory of the 5S module in PostgreSQL (it is in fives-analytics)
db_no_inventory() {
  local bases tables
  bases=$(db_sql postgres "SELECT COUNT(*) FROM pg_database WHERE datname LIKE '%inventory%'")
  tables=$(db_sql b2s_fives "SELECT COUNT(*) FROM pg_tables WHERE schemaname = 'public'
    AND tablename IN ('file_inventory', 'fingerprints', 'folder_stats', 'content_history', 'score_history')")
  echo "bases d'inventaire : $bases, tables d'inventaire : $tables"
  [ "$bases" = 0 ] && [ "$tables" = 0 ]
}
# Every table and view dropped, the databases, their accounts and their rights kept (a server reinstalled by the wizard)
db_wipe() {
  local d
  for d in borntoshare borntoshare_logs; do
    db_psql -q -v ON_ERROR_STOP=1 -d "$d" <<'SQL'
DO $$ DECLARE r record; BEGIN
  FOR r IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
    EXECUTE format('DROP TABLE IF EXISTS %I CASCADE', r.tablename);
  END LOOP;
END $$;
SQL
  done
  echo "tables : $(db_tables borntoshare) et $(db_tables borntoshare_logs)"
}
# The backups of the PostgreSQL server itself (its administrator, as postgres on lab-db), when make backup leaves them to it
db_dba_dump() {
  local d
  for d in borntoshare borntoshare_logs; do
    db_pg_dump --clean --if-exists -d "$d" > "$RUN/dba-$d.sql"
    echo "$d : $(wc -l < "$RUN/dba-$d.sql") lignes"
  done
}
db_dba_restore() {
  local d
  for d in borntoshare borntoshare_logs; do
    db_psql -q -v ON_ERROR_STOP=1 -d "$d" < "$RUN/dba-$d.sql" >/dev/null
    rm -f "$RUN/dba-$d.sql"
  done
  echo "tables : $(db_tables borntoshare) et $(db_tables borntoshare_logs)"
}
web() { podman exec "$P-web" "$@"; }
worker() { podman exec "$P-worker" "$@"; }
pilot() { podman exec -w /srv/borntoshare "$P-pilot" "$@"; }
fives_host() { podman exec "$P-fives" "$@"; }
duck() { podman exec "$P-duck" "$@"; }
lake() { podman exec "$P-lake" "$@"; }
# A host that the wizard reaches over SSH: an account labops with a password only (a test value of the run, in the
# file given), sudo asking for it (group wheel), sshd accepting passwords
password_account() {  # container password-file
  podman exec "$1" sh -c 'id labops >/dev/null 2>&1 || useradd -m -G wheel labops; install -d /etc/ssh/sshd_config.d;
    printf "PasswordAuthentication yes\n" > /etc/ssh/sshd_config.d/10-lab.conf; systemctl enable --now sshd >/dev/null 2>&1; systemctl restart sshd'
  { printf 'labops:'; cat "$2"; printf '\n'; } | podman exec -i "$1" chpasswd
}
# The host of the wizard: lab-app, or lab-pilot when the server of BornToShare is another one
wiz() { if [ -n "$CORE" ]; then pilot "$@"; else app "$@"; fi; }
secret() { head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "${1:-32}"; }

up() {
  setup_scenario "$1"
  RUN="$CACHE/runs/$(date +%Y%m%d-%H%M%S)-$SCEN"
  mkdir -p "$RUN/repo" "$RUN/storage" "$RUN/config"
  chmod 0700 "$RUN"
  echo "$RUN" > "$CACHE/current-$SCEN"
  say "$SCEN : hôtes simulés ($SUBNET$([ "$TOPO" = native ] && echo ", lab-app avec accès Internet" || echo ", sans accès Internet")) — $RUN"
  # Closed network, except for native: it installs its Python packages and builds its interface (PyPI, npm), as a real
  # server does (an internal network has no DNS for outside names, even with a second network)
  podman network create $([ "$TOPO" = native ] || echo --internal) --subnet "$SUBNET" "$NET" >/dev/null
  # Test values made for this run only
  (umask 077; secret 24 > "$RUN/db-root.pw"; secret 20 > "$RUN/admin.pw")

  # PostgreSQL on its own host; on lab-app itself for allinone (prepared there after the bundle, below)
  if [ -z "$DB_LOCAL" ]; then
    podman run -d --name "$P-db" --hostname lab-db --network "$NET:ip=$IP_DB,alias=lab-db" \
      -e POSTGRES_PASSWORD_FILE=/run/lab/root.pw -v "$RUN/db-root.pw:/run/lab/root.pw:ro,z" \
      docker.io/library/postgres:17 >/dev/null
    # The database answers before the wizard checks it (a first start initialises its files: up to a minute)
    for _ in $(seq 1 45); do
      podman exec "$P-db" pg_isready -q -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break
      sleep 2
    done
  fi

  # The code under test (the report gives its commit, « -dirty » when it is not committed yet)
  # The working copy as it is (tracked and staged files, untracked ones left out): a lot is tried before its commit.
  # git stash create changes nothing; it prints nothing when the copy is clean
  local tree
  tree=$(git -C "$REPO" stash create)
  if [ "$SCEN" = upgrade ]; then
    # Installed first: the previous version, its own .env.example; this working copy replaces it later
    git -C "$REPO" archive "${B2S_LAB_FROM:-main}" | tar -x -C "$RUN/repo"
    echo "${tree:-HEAD}" > "$RUN/tree-new"
    echo "$(cat "$CACHE/product-images-from.ref") → $(git -C "$REPO" describe --always --dirty)" > "$RUN/commit"
  else
    git -C "$REPO" archive "${tree:-HEAD}" | tar -x -C "$RUN/repo"
    git -C "$REPO" describe --always --dirty > "$RUN/commit"
  fi
  # The 5S module: copied beside, as its documentation says (docs/module-5s.md)
  if [ "${LAB_FIVES:-}" = 1 ]; then
    (cd "$REPO" && tar -cf - --exclude=__pycache__ --exclude=.pytest_cache fives-service fives-scanner \
      wizard-ui/backend/app/sql/fives) | tar -x -C "$RUN/repo"
    echo "module 5S : $(git -C "${FIVES_REPO:-$HOME/b2s-fives-module}" describe --always --dirty 2>/dev/null || echo copie)" >> "$RUN/commit"
  fi
  # Native: the wizard as its single executable when it is built (make wizard-binary), as a customer may receive it
  if [ "$TOPO" = native ] && [ -x "$REPO/dist/b2s-wizard" ]; then install -D -m 0755 "$REPO/dist/b2s-wizard" "$RUN/repo/dist/b2s-wizard"; fi
  local origin="http://lab-app:3000"
  [ "$TOPO" = hybrid ] && origin="https://lab-web"
  { [ "$TOPO" = native ] || [ "$TOPO" = offline ]; } && origin="$WEB_URL"
  # .env of a new installation (as the documentation asks: .env.example filled in), the wizard adds the rest
  sed -e "s|^INTERNAL_TOKEN=.*|INTERNAL_TOKEN=$(secret 48)|" -e "s|^PRINCIPAL_SIGNING_KEY=.*|PRINCIPAL_SIGNING_KEY=$(secret 48)|" \
      -e "s|^DB_HOST=.*|DB_HOST=lab-db|" -e "s|^FRONTEND_PUBLIC_ORIGIN=.*|FRONTEND_PUBLIC_ORIGIN=$origin|" \
      "$RUN/repo/.env.example" > "$RUN/repo/.env"
  chmod 0600 "$RUN/repo/.env"
  # The simulated hosts in Podman get the product images from an archive, never from a build (no Internet there):
  # they are prebuilt images, as with the offline kit (scripts/images.sh is not run by make wizard nor make deploy)
  case "$TOPO" in containers|hybrid) echo "B2S_PREBUILT_IMAGES=1" >> "$RUN/repo/.env" ;; esac
  # The annex of the lab accepts the key of the run only (no password): the wizard uses it (B2S_WEB_SSH_KEY)
  [ "$TOPO" = hybrid ] && echo "B2S_WEB_SSH_KEY=/root/.ssh/lab_ed25519" >> "$RUN/repo/.env"
  # The simulated servers share the disk of this machine: the free space asked of the storage of the 5S, lowered
  [ -n "$STORAGE" ] && printf 'B2S_ANALYTICS_MIN_FREE_GB=1\nB2S_LAKE_MIN_FREE_GB=1\n' >> "$RUN/repo/.env"

  if [ "$TOPO" = offline ]; then
    # Offline: the bundle only, on a host without Internet; installed as its documentation says (docs/hors-ligne.md)
    podman run -d --name "$P-app" --hostname lab-app --network "$NET:ip=$IP_APP,alias=lab-app" \
      "localhost/b2s-lab-$([ -n "$DB_LOCAL" ] && echo allinone || echo offline)-host" >/dev/null
    for _ in $(seq 1 30); do podman exec "$P-app" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
    podman exec "$P-app" sh -c 'install -d -m 0755 /etc/pki/lab && openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj /CN=lab-app \
      -addext subjectAltName=DNS:lab-app -keyout /etc/pki/lab/web.key -out /etc/pki/lab/web.crt 2>/dev/null && chmod 0600 /etc/pki/lab/web.key'
    podman cp "$BUNDLE_FILE" "$P-app:/root/bundle.tar.gz"
    podman cp "$REPO/packaging/offline/smoke.sh" "$P-app:/root/smoke.sh"
    # The same steps as the CI (packaging/offline/smoke.sh): no network nor Node.js, npm, compiler, PostgreSQL client;
    # install.sh, b2s-ctl init, then the kit
    check "hors ligne : bundle installé sans réseau ni outils de construction (install.sh, RPM, b2s-ctl init)" \
      podman exec -e SMOKE_LOCAL_DB="$DB_LOCAL" "$P-app" /root/smoke.sh install /root/bundle.tar.gz "$DB_HOST_NAME"
    if [ -n "$DB_LOCAL" ]; then
      # As docs/installation.md says: PostgreSQL installed beforehand, then prepared by the script the RPM brings;
      # BornToShare reaches it on this server (127.0.0.1, localhost)
      check "un seul serveur : PostgreSQL 17 préparé sur lab-app (prepare-postgres.sh du RPM)" \
        podman exec "$P-app" /usr/share/borntoshare/scripts/db/prepare-postgres.sh 127.0.0.1
    fi
    check "hors ligne : kit (prérequis, environnements sans index, Kerberos, interface)" podman exec "$P-app" /root/smoke.sh check
    APP_DIR=/opt/borntoshare/install
    app sh -c "if grep -q '^FRONTEND_PUBLIC_ORIGIN=' .env; then sed -i 's|^FRONTEND_PUBLIC_ORIGIN=.*|FRONTEND_PUBLIC_ORIGIN=$origin|' .env; else echo FRONTEND_PUBLIC_ORIGIN=$origin >> .env; fi"
  elif [ "$TOPO" = native ]; then
    # Native: systemd, the Python and Redis of the distribution; the second network gives it PyPI and npm (as a real server)
    podman run -d --name "$P-app" --hostname lab-app --network "$NET:ip=$IP_APP,alias=lab-app" \
      -v "$RUN/repo:/srv/borntoshare:z" localhost/b2s-lab-native-host >/dev/null
    for _ in $(seq 1 30); do app systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
    app sh -c 'install -d -m 0755 /etc/pki/lab && openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj /CN=lab-app \
      -addext subjectAltName=DNS:lab-app -keyout /etc/pki/lab/web.key -out /etc/pki/lab/web.crt 2>/dev/null && chmod 0600 /etc/pki/lab/web.key'
    check "hôte lab-app (natif) : systemd, Python, Redis, httpd, Node.js" app sh -c 'systemctl is-system-running; python3.12 --version; redis-server --version | cut -c1-40; httpd -v | head -1; node --version'
    if [ -n "$CORE" ]; then
      # The pilot: the code (as an administrator unpacks it), the wizard only; lab-app gets the installation over SSH
      podman run -d --name "$P-pilot" --hostname lab-pilot --network "$NET:ip=$IP_PILOT,alias=lab-pilot" \
        -v "$RUN/repo:/srv/borntoshare:z" localhost/b2s-lab-native-host >/dev/null
      for _ in $(seq 1 30); do pilot systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
      # lab-app: an account with a password only (a test value of this run), sudo asking for it, sshd
      (umask 077; secret 20 > "$RUN/core.pw")
      app sh -c 'useradd -m -G wheel labops && printf "PasswordAuthentication yes\n" > /etc/ssh/sshd_config.d/10-lab.conf && systemctl enable --now sshd'
      { printf 'labops:'; cat "$RUN/core.pw"; printf '\n'; } | podman exec -i "$P-app" chpasswd
      check "hôte lab-pilot : le wizard seul (Python, SSH)" pilot sh -c 'python3.12 --version && ssh -V 2>&1'
    fi
  else
    podman run -d --privileged --name "$P-app" --hostname lab-app --network "$NET:ip=$IP_APP,alias=lab-app" \
      -v "$RUN/repo:/srv/borntoshare:z" -v "$RUN/storage:/var/lib/containers:z" \
      -v "$CACHE/$([ "$SCEN" = upgrade ] && echo product-images-from.tar || echo product-images.tar):/lab/images.tar:ro,z" \
      -v "$CACHE/product-images.tar:/lab/images-new.tar:ro,z" -v "$WIZARD_WHEELS:/lab/wheels:ro,z" localhost/b2s-lab-app-host >/dev/null
    check "hôte lab-app : images produit chargées (sans registre)" app podman load -q -i /lab/images.tar
    app sh -c 'printf "[global]\nno-index = true\nfind-links = /lab/wheels\n" > /etc/pip.conf'
  fi

  if [ -n "$WORKER" ]; then
    # The worker server: an account with a password only (a test value of this run), sudo asking for it
    (umask 077; secret 20 > "$RUN/worker.pw")
    podman run -d --privileged --name "$P-worker" --hostname lab-worker --network "$NET:ip=$IP_WORKER,alias=lab-worker" \
      "$WORKER_IMAGE" >/dev/null
    for _ in $(seq 1 30); do worker systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
    password_account "$P-worker" "$RUN/worker.pw"
    check "hôte lab-worker : systemd, sshd, sudo avec mot de passe" worker sh -c 'systemctl is-active sshd && sudo -l -U labops | tail -1; podman --version 2>/dev/null || python3.12 --version'
  fi
  if [ -n "$STORAGE" ]; then
    # Two servers for the storage of the module: an account with a password only (a test value of this run), sudo asking for it
    local h ip
    for h in duck lake; do
      ip=$([ "$h" = duck ] && echo "$IP_DUCK" || echo "$IP_LAKE")
      (umask 077; secret 20 > "$RUN/$h.pw")
      podman run -d --name "$P-$h" --hostname "lab-$h" --network "$NET:ip=$ip,alias=lab-$h" localhost/b2s-lab-native-host >/dev/null
      for _ in $(seq 1 30); do podman exec "$P-$h" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
      password_account "$P-$h" "$RUN/$h.pw"
    done
    check "hôtes lab-duck et lab-lake : systemd, sshd, Python 3.12, sudo avec mot de passe" duck sh -c 'systemctl is-active sshd && python3.12 --version && sudo -l -U labops | tail -1'
  fi
  if [ -n "$FIVES_REMOTE" ]; then
    (umask 077; secret 20 > "$RUN/fives.pw")
    podman run -d --privileged --name "$P-fives" --hostname lab-fives --network "$NET:ip=$IP_FIVES,alias=lab-fives" localhost/b2s-lab-worker-host >/dev/null
    for _ in $(seq 1 30); do fives_host systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
    password_account "$P-fives" "$RUN/fives.pw"
    check "hôte lab-fives : systemd, sshd, Podman, sudo avec mot de passe" fives_host sh -c 'systemctl is-active sshd && podman --version && sudo -l -U labops | tail -1'
  fi

  if [ "$TOPO" = hybrid ]; then
    ssh-keygen -q -t ed25519 -N '' -C "b2s-install-lab" -f "$RUN/lab_ed25519"
    podman run -d --name "$P-web" --hostname lab-web --network "$NET:ip=$IP_WEB,alias=lab-web" localhost/b2s-lab-web-host >/dev/null
    for _ in $(seq 1 30); do web systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 2; done
    podman cp "$RUN/lab_ed25519.pub" "$P-web:/home/labdeploy/.ssh/authorized_keys"
    web sh -c 'chown labdeploy: /home/labdeploy/.ssh/authorized_keys && chmod 0600 /home/labdeploy/.ssh/authorized_keys'
    web sh -c 'install -d -m 0755 /etc/pki/lab && openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj /CN=lab-web \
      -addext subjectAltName=DNS:lab-web -keyout /etc/pki/lab/web.key -out /etc/pki/lab/web.crt 2>/dev/null && chmod 0600 /etc/pki/lab/web.key'
    app install -d -m 0700 /root/.ssh
    podman cp "$RUN/lab_ed25519" "$P-app:/root/.ssh/lab_ed25519"
    app chmod 0600 /root/.ssh/lab_ed25519
    check "hôte lab-web : systemd, sshd, httpd, Node.js" web sh -c 'systemctl is-active sshd && httpd -v | head -1 && node --version'
  fi
}

plan_json() {
  local deploy
  if [ "$TOPO" = native ] || [ "$TOPO" = offline ]; then
    deploy='{"mode": "native", "web": {"location": "local", "server_name": "lab-app", "https_port": 443, "cert": "/etc/pki/lab/web.crt", "key": "/etc/pki/lab/web.key"}}'
    # HTTP, the default of the wizard: no certificate, port 80
    [ "${WEB_URL%%:*}" = http ] && deploy='{"mode": "native", "web": {"location": "local", "server_name": "lab-app", "https_port": 80, "cert": "", "key": ""}}'
    # The worker on lab-worker, without container too
    [ -n "$WORKER" ] && deploy=$(jq -c --arg ip "$IP_WORKER" '. + {worker: {location: "remote", host: "lab-worker", ip: $ip, ssh_user: "labops", api_host: "lab-app", redis_tls: true, tls_source: "ca"}}' <<<"$deploy")
    # The server of BornToShare is lab-app, installed from lab-pilot over SSH
    [ -n "$CORE" ] && deploy=$(jq -c --arg ip "$IP_APP" '. + {core: {location: "remote", host: "lab-app", ip: $ip, ssh_user: "labops"}}' <<<"$deploy")
    # The lake calls the core: the name of lab-app seen from the other servers
    [ -n "$STORAGE" ] && deploy=$(jq -c '. + {network: {api_host: "lab-app", core_port: 8102, auth_port: 8101, fives_port: 8105}}' <<<"$deploy")
  elif [ -n "$FIVES_REMOTE" ]; then
    deploy=$(jq -n --arg ip "$IP_FIVES" '{mode: "containers", web: {origin: "http://lab-app:3000", published_port: 3000},
      fives_server: {location: "remote", host: "lab-fives", ip: $ip, ssh_user: "labops", api_host: "lab-app"}}')
  elif [ -n "$WORKER" ]; then
    deploy=$(jq -n --arg ip "$IP_WORKER" '{mode: "containers", web: {origin: "http://lab-app:3000", published_port: 3000},
      worker: {location: "remote", host: "lab-worker", ip: $ip, ssh_user: "labops", api_host: "lab-app", redis_tls: true, tls_source: "ca"}}')
  elif [ "$TOPO" = containers ]; then
    deploy='{"mode": "containers", "web": {"origin": "http://lab-app:3000", "published_port": 3000}}'
  else
    deploy=$(jq -n --arg ip "$IP_WEB" '{mode: "hybrid",
      web: {location: "annex", server_name: "lab-web", https_port: 443, cert: "/etc/pki/lab/web.crt", key: "/etc/pki/lab/web.key"},
      network: {auth_port: 8101, core_port: 8102, fives_port: 8105, web_host: "lab-web", web_ip: $ip, api_host: "lab-app",
                push: "ssh", ssh_user: "labdeploy", ssh_key: "/root/.ssh/lab_ed25519"}}')
  fi
  # B2S_LAB_DRIVE: « screens » (default) plays the wizard by its screens in a browser, « api » calls its API
  # The account given to the wizard: postgres of lab-db, or b2s_admin made by prepare-postgres.sh on a single server
  local db_user=postgres db_password
  db_password=$(cat "$RUN/db-root.pw")
  if [ -n "$DB_LOCAL" ]; then db_user=b2s_admin; db_password=$(podman exec "$P-app" cat /root/b2s_admin.pw); fi
  jq -n --arg root "$db_password" --arg db_user "$db_user" --arg db_host "$DB_HOST_NAME" --arg admin "$(cat "$RUN/admin.pw")" --argjson deploy "$deploy" --arg scen "$SCEN" --arg topo "$TOPO" --arg web_url "$WEB_URL" \
     --arg token "$(wiz cat secrets/.wizard-token 2>/dev/null)" --arg wizard_url "http://$([ -n "$CORE" ] && echo lab-pilot || echo lab-app):8080" \
     --arg drive "$(case "$SCEN" in faults|upgrade|worker|worker-native|core|fives-remote|fives-storage) echo api ;; *) echo "${B2S_LAB_DRIVE:-screens}" ;; esac)" \
     --argjson storage "$(if [ -n "$STORAGE" ]; then jq -nc --arg duck "$IP_DUCK" --arg lake "$IP_LAKE" '{
        analytics: {location: "remote", host: "lab-duck", ip: $duck, ssh_user: "labops", dir: "/srv/b2s-duck"},
        lake: {location: "remote", host: "lab-lake", ip: $lake, ssh_user: "labops", dir: "/srv/b2s-lake", api_host: "lab-app"}}'; else echo '{"analytics": {"location": "local"}}'; fi)" \
     --argjson first_setup "$(first_setup_played && echo true || echo false)" \
     --arg license "$([ "${LAB_FIVES:-}" = 1 ] && tr -d '[:space:]' < "$LAB_LICENSE")" '{
    scenario: $scen, drive: $drive, first_setup: $first_setup, wizard_url: $wizard_url, wizard_token: $token,
    app_url: (if $topo == "containers" then "http://lab-app:3000" elif ($topo == "native" or $topo == "offline") then $web_url else "https://lab-web" end),
    plan: ({server: {host: $db_host, port: 5432, user: $db_user, password: $root},
           app: {db_name: "borntoshare", logging_db_name: "borntoshare_logs", user: "b2s_app", migrate_user: "b2s_migrate"},
           admin: {username: "admin", email: "admin@lab.test", password: ("Lab-" + $admin + "-9a")},
           modules: {governance: true}, deploy: $deploy}
          + (if $license != "" then {modules: {governance: true, fives: true}, license: $license,
                                     fives: ({db_name: "b2s_fives", user: "b2s_fives"} + $storage)} else {} end))}'
}

# « Vérifier le serveur du worker », as the wizard does it: the password of the account typed once (a file of the run,
# never a command line), the key of BornToShare and sudo installed with it, then what the server offers
worker_server_checked() {
  local body
  body=$(jq -n --rawfile pw "$RUN/worker.pw" --arg mode "$([ "$TOPO" = native ] && echo native || echo containers)" \
    '{host: "lab-worker", user: "labops", password: ($pw | rtrimstr("\n")), mode: $mode}')
  printf '%s' "$body" | podman exec -i -w "$APP_DIR" "$P-app" sh -c 'umask 077; cat > /tmp/worker-check.json'
  # make wizard returns before the wizard listens: wait for it (401 without its token)
  check "wizard : à l'écoute" app sh -c 'for i in $(seq 1 60); do c=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/); [ "$c" != 000 ] && echo "HTTP $c après $i s" && exit 0; sleep 1; done; exit 1'
  check "wizard : « Vérifier le serveur du worker » avec le mot de passe, une fois" app sh -c \
    'out=$(curl -s --max-time 90 -H "X-Wizard-Token: $(cat secrets/.wizard-token)" -H "Content-Type: application/json" --data @/tmp/worker-check.json http://127.0.0.1:8080/api/worker/check);
     rm -f /tmp/worker-check.json; echo "$out"; echo "$out" | jq -e ".reachable and .sudo == \"nopasswd\" and ((.podman | length > 0) or (.python | length > 0))" >/dev/null'
  check "wizard : le mot de passe n'est resté nulle part (ni fichier, ni programme askpass)" app sh -c \
    'left=$(ls -A secrets | grep -E "^\.(ssh-password|askpass)" || true); [ -z "$left" ] && echo "aucun fichier de mot de passe"'
}

# What the pilot keeps and what it sent: lab-app runs BornToShare by itself
checks_core_pilot() {
  check "serveur distant : installation reçue sur lab-app (/opt/borntoshare/install)" app sh -c 'ls .env Makefile scripts/deploy.sh >/dev/null && grep "^B2S_CORE_LOCATION=" .env'
  check "serveur distant : lab-pilot ne garde aucun mot de passe des comptes" pilot sh -c 'left=$(ls secrets/b2s_* 2>/dev/null); [ -z "$left" ] && echo "aucun" || { echo "$left"; exit 1; }'
  check "serveur distant : aucun service BornToShare sur lab-pilot" pilot sh -c '! systemctl list-units "b2s-*" --no-legend | grep -q . && echo "aucun"'
  check "serveur distant : journal de l'installation sur lab-pilot, déploiement sur lab-app" sh -c \
    "podman exec $P-pilot grep -c 'déploiement |' /var/log/borntoshare/wizard/install.log && podman exec $P-app test -s /var/log/borntoshare/deploy.log && echo 'deploy.log présent sur lab-app'"
  check "serveur distant : rapport d'installation écrit par lab-app" pilot sh -c 'grep -m1 "Serveur BornToShare" /var/log/borntoshare/wizard/install-report.md'
}

# « Vérifier le serveur du module 5S »: the password of lab-fives typed once (a file of the run)
fives_server_checked() {
  local body
  body=$(jq -n --rawfile pw "$RUN/fives.pw" '{host: "lab-fives", user: "labops", password: ($pw | rtrimstr("\n")), mode: "containers"}')
  printf '%s' "$body" | podman exec -i -w "$APP_DIR" "$P-app" sh -c 'umask 077; cat > /tmp/fives-check.json'
  check "wizard : à l'écoute" app sh -c 'for i in $(seq 1 60); do c=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/); [ "$c" != 000 ] && echo "HTTP $c après $i s" && exit 0; sleep 1; done; exit 1'
  check "wizard : « Vérifier le serveur du module 5S » avec le mot de passe, une fois" app sh -c \
    'out=$(curl -s --max-time 90 -H "X-Wizard-Token: $(cat secrets/.wizard-token)" -H "Content-Type: application/json" --data @/tmp/fives-check.json http://127.0.0.1:8080/api/fives/check);
     rm -f /tmp/fives-check.json; echo "$out"; echo "$out" | jq -e ".reachable and .sudo == \"nopasswd\" and (.podman | length > 0)" >/dev/null'
}

# The worker on lab-worker without container: its services, its agent reached from lab-app, nothing of it on lab-app
checks_worker_native() {
  check "worker distant (natif) : aucune unité du worker sur lab-app" app sh -c '! systemctl list-units "b2s-agent*" "b2s-jobs*" "b2s-scans*" --no-legend | grep -q . && echo "aucune"'
  check "worker distant (natif) : services actifs sur lab-worker" worker sh -c 'systemctl is-active b2s-worker-agent b2s-worker-jobs b2s-worker-scans'
  check "worker distant (natif) : clé de BornToShare et sudo installés depuis le mot de passe" worker sh -c 'grep -c b2s-deploy@ /home/labops/.ssh/authorized_keys && cat /etc/sudoers.d/b2s-deploy'
  check "worker distant (natif) : agent sain, file des travaux en TLS joignable" worker sh -c 'curl -sk https://127.0.0.1:8443/health | grep -q "\"job_queue\":\"ok\"" && echo "agent et file : ok"'
  check "worker distant (natif) : agent HTTPS joint depuis lab-app" app sh -c 'curl -sk -o /dev/null -w "%{http_code}\n" https://lab-worker:8443/health | grep 200'
}

# « Vérifier le serveur » of the inventory and of the lake, as the wizard does it: the password typed once (a file of
# the run, never a command line), then Python, sudo and the free space of the folder
storage_servers_checked() {
  local h role dir body
  check "wizard : à l'écoute" app sh -c 'for i in $(seq 1 60); do c=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/); [ "$c" != 000 ] && echo "HTTP $c après $i s" && exit 0; sleep 1; done; exit 1'
  for h in duck lake; do
    role=$([ "$h" = duck ] && echo analytics || echo lake); dir="/srv/b2s-$h"
    body=$(jq -n --rawfile pw "$RUN/$h.pw" --arg host "lab-$h" --arg dir "$dir" '{host: $host, user: "labops", password: ($pw | rtrimstr("\n")), dir: $dir}')
    printf '%s' "$body" | podman exec -i -w "$APP_DIR" "$P-app" sh -c "umask 077; cat > /tmp/$role-check.json"
    check "wizard : « Vérifier le serveur » ($role) avec le mot de passe, une fois : Python, sudo, espace libre de $dir" app sh -c \
      "out=\$(curl -s --max-time 90 -H \"X-Wizard-Token: \$(cat secrets/.wizard-token)\" -H 'Content-Type: application/json' --data @/tmp/$role-check.json http://127.0.0.1:8080/api/storage/$role/check);
       rm -f /tmp/$role-check.json; echo \"\$out\"; echo \"\$out\" | jq -e '.reachable and .sudo == \"nopasswd\" and (.python | length > 0) and .folder.free_gb > 0' >/dev/null"
  done
}

# The inventory on lab-duck and the lake on lab-lake, without container: their units, their folders, the module
# reaching its inventory in HTTPS, an export of the lake written in its folder
checks_fives_storage() {
  check "inventaire 5S distant : aucune unité b2s-analytics sur lab-app" app sh -c '! systemctl list-unit-files b2s-analytics.service --no-legend | grep -q . && echo "aucune"'
  check "inventaire 5S distant : service actif sur lab-duck, fichier DuckDB dans son dossier" duck sh -c 'systemctl is-active b2s-fives-analytics && ls -l /srv/b2s-duck/fives.duckdb && stat -c "%U" /srv/b2s-duck'
  check "inventaire 5S distant : HTTPS, certificat de l'autorité de l'installation vérifié depuis lab-app" app sh -c 'curl -s -o /dev/null -w "%{http_code}\n" --cacert analytics-certs/ca.pem https://lab-duck:8460/health | grep 200'
  check "inventaire 5S distant : le module le nomme (ANALYTICS_URL)" app sh -c 'grep -E "^ANALYTICS_(URL|CA)=" /etc/borntoshare/env/fives-service.env'
  check "lac Parquet distant : service actif sur lab-lake, dossier au compte du module" lake sh -c 'systemctl is-active b2s-lake && stat -c "%U %a" /srv/b2s-lake && grep -E "^B2S_LAKE_URI=" /etc/borntoshare-fives/fives-lake.env'
  check "lac Parquet distant : un export lancé à la main (inventaire, base du module, core joints)" lake sh -c \
    'cd /opt/borntoshare-fives/fives-service && set -a && . /etc/borntoshare-fives/fives-lake.env && set +a && runuser -u b2s-fives -- venv/bin/python -m app.lake export | tail -c 600'
  check "lac Parquet distant : l'usage du lac lu" lake sh -c \
    'cd /opt/borntoshare-fives/fives-service && set -a && . /etc/borntoshare-fives/fives-lake.env && set +a && runuser -u b2s-fives -- venv/bin/python -m app.lake usage | tail -c 400'
  check "stockage 5S : journaux de l'installation sur lab-duck et lab-lake" duck sh -c 'grep -c "prêt" /var/log/borntoshare/install-fives.log'
}

# The module on lab-fives: its three services there, nothing of it on lab-app, reached by the core and the interface
checks_fives_remote() {
  check "5S distant : aucun conteneur du module sur lab-app" app sh -c '! podman ps --format "{{.Names}}" | grep -E "^fives-" && echo "aucun"'
  check "5S distant : services du module actifs sur lab-fives" fives_host sh -c 'systemctl is-active b2s-fives-analytics b2s-fives b2s-fives-scanner'
  check "5S distant : l'API du module jointe depuis le core (8105)" app podman exec core-service python3 -c "
import urllib.request
print(urllib.request.urlopen('http://lab-fives:8105/health', timeout=10).status)"
  check "5S distant : l'interface et le core le nomment" app sh -c 'podman exec frontend-service printenv B2S_FIVES_URL; podman exec core-service printenv B2S_FIVES_URL'
  check "5S distant : journal de l'installation sur lab-fives" fives_host sh -c 'grep -c "Module 5S prêt" /var/log/borntoshare/install-fives.log'
}

# « Vérifier le serveur BornToShare » from lab-pilot: the password of lab-app typed once (a file of the run)
core_server_checked() {
  local body
  body=$(jq -n --rawfile pw "$RUN/core.pw" '{host: "lab-app", user: "labops", password: ($pw | rtrimstr("\n"))}')
  printf '%s' "$body" | podman exec -i -w /srv/borntoshare "$P-pilot" sh -c 'umask 077; cat > /tmp/core-check.json'
  check "wizard : à l'écoute (lab-pilot)" pilot sh -c 'for i in $(seq 1 60); do c=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/); [ "$c" != 000 ] && echo "HTTP $c après $i s" && exit 0; sleep 1; done; exit 1'
  check "wizard : « Vérifier le serveur BornToShare » avec le mot de passe, une fois" pilot sh -c \
    'out=$(curl -s --max-time 90 -H "X-Wizard-Token: $(cat secrets/.wizard-token)" -H "Content-Type: application/json" --data @/tmp/core-check.json http://127.0.0.1:8080/api/core/check);
     rm -f /tmp/core-check.json; echo "$out"; echo "$out" | jq -e ".reachable and .sudo == \"nopasswd\"" >/dev/null'
}

# The first start (/setup) played by the controller after the first sign-in: not for the scenarios that break or
# replace the installation right after it, nor with the 5S module (its own steps)
first_setup_played() { [ "${B2S_LAB_FIRST_SETUP:-1}" = 1 ] && [ "${LAB_FIVES:-}" != 1 ] && case "$SCEN" in faults|upgrade) false ;; *) true ;; esac; }
# What /setup recorded: the zone typed by the controller (SETUP_ZONE of controller.py)
db_setup_done() { local zones; zones=$(db_sql borntoshare "SELECT name FROM zones ORDER BY id"); echo "zones : ${zones//$'\n'/, }"; grep -qx "Zone du labo" <<<"$zones"; }

checks_after_install() {
  local services="core-service auth-service capsule-runner redis"
  [ -n "$WORKER" ] && services="core-service auth-service redis"
  [ "$TOPO" = containers ] && services="$services frontend-service"
  # Configuration generated by the wizard and the deployment (secret values masked)
  check "configuration : .env complété par le wizard" app sh -c "grep -E '^(B2S_DEPLOY_MODE|DB_HOST|FRONTEND_PUBLIC_ORIGIN|B2S_WEB_[A-Z_]+|B2S_API_HOST|B2S_[A-Z]+_PORT)=' .env"
  app sh -c "sed -E 's/^([A-Z_]*(TOKEN|KEY|PASSWORD|SECRET)[A-Z_]*)=.*/\1=***masqué***/' .env" > "$RUN/config/env.masked" || true
  app sh -c 'podman secret ls --format "{{.Name}}"' > "$RUN/config/podman-secrets.txt" || true
  cp "$RUN/repo/podman-compose.yml" "$RUN/config/"; [ "$TOPO" = hybrid ] && cp "$RUN/repo/podman-compose.hybrid.yml" "$RUN/config/"
  app sh -c 'cat secrets/.deploy.log 2>/dev/null' > "$RUN/config/deploy.log" || true
  check "configuration : secrets podman créés" app sh -c 'names=$(podman secret ls --format "{{.Name}}" | sort | tr "\n" " "); echo "$names"; echo "$names" | grep -q b2s_db_core'
  check "images et versions en service" app sh -c "podman ps --format '{{.Names}} {{.Image}} {{.ImageID}}' | sort"
  check "healthchecks : services sains ($services)" app sh -c "for s in $services; do st=\$(podman inspect -f '{{.State.Health.Status}}' \$s 2>/dev/null || echo absent); echo \"\$s \$st\"; [ \"\$st\" = healthy ] || bad=1; done; [ -z \"\${bad:-}\" ]"
  check "connectivité : core → base et file Redis (/health)" app podman exec core-service python3 -c "import urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8000/health').read().decode())"
  if [ -z "$WORKER" ]; then
    check "connectivité : core → auth-service, capsule-runner" app podman exec core-service python3 -c "
import urllib.request
for url in ('http://auth-service:8000/health', 'http://capsule-runner:8080/health'):
    print(url, urllib.request.urlopen(url, timeout=5).status)"
  else
    checks_worker
  fi
  check "bases initialisées (tables, administrateur)" db_installed
  if [ "$TOPO" = hybrid ]; then
    check "hybride : services publiés pour l'annexe (B2S_API_BIND)" app sh -c "podman port auth-service; podman port core-service"
    check "hybride : lab-web joint auth et core sur lab-app" web sh -c 'curl -s -o /dev/null -w "auth %{http_code}\n" http://lab-app:8101/health && curl -s -o /dev/null -w "core %{http_code}\n" http://lab-app:8102/health'
    check "hybride : b2s-web et httpd actifs sur lab-web (systemd)" web sh -c 'systemctl is-active b2s-web httpd && systemctl is-enabled b2s-web httpd'
    check "hybride : vhost et certificat sur lab-web" web sh -c 'httpd -t 2>&1 | tail -1; curl -sk -o /dev/null -w "https://lab-web/login %{http_code}\n" https://lab-web/login'
    web cat /etc/httpd/conf.d/borntoshare.conf > "$RUN/config/lab-web-borntoshare.conf" 2>/dev/null || true
    web sh -c "sed -E 's/=.*/=***masqué***/' /etc/borntoshare/web.secrets; cat /etc/borntoshare/web.env" > "$RUN/config/lab-web-env.masked" 2>/dev/null || true
  fi
}

# The worker on lab-worker: installed there, reached from lab-app, its jobs taken from Redis in TLS with its own account
checks_worker() {
  check "worker distant : aucun worker sur lab-app" app sh -c '! podman container exists capsule-runner && echo "capsule-runner absent de lab-app"'
  check "worker distant : service b2s-worker actif sur lab-worker" worker sh -c 'systemctl is-active b2s-worker && systemctl is-enabled b2s-worker'
  check "worker distant : clé de BornToShare et sudo installés depuis le mot de passe" worker sh -c \
    'grep -c b2s-deploy@ /home/labops/.ssh/authorized_keys && cat /etc/sudoers.d/b2s-deploy'
  check "worker distant : agent HTTPS joint depuis le core (certificat de l'autorité de l'installation)" app podman exec core-service python3 -c "
import ssl, urllib.request
ctx = ssl.create_default_context(cafile='/etc/b2s/certs/agent-ca.pem')
print(urllib.request.urlopen('https://lab-worker:8443/health', timeout=10, context=ctx).status)"
  check "worker distant : Redis en TLS seulement pour lab-worker (rediss, compte b2s_worker)" worker sh -c \
    'podman exec b2s-worker python -c "import os, redis; from b2s_common import secret_files; secret_files.load(); u=os.environ[\"CAPSULE_BROKER_URL\"]; print(u.split(\"@\")[0].split(\":\")[0], redis.Redis.from_url(u).ping())"'
  check "worker distant : le compte b2s_worker ne lit pas les sessions" worker sh -c \
    'podman exec b2s-worker python -c "import os, redis; from b2s_common import secret_files; secret_files.load(); r=redis.Redis.from_url(os.environ[\"CAPSULE_BROKER_URL\"])
try:
    r.get(\"bts:auth:x\"); print(\"LU\"); raise SystemExit(1)
except redis.exceptions.NoPermissionError: print(\"refusé\")"'
  # No worker on lab-app: a job of the core that ends was taken by the one of lab-worker
  check "worker distant : un travail du core exécuté sur lab-worker" core_py <<'PY'
import asyncio, time, uuid
from sqlalchemy import text
from app.core.db import SessionLocal
from app.services.provisioning_jobs import create_and_publish_job
created = asyncio.run(create_and_publish_job(payload={
    "correlation_id": f"lab_{uuid.uuid4().hex}", "job_type": "INFRA_HEALTH", "action": "infra_health_check", "status": "QUEUED",
    "payload_json": {"action": "infra_health_check", "payload": {"targets": [], "timeout": 5, "verify_tls": False, "trigger": "install-lab"}}}))
db = SessionLocal()
row = None
for _ in range(60):
    row = db.execute(text("SELECT id, status, error_message FROM provisioning_jobs WHERE id = :id"), {"id": created["job_id"]}).mappings().first()
    db.rollback()
    if row and str(row["status"]).upper() in ("SUCCEEDED", "SUCCESS", "DONE", "FAILED"):
        break
    time.sleep(2)
print(dict(row) if row else "travail introuvable")
raise SystemExit(0 if row and str(row["status"]).upper() in ("SUCCEEDED", "SUCCESS", "DONE") else 1)
PY
}

checks_resilience() {
  # Repeated installation: make deploy again on the installed host (idempotent packs, data kept)
  check "réinstallation : make deploy une 2e fois" app sh -c 'FORCE=1 make deploy > /tmp/redeploy.log 2>&1; rc=$?; tail -4 /tmp/redeploy.log; exit $rc'
  check "réinstallation : l'administrateur et ses données restent" db_admin_kept
  # Restart of the services after a stop
  check "redémarrage : arrêt puis reprise des services" app sh -c 'podman stop -t 10 core-service auth-service redis >/dev/null && podman start redis auth-service core-service >/dev/null &&
    for i in $(seq 1 40); do [ "$(podman inspect -f "{{.State.Health.Status}}" core-service)" = healthy ] && echo "core sain après $((i*3)) s" && exit 0; sleep 3; done; exit 1'
  # A degraded situation: the database stops, the core says so, then comes back alone
  check "panne simulée : base indisponible détectée par le core" sh -c "podman stop -t 5 $P-db >/dev/null; sleep 4;
    podman exec -w /srv/borntoshare $P-app podman exec core-service python3 -c \"
import urllib.request, urllib.error
try:
    urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=10); print('health 200 : panne NON détectée'); raise SystemExit(1)
except urllib.error.HTTPError as e:
    print('health', e.code, e.read().decode()[:200])\""
  check "panne simulée : retour de la base, le core redevient sain" sh -c "podman start $P-db >/dev/null;
    for i in \$(seq 1 40); do podman exec $P-app podman exec core-service python3 -c \"import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=5)\" 2>/dev/null && echo \"sain après \$((i*3)) s\" && exit 0; sleep 3; done; exit 1"
}

# ---- faults (11.6): each one must stop with a message that names its cause, then make deploy takes it up again ----
# expect_failure NAME PATTERN COMMAND…: OK when the command fails AND its output matches PATTERN (grep -Ei)
expect_failure() {
  local name="$1" pattern="$2" started out rc
  shift 2
  started=$SECONDS
  set +e
  out=$("$@" 2>&1)
  rc=$?
  set -e
  if [ "$rc" != 0 ] && grep -Eiq "$pattern" <<<"$out"; then
    step "$name" 0 "$((SECONDS - started))" "refusé avec : $(echo "$out" | grep -Ei "$pattern" | tail -2)"
  elif [ "$rc" = 0 ]; then
    step "$name" 1 "$((SECONDS - started))" "NON détecté : la commande a réussi. $(echo "$out" | tail -3)"
  else
    step "$name" 1 "$((SECONDS - started))" "échec sans message explicite (attendu : $pattern) : $(echo "$out" | tail -4)"
  fi
  return 0
}

# The wizard's check of a PostgreSQL server, from the host itself; the JSON (with the password) goes on stdin
server_check_must_fail() {  # json → output; status 0 only when the wizard accepted the server
  local out
  # The token of the wizard from a header file of the host (never an argument)
  app sh -c 'umask 077; printf "X-Wizard-Token: %s\n" "$(cat secrets/.wizard-token)" > secrets/.wizard-header'
  out=$(printf '%s' "$1" | podman exec -i -w /srv/borntoshare "$P-app" curl -s -w ' HTTP%{http_code}' -X POST -H 'content-type: application/json' \
    -H @secrets/.wizard-header --data-binary @- http://127.0.0.1:8080/api/server/check)
  echo "$out"
  case "$out" in *HTTP200) return 0 ;; *) return 1 ;; esac
}

faults_before_install() {
  local root
  root=$(cat "$RUN/db-root.pw")
  for _ in $(seq 1 40); do app curl -sf -o /dev/null http://127.0.0.1:8080/health && break; sleep 3; done
  expect_failure "panne : DNS faux (serveur PostgreSQL inconnu)" "could not translate host name|Name or service not known|lab-nodb" \
    server_check_must_fail "$(jq -nc --arg p "$root" '{host: "lab-nodb", port: 5432, user: "postgres", password: $p}')"
  expect_failure "panne : port fermé (5433)" "Connection refused|could not connect" \
    server_check_must_fail "$(jq -nc --arg p "$root" '{host: "lab-db", port: 5433, user: "postgres", password: $p}')"
}

redeploy() { app bash -c 'FORCE=1 make deploy > /tmp/deploy.out 2>&1; rc=$?; tail -25 /tmp/deploy.out; exit $rc'; }
# The /health of the core; its answer is printed even when it is a 503 (it names the check that fails)
core_health() { app podman exec core-service python3 -c "
import urllib.request, urllib.error
try:
    print(urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=10).read().decode())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode()); raise SystemExit(1)"; }

checks_faults() {
  # Database stopped during a deployment, then back
  podman stop -t 5 "$P-db" >/dev/null
  expect_failure "panne : base arrêtée pendant le déploiement" "lab-db|could not connect|could not translate|Connection refused|psql" redeploy
  podman start "$P-db" >/dev/null; sleep 5
  check "reprise : make deploy après le retour de la base" redeploy

  # Redis stopped: the core says the job queue is down, then recovers
  app podman stop -t 5 redis >/dev/null
  expect_failure "panne : Redis arrêté, signalé par le core" "job_queue|redis|Connection refused" core_health
  app podman start redis >/dev/null
  check "reprise : Redis redémarré, core sain" sh -c "for i in \$(seq 1 30); do podman exec $P-app podman exec core-service python3 -c \"import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=5)\" 2>/dev/null && echo \"sain après \$((i*3)) s\" && exit 0; sleep 3; done; exit 1"

  # Worker stopped: the core cannot reach its agent; a deployment brings it back
  app podman stop -t 5 capsule-runner >/dev/null
  expect_failure "panne : worker arrêté, injoignable depuis le core" "capsule-runner|Name or service|refused|URLError" \
    app podman exec core-service python3 -c "import urllib.request;urllib.request.urlopen('http://capsule-runner:8080/health', timeout=5)"
  check "reprise : make deploy relance le worker" redeploy

  # Missing image on a server without Internet access: the images come from an archive (B2S_PREBUILT_IMAGES=1, as
  # with the offline kit), the deployment says which one is missing and how to load it, and builds nothing
  app podman untag localhost/b2s-core-service:latest localhost/b2s-core-service:latest
  expect_failure "panne : image absente, serveur sans accès au registre" "absente|load-images" redeploy
  app podman load -q -i /lab/images.tar >/dev/null
  check "reprise : image rechargée, make deploy" redeploy

  # Annex web server unreachable during the push of the interface
  podman stop -t 10 "$P-web" >/dev/null
  expect_failure "panne : serveur annexe injoignable (SSH)" "lab-web|ssh|Connection|resolve" redeploy
  podman start "$P-web" >/dev/null
  for _ in $(seq 1 30); do web systemctl is-active sshd >/dev/null 2>&1 && break; sleep 2; done
  check "reprise : annexe revenue, make deploy" redeploy

  # SSH to the annex (11.4): a key it does not know, an account without sudo, a host key that changed
  app sh -c 'ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/lab_unknown && sed -i "s|^B2S_WEB_SSH_KEY=.*|B2S_WEB_SSH_KEY=/root/.ssh/lab_unknown|" .env'
  expect_failure "panne SSH : clé inconnue de l'annexe" "Permission denied|publickey" redeploy
  app sh -c 'sed -i "s|^B2S_WEB_SSH_KEY=.*|B2S_WEB_SSH_KEY=/root/.ssh/lab_ed25519|" .env && rm -f /root/.ssh/lab_unknown*'
  web mv /etc/sudoers.d/labdeploy /root/labdeploy.sudoers
  expect_failure "panne SSH : compte sans sudo sur l'annexe" "sudo|password is required|not in the sudoers" redeploy
  web mv /root/labdeploy.sudoers /etc/sudoers.d/labdeploy
  web sh -c 'rm -f /etc/ssh/ssh_host_*key* && ssh-keygen -A >/dev/null && systemctl restart sshd'
  expect_failure "panne SSH : clé d'hôte de l'annexe changée" "HOST IDENTIFICATION HAS CHANGED|Host key verification failed" redeploy
  # The administrator checks the new key, then removes the old one from known_hosts
  app ssh-keygen -R lab-web >/dev/null 2>&1
  check "reprise : clé d'hôte acceptée, make deploy" redeploy

  # Certificate missing on the annex
  app sed -i 's|^B2S_WEB_CERT=.*|B2S_WEB_CERT=/etc/pki/lab/absent.crt|' .env
  expect_failure "panne : certificat introuvable sur l'annexe" "Certificat|absent.crt" redeploy
  app sed -i 's|^B2S_WEB_CERT=.*|B2S_WEB_CERT=/etc/pki/lab/web.crt|' .env

  # Incomplete .env: the token shared by the services is missing
  app sh -c 'grep "^INTERNAL_TOKEN=" .env > /tmp/token.line && sed -i "/^INTERNAL_TOKEN=/d" .env'
  expect_failure "panne : .env incomplet (INTERNAL_TOKEN absent)" "INTERNAL_TOKEN" redeploy
  app sh -c 'cat /tmp/token.line >> .env && rm -f /tmp/token.line'
  check "reprise : .env complété, make deploy" redeploy
  check "reprise : connexion de bout en bout par l'annexe" web sh -c 'curl -sk -o /dev/null -w "https://lab-web/login %{http_code}\n" https://lab-web/login | grep " 200"'
}

# ---- native: systemd units, accounts, permissions, journals, restart, reinstallation, removal ----
checks_native() {
  app sh -c 'sed -E "s/^([A-Z_]*(TOKEN|KEY|PASSWORD|SECRET)[A-Z_]*)=.*/\1=***masqué***/" .env' > "$RUN/config/env.masked" || true
  app sh -c 'cat secrets/.deploy.log 2>/dev/null' > "$RUN/config/deploy.log" || true
  app sh -c 'cat /etc/systemd/system/b2s-core.service 2>/dev/null' > "$RUN/config/b2s-core.service" || true
  check "natif : unités systemd actives" app sh -c 'systemctl --no-pager --plain list-units "b2s-*" --all | grep -E "^b2s-" > /tmp/units || true; cat /tmp/units;
    [ -s /tmp/units ] && ! grep -vq " active running" /tmp/units'
  check "natif : borntoshare.target et démarrage au boot" app sh -c 'systemctl is-active borntoshare.target && systemctl is-enabled borntoshare.target'
  check "natif : compte b2s et secrets 0400" app sh -ec 'id b2s; stat -c "%a %U %n" /etc/borntoshare/secrets/* | head -6; ! stat -c "%a" /etc/borntoshare/secrets/* | grep -qv "^400$"'
  check "natif : santé auth et core (127.0.0.1)" app sh -c 'curl -sf http://127.0.0.1:8101/health && echo && curl -sf http://127.0.0.1:8102/health'
  check "natif : journaux dans journald" app sh -c 'journalctl -u b2s-core --no-pager -n 3 -o cat | tail -3; [ "$(journalctl -u b2s-core --no-pager -o cat | wc -l)" -gt 0 ]'
  check "natif : interface publiée par httpd ($WEB_URL)" app sh -c "systemctl is-active httpd b2s-web && curl -sk -o /dev/null -w '%{http_code}\n' $WEB_URL/login | grep 200"
  check "natif : redémarrage automatique après un arrêt brutal" app sh -c 'pid=$(systemctl show -p MainPID --value b2s-core); kill -9 "$pid";
    for i in $(seq 1 40); do sleep 3; new=$(systemctl show -p MainPID --value b2s-core); if [ "$new" != 0 ] && [ "$new" != "$pid" ] && curl -sf -o /dev/null http://127.0.0.1:8102/health; then echo "relancé (pid $pid → $new) en $((i*3)) s"; exit 0; fi; done; systemctl status b2s-core --no-pager -n 0 | head -6; journalctl -u b2s-core --no-pager -n 12 -o cat; exit 1'
  check "natif : arrêt puis démarrage (borntoshare.target)" app sh -c 'systemctl stop borntoshare.target && systemctl start borntoshare.target &&
    for i in $(seq 1 40); do curl -sf -o /dev/null http://127.0.0.1:8102/health && echo "core sain après $((i*3)) s" && exit 0; sleep 3; done; systemctl status b2s-core --no-pager -n 0 | head -6; journalctl -u b2s-core --no-pager -n 12 -o cat; exit 1'
  [ "${LAB_FIVES:-}" = 1 ] && checks_fives_native
  check "natif : réinstallation (make deploy)" app bash -c 'make deploy > /tmp/deploy.out 2>&1; rc=$?; tail -6 /tmp/deploy.out; exit $rc'
  check "natif : point de retour (.previous) après réinstallation" app sh -c 'ls -d /opt/borntoshare/app/*.previous'
  checks_uninstall
}

# ---- offline: nothing downloaded, everything from the kit (then the checks of native) ----
checks_offline() {
  check "hors ligne : services déployés avec les environnements du kit" app sh -c \
    'ls /opt/borntoshare/app; /opt/borntoshare/app/capsule-runner/venv/bin/python -c "import gssapi; print(\"worker : Kerberos ok\")"'
  check "hors ligne : interface servie par le Node.js du kit" app sh -c 'grep -E "^ExecStart=/opt/borntoshare/node/bin/node " /etc/systemd/system/b2s-web.service && /opt/borntoshare/node/bin/node --version'
  check "hors ligne : paquets SQL appliqués sans client PostgreSQL" db_installed
  if [ -n "$DB_LOCAL" ]; then
    check "un seul serveur : PostgreSQL actif, BornToShare branché sur localhost" app sh -c \
      'systemctl is-active postgresql-17 && grep -E "^DB_HOST=localhost$" .env && ! getent hosts lab-db'
    # The client of the PostgreSQL server of this host (PGDG) is there and of its version: the databases in the backup
    check "un seul serveur : make backup avec le pg_dump du serveur (bases dans la sauvegarde)" app sh -c \
      'make backup > /tmp/b.out 2>&1 || { tail -5 /tmp/b.out; exit 1; }; d=$(ls -1d backups/2* | tail -1); grep -E "^databases(_external)?=" "$d/MANIFEST"; grep -q "^databases=borntoshare" "$d/MANIFEST"'
  else
    check "hors ligne : make backup sans pg_dump (bases laissées au serveur PostgreSQL)" app sh -c \
      'make backup > /tmp/b.out 2>&1 || { tail -5 /tmp/b.out; exit 1; }; d=$(ls -1d backups/2* | tail -1); grep -E "^databases(_external)?=" "$d/MANIFEST"; grep -q "^databases_external=borntoshare" "$d/MANIFEST"'
  fi
  check "hors ligne : make reset-admin sans conteneur ni client PostgreSQL" app sh -c \
    'printf "Lab-Reset-Passw0rd!\nLab-Reset-Passw0rd!\n" | make reset-admin 2>&1 | tail -2 | tee /dev/stderr | grep -q "Done: admin"'
}

# ---- native with the 5S module: units, fives-analytics on 127.0.0.1, inventory read and written, backup ----
checks_fives_native() {
  if [ -n "$STORAGE" ]; then
    # The inventory is on lab-duck (checks_fives_storage): the module alone here
    check "natif 5S : unités b2s-fives, b2s-scanner actives" app sh -c 'systemctl is-active b2s-fives b2s-scanner'
  else
    check "natif 5S : unités b2s-analytics, b2s-fives, b2s-scanner actives" app sh -c 'systemctl is-active b2s-analytics b2s-fives b2s-scanner'
    check "natif 5S : fives-analytics sur 127.0.0.1 seulement" app sh -c 'curl -sf http://127.0.0.1:8460/health && ! ss -ltn | grep -E "0.0.0.0:8460|\*:8460"'
  fi
  check "natif 5S : aucune base ni table d'inventaire dans PostgreSQL" db_no_inventory
  check "natif 5S : l'inventaire écrit puis relu (scripts/analytics/client.sh)" app scripts/analytics/client.sh python -c "
from datetime import datetime
from app.analytics_client import analytics
with analytics() as db:
    db.insert('content_history', ['storage_root_id', 'measured_at', 'bytes'], [[1, datetime(2026, 11, 30, 10), 4321]])
    db.commit()
with analytics() as db:
    value = db.execute('SELECT bytes FROM content_history WHERE storage_root_id = 1').scalar()
print('relu :', value)
assert value == 4321"
  check "natif 5S : make backup contient l'inventaire" app sh -c \
    'make backup > /tmp/backup.out 2>&1 || { tail /tmp/backup.out; exit 1; }; b=$(ls -1d backups/2* | tail -1); grep -q "fives-analytics.tar" "$b/MANIFEST" && echo "$b"'
}

# ---- uninstall, then reinstall on the same databases (every mode) ----
checks_uninstall() {
  local gone kept
  check "désinstallation : make uninstall sans CONFIRM ne retire rien" app sh -c 'make uninstall > /tmp/u.out 2>&1; rc=$?; tail -4 /tmp/u.out; grep -q "Rien n.a été retiré" /tmp/u.out && [ $rc = 0 ]'
  check "désinstallation : CONFIRM=yes make uninstall" app sh -c 'CONFIRM=yes make uninstall > /tmp/u.out 2>&1; rc=$?; tail -6 /tmp/u.out; exit $rc'
  case "$TOPO" in
    native|offline) gone='! systemctl list-unit-files "b2s-*" --no-legend | grep -q . && [ ! -d /opt/borntoshare/app ] && [ ! -f /etc/httpd/conf.d/borntoshare.conf ] && echo "unités, code et vhost retirés"'
            kept='ls /etc/borntoshare/secrets | tr "\n" " "' ;;
    *) gone='! podman ps -a --format "{{.Names}}" | grep -Eq "^(core-service|auth-service|capsule-runner|frontend-service|redis)$" && echo "conteneurs retirés"'
       kept='podman secret ls --format "{{.Name}}" | grep b2s_ | tr "\n" " "' ;;
  esac
  check "désinstallation : services retirés de lab-app" app sh -c "$gone"
  check "désinstallation : secrets conservés (sans PURGE)" app sh -c "$kept | grep b2s_master_key"
  if [ "$TOPO" = hybrid ]; then
    check "désinstallation : interface retirée de l'annexe (SSH)" web sh -c '! systemctl list-unit-files b2s-web.service --no-legend | grep -q . && [ ! -f /etc/httpd/conf.d/borntoshare.conf ] && [ ! -d /opt/borntoshare/web ] && echo "b2s-web, vhost et /opt/borntoshare/web retirés"'
  fi
  check "désinstallation : bases conservées" db_admin_kept
  check "réinstallation après désinstallation : make deploy" app bash -c 'FORCE=1 make deploy > /tmp/deploy.out 2>&1; rc=$?; tail -4 /tmp/deploy.out; exit $rc'
  case "$TOPO" in
    containers) check "réinstallation : interface de nouveau servie" app sh -c 'for i in $(seq 1 30); do curl -sf -o /dev/null http://127.0.0.1:3000/login && echo "http://lab-app:3000/login 200" && exit 0; sleep 3; done; exit 1' ;;
    hybrid) check "réinstallation : interface de nouveau servie par l'annexe" web sh -c 'curl -sk -o /dev/null -w "https://lab-web/login %{http_code}\n" https://lab-web/login | grep " 200"' ;;
    native|offline) check "réinstallation : interface de nouveau servie" app sh -c "curl -sk -o /dev/null -w '$WEB_URL/login %{http_code}\n' $WEB_URL/login | grep ' 200'" ;;
  esac
}

# ---- upgrade (8.2): the previous version installed and in use, then this one by make deploy ----
checks_upgrade() {
  check "mise à jour : version de départ en service" sh -c "cat '$RUN/commit'"
  check "mise à jour : mot de passe chiffré en base avant (preuve de la clé)" core_py <<'PY'
from app.core.db import SessionLocal
from app.services.secret_store import store
db = SessionLocal()
print(store(db, "lab/upgrade-proof", "valeur-de-preuve"))
db.commit()
PY
  db_tables borntoshare > "$RUN/tables-before" || true
  # The new code over the old one, as an administrator does: .env, secrets/ and backups/ stay
  check "mise à jour : code remplacé (.env, secrets et sauvegardes gardés)" sh -c "
    cd '$RUN/repo' && find . -mindepth 1 -maxdepth 1 ! -name .env ! -name secrets ! -name backups -exec podman unshare rm -rf {} + &&
    git -C '$REPO' archive '$(cat "$RUN/tree-new")' | tar -x -C '$RUN/repo' && ls '$RUN/repo' | tr '\n' ' '"
  check "mise à jour : images de la nouvelle version chargées" app podman load -q -i /lab/images-new.tar
  check "mise à jour : make deploy" app bash -c 'FORCE=1 make deploy > /tmp/deploy.out 2>&1; rc=$?; tail -6 /tmp/deploy.out; exit $rc'
  checks_after_install
  check "mise à jour : schéma complété par les paquets" sh -c "echo tables : $(cat "$RUN/tables-before" 2>/dev/null) avant, \$1 après" _ "$(db_tables borntoshare)"
  check "mise à jour : données gardées (administrateur)" db_admin_kept
  check "mise à jour : mot de passe d'avant relu" core_py <<'PY'
from app.core.db import SessionLocal
from app.services.secret_store import resolve
value = resolve(SessionLocal(), "sm://lab/upgrade-proof")
print("relu :", "conforme" if value == "valeur-de-preuve" else "DIFFÉRENT")
assert value == "valeur-de-preuve"
PY
  check "mise à jour : sonde de vie de la nouvelle version" app podman exec core-service python3 -c "import urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8000/health/live').read().decode())"
  check "mise à jour : interface servie après la mise à jour" app sh -c 'for i in $(seq 1 30); do curl -sf -o /dev/null http://127.0.0.1:3000/login && echo "http://lab-app:3000/login 200" && exit 0; sleep 3; done; exit 1'
}

# ---- backup, loss of the server, restore (8.3): the data and the key of the stored passwords come back ----
core_py() { podman exec -i -w "$APP_DIR" "$P-app" podman exec -i core-service python3 -; }

# ---- the 5S module and its inventory in DuckDB (fives-analytics), on the same server ----
checks_fives() {
  check "5S : fives-analytics, fives-service, fives-scanner en service" app sh -c \
    'for c in fives-analytics fives-service fives-scanner; do podman inspect --format "$c {{.State.Health.Status}}" $c; done | tee /dev/stderr | grep -vc healthy | grep -qx 0'
  check "5S : schéma du module complet (PostgreSQL et DuckDB)" app sh -c 'podman logs fives-service 2>&1 | grep -m1 "Module schema ready"'
  check "5S : aucune base ni table d'inventaire dans PostgreSQL" db_no_inventory
  check "5S : l'inventaire écrit puis relu dans DuckDB" app scripts/analytics/client.sh python -c "
from datetime import datetime
from app.analytics_client import analytics
with analytics() as db:
    db.insert('content_history', ['storage_root_id', 'measured_at', 'bytes'], [[1, datetime(2026, 11, 30, 10), 1234]])
    db.commit()
with analytics() as db:
    value = db.execute('SELECT bytes FROM content_history WHERE storage_root_id = 1').scalar()
print('relu :', value)
assert value == 1234"
  check "5S : make backup contient l'inventaire (fives-analytics.tar, dans le MANIFEST)" app sh -c \
    'make backup > /tmp/backup.out 2>&1 || { tail /tmp/backup.out; exit 1; }; b=$(ls -1d backups/2* | tail -1); grep -q "fives-analytics.tar" "$b/MANIFEST" && tar -tf "$b/fives-analytics.tar" | tr "\n" " "'
  check "5S : l'inventaire de la sauvegarde rendu" app sh -c \
    'b=$(ls -1d backups/2* | tail -1); scripts/analytics/client.sh restore < "$b/fives-analytics.tar"'
  check "5S : un nouveau déploiement garde tout (paquets rejoués, inventaire intact)" redeploy
  check "5S : l'inventaire toujours là après le déploiement" app scripts/analytics/client.sh python -c "
from app.analytics_client import analytics
with analytics() as db:
    assert db.execute('SELECT bytes FROM content_history WHERE storage_root_id = 1').scalar() == 1234
print('inventaire intact')"
}
checks_restore() {
  local proof
  check "restauration : mot de passe chiffré en base (preuve de la clé)" core_py <<'PY'
from app.core.db import SessionLocal
from app.services.secret_store import store
db = SessionLocal()
print(store(db, "lab/restore-proof", "valeur-de-preuve"))
db.commit()
PY
  check "sauvegarde : make backup (bases, .env, certificats, secrets)" app sh -c 'make backup > /tmp/b.out 2>&1; rc=$?; tail -8 /tmp/b.out; exit $rc'
  # 4 files with the databases (pg_dump of the host), 2 when they are left to the PostgreSQL server (no client here)
  check "sauvegarde : manifeste et empreintes" app sh -c 'd=$(ls -d backups/*/ | tail -1); cat "$d/MANIFEST"; ls -l "$d"; n=2; grep -q "^databases=." "$d/MANIFEST" && n=4; grep -c "^[0-9a-f]\{64\}  " "$d/MANIFEST" | grep -qx $n'
  check "sauvegarde : fichiers lisibles par leur seul propriétaire" app sh -c 'd=$(ls -d backups/*/ | tail -1); stat -c "%a %n" "$d" "$d"/*; ! stat -c %a "$d" "$d"/* | grep -qv "^[67]00$"'
  check "sauvegarde chiffrée : secrets et configuration illisibles sans la phrase de passe" app sh -c 'head -c 32 /dev/urandom | base64 > /root/b2s.pass; rm -rf /tmp/enc; B2S_BACKUP_PASSPHRASE_FILE=/root/b2s.pass ./scripts/backup.sh /tmp/enc > /tmp/e.out 2>&1 || { tail -5 /tmp/e.out; exit 1; }; ls /tmp/enc; [ ! -e /tmp/enc/config.tar.gz ] && [ ! -e /tmp/enc/secrets.tar.gz ] && ! zcat -f /tmp/enc/*.enc 2>/dev/null | grep -aq INTERNAL_TOKEN'
  check "sauvegarde chiffrée : relue avec la phrase de passe, refusée sans ou avec une fausse" app sh -c 'B2S_BACKUP_PASSPHRASE_FILE=/root/b2s.pass ./scripts/restore.sh /tmp/enc > /tmp/r1.out 2>&1 && grep -q "Rien n.a été restauré" /tmp/r1.out || { tail -4 /tmp/r1.out; exit 1; }; ./scripts/restore.sh /tmp/enc > /tmp/r2.out 2>&1 && exit 1; echo faux > /tmp/bad.pass; B2S_BACKUP_PASSPHRASE_FILE=/tmp/bad.pass ./scripts/restore.sh /tmp/enc > /tmp/r3.out 2>&1 && exit 1; tail -1 /tmp/r2.out; tail -1 /tmp/r3.out; rm -rf /tmp/enc /root/b2s.pass /tmp/bad.pass'
  check "sauvegarde : une sauvegarde altérée est refusée" app sh -c 'd=$(ls -d backups/*/ | tail -1); rm -rf /tmp/bad; cp -a "$d" /tmp/bad; echo x >> /tmp/bad/config.tar.gz; ./scripts/restore.sh /tmp/bad > /tmp/r.out 2>&1; rc=$?; tail -2 /tmp/r.out; rm -rf /tmp/bad; [ $rc != 0 ] && grep -q altérée /tmp/r.out'
  # The server lost: BornToShare purged (services, secrets, images), .env gone, and the databases emptied
  check "perte du serveur : CONFIRM=yes PURGE=1 make uninstall, .env retiré" app sh -c 'CONFIRM=yes PURGE=1 make uninstall > /tmp/u.out 2>&1; rc=$?; rm -f .env; tail -3 /tmp/u.out; podman secret ls --format "{{.Name}}" | grep -c b2s_ | grep -qx 0 && exit $rc'
  # Databases left to the PostgreSQL server by make backup: its administrator saves them at the same moment (here, as
  # lab-db's postgres), and restores them before make restore, as docs/exploitation.md says
  local external
  external=$(app sh -c 'd=$(ls -d backups/*/ | tail -1); sed -n "s/^databases_external=//p" "$d/MANIFEST"')
  [ -z "$external" ] || check "sauvegarde des bases par le serveur PostgreSQL (son administrateur)" db_dba_dump
  check "perte des données : bases vidées sur lab-db" db_wipe
  [ -z "$external" ] || check "restauration des bases par le serveur PostgreSQL (son administrateur)" db_dba_restore
  app podman load -q -i /lab/images.tar >/dev/null
  check "restauration : make restore sans CONFIRM ne change rien" app sh -c 'd=$(ls -d backups/*/ | tail -1); make restore FROM="$d" > /tmp/r.out 2>&1; rc=$?; tail -12 /tmp/r.out; [ $rc = 0 ] && grep -q "Rien n.a été restauré" /tmp/r.out && [ ! -f .env ]'
  check "restauration : CONFIRM=yes make restore" app bash -c 'd=$(ls -d backups/*/ | tail -1); CONFIRM=yes make restore FROM="$d" > /tmp/r.out 2>&1; rc=$?; tail -10 /tmp/r.out; exit $rc'
  check "restauration : .env et secrets de retour" app sh -c 'test -f .env && podman secret ls --format "{{.Name}}" | sort | tr "\n" " " | tee /dev/stderr | grep -q b2s_master_key'
  check "restauration : services sains" app sh -c 'for i in $(seq 1 40); do podman exec core-service python3 -c "import urllib.request;print(urllib.request.urlopen(\"http://127.0.0.1:8000/health\", timeout=5).read().decode())" 2>/dev/null && exit 0; sleep 3; done; exit 1'
  check "restauration : données de retour (administrateur)" db_admin_kept
  check "restauration : mot de passe stocké relu avec la clé restaurée" core_py <<'PY'
from app.core.db import SessionLocal
from app.services.secret_store import resolve
value = resolve(SessionLocal(), "sm://lab/restore-proof")
print("relu :", "conforme" if value == "valeur-de-preuve" else "DIFFÉRENT")
assert value == "valeur-de-preuve"
PY
  check "restauration : interface servie, première connexion" app sh -c 'for i in $(seq 1 30); do curl -sf -o /dev/null http://127.0.0.1:3000/login && echo "http://lab-app:3000/login 200" && exit 0; sleep 3; done; exit 1'
}

# The offline bundle under test: B2S_LAB_BUNDLE, else the one built from this working copy (packaging/offline/build-kit.sh,
# without images: the scenario installs natively)
offline_bundle() {
  BUNDLE_FILE="${B2S_LAB_BUNDLE:-}"
  if [ -z "$BUNDLE_FILE" ]; then
    say "bundle hors ligne construit depuis le code (packaging/offline/build-kit.sh)"
    "$REPO/packaging/offline/build-kit.sh"
    BUNDLE_FILE=$(ls -t "$REPO"/dist/borntoshare-*-offline.tar.gz | head -1)
  fi
  [ -f "$BUNDLE_FILE" ] || { echo "bundle introuvable : $BUNDLE_FILE" >&2; exit 1; }
  echo "bundle : $BUNDLE_FILE"
}

down() {
  setup_scenario "$1"
  RUN="$(cat "$CACHE/current-$SCEN" 2>/dev/null || true)"
  podman rm -f -t 5 "$P-app" "$P-web" "$P-worker" "$P-pilot" "$P-fives" "$P-duck" "$P-lake" "$P-db" >/dev/null 2>&1 || true
  podman network rm -f "$NET" >/dev/null 2>&1 || true
  if [ -n "$RUN" ] && [ -d "$RUN" ]; then
    # The nested storage and the copy of the code are large; the passwords and the key of the run go with them
    # (from inside the user namespace of rootless Podman; as root, directly)
    if [ "$(id -u)" = 0 ]; then rm -rf "$RUN/storage" "$RUN/repo"; else podman unshare rm -rf "$RUN/storage" "$RUN/repo"; fi
    rm -f "$RUN/db-root.pw" "$RUN/admin.pw" "$RUN/worker.pw" "$RUN/core.pw" "$RUN/fives.pw" "$RUN/duck.pw" "$RUN/lake.pw" "$RUN/lab_ed25519" "$RUN/lab_ed25519.pub" "$RUN/run.json"
  fi
}

run_scenario() {
  [ "$1" = upgrade ] && images_from
  if [ "$1" = fives ] || [ "$1" = fives-remote ] || [ "$1" = fives-storage ] || [ "${B2S_LAB_WITH_FIVES:-}" = 1 ]; then
    LAB_FIVES=1
    [ -d "$REPO/fives-service" ] && [ -d "$REPO/fives-scanner" ] || { echo "module 5S absent de $REPO (copier fives-service, fives-scanner)" >&2; exit 1; }
    [ -s "$LAB_LICENSE" ] || { echo "licence de labo introuvable : $LAB_LICENSE (B2S_LAB_LICENSE)" >&2; exit 1; }
  fi
  images
  setup_scenario "$1"
  [ "$TOPO" = offline ] && offline_bundle
  if [ -n "$DB_LOCAL" ]; then
    podman image exists localhost/b2s-lab-allinone-host ||
      podman build -q -t localhost/b2s-lab-allinone-host -f "$LAB/Containerfile.allinone-host" "$LAB" >/dev/null
  fi
  down "$SCEN" 2>/dev/null || true
  # A run stopped halfway (a command failing under set -e, Ctrl-C) still removes its hosts, passwords and SSH key
  trap 'echo "== $SCEN : interrompu, nettoyage"; down "$SCEN"' EXIT
  trap 'exit 130' INT TERM
  local t0=$SECONDS
  up "$SCEN"
  # The wizard, the way the documentation says (make wizard), on the simulated host
  check "wizard : make wizard sur $([ -n "$CORE" ] && echo lab-pilot || echo lab-app)" wiz make wizard
  [ "$SCEN" = faults ] && faults_before_install
  [ -n "$WORKER" ] && worker_server_checked
  [ -n "$CORE" ] && core_server_checked
  [ -n "$FIVES_REMOTE" ] && fives_server_checked
  [ -n "$STORAGE" ] && storage_servers_checked
  (umask 077; plan_json > "$RUN/run.json")
  say "$SCEN : installation par le wizard, déploiement, parcours (contrôleur Playwright)"
  podman run --rm --network "$NET" -v "$LAB:/lab:ro,z" -v "$RUN:/run-dir:z" --entrypoint python3 "$CONTROLLER_IMAGE" \
    /lab/controller.py /run-dir/run.json /run-dir/steps.json || true
  say "$SCEN : contrôles depuis les hôtes"
  # The server of BornToShare holds the installation sent by lab-pilot (scripts/remote/push-install.sh)
  [ -n "$CORE" ] && { APP_DIR=/opt/borntoshare/install; checks_core_pilot; }
  first_setup_played && check "premier démarrage : zone enregistrée en base" db_setup_done
  if [ "$TOPO" = offline ]; then
    checks_offline
    checks_native
  elif [ "$TOPO" = native ]; then
    [ -n "$WORKER" ] && checks_worker_native
    [ -n "$STORAGE" ] && checks_fives_storage
    checks_native
  else
    checks_after_install
    [ -n "$FIVES_REMOTE" ] && checks_fives_remote
    case "$SCEN" in faults) checks_faults ;; restore) checks_restore ;; upgrade) checks_upgrade ;; fives) checks_fives ;; *) checks_resilience; checks_uninstall ;; esac
  fi
  echo "$((SECONDS - t0))" > "$RUN/duration"
  # B2S_LAB_KEEP=1: the hosts stay up for a diagnosis (their passwords too); lab.sh down <scenario> removes them
  if [ "${B2S_LAB_KEEP:-0}" = 1 ]; then
    trap - EXIT INT TERM
    say "$SCEN : hôtes gardés (B2S_LAB_KEEP=1) : testing/install-lab/lab.sh down $SCEN pour les retirer"
    python3 "$LAB/report.py" "$CACHE"
    return 0
  fi
  say "$SCEN : nettoyage"
  down "$SCEN"
  trap - EXIT INT TERM
  local left
  left=$(podman ps -a --format '{{.Names}}' | grep -c "^b2s-lab-$SCEN-" || true)
  left=$((left + $(podman network ls --format '{{.Name}}' | grep -c "^b2s-lab-$SCEN$" || true)))
  step "nettoyage : aucune ressource orpheline" "$([ "$left" = 0 ] && echo 0 || echo 1)" 0 "$left conteneur(s) ou réseau restant(s)"
  python3 "$LAB/report.py" "$CACHE"
}

case "${1:-}" in
  images) images ;;
  run) run_scenario "${2:?scénario : containers, hybrid, faults, native, restore, upgrade, fives, offline, allinone, worker, worker-native, fives-remote, fives-storage ou core}" ;;
  down) down "${2:?scénario}" ;;
  report) python3 "$LAB/report.py" "$CACHE" ;;
  *) sed -n '2,/^set -Eeuo/p' "$0" | sed '$d'; exit 1 ;;
esac
