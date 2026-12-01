from __future__ import annotations

from datetime import datetime, timedelta


from app.services import infrastructure_service as infra


class _Conn:
    """A connection answering the queries of database_info (one database)."""

    def __init__(self, database, rights, schema_rights, tables):
        self.database, self.rights, self.schema_rights, self.tables = database, rights, schema_rights, tables

    def execute(self, statement, params=None):
        sql = str(statement)
        if "server_version" in sql:
            return _Scalar("17.12")
        if "role_table_grants" in sql:
            return _One(("b2s_core", self.database, self.rights, self.schema_rights))
        return _All([(name,) for name in self.tables])

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class _Scalar:
    def __init__(self, value):
        self.value = value

    def scalar(self):
        return self.value


class _One:
    def __init__(self, row):
        self.row = row

    def one(self):
        return self.row


class _All:
    def __init__(self, rows):
        self.rows = rows

    def all(self):
        return self.rows

    def __iter__(self):
        return iter(self.rows)


class _Db:
    def __init__(self, conn):
        self.conn = conn

    def connection(self):
        return self.conn


def _audit(monkeypatch, schema_rights=False):
    audit = _Conn("borntoshare_logging", "DELETE, INSERT, SELECT", schema_rights, ["audit_event"])
    monkeypatch.setattr(infra, "_logging_connection", lambda: audit)


def test_database_info_shows_the_rights_of_the_account_without_its_password(monkeypatch) -> None:
    monkeypatch.setenv("DB_PASSWORD_FILE", "/run/secrets/b2s_db_core")
    _audit(monkeypatch)
    info = infra.database_info(_Db(_Conn("borntoshare", "DELETE, INSERT, SELECT, UPDATE", False, list(infra.REQUIRED_TABLES))))
    assert info["ok"] is True and info["tables"] == len(set(infra.REQUIRED_TABLES)) and info["logging_tables"] == 1
    assert info["version"] == "PostgreSQL 17.12"
    assert info["schema_rights"] is False and info["password_from"] == "secret"
    assert info["grants"] == ["GRANT DELETE, INSERT, SELECT, UPDATE ON borntoshare (tables) TO b2s_core",
                              "GRANT DELETE, INSERT, SELECT ON borntoshare_logging (tables) TO b2s_core"]


def test_database_info_warns_when_the_account_can_change_the_schema(monkeypatch) -> None:
    _audit(monkeypatch)
    info = infra.database_info(_Db(_Conn("borntoshare", "SELECT", True, list(infra.REQUIRED_TABLES))))
    assert info["schema_rights"] is True


def test_agent_url_brackets_ipv6() -> None:
    assert infra.agent_url({"host": "fd00::5", "port": 8443, "use_tls": True}) == "https://[fd00::5]:8443"
    assert infra.agent_url({"host": "worker01", "port": 9000, "use_tls": False}) == "http://worker01:9000"


class _Rows:
    def __init__(self, rows):
        self._rows = rows

    def mappings(self):
        return self

    def __iter__(self):
        return iter(self._rows)

    def scalar(self):
        return 5


class _DB:
    def __init__(self, status_rows, history_rows):
        self.status_rows, self.history_rows = status_rows, history_rows

    def execute(self, statement, params=None):
        sql = str(statement)
        if "FROM infra_component_status" in sql:
            return _Rows(self.status_rows)
        if "FROM infra_check_history" in sql:
            return _Rows(self.history_rows)
        return _Rows([])


def test_overview_marks_old_results_unknown_and_computes_uptime() -> None:
    now = datetime.utcnow()
    rows = [
        {"component": "web", "label": "Web", "category": "web", "status": "healthy", "latency_ms": 5, "message": "HTTP 200", "checked_by": "w", "details_json": None, "checked_at": now},
        {"component": "old", "label": "Old", "category": "custom", "status": "healthy", "latency_ms": 5, "message": "", "checked_by": "w", "details_json": None, "checked_at": now - timedelta(hours=2)},
    ]
    history = [
        {"component": "web", "status": s, "latency_ms": 5, "checked_at": now - timedelta(minutes=i)}
        for i, s in enumerate(["healthy", "healthy", "down", "healthy"])
    ]

    out = infra.overview(_DB(rows, history))

    by = {c["component"]: c for c in out["components"]}
    assert by["web"]["uptime_24h"] == 75.0
    assert by["old"]["status"] == "unknown" and by["old"]["stale"] is True
    assert out["summary"]["healthy"] == 1 and out["summary"]["unknown"] == 1


class _WorkerDb:
    def __init__(self, existing: bool = False) -> None:
        self.existing = existing
        self.inserted: list[dict] = []
        self.committed = False

    def execute(self, statement, params=None):
        sql = " ".join(str(statement).split())
        if sql.startswith("INSERT INTO infra_workers"):
            self.inserted.append(dict(params))
        return self

    def first(self):
        return (1,) if self.existing else None

    def scalar_one(self) -> int:
        return 1

    def commit(self) -> None:
        self.committed = True


def test_the_local_worker_declares_itself_on_the_port_where_its_agent_answers(monkeypatch) -> None:
    import asyncio

    async def check(row):
        return {"status": "healthy" if row["port"] == 8443 else "down"}

    monkeypatch.setattr(infra, "check_agent", check)
    monkeypatch.setattr(infra, "record_worker_check", lambda *a, **k: None)
    db = _WorkerDb()

    assert asyncio.run(infra.register_local_worker(db))["port"] == 8443
    assert db.inserted[0]["use_tls"] is True and db.committed is True


def test_no_local_worker_when_one_is_declared_or_none_answers(monkeypatch) -> None:
    import asyncio

    async def down(row):
        return {"status": "down"}

    monkeypatch.setattr(infra, "check_agent", down)
    assert asyncio.run(infra.register_local_worker(_WorkerDb(existing=True))) is None
    db = _WorkerDb()
    assert asyncio.run(infra.register_local_worker(db)) is None
    assert db.inserted == []
