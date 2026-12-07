"""The SQL packs of backend/app/sql, applied in order: schema/ → views/ → indexes/ for the database of BornToShare,
logging/schema → logging/indexes for its audit database. Every file is idempotent (scripts/deploy.sh replays them,
through db_tool.py: the same files, in the same order)."""
from __future__ import annotations

import logging
import re
from pathlib import Path
from typing import Iterable

logger = logging.getLogger("wizard.sql")

SQL_DIR = Path(__file__).resolve().parent / "sql"

# Files that others depend on: first, then the rest by name (scripts/deploy.sh keeps the same order)
_VIEWS_FIRST = ["010_views_base.sql", "011_views_context.sql", "011b_views_effective_access.sql", "012_views_dashboard.sql"]


def _files(directory: Path, first: list[str] | None = None) -> list[Path]:
    paths = sorted(p for p in directory.glob("*.sql") if p.is_file()) if directory.exists() else []
    order = {name: index for index, name in enumerate(first or [])}
    return sorted(paths, key=lambda p: (0, order[p.name]) if p.name in order else (1, p.name))


def split_statements(sql: str) -> list[str]:
    """Statements of a pack, on « ; » at the end of a line, outside a $$ … $$ body (functions, DO blocks)."""
    statements: list[str] = []
    buffer: list[str] = []
    in_body = False
    for line in sql.splitlines():
        stripped = line.strip()
        if not in_body and (not stripped or stripped.startswith("--")):
            continue
        buffer.append(line)
        if line.count("$$") % 2:
            in_body = not in_body
        if not in_body and stripped.endswith(";"):
            statement = "\n".join(buffer).rstrip().rstrip(";").strip()
            if statement:
                statements.append(statement)
            buffer = []
    if buffer and "\n".join(buffer).strip():
        statements.append("\n".join(buffer).strip())
    return statements


# The packs of each database, by kind: main (BornToShare), logging (its audit), fives (the 5S module)
PACK_KINDS = ("main", "logging", "fives")


def pack_files(kind: str, sql_dir: Path = SQL_DIR) -> list[Path]:
    """The files of a kind of pack, in the order they are applied."""
    if kind == "main":
        return _files(sql_dir / "schema") + _files(sql_dir / "views", _VIEWS_FIRST) + _files(sql_dir / "indexes")
    if kind == "logging":
        return _files(sql_dir / "logging" / "schema") + _files(sql_dir / "logging" / "indexes")
    if kind == "fives":
        return _files(sql_dir / "fives")
    raise ValueError(f"unknown pack kind: {kind}")


def apply_files(conn, paths: Iterable[Path]) -> int:
    """Every statement of the files on conn, in one transaction (committed at the end, rolled back on an error)."""
    cur = conn.cursor()
    count = 0
    try:
        for path in paths:
            logger.info("[SQL] %s", path.name)
            for statement in split_statements(path.read_text(encoding="utf-8")):
                if re.sub(r"/\*.*?\*/|--[^\n]*", "", statement, flags=re.S).strip():  # not a comment alone
                    cur.execute(statement)
            count += 1
        conn.commit()
        return count
    except Exception:
        conn.rollback()
        logger.exception("[SQL] pack failed")
        raise
    finally:
        cur.close()


def _run(db_name: str, paths: Iterable[Path], root_cfg: dict) -> int:
    from .db import get_connection  # psycopg2: only when a pack is applied

    conn = get_connection(root_cfg=root_cfg, database=True, db_name=db_name)
    try:
        return apply_files(conn, paths)
    finally:
        conn.close()


def run_schema_pack(db_name: str, root_cfg: dict) -> int:
    """Tables, views and indexes of the database of BornToShare; the number of files applied."""
    return _run(db_name, pack_files("main"), root_cfg)


def run_logging_schema_pack(db_name: str, root_cfg: dict) -> int:
    """Tables and indexes of the audit database."""
    return _run(db_name, pack_files("logging"), root_cfg)


def run_fives_packs(db_name: str, root_cfg: dict) -> int:
    """Tables of the 5S module: sql/fives on its database (its inventory is in fives-analytics, DuckDB)."""
    return _run(db_name, pack_files("fives"), root_cfg)
