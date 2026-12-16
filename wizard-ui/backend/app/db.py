"""Connections of the wizard to PostgreSQL: always with the account typed on screen (never written anywhere)."""
from __future__ import annotations

import logging
from typing import Optional

import psycopg2

from .deploy_plan import host_from_here

logger = logging.getLogger("wizard.db")

# The database a server always has: where the wizard connects to create the others
MAINTENANCE_DB = "postgres"



def get_connection(*, root_cfg: dict, database: bool = False, db_name: Optional[str] = None):
    """A connection with the account of root_cfg (host, port, user, password); on db_name when database is True, else on
    the maintenance database. Sessions in UTC (as the services)."""
    cfg = {
        "host": host_from_here(root_cfg["host"]),
        "port": int(root_cfg.get("port") or 5432),
        "user": root_cfg["user"],
        "password": root_cfg["password"],
        "dbname": db_name if database and db_name else MAINTENANCE_DB,
        "connect_timeout": 5,
        "options": "-c timezone=UTC",
        "application_name": "b2s-wizard",
    }
    logger.info("[DB-CONNECT] %s@%s:%s/%s", cfg["user"], cfg["host"], cfg["port"], cfg["dbname"])
    return psycopg2.connect(**cfg)
