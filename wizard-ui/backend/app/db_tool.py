"""The database work of the scripts (deploy, reset-admin, backup), in Python: no PostgreSQL client and no image of
PostgreSQL on this server. The database is always external, already installed and configured: BornToShare never
downloads nor installs PostgreSQL.

Run by scripts/lib.sh (b2s_dbtool): in the image of the wizard (containers, hybrid), or with the Python environment of
the wizard on the host (native, RPM). The password is read from a file (a podman secret mounted in the container, or
/etc/borntoshare/secrets): never an argument, never the environment.

    python -m backend.app.db_tool --host H [--port P] --user U --password-file F COMMAND …
      packs DATABASE KIND…       the SQL packs of KIND (main, logging, fives), in one transaction  [--sql-dir DIR]
      scalar DATABASE            the first column of the first row of the statement read on stdin
      server-version             the version of the server (server_version_num, e.g. 170006)
      reset-password DATABASE ACCOUNT
                                 a temporary password (read on stdin) for a local account, to change at sign-in
"""
from __future__ import annotations

import argparse
import logging
import sys
from pathlib import Path

from .migrations_runner import PACK_KINDS, SQL_DIR, apply_files, pack_files

logger = logging.getLogger("wizard.db_tool")

# The account name in the SQL of reset-password is a parameter, but checked first like make reset-admin always did
ACCOUNT_CHARS = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._@-")

RESET_SQL = """
WITH changed AS (
  UPDATE local_credentials lc
  SET password_hash = %(hash)s, password_version = 'b2s$v=1$bcrypt', last_rotated_at = LOCALTIMESTAMP,
      must_change_password = 1
  FROM identities i
  WHERE i.id = lc.identity_id AND LOWER(i.username) = LOWER(%(account)s) AND i.auth_source IN ('local', 'internal')
  RETURNING lc.identity_id
), activated AS (UPDATE identities SET is_active = 1 WHERE id IN (SELECT identity_id FROM changed))
SELECT COUNT(*) FROM changed
"""


class ToolError(Exception):
    """A refusal said to the operator (exit 1), without a stack trace."""


def read_password(path: str) -> str:
    try:
        value = Path(path).read_text(encoding="utf-8")
    except OSError as exc:
        raise ToolError(f"Mot de passe illisible : {path} ({exc.strerror})") from exc
    value = value.rstrip("\r\n")
    if not value:
        raise ToolError(f"Mot de passe vide : {path}")
    return value


def connect(args: argparse.Namespace, database: str):
    import psycopg2  # only when the database is reached (the tests of the parser run without it)

    from .deploy_plan import host_from_here

    return psycopg2.connect(
        host=host_from_here(args.host), port=args.port, user=args.user, password=read_password(args.password_file), dbname=database,
        connect_timeout=10, options="-c timezone=UTC -c client_min_messages=warning", application_name="b2s-db-tool",
    )


def check_account(account: str) -> str:
    if not account or len(account) > 190 or not set(account) <= ACCOUNT_CHARS:
        raise ToolError(f"Nom de compte invalide : {account}")
    return account


def temporary_password_hash(password: str, account: str) -> str:
    """The rules of the wizard, and never the account name inside; the hash as core-service writes it."""
    from .security import hash_password_b2s, validate_password_complexity

    try:
        validate_password_complexity(password)
    except ValueError as exc:
        raise ToolError(f"{exc}: nothing changed.") from exc
    if account.lower() in password.lower():
        raise ToolError("The password must not hold the account name: nothing changed.")
    return hash_password_b2s(password, validate=False)


def cmd_packs(args: argparse.Namespace) -> int:
    paths = []
    for kind in args.kinds:
        paths += pack_files(kind, Path(args.sql_dir))
    if not paths:
        raise ToolError(f"Aucun paquet SQL dans {args.sql_dir} pour : {' '.join(args.kinds)}")
    conn = connect(args, args.database)
    try:
        count = apply_files(conn, paths)
    finally:
        conn.close()
    print(f"{args.database} : {count} fichiers SQL appliqués")
    return 0


def _scalar(args: argparse.Namespace, database: str, sql: str, params: dict | None = None):
    conn = connect(args, database)
    try:
        with conn.cursor() as cur:
            cur.execute(sql, params)
            row = cur.fetchone() if cur.description else None
        conn.commit()
        return row[0] if row else None
    finally:
        conn.close()


def cmd_scalar(args: argparse.Namespace) -> int:
    sql = sys.stdin.read().strip().rstrip(";")
    if not sql:
        raise ToolError("Aucune requête sur l'entrée standard")
    value = _scalar(args, args.database, sql)
    print("" if value is None else value)
    return 0


def cmd_server_version(args: argparse.Namespace) -> int:
    print(_scalar(args, "postgres" if args.database is None else args.database, "SHOW server_version_num"))
    return 0


def cmd_reset_password(args: argparse.Namespace) -> int:
    account = check_account(args.account)
    password = sys.stdin.read().rstrip("\r\n")
    hashed = temporary_password_hash(password, account)
    changed = int(_scalar(args, args.database, RESET_SQL, {"hash": hashed, "account": account}) or 0)
    print(changed)
    return 0


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="db_tool", description="Database work of the BornToShare scripts")
    p.add_argument("--host", required=True)
    p.add_argument("--port", type=int, default=5432)
    p.add_argument("--user", required=True)
    p.add_argument("--password-file", required=True)
    p.add_argument("--sql-dir", default=str(SQL_DIR))
    sub = p.add_subparsers(dest="command", required=True)
    packs = sub.add_parser("packs")
    packs.add_argument("database")
    packs.add_argument("kinds", nargs="+", choices=PACK_KINDS)
    packs.set_defaults(func=cmd_packs)
    scalar = sub.add_parser("scalar")
    scalar.add_argument("database")
    scalar.set_defaults(func=cmd_scalar)
    version = sub.add_parser("server-version")
    version.add_argument("database", nargs="?")
    version.set_defaults(func=cmd_server_version)
    reset = sub.add_parser("reset-password")
    reset.add_argument("database")
    reset.add_argument("account")
    reset.set_defaults(func=cmd_reset_password)
    return p


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(level=logging.WARNING, format="%(message)s")
    args = parser().parse_args(argv)
    try:
        return args.func(args)
    except ToolError as exc:
        print(str(exc), file=sys.stderr)
        return 1
    except Exception as exc:  # a database error: its message, never the password (it is in no message)
        print(f"{type(exc).__name__}: {str(exc).strip()}"[:600], file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
