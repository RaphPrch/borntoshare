from __future__ import annotations

import asyncio

from app.api.governance import access_requests as api
from app.tests.governance.route_fakes import fake_routes


class _Req:
    def __init__(self, payload: dict) -> None:
        self._payload = payload
        self.headers = {"x-request-id": "req_decided", "x-identity-id": "7", "x-roles": "platform_admin"}

    async def json(self):
        return dict(self._payload)


def _unexpected(path, payload=None):
    raise AssertionError(f"nothing should run: {path}")


def test_approving_a_decided_request_runs_nothing(monkeypatch) -> None:
    for status in ("approved", "executed", "rejected", "revoked"):
        fake_routes(monkeypatch, api, get=_unexpected, post=_unexpected, statuses={5: status})
        out = asyncio.run(api.bulk_decision(_Req({"ids": [5], "decision": "approve"})))["data"]
        assert out["failed_ids"] == [5]
        assert out["failed_details"][5]["code"] == "REQUEST_ALREADY_DECIDED"
        assert int(out["executions_started"]) == 0


def test_rejecting_an_applied_request_does_not_hide_the_access(monkeypatch) -> None:
    fake_routes(monkeypatch, api, get=_unexpected, post=_unexpected, statuses={5: "approved"})
    out = asyncio.run(api.bulk_decision(_Req({"ids": [5], "decision": "reject"})))["data"]
    assert out["failed_ids"] == [5]
    assert out["updated_ids"] == []


def test_a_request_being_approved_is_not_approved_twice(monkeypatch) -> None:
    fake_routes(monkeypatch, api, get=_unexpected, post=_unexpected)
    monkeypatch.setattr(api, "_approvals_in_progress", {5})
    out = asyncio.run(api.bulk_decision(_Req({"ids": [5], "decision": "approve"})))["data"]
    assert out["failed_ids"] == [5]
    assert api._approvals_in_progress == {5}


def _reject_fakes(monkeypatch, *, attempted: bool) -> list[int]:
    async def get(path):
        assert path.endswith("/approval-attempted"), path
        return attempted

    async def post(path, payload):
        assert path == "/api/access-requests/bulk" and payload["decision"] == "reject"
        return {"ok": True, "updated_ids": list(payload["ids"]), "updated_count": len(payload["ids"])}

    fake_routes(monkeypatch, api, get=get, post=post)
    removed: list[int] = []

    async def revoke(*, req_id, request, correlation_id):
        assert correlation_id.startswith(f"rej_{req_id}_")
        removed.append(req_id)
        return None

    monkeypatch.setattr(api, "_revoke_request_memberships", revoke)
    return removed


def test_rejecting_after_a_failed_approval_takes_the_person_out_of_the_groups(monkeypatch) -> None:
    # The approval added the member, then the ACL was refused: the request stayed pending, the member in the group
    removed = _reject_fakes(monkeypatch, attempted=True)
    out = asyncio.run(api.bulk_decision(_Req({"ids": [5], "decision": "reject"})))["data"]
    assert out["updated_ids"] == [5]
    assert removed == [5]
    assert out["memberships_removed_ids"] == [5]


def test_rejecting_a_request_never_approved_touches_no_group(monkeypatch) -> None:
    removed = _reject_fakes(monkeypatch, attempted=False)
    out = asyncio.run(api.bulk_decision(_Req({"ids": [5], "decision": "reject"})))["data"]
    assert out["updated_ids"] == [5]
    assert removed == []
    assert "memberships_removed_ids" not in out
