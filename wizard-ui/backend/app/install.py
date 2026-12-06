"""The installation done by the wizard, in order, each action reported (done, or the error that stopped it):

1. the databases (BornToShare, its audit, and the two of the 5S module when the license opens it);
2. one SQL account (PostgreSQL role) per use, each with the least rights, and a password generated here, written to
   SECRETS_DIR (secrets/ of the host, mode 0600; make deploy turns them into podman secrets and removes the files):
   - the migration account: owner of every database, schema changes and data (the wizard and make deploy only);
   - the account of core-service: read and write on BornToShare, insert/read/purge on the audit;
   - the account of the 5S module: read and write on its database;
   the rights of the application accounts are also the default ones of every table the migration account creates;
3. the SQL packs, applied with the migration account (tables, views, indexes; audit; module);
4. the first local administrator (a temporary password, changed at the first sign-in), the license and the modules
   chosen (the governance can be left off: an installation for the 5S only);
5. a check that each account opens its databases and that the application accounts cannot change the schema.

The PostgreSQL administrator account is used for the databases and the accounts only, never written. Everything can be
run again: nothing is deleted, every pack applies again, each account gets a new password (and its file).
"""
from __future__ import annotations

import logging
import os
import re
import secrets
import string
from pathlib import Path
from typing import Any, Callable

from . import deploy_plan
from .admin_logic import create_local_admin_if_needed
from .db import get_connection
from .license import License, decode, record
from .migrations_runner import run_fives_packs, run_logging_schema_pack, run_schema_pack
from .security import validate_password_complexity

logger = logging.getLogger("wizard.install")

_IDENTIFIER = re.compile(r"^[a-z_][a-z0-9_]{0,62}$")
# PostgreSQL 16: a role with CREATEROLE grants itself the right to act as the roles it creates (owner of the databases)
MIN_SERVER_VERSION = 160000
SYSTEM_DATABASES = {"postgres", "template0", "template1"}

# Rights of each application account on the tables of a database (least privilege; the migration account owns them)
APP_RIGHTS = "SELECT, INSERT, UPDATE, DELETE"
AUDIT_RIGHTS = "SELECT, INSERT, DELETE"
# Names of the podman secrets (podman-compose.yml), one file each in SECRETS_DIR
SECRET_NAMES = {"migrate": "b2s_db_migrate", "core": "b2s_db_core", "fives": "b2s_db_fives"}
# What podman-compose.yml and the scripts take when the line is not in .env
ENV_DEFAULTS = {"DB_PORT": "5432", "DB_NAME": "borntoshare", "LOGGING_DB_NAME": "borntoshare_logging", "DB_USER": "b2s_core",
                "DB_MIGRATE_USER": "b2s_migrate", "FIVES_DB_NAME": "b2s_fives",
                "FIVES_DB_USER": "b2s_fives"}


class InstallError(ValueError):
    pass


def check_identifier(value: str, label: str) -> str:
    value = str(value or "").strip()
    if not _IDENTIFIER.match(value):
        raise InstallError(f"{label} : lettres minuscules, chiffres et « _ » uniquement, sans chiffre au début (63 au plus).")
    if value.lower() in SYSTEM_DATABASES or value.lower() in {"public", "root"} or value.lower().startswith("pg_"):
        raise InstallError(f"{label} : « {value} » est réservé par PostgreSQL.")
    return value


def check_password(value: str, label: str) -> str:
    try:
        validate_password_complexity(value)
    except ValueError as exc:
        raise InstallError(f"{label} : 12 caractères au moins, avec minuscule, majuscule, chiffre et caractère spécial.") from exc
    return value


def generate_password() -> str:
    """40 characters, letters and digits (nothing to escape in a URL or a shell), from the system random source."""
    alphabet = string.ascii_letters + string.digits
    while True:
        value = "".join(secrets.choice(alphabet) for _ in range(40))
        if any(c.islower() for c in value) and any(c.isupper() for c in value) and any(c.isdigit() for c in value):
            return value


def secrets_dir() -> Path:
    return Path(os.getenv("SECRETS_DIR") or "/secrets")


def _this_server() -> dict[str, Any]:
    """Name and addresses of this server, as scripts/host-check.sh read them (empty when it did not run)."""
    import json

    try:
        return json.loads((secrets_dir() / ".host-check.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def validate(plan: dict[str, Any]) -> dict[str, Any]:
    """The plan checked and normalized; InstallError on the first problem."""
    server, app, admin = plan.get("server") or {}, plan.get("app") or {}, plan.get("admin") or {}
    if not str(server.get("host") or "").strip() or not server.get("user") or not server.get("password"):
        raise InstallError("Serveur PostgreSQL : adresse, compte et mot de passe requis.")
    out: dict[str, Any] = {
        "server": {"host": str(server["host"]).strip(), "port": int(server.get("port") or 5432), "user": str(server["user"]),
                   "password": str(server["password"])},
        "app": {"db_name": check_identifier(app.get("db_name"), "Base de données"),
                "logging_db_name": check_identifier(app.get("logging_db_name"), "Base des journaux"),
                "user": check_identifier(app.get("user"), "Compte de l'application"),
                "migrate_user": check_identifier(app.get("migrate_user"), "Compte de migration")},
    }
    username = str(admin.get("username") or "").strip()
    if not username or len(username) > 190:
        raise InstallError("Administrateur : identifiant requis.")
    password = check_password(str(admin.get("password") or ""), "Mot de passe de l'administrateur")
    if username.lower() in password.lower():
        raise InstallError("Mot de passe de l'administrateur : il ne doit pas contenir l'identifiant.")
    out["admin"] = {"username": username, "email": str(admin.get("email") or "").strip() or None, "password": password}
    out["license"] = decode(plan["license"]) if plan.get("license") else None
    fives = plan.get("fives")
    if fives:
        if not out["license"] or "fives" not in out["license"].features:
            raise InstallError("Module 5S : la clé de licence ne l'ouvre pas.")
        out["fives"] = {"db_name": check_identifier(fives.get("db_name"), "Base du module 5S"),
                        "user": check_identifier(fives.get("user"), "Compte du module 5S"),
                        "analytics": deploy_plan.validate_analytics(fives.get("analytics"), out["server"]["host"])}
    else:
        out["fives"] = None
    # An installation for the 5S only: the governance stays off (no access request, nothing created in the directory)
    modules = plan.get("modules") or {}
    out["governance"] = bool(modules.get("governance", True))
    if not out["governance"] and not out["fives"]:
        raise InstallError("Modules : choisir la gouvernance des accès, le 5S, ou les deux.")
    users = [out["app"]["user"], out["app"]["migrate_user"]] + ([out["fives"]["user"]] if out["fives"] else [])
    if len({user.lower() for user in users}) != len(users) or out["server"]["user"].lower() in {user.lower() for user in users}:
        raise InstallError("Chaque usage a son propre compte SQL, distinct du compte administrateur : choisir des noms différents.")
    names = [out["app"]["db_name"], out["app"]["logging_db_name"]] + ([out["fives"]["db_name"]] if out["fives"] else [])
    if len({name.lower() for name in names}) != len(names):
        raise InstallError("Chaque base doit avoir son propre nom.")
    # Where it runs, and the settings recorded by the core at its first start (e-mail, syslog)
    try:
        out["deploy"] = deploy_plan.validate_deploy(plan.get("deploy"), fives=bool(out["fives"]))
        deploy_plan.check_database_host(out["server"]["host"], out["deploy"], _this_server())
        out["smtp"], out["smtp_password"] = deploy_plan.validate_smtp(plan.get("smtp"))
        out["syslog"] = deploy_plan.validate_syslog(plan.get("syslog"))
    except deploy_plan.PlanError as exc:
        raise InstallError(str(exc)) from exc
    return out


def check_server(server: dict[str, Any]) -> dict[str, Any]:
    """Can this account create the databases and the accounts? Its version, and the databases already there."""
    import time

    started = time.monotonic()
    conn = get_connection(root_cfg=server)
    latency = int((time.monotonic() - started) * 1000)
    cur = conn.cursor()
    try:
        cur.execute("SHOW server_version")
        version = "PostgreSQL " + str(cur.fetchone()[0])
        cur.execute("SELECT datname FROM pg_database WHERE NOT datistemplate")
        databases = sorted(str(row[0]) for row in cur.fetchall() if str(row[0]) not in SYSTEM_DATABASES)
        # The packs create the citext extension (text compared without case): its package (contrib) must be there
        cur.execute("SELECT EXISTS (SELECT 1 FROM pg_available_extensions WHERE name = 'citext')")
        citext = bool(cur.fetchone()[0])
        cur.execute("SELECT rolsuper, rolcreatedb, rolcreaterole, current_setting('server_version_num')::int FROM pg_roles "
                    "WHERE rolname = current_user")
        superuser, createdb, createrole, number = cur.fetchone()
        can = {
            "create_database": bool(superuser or createdb),
            "create_user": bool(superuser or createrole),
            # Granting the rights of the migration account (owner of the databases): PostgreSQL 16 or later
            "grant": bool(superuser or createrole) and int(number) >= MIN_SERVER_VERSION,
        }
        return {"version": version, "latency_ms": latency, "databases": databases, "tables": _tables(server, databases),
                "privileges": can, "citext": citext, "ready": all(can.values()) and citext, "secrets_writable": _writable(secrets_dir())}
    finally:
        cur.close()
        conn.close()


def _tables(server: dict[str, Any], databases: list[str]) -> dict[str, int | None]:
    """The tables of each database already there (None: not readable with this account): a database with tables is
    kept by the installation, the screen « Bases » asks to confirm it."""
    out: dict[str, int | None] = {}
    for name in databases[:20]:
        try:
            conn = get_connection(root_cfg=server, database=True, db_name=name)
        except Exception:
            out[name] = None
            continue
        try:
            cur = conn.cursor()
            cur.execute("SELECT COUNT(*) FROM pg_tables WHERE schemaname = 'public'")
            out[name] = int(cur.fetchone()[0])
        except Exception:
            out[name] = None
        finally:
            conn.close()
    return out


def _writable(directory: Path) -> bool:
    return directory.is_dir() and os.access(directory, os.W_OK)


def _role(cur, user: str, password: str) -> None:
    """The account (a role that signs in, nothing more) with this password; the password goes in the statement as a
    parameter, never on a command line."""
    cur.execute("SELECT 1 FROM pg_roles WHERE rolname = %s", (user,))
    if cur.fetchone():  # created by an earlier installation, without any other attribute: a new password only
        cur.execute(f'ALTER ROLE "{user}" WITH LOGIN PASSWORD %s', (password,))
    else:
        cur.execute(f'CREATE ROLE "{user}" WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD %s',
                    (password,))


def _rights(server: dict[str, Any], database: str, owner: str, grants: list[tuple[str, str]]) -> None:
    """On one database, as its owner (the migration account): the schema closed to everyone else, and exactly these
    rights for each application account, on the tables there and on those created later (default privileges)."""
    conn = get_connection(root_cfg=server, database=True, db_name=database)
    cur = conn.cursor()
    try:
        cur.execute(f'SET ROLE "{owner}"')
        cur.execute("REVOKE ALL ON SCHEMA public FROM PUBLIC")
        for user, privileges in grants:
            cur.execute(f'GRANT USAGE ON SCHEMA public TO "{user}"')
            cur.execute(f'REVOKE ALL ON ALL TABLES IN SCHEMA public FROM "{user}"')
            cur.execute(f'GRANT {privileges} ON ALL TABLES IN SCHEMA public TO "{user}"')
            cur.execute(f'GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO "{user}"')
            cur.execute(f'ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM "{user}"')
            cur.execute(f'ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT {privileges} ON TABLES TO "{user}"')
            cur.execute(f'ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO "{user}"')
        cur.execute("RESET ROLE")
        conn.commit()
    finally:
        cur.close()
        conn.close()


def _write_secret(name: str, value: str) -> None:
    directory = secrets_dir()
    path = directory / name
    tmp = directory / f".{name}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(value)
    os.replace(tmp, path)


def _databases_and_accounts(server: dict[str, Any], app: dict[str, Any], fives: dict[str, Any] | None,
                            passwords: dict[str, str]) -> list[str]:
    """Create the databases (those already there are kept) and the accounts; the names of the databases created."""
    app_dbs = [app["db_name"], app["logging_db_name"]]
    module_dbs = [fives["db_name"]] if fives else []
    migrate = app["migrate_user"]
    conn = get_connection(root_cfg=server)
    conn.autocommit = True  # CREATE DATABASE runs outside a transaction
    cur = conn.cursor()
    try:
        _role(cur, migrate, passwords["migrate"])
        _role(cur, app["user"], passwords["core"])
        if fives:
            _role(cur, fives["user"], passwords["fives"])
        cur.execute("SELECT rolsuper FROM pg_roles WHERE rolname = current_user")
        if not cur.fetchone()[0]:  # an administrator with CREATEROLE: may act as the owner it gives the databases
            cur.execute(f'GRANT "{migrate}" TO CURRENT_USER WITH INHERIT FALSE, SET TRUE')
        cur.execute("SELECT datname FROM pg_database")
        existing = {str(row[0]) for row in cur.fetchall()}
        connect = {app["db_name"]: [app["user"]], app["logging_db_name"]: [app["user"]]}
        for name in module_dbs:
            connect[name] = [fives["user"]]
        for name in app_dbs + module_dbs:
            if name in existing:
                cur.execute(f'ALTER DATABASE "{name}" OWNER TO "{migrate}"')
            else:
                cur.execute(f"CREATE DATABASE \"{name}\" OWNER \"{migrate}\" ENCODING 'UTF8' TEMPLATE template0")
            # As the owner: the database closed to everyone but its accounts (and this administrator, for the rights below)
            cur.execute(f'SET ROLE "{migrate}"')
            cur.execute(f"ALTER DATABASE \"{name}\" SET timezone TO 'UTC'")
            cur.execute(f'REVOKE ALL ON DATABASE "{name}" FROM PUBLIC')
            for user in connect[name]:
                cur.execute(f'GRANT CONNECT ON DATABASE "{name}" TO "{user}"')
            cur.execute(f'GRANT CONNECT ON DATABASE "{name}" TO SESSION_USER')
            cur.execute("RESET ROLE")
    finally:
        cur.close()
        conn.close()
    _rights(server, app["db_name"], migrate, [(app["user"], APP_RIGHTS)])
    _rights(server, app["logging_db_name"], migrate, [(app["user"], AUDIT_RIGHTS)])
    for name in module_dbs:
        _rights(server, name, migrate, [(fives["user"], APP_RIGHTS)])
    return [name for name in app_dbs + module_dbs if name not in existing]


def _check_account(server: dict[str, Any], user: str, password: str, databases: list[str]) -> None:
    """The account opens each of its databases and cannot change their schema."""
    for name in databases:
        conn = get_connection(root_cfg={**server, "user": user, "password": password}, database=True, db_name=name)
        cur = conn.cursor()
        try:
            try:
                cur.execute("CREATE TABLE b2s_wizard_rights_check (id INT)")
            except Exception:
                conn.rollback()
                continue  # refused: as expected
            conn.rollback()
            raise InstallError(f"Le compte {user} peut modifier le schéma de {name} : ses droits sont trop larges.")
        finally:
            cur.close()
            conn.close()


def _license(cfg: dict[str, Any], db_name: str, lic: License, by: str, switch_on: list[str]) -> None:
    conn = get_connection(root_cfg=cfg, database=True, db_name=db_name)
    cur = conn.cursor()
    try:
        record(cur, lic, by=by, switch_on=switch_on)
        conn.commit()
    finally:
        cur.close()
        conn.close()


def _switch(cfg: dict[str, Any], db_name: str, feature: str, on: bool, by: str) -> None:
    """A module switched on or off, as Réglages avancés › Fonctionnalités does (the governance needs no license)."""
    conn = get_connection(root_cfg=cfg, database=True, db_name=db_name)
    cur = conn.cursor()
    try:
        cur.execute("INSERT INTO feature_flags (feature, enabled, updated_by) VALUES (%s, %s, %s) "
                    "ON CONFLICT (feature) DO UPDATE SET enabled = EXCLUDED.enabled, updated_by = EXCLUDED.updated_by", (feature, 1 if on else 0, by))
        conn.commit()
    finally:
        cur.close()
        conn.close()


def run(plan: dict[str, Any]) -> dict[str, Any]:
    """Every action in order; stops at the first failure. {ok, steps: [{key, label, ok, detail}], env: [[name, value]]}."""
    server, app, admin, lic, fives = plan["server"], plan["app"], plan["admin"], plan["license"], plan["fives"]
    app_dbs = [app["db_name"], app["logging_db_name"]]
    module_dbs = [fives["db_name"]] if fives else []
    passwords = {"migrate": generate_password(), "core": generate_password()}
    if fives:
        passwords["fives"] = generate_password()
    migrate = {**server, "user": app["migrate_user"], "password": passwords["migrate"]}
    steps: list[dict[str, Any]] = []

    def step(key: str, label: str, action: Callable[[], str | None]) -> bool:
        try:
            detail = action()
            steps.append({"key": key, "label": label, "ok": True, "detail": detail or ""})
            return True
        except Exception as exc:  # the error is shown on screen, no password is ever in it
            logger.exception("[INSTALL] %s failed", key)
            steps.append({"key": key, "label": label, "ok": False, "detail": str(exc)[:500]})
            return False

    def writable() -> str:
        if not _writable(secrets_dir()):
            raise InstallError(f"{secrets_dir()} n'est pas accessible en écriture : lancer le wizard avec make wizard.")
        return "les mots de passe des comptes y seront écrits (fichiers 0600), jamais affichés"

    def databases() -> str:
        created = _databases_and_accounts(server, app, fives, passwords)
        # The files right away: a later failure must not lose a password already given to an account
        for key, value in passwords.items():
            _write_secret(SECRET_NAMES[key], value)
        kept = [name for name in app_dbs + module_dbs if name not in created]
        users = [app["migrate_user"], app["user"]] + ([fives["user"]] if fives else [])
        return (f"{', '.join(app_dbs + module_dbs)} · comptes {', '.join(users)}"
                + (f" ; déjà présente(s), conservée(s) : {', '.join(kept)}" if kept else ""))

    def packs() -> str:
        count = run_schema_pack(app["db_name"], migrate)
        audit = run_logging_schema_pack(app["logging_db_name"], migrate)
        detail = f"{count} paquets sur {app['db_name']}, {audit} sur {app['logging_db_name']}"
        if fives:
            module = run_fives_packs(fives["db_name"], migrate)
            detail += f", {module} pour le module 5S"
        return detail + f" (compte {app['migrate_user']})"

    def administrator() -> str:
        create_local_admin_if_needed(db_name=app["db_name"], root_cfg=migrate, username=admin["username"], email=admin["email"],
                                     password=admin["password"])
        return f"{admin['username']} (compte local, administrateur de la plateforme)"

    def license_() -> str:
        _license(migrate, app["db_name"], lic, admin["username"], ["fives"] if fives else [])
        return f"{lic.customer} · {lic.key_hint}" + (" · module 5S activé" if fives else "")

    def modules() -> str:
        _switch(migrate, app["db_name"], "governance", plan["governance"], admin["username"])
        chosen = (["gouvernance des accès"] if plan["governance"] else []) + (["5S"] if fives else [])
        return " + ".join(chosen)

    def settings() -> str:
        """For scripts/post-install.sh, once the core runs: it checks and records them (its store needs its key)."""
        import json

        directory = secrets_dir()
        post = {"smtp": plan.get("smtp"), "syslog": plan.get("syslog")}
        _write_secret(".post-install.json", json.dumps(post))
        if plan.get("smtp_password"):
            _write_secret(".smtp-password", plan["smtp_password"])
        else:
            (directory / ".smtp-password").unlink(missing_ok=True)
        said = ([f"messagerie {plan['smtp']['host']}:{plan['smtp']['port']}"] if plan.get("smtp") else []) + \
               ([f"syslog {plan['syslog']['config']['host']}:{plan['syslog']['config']['port']}"] if plan.get("syslog") else [])
        return ", ".join(said) + " : enregistrés par BornToShare à son premier démarrage"

    def accounts() -> str:
        _check_account(server, app["user"], passwords["core"], app_dbs)
        if fives:
            _check_account(server, fives["user"], passwords["fives"], module_dbs)
        return "chaque compte ouvre ses bases, les comptes de l'application ne peuvent pas modifier le schéma"

    actions: list[tuple[str, str, Callable[[], str | None]]] = [
        ("secrets", "Dossier des mots de passe", writable),
        ("databases", "Bases et comptes SQL", databases),
        ("packs", "Tables, vues et index", packs),
        ("admin", "Premier administrateur", administrator),
    ]
    if lic:
        actions.append(("license", "Licence", license_))
    actions.append(("modules", "Modules", modules))
    if plan.get("smtp") or plan.get("syslog"):
        actions.append(("settings", "Messagerie et syslog", settings))
    actions.append(("check", "Vérification des droits", accounts))
    ok = all(step(*action) for action in actions)

    # .env needs the server only: the other lines when they differ from the defaults (podman-compose.yml, scripts)
    env = [["DB_HOST", server["host"]]]
    chosen = [("DB_PORT", str(server["port"])), ("DB_NAME", app["db_name"]), ("LOGGING_DB_NAME", app["logging_db_name"]),
              ("DB_USER", app["user"]), ("DB_MIGRATE_USER", app["migrate_user"])]
    if fives:
        chosen += [("FIVES_DB_NAME", fives["db_name"]), ("FIVES_DB_USER", fives["user"])]
    env += [[name, value] for name, value in chosen if value != ENV_DEFAULTS[name]]
    env += deploy_plan.env_lines(plan.get("deploy"))
    if fives:
        env += deploy_plan.analytics_env_lines(fives["analytics"], server["host"])
    if ok:
        signal_installed(env)
    return {"ok": ok, "steps": steps, "env": env, "secrets": [SECRET_NAMES[key] for key in passwords]}


def signal_installed(env: list[list[str]]) -> None:
    """For scripts/after-wizard.sh, on the host: the .env lines, then it deploys (no password in it)."""
    import json

    directory = secrets_dir()
    tmp = directory / ".installed.tmp"
    tmp.write_text(json.dumps({"env": env}), encoding="utf-8")
    os.replace(tmp, directory / ".installed")


def deploy_status() -> dict[str, Any]:
    """Where the automatic deployment is: waiting (no watcher yet), running (its last phase), done or failed. The
    phases are the ones scripts/deploy.sh announced (they depend on the way of installing)."""
    import json

    directory = secrets_dir()
    try:
        status = json.loads((directory / ".deploy-status").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"state": "waiting", "phase": "", "phase_index": -1, "phases": [], "installed": (directory / ".installed").exists()}
    phase = str(status.get("phase") or "")
    phases = [str(item) for item in status.get("phases") or []]
    match = re.match(r"^(\d+)/(\d+)\b", phase)
    index = int(match.group(1)) - 1 if match else -1
    state = str(status.get("state") or "running")
    if state == "done":
        index = len(phases) if phases else 5
    out = {"state": state, "phase": phase, "phase_index": index, "phases": phases, "installed": True}
    if state == "failed":
        try:
            out["log"] = (directory / ".deploy.log").read_text(encoding="utf-8").splitlines()[-15:]
        except OSError:
            out["log"] = []
    return out
