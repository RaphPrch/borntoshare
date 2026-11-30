"""The whole list of folders is computed once for the requests of a few seconds; one folder or one zone is always read."""
from app.services import policies


def _counting(monkeypatch):
    calls = []

    def fake(db, *, root_id=None, zone_id=None):
        calls.append((root_id, zone_id))
        return [{"storage_root_id": 7, "tags": ["a"]}, {"storage_root_id": 8, "tags": []}]

    monkeypatch.setattr(policies, "_folder_rows", fake)
    policies.forget_folder_rows()
    return calls


def test_the_whole_list_is_read_once_and_each_caller_gets_its_own_rows(monkeypatch):
    calls = _counting(monkeypatch)
    first = policies.folder_rows(None)
    second = policies.folder_rows(None)
    assert calls == [(None, None)] and first == second
    first[0]["storage_root_id"] = 99
    assert second[0]["storage_root_id"] == 7


def test_one_folder_or_one_zone_is_always_read(monkeypatch):
    calls = _counting(monkeypatch)
    policies.folder_rows(None, root_id=7)
    policies.folder_rows(None, root_id=7)
    policies.folder_rows(None, zone_id=2)
    assert calls == [(7, None), (7, None), (None, 2)]


def test_an_old_list_or_a_forgotten_one_is_read_again(monkeypatch):
    calls = _counting(monkeypatch)
    policies.folder_rows(None)
    policies._rows_cache["at"] -= policies.FOLDER_ROWS_SECONDS + 1
    policies.folder_rows(None)
    policies.forget_folder_rows()
    policies.folder_rows(None)
    assert len(calls) == 3
