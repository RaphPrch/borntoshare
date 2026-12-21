"""Size of a folder as the lists show it: an empty folder that was measured shows 0, not « not measured yet »."""
from app.data.repositories.storage_roots_views_repo import StorageRootsViewsRepo


def metrics(payload: dict) -> dict:
    return StorageRootsViewsRepo.__new__(StorageRootsViewsRepo)._content_metrics_from_payload(payload)


def test_an_empty_measured_folder_keeps_its_zero_size() -> None:
    got = metrics({"content_size_bytes": 0, "content_updated_at": "2026-12-21T16:41:34+00:00"})
    assert got["content_size_bytes"] == 0
    assert got["content_size_label"] == "0 B"


def test_a_folder_never_measured_has_no_size() -> None:
    assert metrics({})["content_size_bytes"] is None


def test_the_first_size_given_is_kept() -> None:
    assert metrics({"estimated_size_bytes": "2048", "size_bytes": 5})["content_size_bytes"] == 2048
