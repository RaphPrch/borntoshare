"""The monitoring of a person reads the audit log through its indexes (one branch per condition), never with OR."""

from app.services import activity_store_db


class _FakeResult:
    def mappings(self):
        return self

    def all(self):
        return []


class _FakeSession:
    seen: list = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, statement, params):
        _FakeSession.seen.append((str(statement), params))
        return _FakeResult()


def test_list_for_person_is_a_union_of_indexed_branches(monkeypatch):
    _FakeSession.seen = []
    monkeypatch.setattr(activity_store_db, "LoggingSessionLocal", _FakeSession)

    activity_store_db.list_for_person(actor_id="3", request_ids=["7"], root_ids=["12"], limit=50)

    sql, params = _FakeSession.seen[-1]
    assert " OR " not in sql.upper()
    # The actor, the requests, the folder as target and the folder as scope: four branches
    assert sql.count("UNION") == 3
    assert "actor_type = 'user' AND actor_id = :aid" in sql
    assert params["limit"] == 50 and params["aid"] == "3"


def test_list_for_person_without_requests_nor_folders_reads_the_actor_only(monkeypatch):
    _FakeSession.seen = []
    monkeypatch.setattr(activity_store_db, "LoggingSessionLocal", _FakeSession)

    activity_store_db.list_for_person(actor_id="3", request_ids=[], root_ids=[], limit=500)

    sql, params = _FakeSession.seen[-1]
    assert "UNION" not in sql
    assert params["limit"] == 300
