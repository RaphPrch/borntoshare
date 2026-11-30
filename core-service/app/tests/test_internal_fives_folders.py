"""The module checks one folder at each call: the core reads only that folder, never the whole list (seconds)."""

from app.api import internal_fives
from app.services import policies


def test_one_folder_asked_reads_only_that_folder(monkeypatch):
    seen = {}

    def fake_rows(db, *, root_id=None, zone_id=None):
        seen.update(root_id=root_id, zone_id=zone_id)
        return [{"storage_root_id": 7, "zone_id": 2, "storage_root_name": "Finance"}]

    monkeypatch.setattr(policies, "folder_rows", fake_rows)
    monkeypatch.setattr(internal_fives, "actor_from_request", lambda request: object())
    monkeypatch.setattr(internal_fives, "require_storage_roots_index", lambda db, actor: None)
    monkeypatch.setattr(internal_fives, "filter_storage_root_rows", lambda db, actor, rows: rows)
    monkeypatch.setattr(internal_fives.lookups_repo, "sensitivity_scanned_at", lambda db, ids: {})

    result = internal_fives.folders(request=None, zone_id=None, root_id=7, db=None)

    assert seen == {"root_id": 7, "zone_id": None}
    rows = result["data"] if isinstance(result, dict) and "data" in result else result
    assert [row["storage_root_id"] for row in rows] == [7]
