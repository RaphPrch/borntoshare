from __future__ import annotations

import json
import uuid
import hashlib
import time
from datetime import datetime, timezone
from typing import Any

from sqlalchemy import bindparam, text
from sqlalchemy.exc import OperationalError

from app.core.logging_db import LoggingSessionLocal


def _utc_now() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


def _sha256_hex(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def _canonical_json(obj: Any) -> bytes:
    return json.dumps(obj, separators=(",", ":"), sort_keys=True, ensure_ascii=False).encode("utf-8")


def _compute_hash(prev_hash: str | None, event_payload: dict[str, Any]) -> tuple[str | None, str]:
    prev = (prev_hash or "").strip() or None
    material = {
        "prev": prev,
        "event": event_payload,
    }
    cur = _sha256_hex(_canonical_json(material))
    return prev, cur


def _is_retryable_lock_error(exc: Exception) -> bool:
    """PostgreSQL deadlock (40P01), lock not available (55P03) or serialization failure (40001)."""
    if not isinstance(exc, OperationalError):
        return False
    return getattr(getattr(exc, "orig", None), "pgcode", None) in {"40P01", "55P03", "40001"}


def _row_to_activity(r: dict[str, Any]) -> dict[str, Any]:
    meta = r.get("metadata_json") or {}
    if isinstance(meta, str):
        try:
            meta = json.loads(meta)
        except Exception:
            meta = {}

    def _to_dict(value: Any) -> dict[str, Any]:
        return value if isinstance(value, dict) else {}

    def _normalize_value(value: Any) -> str:
        if value is None:
            return "∅"
        if isinstance(value, (str, int, float, bool)):
            text = str(value).strip()
            return text if text else "∅"
        try:
            return json.dumps(value, ensure_ascii=False, sort_keys=True)
        except Exception:
            return str(value)

    ctx = _to_dict(meta.get("context_json"))
    details_blob = _to_dict(meta.get("details"))
    before = _to_dict(meta.get("before") or ctx.get("before") or details_blob.get("before"))
    after = _to_dict(meta.get("after") or ctx.get("after") or details_blob.get("after"))

    details_changes: list[dict[str, str]] = []
    if before or after:
        keys = sorted(set(before.keys()) | set(after.keys()))
        for key in keys:
            prev = before.get(key)
            nxt = after.get(key)
            if prev == nxt:
                continue
            details_changes.append(
                {
                    "field": str(key),
                    "from": _normalize_value(prev),
                    "to": _normalize_value(nxt),
                }
            )

    action = str(r.get("action") or "").strip()
    entity_type = r.get("entity_type")

    target_display = (
        meta.get("target_display")
        or meta.get("zone_name")
        or meta.get("endpoint")
        or meta.get("root")
        or meta.get("request_code")
        or meta.get("job_id")
    )

    module = str(r.get("source_service") or "unknown").strip() or "unknown"
    category = str(action.split(".", 1)[0] if "." in action else "system").strip() or "system"

    activity: dict[str, Any] = {
        "id": r.get("id"),
        "actor_type": r.get("actor_type"),
        "actor_id": r.get("actor_id"),
        "actor_display": meta.get("actor_display"),
        "action": action,
        "outcome": r.get("result"),
        "target_type": entity_type,
        "target_id": r.get("entity_id"),
        "target_display": target_display,
        "context_json": meta.get("context_json") if meta.get("context_json") is not None else meta,
        "details_changes": details_changes,
        "correlation_id": r.get("correlation_id"),
        "created_at": r.get("event_time"),
        # Helpful extra fields for future UI
        "severity": r.get("severity"),
        "source_service": module,
        "module": module,
        "category": category,
        "zone_id": r.get("zone_id"),
        "root_id": r.get("root_id"),
        "endpoint_id": r.get("endpoint_id"),
    }

    activity["is_business"] = _is_business_activity(activity)
    return activity


def _is_business_activity(activity: dict[str, Any]) -> bool:
    action = str(activity.get("action") or "").strip().lower()
    actor_type = str(activity.get("actor_type") or "").strip().lower()
    target_type = str(activity.get("target_type") or "").strip().lower()

    noisy_exact = {
        "dashboard.refreshed",
        "activity_list_latest",
        "activity_list_by_target",
        "activity_list_by_actor",
        "activity_create",
        "seed.started",
    }
    if action in noisy_exact:
        return False

    noisy_prefixes = (
        "http.",
        "api.",
        "request.",
        "response.",
        "ui.",
        "frontend.",
        "frontend.http",
    )
    if any(action.startswith(p) for p in noisy_prefixes):
        return False

    business_target_types = {
        "zone",
        "storage_endpoint",
        "storage_root",
        "access_request",
        "access_request_item_execution",
        "storage_root_access_profile",
        "naming_policy_overrides",
        "capsule_execution",
        "group_membership_snapshot",
        "identity_group",
        "acl",
    }
    if target_type in business_target_types:
        return True

    business_action_prefixes = (
        "zone.",
        "storage_endpoint.",
        "storage_root.",
        "access_request.",
        "provisioning_job.",
        "acl.",
        "group.",
        "ad_group.",
        "naming_policy.",
        "policy.",
        "identity_orchestration.",
        "capsule_execution.",
    )
    if any(action.startswith(p) for p in business_action_prefixes):
        return True

    return actor_type in {"user", "system"}


def list_latest(*, limit: int = 100, business_only: bool = False) -> list[dict[str, Any]]:
    limit = max(1, min(int(limit or 100), 500))
    query_limit = min(500, max(limit * 5, limit)) if business_only else limit
    with LoggingSessionLocal() as db:
        rows = db.execute(
            text(
                """
                SELECT
                  encode(id, 'hex') AS id,
                  event_time,
                  actor_type,
                  actor_id,
                  action,
                  entity_type,
                  entity_id,
                  zone_id,
                  root_id,
                  endpoint_id,
                  result,
                  severity,
                  correlation_id,
                  source_service,
                  metadata_json
                FROM audit_event
                ORDER BY event_time DESC
                LIMIT :limit
                """
            ),
            {"limit": query_limit},
        ).mappings().all()
        activities = [_row_to_activity(dict(r)) for r in rows]
        if business_only:
            activities = [a for a in activities if bool(a.get("is_business"))]
        return activities[:limit]


def list_for_person(
    *, actor_id: str, request_ids: list[str], root_ids: list[str], limit: int = 100
) -> list[dict[str, Any]]:
    """What a person did, and what happened to their requests and to the folders they guard."""
    limit = max(1, min(int(limit or 100), 300))
    # One branch per condition, each read through its own index (actor, entity, root) and already cut to the
    # limit, then merged: a single WHERE … OR … scans the whole audit log (a minute on 300 000 events).
    # The actions of a person are always written with actor_type 'user'.
    clauses = ["actor_type = 'user' AND actor_id = :aid"]
    params: dict[str, Any] = {"aid": str(actor_id), "limit": limit}
    if request_ids:
        clauses.append("entity_type = 'access_request' AND entity_id IN :rids")
        params["rids"] = [str(v) for v in request_ids]
    if root_ids:
        clauses.append("entity_type = 'storage_root' AND entity_id IN :roots")
        clauses.append("root_id IN :root_nums")
        params["roots"] = [str(v) for v in root_ids]
        params["root_nums"] = [int(v) for v in root_ids]
    columns = """
          id, event_time, actor_type, actor_id, action,
          entity_type, entity_id,
          zone_id, root_id, endpoint_id,
          result, severity,
          correlation_id, source_service, metadata_json"""
    branches = " UNION ".join(
        f"(SELECT {columns} FROM audit_event WHERE {clause} ORDER BY event_time DESC LIMIT :limit)" for clause in clauses
    )
    statement = text(
        f"""
        SELECT
          encode(id, 'hex') AS id,
          event_time, actor_type, actor_id, action,
          entity_type, entity_id,
          zone_id, root_id, endpoint_id,
          result, severity,
          correlation_id, source_service, metadata_json
        FROM ({branches}) AS person_events
        ORDER BY event_time DESC
        LIMIT :limit
        """
    )
    for name in ("rids", "roots", "root_nums"):
        if name in params:
            statement = statement.bindparams(bindparam(name, expanding=True))
    with LoggingSessionLocal() as db:
        rows = db.execute(statement, params).mappings().all()
    return [_row_to_activity(dict(r)) for r in rows]


def list_by_target(*, target_type: str, target_id: str | None = None, limit: int = 200) -> list[dict[str, Any]]:
    limit = max(1, min(int(limit or 200), 500))
    target_type = str(target_type or "").strip()
    if not target_type:
        return []

    with LoggingSessionLocal() as db:
        if target_id is None:
            rows = db.execute(
                text(
                    """
                    SELECT
                      encode(id, 'hex') AS id,
                      event_time, actor_type, actor_id, action,
                      entity_type, entity_id,
                      zone_id, root_id, endpoint_id,
                      result, severity,
                      correlation_id, source_service, metadata_json
                    FROM audit_event
                    WHERE entity_type = :etype
                    ORDER BY event_time DESC
                    LIMIT :limit
                    """
                ),
                {"etype": target_type, "limit": limit},
            ).mappings().all()
        else:
            rows = db.execute(
                text(
                    """
                    SELECT
                      encode(id, 'hex') AS id,
                      event_time, actor_type, actor_id, action,
                      entity_type, entity_id,
                      zone_id, root_id, endpoint_id,
                      result, severity,
                      correlation_id, source_service, metadata_json
                    FROM audit_event
                    WHERE (entity_type = :etype AND entity_id = :eid)
                       OR (:etype = 'storage_root' AND root_id = :eid AND LEFT(action, 15) = 'access_request.')
                    ORDER BY event_time DESC
                    LIMIT :limit
                    """
                ),
                {"etype": target_type, "eid": str(target_id), "limit": limit},
            ).mappings().all()

        return [_row_to_activity(dict(r)) for r in rows]


def create_event(payload: dict[str, Any]) -> dict[str, Any]:
    """Append-only insert into audit_event.

    Expected payload keys (best-effort):
    - action, actor_type, actor_id, actor_display
    - target_type/entity_type, target_id/entity_id, target_display
    - zone_id, root_id, endpoint_id
    - outcome/result, severity
    - correlation_id, source_service
    - context_json / metadata_json
    """
    if not isinstance(payload, dict):
        payload = {}

    action = str(payload.get("action") or "").strip() or "unknown_action"
    actor_type = str(payload.get("actor_type") or "system").strip().lower() or "system"
    actor_id = payload.get("actor_id")
    actor_id = None if actor_id is None else str(actor_id)

    entity_type = str(payload.get("entity_type") or payload.get("target_type") or "").strip() or None
    entity_id = payload.get("entity_id") or payload.get("target_id")
    entity_id = None if entity_id is None else str(entity_id)

    zone_id = payload.get("zone_id")
    zone_id = None if zone_id is None else str(zone_id)
    root_id = payload.get("root_id") or payload.get("storage_root_id")
    root_id = None if root_id is None else str(root_id)
    endpoint_id = payload.get("endpoint_id")
    endpoint_id = None if endpoint_id is None else str(endpoint_id)

    result = str(payload.get("result") or payload.get("outcome") or "success").strip().lower()
    if result not in {"success", "failure", "denied"}:
        result = "success"

    severity = str(payload.get("severity") or "info").strip().lower()
    if severity not in {"info", "warning", "high", "critical"}:
        severity = "info"

    correlation_id = str(payload.get("correlation_id") or "").strip() or uuid.uuid4().hex[:16]
    source_service = str(payload.get("source_service") or payload.get("source") or "unknown").strip() or "unknown"

    # Merge metadata
    meta: dict[str, Any] = {}
    for k in ("metadata_json", "context_json"):
        v = payload.get(k)
        if isinstance(v, dict):
            meta.update(v)
    # enrich with display fields if present
    if payload.get("actor_display") is not None:
        meta["actor_display"] = payload.get("actor_display")
    if payload.get("target_display") is not None:
        meta["target_display"] = payload.get("target_display")
    if payload.get("context_json") is not None:
        meta["context_json"] = payload.get("context_json")

    event_time = _utc_now()

    # Prepare canonical event payload (for hash chain)
    canonical = {
        "event_time": event_time.isoformat(timespec="microseconds"),
        "actor_type": actor_type,
        "actor_id": actor_id,
        "action": action,
        "entity_type": entity_type,
        "entity_id": entity_id,
        "zone_id": zone_id,
        "root_id": root_id,
        "endpoint_id": endpoint_id,
        "result": result,
        "severity": severity,
        "correlation_id": correlation_id,
        "source_service": source_service,
        "metadata_json": meta,
    }

    new_id = uuid.uuid4()
    new_id_bytes = new_id.bytes

    # Retry short transactions on deadlock/lock-timeout to avoid noisy WARN logs
    # under concurrent writers while preserving hash-chain consistency.
    max_attempts = 5
    base_backoff_s = 0.05

    last_lock_exc: OperationalError | None = None
    hash_current: str | None = None

    for attempt in range(1, max_attempts + 1):
        try:
            with LoggingSessionLocal() as db:
                # Concurrency: one writer of the chain at a time (transaction lock). No FOR UPDATE on the last row:
                # PostgreSQL asks the UPDATE right for it, which the account of the core never has on the audit
                # (append only): every audit write was refused
                db.execute(text("SELECT pg_advisory_xact_lock(hashtext('b2s_audit_chain'))"))
                last = db.execute(
                    text("""SELECT hash_current FROM audit_event ORDER BY event_time DESC LIMIT 1""")
                ).mappings().first()
                prev_hash = None if not last else last.get("hash_current")

                hash_prev, hash_current = _compute_hash(prev_hash, canonical)

                db.execute(
                    text(
                        """
                        INSERT INTO audit_event (
                          id, event_time,
                          actor_type, actor_id,
                          action, entity_type, entity_id,
                          zone_id, root_id, endpoint_id,
                          result, severity,
                          correlation_id, source_service,
                          metadata_json,
                          hash_prev, hash_current
                        )
                        VALUES (
                          :id, :event_time,
                          :actor_type, :actor_id,
                          :action, :entity_type, :entity_id,
                          :zone_id, :root_id, :endpoint_id,
                          :result, :severity,
                          :correlation_id, :source_service,
                          :metadata_json,
                          :hash_prev, :hash_current
                        )
                        """
                    ),
                    {
                        "id": new_id_bytes,
                        "event_time": event_time,
                        "actor_type": actor_type,
                        "actor_id": actor_id,
                        "action": action,
                        "entity_type": entity_type,
                        "entity_id": entity_id,
                        "zone_id": zone_id,
                        "root_id": root_id,
                        "endpoint_id": endpoint_id,
                        "result": result,
                        "severity": severity,
                        "correlation_id": correlation_id,
                        "source_service": source_service,
                        "metadata_json": json.dumps(meta, ensure_ascii=False),
                        "hash_prev": hash_prev,
                        "hash_current": hash_current,
                    },
                )
                db.commit()
                break
        except OperationalError as exc:
            if not _is_retryable_lock_error(exc):
                raise

            last_lock_exc = exc
            if attempt >= max_attempts:
                raise

            time.sleep(base_backoff_s * attempt)

    if hash_current is None and last_lock_exc is not None:
        raise last_lock_exc

    return {
        "ok": True,
        "id": new_id.hex,
        "hash_current": hash_current,
    }


_SEARCH_COLUMNS = """
  encode(id, 'hex') AS id, event_time, actor_type, actor_id, action, entity_type, entity_id,
  zone_id, root_id, endpoint_id, result, severity, correlation_id, source_service, metadata_json
"""
# Technical traces never shown in Observability › Events (same rule as the business filter)
_NOISY_SQL = """
  action NOT LIKE 'http.%' AND action NOT LIKE 'api.%' AND action NOT LIKE 'request.%'
  AND action NOT LIKE 'response.%' AND action NOT LIKE 'ui.%' AND action NOT LIKE 'frontend.%'
  AND action NOT IN ('dashboard.refreshed', 'activity_list_latest', 'activity_list_by_target',
                     'activity_list_by_actor', 'activity_create', 'seed.started')
"""


def search_events(
    *,
    page: int = 1,
    page_size: int = 50,
    hours: int | None = None,
    module: str | None = None,
    severity: str | None = None,
    outcome: str | None = None,
    actor: str | None = None,
    q: str | None = None,
) -> dict[str, Any]:
    """Events of the audit log, filtered and paginated in SQL, with the modules for the filter list."""
    page = max(1, int(page or 1))
    page_size = max(10, min(int(page_size or 50), 200))
    where = [_NOISY_SQL]
    params: dict[str, Any] = {}
    if hours:
        where.append("event_time >= LOCALTIMESTAMP - (:hours * INTERVAL '1 hour')")
        params["hours"] = int(hours)
    if module:
        where.append("action LIKE :module")
        params["module"] = f"{module}.%"
    if severity:
        where.append("LOWER(severity) = :severity")
        params["severity"] = severity.lower()
    if outcome == "failure":
        where.append("LOWER(result) IN ('failure', 'failed', 'error')")
    elif outcome == "success":
        where.append("LOWER(result) = 'success'")
    if actor:
        where.append("LOWER((CAST(metadata_json AS JSONB) #>> '{actor_display}')) LIKE :actor")
        params["actor"] = f"%{actor.lower()}%"
    if q:
        where.append("(LOWER(action) LIKE :q OR LOWER(CAST(metadata_json AS TEXT)) LIKE :q)")
        params["q"] = f"%{q.lower()}%"
    clause = " AND ".join(where)
    with LoggingSessionLocal() as db:
        total = int(db.execute(text(f"SELECT COUNT(*) FROM audit_event WHERE {clause}"), params).scalar() or 0)
        rows = db.execute(
            text(f"SELECT {_SEARCH_COLUMNS} FROM audit_event WHERE {clause} ORDER BY event_time DESC LIMIT :limit OFFSET :offset"),
            {**params, "limit": page_size, "offset": (page - 1) * page_size},
        ).mappings().all()
        modules = [
            str(r[0])
            for r in db.execute(
                text(
                    f"""
                    SELECT split_part(action, '.', 1) AS m FROM audit_event
                    WHERE {_NOISY_SQL} AND action LIKE '%.%'
                    GROUP BY m ORDER BY m
                    """
                )
            )
        ]
    return {
        "items": [_row_to_activity(dict(r)) for r in rows],
        "total": total,
        "page": page,
        "page_size": page_size,
        "modules": modules,
    }


def root_names_of_requests(request_ids: list[int]) -> dict[int, str]:
    """Folder name of access requests whose folder is gone, as recorded when each request was created."""
    ids = sorted({int(v) for v in request_ids if int(v) > 0})
    if not ids:
        return {}
    try:
        with LoggingSessionLocal() as db:
            rows = db.execute(
                text(
                    "SELECT entity_id, metadata_json FROM audit_event "
                    "WHERE entity_type = 'access_request' AND entity_id IN :ids AND action = 'access_request.created'"
                ).bindparams(bindparam("ids", expanding=True)),
                {"ids": [str(v) for v in ids]},
            ).mappings().all()
    except Exception:  # a label only: the list stays usable without the activity log
        return {}
    names: dict[int, str] = {}
    for row in rows:
        meta = row.get("metadata_json")
        if isinstance(meta, str):
            try:
                meta = json.loads(meta)
            except ValueError:
                meta = None
        name = str((meta or {}).get("root") or "").strip() if isinstance(meta, dict) else ""
        if name:
            names[int(row["entity_id"])] = name
    return names

