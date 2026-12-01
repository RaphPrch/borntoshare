"""Named locks (PostgreSQL session advisory locks) held on their own connection: the work inside commits with its own
session, and the lock is released however the block ends (exception, return)."""
from __future__ import annotations

import time
from contextlib import contextmanager

from sqlalchemy import text

TRY_LOCK = text("SELECT pg_try_advisory_lock(hashtext(:name))")
UNLOCK = text("SELECT pg_advisory_unlock(hashtext(:name))")


class LockBusy(RuntimeError):
    """Another holder kept the lock beyond the wait."""


def try_lock(conn, name: str, wait_seconds: float = 0) -> bool:
    """The lock taken on this connection within the wait (0: one try only)."""
    deadline = time.monotonic() + max(0.0, float(wait_seconds))
    while True:
        if conn.execute(TRY_LOCK, {"name": name}).scalar():
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.2)


def unlock(conn, name: str) -> None:
    conn.execute(UNLOCK, {"name": name})


@contextmanager
def named_lock(name: str, wait_seconds: int):
    from app.core.db import engine

    with engine.connect() as conn:
        if not try_lock(conn, name, wait_seconds):
            raise LockBusy(name)
        try:
            yield
        finally:
            unlock(conn, name)
