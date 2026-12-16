#!/bin/bash
# Started by make wizard, on the host, beside the wizard process (B2S_WIZARD_PID). Waits for the end of the
# installation, then without any command to type:
#   1. writes into .env the lines the wizard gives (the server, and the names that differ from the defaults);
#   2. runs scripts/deploy.sh (secrets, SQL packs, images, services), its progress shown by the last step of the wizard;
#   3. stops the wizard (it must not stay exposed).
# It exits when the wizard is stopped without an installation. Its files are in secrets/ (no password there, but
# .ssh-password for the few seconds of « Vérifier l'annexe »):
#   .installed       written by the wizard: the .env lines (JSON)
#   .deploy-status   written here: {"state": "running|done|failed", "phase": "<last phase of deploy.sh>"}
#   .deploy.log      the output of deploy.sh (it never prints a password)
#   .deploy-phases   the phases deploy.sh announces (« PHASES: … »), shown by the wizard
#   .host-check.request  written by the wizard (« Relire » of the prerequisites): the server is read again here
#   .annex-check.request written by the wizard (« Vérifier l'annexe »): {"host", "user", …}; the annex is read
#                        through SSH by scripts/web/check-annex.sh, its answer in .annex-check.json; with
#   .worker-check.request  the same for « Vérifier le serveur du worker » (scripts/worker/check-worker.sh)
#   .ssh-password        written by the wizard just before (the password typed once): scripts/remote/ssh-setup.sh
#                        installs the key of the deployment with it, then removes it
set -uo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
DIR=secrets
DEPLOY="${B2S_DEPLOY_CMD:-scripts/deploy.sh}"   # tests: another command
STOP_AFTER="${B2S_WIZARD_STOP_AFTER:-180}"      # seconds left to read the result before the wizard stops
# A wizard left open without installing stops by itself: it holds the link that creates the databases and the first
# administrator (B2S_WIZARD_MAX_AGE in seconds, 24 h by default; a new make wizard gives a new link)
MAX_AGE="${B2S_WIZARD_MAX_AGE:-$(sed -n 's/^B2S_WIZARD_MAX_AGE=//p' .env 2>/dev/null | tail -1)}"
MAX_AGE="${MAX_AGE:-86400}"
[[ "$MAX_AGE" =~ ^[0-9]+$ ]] || MAX_AGE=86400

# The token of the wizard this watcher follows: removed when it stops, and only that one (a make wizard run again in the
# meantime has written its own, which its own watcher follows)
OWN_TOKEN=$(cat "$DIR/.wizard-token" 2>/dev/null || true)
own_token_removed() { [ "$(cat "$DIR/.wizard-token" 2>/dev/null || true)" = "$OWN_TOKEN" ] && rm -f "$DIR/.wizard-token"; return 0; }
# One watcher at a time (make wizard run twice)
exec 9> "$DIR/.after-wizard.lock"
flock -w 60 9 || exit 0   # the watcher of a wizard just stopped ends within seconds
# The journal of this installation: what was checked, received and deployed (never a password)
b2s_log_open wizard/install
b2s_log "== installateur démarré sur $(hostname -f 2>/dev/null || hostname), processus ${B2S_WIZARD_PID:-?}"
# One line for the answer of a check: the server, the account, reachable or why not
log_check() {  # label json
  b2s_log "$1 : $(python3 -c 'import json, sys
d = json.load(open(sys.argv[1]))
print("%s@%s%s : %s" % (d.get("user", "?"), d.get("host", "?"), " (" + d["address"] + ")" if d.get("address") else "",
      "joint" if d.get("reachable") else "refusé, " + str(d.get("error", ""))[:200]))' "$2" 2>/dev/null || echo "réponse illisible")"
}
# The own journal of the wizard (requests, errors), its tokens masked, when it stops
wizard_log_saved() {
  b2s_log "== journal du wizard"
  b2s_log_masked < "$DIR/.wizard.log" 2>/dev/null || true
}

# The status as JSON (python3: the texts of deploy.sh may hold quotes)
status() {
  python3 -c 'import json, sys; print(json.dumps({"state": sys.argv[1], "phase": sys.argv[2], "phases": [p for p in sys.argv[3].split("|") if p]}))' \
    "$1" "$2" "$(cat "$DIR/.deploy-phases" 2>/dev/null)" > "$DIR/.deploy-status.tmp" && mv "$DIR/.deploy-status.tmp" "$DIR/.deploy-status"
}
# The wizard: its process (B2S_WIZARD_PID, given by make wizard)
running() { [ -n "${B2S_WIZARD_PID:-}" ] && kill -0 "$B2S_WIZARD_PID" 2>/dev/null; }
stop_wizard() {
  wizard_log_saved
  b2s_log "== installateur arrêté"
  scripts/wizard-firewall.sh close
  own_token_removed
  rm -f "$DIR/.ssh-password" "$DIR/.wizard-draft.json"   # its links and its draft go with it; a password never left behind
  [ -z "${B2S_WIZARD_PID:-}" ] || kill "$B2S_WIZARD_PID" 2>/dev/null || true
}

rm -f "$DIR/.installed" "$DIR/.deploy-status" "$DIR/.deploy.log" "$DIR/.deploy-phases"
# Wait for the installation (the wizard may stay open for a long time, MAX_AGE at most)
STARTED=$SECONDS
until [ -f "$DIR/.installed" ]; do
  running || { b2s_log "== installateur arrêté sans installation"; scripts/wizard-firewall.sh close; own_token_removed; exit 0; }
  if [ $((SECONDS - STARTED)) -ge "$MAX_AGE" ]; then
    echo "$(date -Is) wizard arrêté : aucune installation en $((MAX_AGE / 3600)) h ($MAX_AGE s) ; make wizard pour un nouveau lien"
    stop_wizard
    exit 0
  fi
  # « Relire » in the prerequisites: the wizard cannot read the server from its container, this script can
  if [ -f "$DIR/.host-check.request" ]; then
    rm -f "$DIR/.host-check.request"
    scripts/host-check.sh >/dev/null 2>&1 || true
    b2s_log "prérequis de ce serveur relus"
  fi
  # « Vérifier l'annexe »: the key of the deployment is on this host, not in the container of the wizard
  if [ -f "$DIR/.annex-check.request" ]; then
    mapfile -t request < <(python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
for k in ("host", "user", "name", "cert", "cert_key", "ip", "api"):
    print(str(r.get(k) or "").replace("\n", " "))' "$DIR/.annex-check.request" 2>/dev/null)
    rm -f "$DIR/.annex-check.request"
    (umask 077; scripts/web/check-annex.sh "${request[0]:-}" "${request[1]:-}" "${request[2]:-}" "${request[3]:-}" "${request[4]:-}" \
      "${request[5]:-}" "${request[6]:-}" > "$DIR/.annex-check.json.tmp" 2>/dev/null) &&
      mv "$DIR/.annex-check.json.tmp" "$DIR/.annex-check.json" && log_check "vérification de l'annexe" "$DIR/.annex-check.json"
  fi
  # « Vérifier le serveur du worker »: the same, for a worker on another server (scripts/worker/check-worker.sh)
  if [ -f "$DIR/.worker-check.request" ]; then
    mapfile -t request < <(python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
for k in ("host", "user", "mode", "api"):
    print(str(r.get(k) or "").replace("\n", " "))' "$DIR/.worker-check.request" 2>/dev/null)
    rm -f "$DIR/.worker-check.request"
    (umask 077; scripts/worker/check-worker.sh "${request[0]:-}" "${request[1]:-}" "${request[2]:-}" "${request[3]:-}" \
      > "$DIR/.worker-check.json.tmp" 2>/dev/null) &&
      mv "$DIR/.worker-check.json.tmp" "$DIR/.worker-check.json" && log_check "vérification du serveur du worker" "$DIR/.worker-check.json"
  fi
  # The address of a server typed in the wizard, as this host resolves it
  if [ -f "$DIR/.resolve.request" ]; then
    name=$(python3 -c 'import json, re, sys
h = str(json.load(open(sys.argv[1])).get("host", ""))
print(h if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{0,252}", h) else "")' "$DIR/.resolve.request" 2>/dev/null)
    rm -f "$DIR/.resolve.request"
    address=$( [ -n "$name" ] && getent ahostsv4 "$name" 2>/dev/null | awk 'NR == 1 {print $1}')
    python3 -c 'import json, sys; print(json.dumps({"host": sys.argv[1], "address": sys.argv[2] or None}))' "$name" "$address" \
      > "$DIR/.resolve.json.tmp" && mv "$DIR/.resolve.json.tmp" "$DIR/.resolve.json"
  fi
  # « Vérifier le serveur du module 5S »: the same checks as for a worker (its scanner needs the same)
  if [ -f "$DIR/.fives-check.request" ]; then
    mapfile -t request < <(python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
for k in ("host", "user", "mode"):
    print(str(r.get(k) or "").replace("\n", " "))' "$DIR/.fives-check.request" 2>/dev/null)
    rm -f "$DIR/.fives-check.request"
    (umask 077; scripts/worker/check-worker.sh "${request[0]:-}" "${request[1]:-}" "${request[2]:-}" > "$DIR/.fives-check.json.tmp" 2>/dev/null) &&
      mv "$DIR/.fives-check.json.tmp" "$DIR/.fives-check.json" && log_check "vérification du serveur du module 5S" "$DIR/.fives-check.json"
  fi
  # « Vérifier le serveur » of the storage of the 5S module (its inventory, its lake): without container, the free space
  # of its folder read there
  for role in analytics lake; do
    [ -f "$DIR/.$role-check.request" ] || continue
    mapfile -t request < <(python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
for k in ("host", "user", "dir"):
    print(str(r.get(k) or "").replace("\n", " "))' "$DIR/.$role-check.request" 2>/dev/null)
    rm -f "$DIR/.$role-check.request"
    (umask 077; scripts/worker/check-worker.sh "${request[0]:-}" "${request[1]:-}" native "" "${request[2]:-}" > "$DIR/.$role-check.json.tmp" 2>/dev/null) &&
      mv "$DIR/.$role-check.json.tmp" "$DIR/.$role-check.json" && log_check "vérification du serveur $([ "$role" = lake ] && echo "du lac Parquet" || echo "de l'inventaire") 5S" "$DIR/.$role-check.json"
  done
  # « Vérifier le serveur BornToShare »: the server of auth, core and Redis, when the wizard runs elsewhere
  if [ -f "$DIR/.core-check.request" ]; then
    mapfile -t request < <(python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
for k in ("host", "user"):
    print(str(r.get(k) or "").replace("\n", " "))' "$DIR/.core-check.request" 2>/dev/null)
    rm -f "$DIR/.core-check.request"
    (umask 077; scripts/remote/check-core.sh "${request[0]:-}" "${request[1]:-}" > "$DIR/.core-check.json.tmp" 2>/dev/null) &&
      mv "$DIR/.core-check.json.tmp" "$DIR/.core-check.json" && log_check "vérification du serveur BornToShare" "$DIR/.core-check.json"
  fi
  # « Vérifier l'accès à l'annuaire »: from this server, and from the worker server over SSH (scripts/ad-check.sh)
  if [ -f "$DIR/.ad-check.request" ]; then
    mapfile -t request < <(python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
print(r.get("dc", "")); print(" ".join(r.get("servers", []))); print(r.get("worker_host", "")); print(r.get("worker_user", ""))' "$DIR/.ad-check.request" 2>/dev/null)
    rm -f "$DIR/.ad-check.request"
    # shellcheck disable=SC2086
    here=$(scripts/ad-check.sh "${request[0]:-}" ${request[1]:-} 2>/dev/null || echo '{"error": "vérification impossible"}')
    worker='null'
    if [ -n "${request[2]:-}" ] && [ -n "${request[3]:-}" ]; then
      mapfile -t options < <(b2s_ssh_options)
      # shellcheck disable=SC2086
      worker=$(ssh "${options[@]}" "${request[3]}@${request[2]}" "bash -s -- ${request[0]:-} ${request[1]:-}" < scripts/ad-check.sh 2>/dev/null) || worker=""
      [ -n "$worker" ] || worker='{"error": "serveur du worker injoignable par SSH : « Vérifier le serveur du worker » en premier"}'
    fi
    printf '{"here": %s, "worker": %s}\n' "$here" "$worker" > "$DIR/.ad-check.json.tmp" && mv "$DIR/.ad-check.json.tmp" "$DIR/.ad-check.json"
    b2s_log "vérification de l'annuaire (${request[0]:-}) depuis ce serveur${request[2]:+ et depuis ${request[2]}}"
  fi
  sleep 2
done

status running "Lignes de .env"
python3 - "$DIR/.installed" <<'PY' || { status failed "Lignes de .env"; exit 1; }
import json, re, sys
lines = json.load(open(sys.argv[1])).get("env") or []
env = open(".env").read()
for name, value in lines:
    if not re.fullmatch(r"[A-Z][A-Z0-9_]*", str(name)) or "\n" in str(value):
        continue
    line = f"{name}={value}"
    if re.search(rf"^{name}=", env, re.M):
        env = re.sub(rf"^{name}=.*$", lambda _m: line, env, count=1, flags=re.M)
    else:
        env = env.rstrip("\n") + "\n" + line + "\n"
open(".env", "w").write(env)
PY

b2s_log "installation reçue du wizard (bases, comptes, administrateur) : lignes de .env écrites, déploiement"
status running "Déploiement"
# The server of BornToShare elsewhere (B2S_CORE_LOCATION=remote): the installation sent there and deployed there
[ "$(env_value B2S_CORE_LOCATION local)" = remote ] && [ -z "${B2S_DEPLOY_CMD:-}" ] && DEPLOY=scripts/remote/push-install.sh
"$DEPLOY" 2>&1 | while IFS= read -r line; do
  printf '%s\n' "$line" >> "$DIR/.deploy.log"
  b2s_log "déploiement | $line"
  case "$line" in
    PHASES:*) printf '%s' "${line#PHASES: }" > "$DIR/.deploy-phases"; status running "Déploiement" ;;
    [0-9]/[0-9]*|[0-9][0-9]/[0-9]*) status running "$line" ;;
  esac
done
if [ "${PIPESTATUS[0]}" -eq 0 ]; then
  # The report of the installation: beside the journal, and for the last screen of the wizard (download)
  report="$(dirname "$B2S_LOG")/install-report.md"
  if [ "$DEPLOY" = scripts/remote/push-install.sh ]; then
    # Written by that server, about itself
    mapfile -t options < <(b2s_ssh_options)
    ssh "${options[@]}" "$(env_value B2S_CORE_SSH_USER)@$(env_value B2S_CORE_HOST)" 'cd /opt/borntoshare/install && make -s report' > "$report" 2>/dev/null
  else
    scripts/install-report.sh "$report"
  fi
  [ -s "$report" ] && cp "$report" "$DIR/.install-report.md" && chmod 0600 "$DIR/.install-report.md"
  status done "BornToShare est démarré"; b2s_log "== déploiement terminé : BornToShare est démarré ; rapport : $report"
else status failed "$(tail -1 "$DIR/.deploy.log")"; b2s_log "== déploiement arrêté : $(tail -1 "$DIR/.deploy.log")"; fi

sleep "$STOP_AFTER"
stop_wizard
rm -f "$DIR/.installed"
