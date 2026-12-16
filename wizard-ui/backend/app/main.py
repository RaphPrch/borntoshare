"""BornToShare installation wizard: creates the databases (BornToShare, its audit, the 5S module), the SQL accounts,
the first administrator and records the license. Run once (make wizard), then stopped (make wizard-down)."""
from __future__ import annotations

import hmac
import logging
import os
from pathlib import Path
from typing import Annotated, Any, Optional

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from . import deploy_plan, install
from .license import LicenseError, decode

logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO").upper(), format="%(asctime)s | %(levelname)-8s | %(name)s | %(message)s")
logger = logging.getLogger("wizard")


STATIC_DIR = Path(__file__).resolve().parent / "static"

app = FastAPI(title="BornToShare — installation", openapi_url=None, docs_url=None, redoc_url=None)

# Who may use the wizard: whoever has the link make wizard printed (secrets/.wizard-token, 0600, a new one at each
# make wizard, removed when the wizard stops). Its first visit sets a cookie (HttpOnly, SameSite=Strict); the API
# also takes the header X-Wizard-Token (scripts, tests). Without it: nothing but /health and the static files.
TOKEN_FILE = ".wizard-token"
COOKIE = "b2s_wizard"
_DENIED = """<!doctype html><html lang="fr"><meta charset="utf-8"><title>Installateur BornToShare</title>
<body style="font-family:system-ui;margin:4rem auto;max-width:36rem;color:#12313d">
<h1>Accès réservé</h1><p>Ouvrez le lien affiché par <code>make wizard</code> sur le serveur (il se termine par
<code>?token=…</code>). Pour un nouveau lien : relancer <code>make wizard</code>.</p></body></html>"""


def _token() -> str:
    explicit = os.getenv("WIZARD_TOKEN", "").strip()
    if explicit:
        return explicit
    try:
        return (install.secrets_dir() / TOKEN_FILE).read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def _same(given: str, expected: str) -> bool:
    return bool(given) and bool(expected) and hmac.compare_digest(given.encode(), expected.encode())


@app.middleware("http")
async def _access(request: Request, call_next):
    path = request.url.path
    if path == "/health" or path.startswith("/static/"):
        return await call_next(request)
    expected = _token()
    offered = request.query_params.get("token", "")
    if path == "/" and offered:
        if not _same(offered, expected):
            return HTMLResponse(_DENIED, status_code=401)
        # The token leaves the address bar (history, screenshots): the cookie carries it from now on
        response = RedirectResponse("/", status_code=303)
        response.set_cookie(COOKIE, expected, httponly=True, samesite="strict")
        return response
    if _same(request.headers.get("x-wizard-token", "") or request.cookies.get(COOKIE, ""), expected):
        return await call_next(request)
    if path.startswith("/api/"):
        return JSONResponse({"detail": "Accès refusé : ouvrir le lien donné par make wizard."}, status_code=401)
    return HTMLResponse(_DENIED, status_code=401)


@app.middleware("http")
async def _no_store(request: Request, call_next):
    """Nothing of the wizard is kept by the browser: a new version (make wizard again) is the one shown, and its
    answers (database, licence, host) are not left in a cache. Declared after _access, so around it (the last one
    declared is the outermost): its refusals too."""
    response = await call_next(request)
    response.headers["Cache-Control"] = "no-store"
    return response


@app.get("/health", include_in_schema=False)
def health():
    return {"status": "ok"}


def _env(name: str, default: str) -> str:
    return (os.getenv(name) or "").strip() or default


@app.get("/api/defaults")
def defaults() -> dict[str, Any]:
    """What .env already says (names only: the passwords of the accounts are generated): the fields start from it."""
    return {
        "server": {"host": _env("DB_HOST", ""), "port": int(_env("DB_PORT", "5432"))},
        "app": {"db_name": _env("DB_NAME", "borntoshare"), "logging_db_name": _env("LOGGING_DB_NAME", "borntoshare_logging"),
                "user": _env("DB_USER", "b2s_core"), "migrate_user": _env("DB_MIGRATE_USER", "b2s_migrate")},
        "fives": {"db_name": _env("FIVES_DB_NAME", "b2s_fives"), "user": _env("FIVES_DB_USER", "b2s_fives"),
                  # Its storage: the inventory in DuckDB with the module or on a server of its own, the Parquet lake
                  # off or on a server of its own (both without container there)
                  "analytics": {"location": "remote" if _env("B2S_ANALYTICS_HOST", "") else "local",
                                "host": _env("B2S_ANALYTICS_HOST", ""), "ip": _env("B2S_ANALYTICS_IP", ""),
                                "ssh_user": _env("B2S_ANALYTICS_SSH_USER", "b2s-deploy"),
                                "dir": _env("B2S_ANALYTICS_DIR", "/var/lib/borntoshare-fives/analytics")},
                  "lake": {"location": _env("B2S_LAKE_LOCATION", "off"), "host": _env("B2S_LAKE_HOST", ""), "ip": _env("B2S_LAKE_IP", ""),
                           "ssh_user": _env("B2S_LAKE_SSH_USER", "b2s-deploy"),
                           "dir": _env("B2S_LAKE_DIR", "/var/lib/borntoshare-fives/lake")}},
        # Where it runs: an installation run again starts from what .env says
        "deploy": {
            "mode": _env("B2S_DEPLOY_MODE", ""),
            "web": {"origin": _env("FRONTEND_PUBLIC_ORIGIN", ""), "published_port": int(_env("FRONTEND_PUBLISHED_PORT", "3000")),
                    "location": _env("B2S_WEB_LOCATION", "local"), "server_name": _env("B2S_WEB_SERVER_NAME", ""),
                    "https_port": int(_env("B2S_WEB_HTTPS_PORT", "443" if os.getenv("B2S_WEB_CERT", "").strip() else "80")),
                    # HTTP by default: no certificate unless .env gives one (HTTPS set later)
                    "cert": (os.getenv("B2S_WEB_CERT") or "").strip(), "key": (os.getenv("B2S_WEB_KEY") or "").strip()},
            "network": {"web_host": _env("B2S_WEB_HOST", ""), "web_ip": _env("B2S_WEB_IP", ""), "api_host": _env("B2S_API_HOST", ""),
                        "auth_port": int(_env("B2S_AUTH_PORT", "8101")), "core_port": int(_env("B2S_CORE_PORT", "8102")),
                        "fives_port": int(_env("B2S_FIVES_PORT", "8105")), "push": _env("B2S_WEB_PUSH", "ssh"),
                        "ssh_user": _env("B2S_WEB_SSH_USER", "b2s-deploy"), "ssh_key": _env("B2S_WEB_SSH_KEY", "")},
            "core": {"location": _env("B2S_CORE_LOCATION", "local"), "host": _env("B2S_CORE_HOST", ""), "ip": _env("B2S_CORE_IP", ""),
                     "ssh_user": _env("B2S_CORE_SSH_USER", "b2s-deploy")},
            "fives_server": {"location": _env("B2S_FIVES_LOCATION", "local"), "host": _env("B2S_FIVES_HOST", ""), "ip": _env("B2S_FIVES_IP", ""),
                             "ssh_user": _env("B2S_FIVES_SSH_USER", "b2s-deploy")},
            "worker": {"location": _env("B2S_WORKER_LOCATION", "local"), "host": _env("B2S_WORKER_HOST", ""), "ip": _env("B2S_WORKER_IP", ""),
                       "ssh_user": _env("B2S_WORKER_SSH_USER", "b2s-deploy"), "redis_tls": _env("B2S_REDIS_TLS", "1") == "1",
                       "tls_source": _env("B2S_TLS_SOURCE", "ca"), "ca_file": _env("B2S_TLS_CA_FILE", ""),
                       "agent_cert": _env("B2S_WORKER_TLS_CERT", ""), "agent_key": _env("B2S_WORKER_TLS_KEY", ""),
                       "redis_cert": _env("B2S_REDIS_TLS_CERT", ""), "redis_key": _env("B2S_REDIS_TLS_KEY", "")},
        },
        "host": host_check(),
    }


@app.get("/api/host-check")
def host_check() -> dict[str, Any]:
    """What scripts/host-check.sh read on the host (make wizard, make wizard-check): the step « Prérequis »."""
    import json

    try:
        return json.loads((install.secrets_dir() / ".host-check.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


@app.post("/api/host-check/refresh")
def refresh_host_check() -> dict[str, Any]:
    """« Relire »: asks the host to read itself again (scripts/after-wizard.sh does it), then gives what it read."""
    import time

    directory = install.secrets_dir()
    result = directory / ".host-check.json"
    before = result.stat().st_mtime if result.exists() else 0.0
    (directory / ".host-check.request").write_text("", encoding="utf-8")
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        if result.exists() and result.stat().st_mtime > before:
            return host_check()
        time.sleep(0.5)
    raise HTTPException(status_code=504, detail="Le serveur n'a pas répondu : relancer l'installateur sur le serveur.")


class Annex(BaseModel):
    host: str = Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")
    user: str = Field(pattern=r"^[a-z_][a-z0-9_.-]{0,31}$")
    # Typed once: the host installs the key of the deployment with it (scripts/remote/ssh-setup.sh), then removes it.
    # Empty: the key is already there (an installation run again)
    password: Optional[str] = Field(default=None, max_length=512)
    # The screen « Réseau entre serveurs »: what the annex must hold and resolve (all or none)
    name: Optional[str] = Field(default=None, pattern=r"^[A-Za-z0-9.-]{1,253}$")
    # Empty: no certificate (HTTP, HTTPS set later)
    cert: Optional[str] = Field(default=None, pattern=r"^(/[A-Za-z0-9._/-]{1,250})?$")
    cert_key: Optional[str] = Field(default=None, pattern=r"^(/[A-Za-z0-9._/-]{1,250})?$")
    ip: Optional[str] = Field(default=None, pattern=r"^[0-9a-fA-F.:]{3,45}$")
    api: Optional[str] = Field(default=None, pattern=r"^[A-Za-z0-9.-]{1,253}$")


@app.post("/api/annex/check")
def check_annex(annex: Annex) -> dict[str, Any]:
    """« Vérifier l'annexe »: the host reads the annex web server through SSH with the key of the deployment
    (scripts/after-wizard.sh runs scripts/web/check-annex.sh), then gives what it read (_ask_host)."""
    second = [annex.name, annex.ip, annex.api]
    if any(second) and not all(second):
        raise HTTPException(status_code=422, detail="Nom publié, IP et nom de ce serveur : tous ou aucun.")
    if bool(annex.cert) != bool(annex.cert_key):
        raise HTTPException(status_code=422, detail="Certificat et clé : les deux pour HTTPS, ou aucun pour HTTP.")
    if annex.cert and not annex.name:
        raise HTTPException(status_code=422, detail="Certificat sans nom publié : donner aussi le nom, l'IP et le nom de ce serveur.")
    return _ask_host("annex-check", annex.model_dump(exclude_none=True, exclude={"password"}), annex.user, annex.password)


def _ask_host(name: str, request: dict[str, Any], user: str, password: Optional[str]) -> dict[str, Any]:
    """A reading of another server by the host (scripts/after-wizard.sh): the request in secrets/.<name>.request, the
    answer in secrets/.<name>.json. The password typed once goes alone to secrets/.ssh-password (0600), removed by
    scripts/remote/ssh-setup.sh (an old one is removed here first): never in the request, a log or .env."""
    import json
    import time

    if password is not None and ("\n" in password or "\r" in password):
        raise HTTPException(status_code=422, detail="Mot de passe : une seule ligne.")
    directory = install.secrets_dir()
    result = directory / f".{name}.json"
    before = result.stat().st_mtime if result.exists() else 0.0
    (directory / ".ssh-password").unlink(missing_ok=True)
    if password:
        install._write_secret(".ssh-password", password)
    pending = directory / f".{name}.request.tmp"
    pending.write_text(json.dumps(request), encoding="utf-8")
    pending.replace(directory / f".{name}.request")
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        if result.exists() and result.stat().st_mtime > before:
            try:
                return json.loads(result.read_text(encoding="utf-8"))
            except ValueError:
                pass
        time.sleep(0.5)
    raise HTTPException(status_code=504, detail="Le serveur n'a pas répondu : relancer l'installateur sur le serveur.")


@app.get("/api/report")
def install_report():
    """The report of the installation (scripts/install-report.sh, at the end of the deployment): Markdown, no secret."""
    from fastapi.responses import PlainTextResponse

    path = install.secrets_dir() / ".install-report.md"
    if not path.exists():
        raise HTTPException(status_code=404, detail="Rapport pas encore écrit : à la fin du déploiement.")
    return PlainTextResponse(path.read_text(encoding="utf-8"), media_type="text/markdown; charset=utf-8",
                             headers={"Content-Disposition": 'attachment; filename="borntoshare-installation.md"'})


@app.get("/api/draft")
def get_draft() -> dict[str, Any]:
    """The fields typed so far (secrets/.wizard-draft.json, 0600), for a reload of the page: never a password."""
    import json

    path = install.secrets_dir() / ".wizard-draft.json"
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


@app.post("/api/draft")
def save_draft(draft: dict[str, Any]) -> dict[str, Any]:
    """Kept by the server, removed when the wizard stops (scripts/after-wizard.sh). Its fields are values typed in
    the page: never a password field, refused by name too."""
    import json

    fields = draft.get("fields") or {}
    state = draft.get("state") or {}
    if not isinstance(fields, dict) or not isinstance(state, dict) or len(fields) > 300:
        raise HTTPException(status_code=422, detail="Brouillon invalide.")
    fields = {str(k)[:40]: v for k, v in fields.items()
              if isinstance(v, (str, bool)) and "password" not in str(k) and len(str(v)) <= 4000}
    install._write_secret(".wizard-draft.json", json.dumps({"state": state, "fields": fields}))
    return {"ok": True}


class Resolve(BaseModel):
    host: str = Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")


class DatabaseReach(BaseModel):
    host: str = Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")
    port: int = Field(default=5432, ge=1, le=65535)


@app.post("/api/db/reach")
def database_reach(target: DatabaseReach) -> dict[str, Any]:
    """« Tester l'accès » of the placement: the server of PostgreSQL reached from here, without any account. The name
    resolved, the port open, and a PostgreSQL answering there: its answer to an SSLRequest is one byte, S or N, that no
    other service gives. Nothing is sent but these 8 bytes."""
    import socket
    import struct
    import time

    try:
        address = socket.getaddrinfo(deploy_plan.host_from_here(target.host), target.port, socket.AF_INET, socket.SOCK_STREAM)[0][4][0]
    except OSError:
        return {"host": target.host, "address": None, "reachable": False, "postgres": False, "latency_ms": None,
                "error": "nom inconnu de ce serveur (DNS ou /etc/hosts)"}
    started = time.monotonic()
    try:
        with socket.create_connection((address, target.port), timeout=5) as sock:
            latency = round((time.monotonic() - started) * 1000)
            sock.settimeout(5)
            sock.sendall(struct.pack("!ii", 8, 80877103))
            answer = sock.recv(1)
            # PostgreSQL answers this one byte and waits; a service that talks first (SSH: « SSH-2.0… ») goes on
            sock.settimeout(0.5)
            try:
                more = sock.recv(64)
            except socket.timeout:
                more = b""
            if more:
                answer = answer + more
    except socket.timeout:
        return {"host": target.host, "address": address, "reachable": False, "postgres": False, "latency_ms": None,
                "error": f"pas de réponse sur {target.port} (pare-feu, ou serveur arrêté)"}
    except OSError as exc:
        reason = "port fermé (PostgreSQL arrêté, ou listen_addresses)" if isinstance(exc, ConnectionRefusedError) else str(exc)[:200]
        return {"host": target.host, "address": address, "reachable": False, "postgres": False, "latency_ms": None, "error": reason}
    postgres = answer in (b"S", b"N")
    return {"host": target.host, "address": address, "reachable": True, "postgres": postgres, "latency_ms": latency,
            "tls": answer == b"S", "error": "" if postgres else f"le port {target.port} répond, mais pas comme PostgreSQL"}


@app.post("/api/resolve")
def resolve(name: Resolve) -> dict[str, Any]:
    """The address of a server as the host finds it (its DNS, its /etc/hosts): the one SSH and the firewall use. The
    wizard itself, in its container, could resolve it otherwise."""
    return _ask_host("resolve", name.model_dump(), "nobody", None)


class DirectoryCheck(BaseModel):
    """The directory and the file servers to reach, from this server and from the server of a remote worker."""
    dc: str = Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")
    servers: list[Annotated[str, Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")]] = Field(default_factory=list, max_length=20)
    worker_host: Optional[str] = Field(default=None, pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")
    worker_user: Optional[str] = Field(default=None, pattern=r"^[a-z_][a-z0-9_.-]{0,31}$")


@app.post("/api/directory/check")
def check_directory(check: DirectoryCheck) -> dict[str, Any]:
    """« Vérifier l'accès à l'annuaire »: scripts/ad-check.sh here, and on the worker server through SSH (its key)."""
    return _ask_host("ad-check", check.model_dump(exclude_none=True), check.worker_user or "nobody", None)


class WorkerServer(BaseModel):
    host: str = Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")
    user: str = Field(pattern=r"^[a-z_][a-z0-9_.-]{0,31}$")
    password: Optional[str] = Field(default=None, max_length=512)
    mode: str = Field(pattern=r"^(containers|native)$")
    # This server, as the worker names it (Redis and the core): checked there when given
    api: Optional[str] = Field(default=None, pattern=r"^[A-Za-z0-9.-]{1,253}$")


class CoreServer(BaseModel):
    host: str = Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")
    user: str = Field(pattern=r"^[a-z_][a-z0-9_.-]{0,31}$")
    password: Optional[str] = Field(default=None, max_length=512)


@app.post("/api/core/check")
def check_core(core: CoreServer) -> dict[str, Any]:
    """« Vérifier le serveur BornToShare » (the wizard runs elsewhere): scripts/remote/check-core.sh through the host."""
    return _ask_host("core-check", core.model_dump(exclude_none=True, exclude={"password"}), core.user, core.password)


@app.post("/api/fives/check")
def check_fives_server(server: WorkerServer) -> dict[str, Any]:
    """« Vérifier le serveur du module 5S »: its scanner needs what the worker needs (Podman, or Python and kinit)."""
    return _ask_host("fives-check", server.model_dump(exclude_none=True, exclude={"password"}), server.user, server.password)


class StorageServer(BaseModel):
    host: str = Field(pattern=r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$")
    user: str = Field(pattern=r"^[a-z_][a-z0-9_.-]{0,31}$")
    password: Optional[str] = Field(default=None, max_length=512)
    # Where its data go there: the free space of that file system is read
    dir: str = Field(pattern=r"^/[A-Za-z0-9._/-]{1,200}$")


@app.post("/api/storage/{role}/check")
def check_storage_server(role: str, server: StorageServer) -> dict[str, Any]:
    """« Vérifier le serveur » of the inventory (role analytics) or of the Parquet lake (role lake) of the 5S module:
    Python, sudo, and the free space where its folder goes (scripts/worker/check-worker.sh, without container)."""
    if role not in ("analytics", "lake"):
        raise HTTPException(status_code=404, detail="Rôle inconnu.")
    if ".." in server.dir:
        raise HTTPException(status_code=422, detail="Dossier : un chemin absolu, sans « .. ».")
    return _ask_host(f"{role}-check", server.model_dump(exclude_none=True, exclude={"password"}), server.user, server.password)


@app.post("/api/worker/check")
def check_worker(worker: WorkerServer) -> dict[str, Any]:
    """« Vérifier le serveur du worker »: as « Vérifier l'annexe », with scripts/worker/check-worker.sh."""
    return _ask_host("worker-check", worker.model_dump(exclude_none=True, exclude={"password"}), worker.user, worker.password)


class Server(BaseModel):
    host: str = Field(min_length=1, max_length=255)
    port: int = Field(default=5432, ge=1, le=65535)
    user: str = Field(min_length=1, max_length=80)
    password: str = Field(min_length=1, max_length=512)


@app.post("/api/server/check")
def check_server(server: Server) -> dict[str, Any]:
    try:
        return install.check_server(server.model_dump())
    except Exception as exc:
        logger.warning("[SERVER] %s:%s refused: %s", server.host, server.port, exc)
        raise HTTPException(status_code=400, detail=f"Connexion impossible : {str(exc)[:300]}") from exc


class LicenseKey(BaseModel):
    key: str = Field(min_length=1, max_length=4000)


@app.post("/api/license/check")
def check_license(payload: LicenseKey) -> dict[str, Any]:
    try:
        return decode(payload.key).public()
    except LicenseError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


class Plan(BaseModel):
    server: dict[str, Any]
    app: dict[str, Any]
    admin: dict[str, Any]
    # The access governance (included) and the 5S (licensed): at least one
    modules: Optional[dict[str, Any]] = None
    license: Optional[str] = Field(default=None, max_length=4000)
    fives: Optional[dict[str, Any]] = None
    # Where it runs (containers, hybrid, native)
    deploy: Optional[dict[str, Any]] = None


@app.post("/api/install")
def run_install(payload: Plan) -> dict[str, Any]:
    try:
        plan = install.validate(payload.model_dump())
    except (install.InstallError, LicenseError) as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    logger.info("[INSTALL] start: %s, %s, module 5S %s, deployment %s", plan["app"]["db_name"], plan["app"]["logging_db_name"],
                "yes" if plan["fives"] else "no", (plan["deploy"] or {}).get("mode", "unchanged"))
    result = install.run(plan)
    logger.info("[INSTALL] %s", "done" if result["ok"] else "stopped")
    return result


@app.get("/api/deploy")
def deploy_status() -> dict[str, Any]:
    """The automatic deployment after the installation (scripts/after-wizard.sh on the host), and where to open BornToShare."""
    return {**install.deploy_status(), "app_url": _env("FRONTEND_PUBLIC_ORIGIN", "")}


app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")


@app.get("/", include_in_schema=False)
def index():
    return FileResponse(STATIC_DIR / "index.html")
