"""An installation for the 5S only raises the probe alerts of a folder, never the ones of the access governance."""
from __future__ import annotations

from typing import Any

from app.data.repositories import governance_alerts_repo as repo_module
from app.services import features
from app.services import storage_root_permissions

ROOT = {
    "storage_root_id": 7, "storage_root_name": "Lyon", "root_path": r"\\dfs01\Lyon", "last_probe_status": "failed",
    "last_probe_at": None, "last_probe_message": "SMB storage root read failed", "discovered_permissions_json": None,
    "storage_endpoint_id": 3, "storage_endpoint_name": "DFS01", "endpoint_probe_status": "ok", "endpoint_probe_at": None,
    "endpoint_probe_message": None, "endpoint_account": "svc", "identity_source_id": 1, "zone_id": 1, "zone_name": "CORP",
}


class _NoPropagation:
    def __init__(self, db: Any) -> None:
        pass

    def _propagation(self, root_id: int) -> None:
        return None


def _reconcile(monkeypatch, governance: bool) -> list[str]:
    class Db:
        def flush(self) -> None:
            pass

    repo = repo_module.GovernanceAlertsRepo.__new__(repo_module.GovernanceAlertsRepo)
    repo.db = Db()
    stored: list[str] = []
    monkeypatch.setattr(storage_root_permissions, "StorageRootPermissions", _NoPropagation)
    monkeypatch.setattr(features, "enabled", lambda db, key: governance if key == "governance" else True)
    monkeypatch.setattr(repo, "_one", lambda sql, params=None: dict(ROOT) if "FROM storage_roots" in sql else {"count": 0}, raising=False)
    # No guardian, no access profile: what a new folder of a 5S installation has
    monkeypatch.setattr(repo, "_all", lambda sql, params=None: [], raising=False)
    monkeypatch.setattr(repo, "_membership_drift_alerts", lambda **kwargs: [], raising=False)

    def store(root_id: int, alerts: list[dict[str, Any]], *, commit: bool) -> list[dict[str, Any]]:
        stored.extend(alert["alert_type"] for alert in alerts)
        return alerts

    monkeypatch.setattr(repo, "_store_alerts", store, raising=False)
    repo.reconcile_storage_root(7)
    return stored


def test_without_the_governance_a_folder_keeps_its_probe_alerts_only(monkeypatch) -> None:
    raised = _reconcile(monkeypatch, governance=False)
    assert "root_probe_failed" in raised
    assert "missing_guardian" not in raised


def test_with_the_governance_a_folder_without_guardian_is_still_flagged(monkeypatch) -> None:
    raised = _reconcile(monkeypatch, governance=True)
    assert {"root_probe_failed", "missing_guardian"} <= set(raised)
