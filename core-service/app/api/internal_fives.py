"""What the 5S module (fives-service) asks the core, with the shared internal token: is it licensed and on, and
which folders may this person see (with what the core knows of them). The module never reads this database."""
from __future__ import annotations

from fastapi import APIRouter, Depends, Request
from pydantic import BaseModel, Field
from fastapi.encoders import jsonable_encoder
from sqlalchemy.orm import Session

from app.data.repositories import lookups_repo
from app.api._helpers import ui_data
from app.core.db import get_db
from app.services import features
from app.services.authorization import actor_from_request, filter_storage_root_rows, require_storage_roots_index

router = APIRouter(prefix="/internal/modules/fives", tags=["internal-modules"])

# What the module needs of a folder (the rest stays in the core)
FIELDS = (
    "storage_root_id", "storage_root_name", "root_path", "dfs_path", "zone_id", "zone_name", "storage_endpoint_id", "storage_endpoint_name",
    "content_size_bytes", "content_updated_at", "content_files", "cold_1y_bytes", "cold_3y_bytes", "junk_files", "junk_bytes", "last_modified_at",
    "dup_wasted_bytes", "dup_groups", "guardians_count", "tags", "quota_status", "quota_limit_bytes", "quota_used_bytes", "quota_used_percent",
    "quota_warn_percent", "quota_pending_requests", "sensitive_files", "password_files", "key_files", "remediation_status",
    "inheritance_broken", "open_alerts_error_count", "last_probe_status", "pending_validation_count", "measure_status",
)


@router.get("/license")
def license_state(db: Session = Depends(get_db)):
    state = next((item for item in features.state(db)["features"] if item["key"] == "fives"), {})
    limits = {}
    for lic in features.state(db)["licenses"]:
        if "fives" in lic["features"] and not lic["expired"]:
            limits.update(lic.get("limits") or {})
    # The module asks while it runs: licensed and switched on is enough (« enabled » also needs it to answer)
    on = bool(state.get("licensed")) and bool(state.get("switched_on"))
    return ui_data({"licensed": bool(state.get("licensed")), "enabled": on, "expires_on": state.get("expires_on"), "limits": limits})


@router.get("/folders")
def folders(request: Request, zone_id: int | None = None, root_id: int | None = None, db: Session = Depends(get_db)):
    """The folders of the person forwarded by the module (x-identity-id, x-roles): administrators all, guardians theirs."""
    from app.services.policies import folder_rows

    actor = actor_from_request(request)
    require_storage_roots_index(db, actor)
    # Only the folder (or the zone) asked: the module checks one folder at each call
    rows = filter_storage_root_rows(db, actor, folder_rows(db, root_id=root_id or None, zone_id=zone_id or None))
    if zone_id:
        rows = [row for row in rows if int(row.get("zone_id") or 0) == int(zone_id)]
    if root_id:
        rows = [row for row in rows if int(row.get("storage_root_id") or 0) == int(root_id)]
    ids = [int(row.get("storage_root_id") or 0) for row in rows]
    scanned: dict[int, object] = {}
    if ids:
        scanned = lookups_repo.sensitivity_scanned_at(db, ids)
    out = []
    for row in rows:
        item = {key: row.get(key) for key in FIELDS}
        at = scanned.get(int(row.get("storage_root_id") or 0))
        item["sensitivity_scanned_at"] = at.isoformat() + "Z" if at else None
        out.append(item)
    return ui_data(jsonable_encoder(out))


@router.get("/scan-context/{root_id}")
async def scan_context(root_id: int):
    """Where the folder is and with which account the scanner of the module walks it (never the password: it asks
    the secret broker for it)."""
    from fastapi import HTTPException

    from app.api import provisioning_internal
    from app.core.direct_call import call_route
    from app.services.probe_service import _parse_unc_root_path, _probe_credentials

    ctx = await call_route(provisioning_internal.get_storage_root_provisioning_context, storage_root_id=int(root_id))
    if not isinstance(ctx, dict):
        raise HTTPException(status_code=404, detail="Storage root not found")
    host, share, path = _parse_unc_root_path(ctx.get("root_path"))
    username, secret_ref = _probe_credentials({}, ctx)
    windows = str(ctx.get("endpoint_type") or "smb").strip().lower() == "smb"
    return ui_data({"storage_root_id": int(root_id), "host": host, "share": share, "path": path or "", "username": username, "secret_ref": secret_ref,
                    "domain": str(ctx.get("domain_name") or ""), "server_name": (str(ctx.get("endpoint_name") or "").strip() or None) if windows else None,
                    "kdc_host": str(ctx.get("identity_source_host") or "").strip() or None, "endpoint_type": ctx.get("endpoint_type")})


class MeasureResult(BaseModel):
    storage_root_id: int = Field(gt=0)
    status: str = Field(pattern="^(running|done|failed)$")
    stats: dict | None = None
    method: str | None = None
    elapsed_ms: int | None = None
    files: int | None = None
    progress: dict | None = None
    error: str | None = None
    # running + stats: the figures of the walk, published before the fingerprints (the history of the measures is not touched)
    interim: bool = False


@router.post("/measure-result")
def measure_result(payload: MeasureResult, db: Session = Depends(get_db)):
    """The scanner of the module reports a measure: its progress, its content (the folder page, the policies), or why it failed."""
    from app.services import scans

    kept, problem = scans.record_module_state(db, payload.storage_root_id, status=payload.status, stats=payload.stats, method=payload.method,
                                              elapsed_ms=payload.elapsed_ms, files=payload.files, progress=payload.progress, error=payload.error,
                                              interim=payload.interim)
    if kept in ("done", "failed"):
        scans.unreadable_alert(db, int(payload.storage_root_id), problem)
        scans.tell_end(db, int(payload.storage_root_id), ok=kept == "done", stats=payload.stats, problem=problem or payload.error)
    if kept == "done":
        try:
            from app.services.policies import run_all

            run_all(db, only_root_ids={int(payload.storage_root_id)}, trigger="folder_scan", allow_jobs=False)
        except Exception:
            db.rollback()
    return ui_data({"stored": True})


class DelegatePayload(BaseModel):
    storage_root_id: int = Field(gt=0)
    reason: str | None = Field(default=None, max_length=300)


@router.post("/delegate-measure")
async def delegate_measure(payload: DelegatePayload, db: Session = Depends(get_db)):
    """The server cannot be walked on by the module (DFS, no WinRM): the worker of the core measures it through SMB;
    its result goes back to the module as any measure of the core."""
    from app.services import scans
    from app.services.probe_service import submit_probe_run

    job = await submit_probe_run({"kind": "folder", "protocol": "measure", "scope": "read", "target": {"storage_root_id": payload.storage_root_id},
                                  "context": {"storage_root_id": payload.storage_root_id, "ui_origin": "fives_delegate"}})
    scans.mark_requested(db, payload.storage_root_id, int(job.get("job_id") or 0) or None)
    return ui_data({"job_id": job.get("job_id"), "reason": payload.reason})


@router.get("/server-state")
def server_state(host: str, db: Session = Depends(get_db)):
    """Whether a server is left alone for now (server_breaker): the scanner does not walk on it before its retry time."""
    from datetime import datetime, timezone

    from app.services import server_breaker

    state = server_breaker.state(db, host)
    retry_at = state.get("retry_at")
    wait = int((retry_at - datetime.now(timezone.utc).replace(tzinfo=None)).total_seconds()) if state.get("waiting") and retry_at else 0
    return ui_data({"host": state.get("host"), "down": bool(state.get("down")), "waiting": bool(state.get("waiting")),
                    "failures": int(state.get("failures") or 0), "wait_seconds": max(0, wait)})


# What the 5S module does to the files (moves, archives, restores, purges) and its settings: written to the chained
# audit log of the core, never only to the module's own tables. The module sends the person (x-identity-id…) when a
# person acted, nothing when its scanner did.
FIVES_AUDIT_ACTIONS = (
    "storage_root.duplicate_decided",
    "storage_root.duplicate_decision_removed",
    "storage_root.duplicates_quarantine_requested",
    "storage_root.duplicates_quarantined",
    "storage_root.folder_archive_requested",
    "storage_root.folder_archived",
    "storage_root.quarantine_restore_requested",
    "storage_root.quarantine_restored",
    "storage_root.quarantine_purged",
    "infrastructure.fives_settings_updated",
)


class FivesAuditPayload(BaseModel):
    action: str = Field(min_length=3, max_length=80)
    outcome: str = Field(default="success", pattern="^(success|failure)$")
    storage_root_id: int | None = Field(default=None, gt=0)
    context: dict = Field(default_factory=dict)


@router.post("/audit")
def fives_audit(payload: FivesAuditPayload, request: Request, db: Session = Depends(get_db)):
    from fastapi import HTTPException

    from app.services.activity_log import log_activity

    if payload.action not in FIVES_AUDIT_ACTIONS:
        raise HTTPException(status_code=422, detail={"error_code": "FIVES_AUDIT_ACTION_UNKNOWN", "message": "Unknown 5S audit action"})
    actor = actor_from_request(request)
    target_type = target_id = target_display = None
    if payload.storage_root_id:
        root = lookups_repo.storage_root(db, int(payload.storage_root_id))
        if root is None:
            raise HTTPException(status_code=404, detail="Storage root not found")
        target_type, target_id, target_display = "storage_root", str(root.id), str(root.root_path or root.name or root.id)
    elif payload.action.startswith("infrastructure."):
        target_type, target_display = "infrastructure", "Module 5S"
    # Written before the module answers the person: the event is in the log even if the action then fails
    log_activity(
        db,
        actor_type="user" if actor.identity_id is not None else "system",
        actor_id=actor.identity_id,
        actor_display=actor.display_name or ("Module 5S" if actor.identity_id is None else None),
        action=payload.action,
        outcome=payload.outcome,
        target_type=target_type,
        target_id=target_id,
        target_display=target_display,
        context_json={**payload.context, "module": "fives"},
        correlation_id=(request.headers.get("x-request-id") or None),
        background=False,
    )
    return ui_data({"recorded": True})


class FolderAcesPayload(BaseModel):
    storage_root_id: int = Field(gt=0)
    # The entries the 5S scanner read on one sub-folder: {who, level R/W/F (« ! » for a deny), inherited}
    entries: list[dict] = Field(default_factory=list, max_length=500)


@router.post("/folder-access")
def folder_access(payload: FolderAcesPayload, db: Session = Depends(get_db)):
    """Who reaches a sub-folder and why (nested groups, direct accounts, system, the whole company, orphan SIDs),
    resolved with the directory of the core: the 5S module never rebuilds the identities."""
    from fastapi import HTTPException

    from app.services.storage_root_permissions import analyze_folder_aces

    result = analyze_folder_aces(db, payload.storage_root_id, payload.entries)
    if result is None:
        raise HTTPException(status_code=404, detail="Storage root not found")
    return ui_data(jsonable_encoder(result))
