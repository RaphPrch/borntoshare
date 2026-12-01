from __future__ import annotations

import datetime as dt
import json
from typing import Any

from sqlalchemy import bindparam, text
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.core.logging import get_logger


logger = get_logger(__name__)


def _iter_ou_ancestor_dns(dn: str | None) -> list[str]:
    raw = str(dn or "").strip()
    if not raw or "," not in raw:
        return []

    current = raw.split(",", 1)[1].strip()
    if not current or not current.lower().startswith("ou="):
        return []

    out: list[str] = []
    seen: set[str] = set()
    while current and current.lower().startswith("ou="):
        key = current.lower()
        if key not in seen:
            out.append(current)
            seen.add(key)
        if "," not in current:
            break
        current = current.split(",", 1)[1].strip()
    return out


def _extract_ou_name(ou_dn: str) -> str:
    head = str(ou_dn or "").split(",", 1)[0].strip()
    if not head:
        return "OU"
    if "=" not in head:
        return head
    return head.split("=", 1)[1].strip() or "OU"


def _normalize_dn_for_match(value: str | None) -> str:
    raw = str(value or "").strip()
    if not raw:
        return ""
    parts = [part.strip() for part in raw.split(",") if part is not None and str(part).strip()]
    return ",".join(parts)


def _coerce_mysql_datetime(value: Any) -> tuple[dt.datetime | None, bool]:
    """Return `(normalized_datetime, invalid)` for MySQL DATETIME columns.

    Accepted inputs:
    - Python `datetime`
    - ISO8601 (`...Z`, with/without microseconds, with timezone offsets)
    - LDAP generalized time (`YYYYmmddHHMMSS(.fff)Z`)

    Timezone-aware values are normalized to UTC and stored as naive datetimes
    because repository columns are `DATETIME` (timezone=False).
    """

    if value is None:
        return None, False

    if isinstance(value, dt.datetime):
        parsed = value
        if parsed.tzinfo is not None:
            parsed = parsed.astimezone(dt.timezone.utc).replace(tzinfo=None)
        return parsed, False

    raw = str(value).strip()
    if not raw:
        return None, False

    for fmt in (
        "%Y%m%d%H%M%S.%fZ",
        "%Y%m%d%H%M%S.0Z",
        "%Y%m%d%H%M%SZ",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%dT%H:%M:%S",
        "%Y-%m-%dT%H:%M:%S.%f",
    ):
        try:
            return dt.datetime.strptime(raw, fmt), False
        except ValueError:
            continue

    try:
        cleaned = f"{raw[:-1]}+00:00" if raw.endswith("Z") else raw
        parsed = dt.datetime.fromisoformat(cleaned)
        if parsed.tzinfo is not None:
            parsed = parsed.astimezone(dt.timezone.utc).replace(tzinfo=None)
        return parsed, False
    except Exception:
        return None, True


# Archived snapshots whose detail rows are kept (rollback / comparison); older ones are purged.
SNAPSHOT_DETAIL_KEEP_ARCHIVED = 1


# A queued or running snapshot not updated for this long is considered abandoned
SNAPSHOT_RUN_STALE_MINUTES = 30


class DirectorySnapshotsRepo:
    def __init__(self, db: Session):
        self.db = db

    def create_run(
        self,
        *,
        identity_source_id: int,
        initiated_by: str | None,
        snapshot_source: str | None,
        correlation_id: str | None,
        summary_json: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        source_id = int(identity_source_id)
        max_attempts = 5

        for _attempt in range(max_attempts):
            next_version_row = self.db.execute(
                text(
                    """
                    SELECT COALESCE(MAX(version), 0) + 1 AS next_version
                    FROM directory_snapshots
                    WHERE identity_source_id = :identity_source_id
                    """
                ),
                {"identity_source_id": source_id},
            ).mappings().first()
            next_version = int((next_version_row or {}).get("next_version") or 1)

            try:
                self.db.execute(
                    text(
                        """
                        INSERT INTO directory_snapshots (
                            identity_source_id,
                            version,
                            status,
                            snapshot_source,
                            initiated_by,
                            correlation_id,
                            summary_json,
                            started_at,
                            created_at,
                            updated_at
                        ) VALUES (
                            :identity_source_id,
                            :version,
                            'RUNNING',
                            :snapshot_source,
                            :initiated_by,
                            :correlation_id,
                            :summary_json,
                            LOCALTIMESTAMP,
                            LOCALTIMESTAMP,
                            LOCALTIMESTAMP
                        )
                        """
                    ),
                    {
                        "identity_source_id": source_id,
                        "version": next_version,
                        "snapshot_source": str(snapshot_source or "governance"),
                        "initiated_by": str(initiated_by or "").strip() or None,
                        "correlation_id": str(correlation_id or "").strip() or None,
                        "summary_json": json.dumps(summary_json or {}, ensure_ascii=False),
                    },
                )
                self.db.commit()
                return self.get_by_source_version(identity_source_id=source_id, version=next_version) or {}
            except IntegrityError:
                self.db.rollback()
                continue

        raise RuntimeError("Could not allocate unique snapshot version after retries")

    def running_runs(self, *, identity_source_id: int | None = None) -> dict[int, int]:
        """Snapshots still queued or running, by source: {identity_source_id: snapshot_id}.

        A run older than SNAPSHOT_RUN_STALE_MINUTES is considered abandoned (runner restarted)."""
        rows = self.db.execute(
            text(
                """
                SELECT identity_source_id, MAX(id) AS snapshot_id
                FROM directory_snapshots
                WHERE UPPER(status) IN ('QUEUED', 'RUNNING')
                  AND COALESCE(updated_at, created_at) >= NOW() - (:stale_minutes * INTERVAL '1 minute')
                  AND (:identity_source_id IS NULL OR identity_source_id = :identity_source_id)
                GROUP BY identity_source_id
                """
            ),
            {
                "identity_source_id": int(identity_source_id) if identity_source_id is not None else None,
                "stale_minutes": SNAPSHOT_RUN_STALE_MINUTES,
            },
        ).mappings().all()
        return {int(r["identity_source_id"]): int(r["snapshot_id"]) for r in rows}

    def list_runs(
        self,
        *,
        identity_source_id: int | None = None,
        status: str | None = None,
        limit: int = 50,
    ) -> list[dict[str, Any]]:
        rows = self.db.execute(
            text(
                """
                SELECT
                    id,
                    identity_source_id,
                    version,
                    status,
                    snapshot_source,
                    initiated_by,
                    correlation_id,
                    started_at,
                    finished_at,
                    activated_at,
                    archived_at,
                    summary_json,
                    error_message,
                    created_at,
                    updated_at
                FROM directory_snapshots
                WHERE (:identity_source_id IS NULL OR identity_source_id = :identity_source_id)
                  AND (:status IS NULL OR status = :status)
                ORDER BY id DESC
                LIMIT :limit
                """
            ),
            {
                "identity_source_id": int(identity_source_id) if identity_source_id is not None else None,
                "status": str(status or "").strip().upper() or None,
                "limit": max(1, min(int(limit or 50), 500)),
            },
        ).mappings().all()
        return [dict(r) for r in rows]

    def get(self, snapshot_id: int) -> dict[str, Any] | None:
        row = self.db.execute(
            text(
                """
                SELECT
                    id,
                    identity_source_id,
                    version,
                    status,
                    snapshot_source,
                    initiated_by,
                    correlation_id,
                    started_at,
                    finished_at,
                    activated_at,
                    archived_at,
                    summary_json,
                    error_message,
                    created_at,
                    updated_at
                FROM directory_snapshots
                WHERE id = :id
                LIMIT 1
                """
            ),
            {"id": int(snapshot_id)},
        ).mappings().first()
        return dict(row) if row else None

    def get_by_source_version(self, *, identity_source_id: int, version: int) -> dict[str, Any] | None:
        row = self.db.execute(
            text(
                """
                SELECT
                    id,
                    identity_source_id,
                    version,
                    status,
                    snapshot_source,
                    initiated_by,
                    correlation_id,
                    started_at,
                    finished_at,
                    activated_at,
                    archived_at,
                    summary_json,
                    error_message,
                    created_at,
                    updated_at
                FROM directory_snapshots
                WHERE identity_source_id = :identity_source_id
                  AND version = :version
                LIMIT 1
                """
            ),
            {
                "identity_source_id": int(identity_source_id),
                "version": int(version),
            },
        ).mappings().first()
        return dict(row) if row else None

    def patch_status(
        self,
        *,
        snapshot_id: int,
        status: str,
        summary_json: dict | None,
        error_message: str | None,
    ) -> dict[str, Any] | None:
        next_status = str(status or "").strip().upper()
        if not next_status:
            return self.get(snapshot_id)

        finish_states = {"SUCCEEDED", "FAILED", "ACTIVE", "ARCHIVED"}
        self.db.execute(
            text(
                """
                UPDATE directory_snapshots
                SET status = :status,
                    summary_json = :summary_json,
                    error_message = :error_message,
                    started_at = CASE
                        WHEN started_at IS NULL AND :status = 'RUNNING' THEN LOCALTIMESTAMP
                        ELSE started_at
                    END,
                    finished_at = CASE
                        WHEN :status IN ('SUCCEEDED','FAILED','ACTIVE','ARCHIVED') THEN COALESCE(finished_at, LOCALTIMESTAMP)
                        ELSE finished_at
                    END,
                    updated_at = LOCALTIMESTAMP
                WHERE id = :id
                """
            ),
            {
                "id": int(snapshot_id),
                "status": next_status,
                "summary_json": json.dumps(summary_json or {}, ensure_ascii=False),
                "error_message": str(error_message or "").strip() or None,
            },
        )
        if next_status in finish_states and next_status != "ACTIVE":
            self.db.execute(
                text(
                    """
                    UPDATE directory_snapshots
                    SET finished_at = COALESCE(finished_at, LOCALTIMESTAMP)
                    WHERE id = :id
                    """
                ),
                {"id": int(snapshot_id)},
            )
        self.db.commit()
        return self.get(snapshot_id)

    def bulk_upsert(
        self,
        *,
        snapshot_id: int,
        users: list[dict[str, Any]],
        groups: list[dict[str, Any]],
        memberships: list[dict[str, Any]],
    ) -> dict[str, Any]:
        snapshot = self.get(snapshot_id)
        if not snapshot:
            return {"snapshot_id": int(snapshot_id), "users": 0, "groups": 0, "memberships": 0}

        source_id = int(snapshot["identity_source_id"])
        version = int(snapshot["version"])

        if users:
            user_rows: list[dict[str, Any]] = []
            invalid_users_when_changed = 0
            for item in users:
                external_id = str(item.get("external_id") or "").strip()
                if not external_id:
                    continue

                when_changed, invalid_when_changed = _coerce_mysql_datetime(item.get("when_changed"))
                if invalid_when_changed:
                    invalid_users_when_changed += 1

                user_rows.append(
                    {
                        "snapshot_id": int(snapshot_id),
                        "identity_source_id": source_id,
                        "external_id": external_id,
                        "object_guid": str(item.get("object_guid") or "").strip() or None,
                        "object_sid": str(item.get("object_sid") or "").strip() or None,
                        "upn": str(item.get("upn") or "").strip() or None,
                        "dn": str(item.get("dn") or "").strip() or None,
                        "when_changed": when_changed,
                        "usn_changed": int(item.get("usn_changed")) if item.get("usn_changed") is not None else None,
                        "username": str(item.get("username") or "").strip() or None,
                        "display_name": str(item.get("display_name") or "").strip() or None,
                        "email": str(item.get("email") or "").strip() or None,
                        "source": str(item.get("source") or "snapshot").strip() or "snapshot",
                        "snapshot_version": version,
                        "is_active": 1 if bool(item.get("is_active", True)) else 0,
                    }
                )

            if invalid_users_when_changed:
                logger.warning(
                    "directory_snapshot.bulk_upsert normalized invalid users.when_changed to NULL",
                    extra={
                        "snapshot_id": int(snapshot_id),
                        "invalid_when_changed_count": int(invalid_users_when_changed),
                    },
                )

            if user_rows:
                self.db.execute(
                    text(
                        """
                        INSERT INTO directory_snapshot_users (
                            snapshot_id,
                            identity_source_id,
                            external_id,
                            object_guid,
                            object_sid,
                            upn,
                            dn,
                            when_changed,
                            usn_changed,
                            username,
                            display_name,
                            email,
                            source,
                            snapshot_version,
                            is_active,
                            created_at,
                            updated_at
                        ) VALUES (
                            :snapshot_id,
                            :identity_source_id,
                            :external_id,
                            :object_guid,
                            :object_sid,
                            :upn,
                            :dn,
                            :when_changed,
                            :usn_changed,
                            :username,
                            :display_name,
                            :email,
                            :source,
                            :snapshot_version,
                            :is_active,
                            LOCALTIMESTAMP,
                            LOCALTIMESTAMP
                        )
                        ON CONFLICT (snapshot_id, external_id) DO UPDATE SET
                            object_guid = EXCLUDED.object_guid,
                            object_sid = EXCLUDED.object_sid,
                            upn = EXCLUDED.upn,
                            dn = EXCLUDED.dn,
                            when_changed = EXCLUDED.when_changed,
                            usn_changed = EXCLUDED.usn_changed,
                            username = EXCLUDED.username,
                            display_name = EXCLUDED.display_name,
                            email = EXCLUDED.email,
                            source = EXCLUDED.source,
                            snapshot_version = EXCLUDED.snapshot_version,
                            is_active = EXCLUDED.is_active,
                            updated_at = LOCALTIMESTAMP
                        """
                    ),
                    user_rows,
                )

        if groups:
            group_rows: list[dict[str, Any]] = []
            invalid_groups_when_changed = 0
            for item in groups:
                external_id = str(item.get("external_id") or "").strip()
                if not external_id:
                    continue

                when_changed, invalid_when_changed = _coerce_mysql_datetime(item.get("when_changed"))
                if invalid_when_changed:
                    invalid_groups_when_changed += 1

                group_rows.append(
                    {
                        "snapshot_id": int(snapshot_id),
                        "identity_source_id": source_id,
                        "external_id": external_id,
                        "dn": str(item.get("dn") or "").strip() or None,
                        "when_changed": when_changed,
                        "usn_changed": int(item.get("usn_changed")) if item.get("usn_changed") is not None else None,
                        "name": str(item.get("name") or "").strip() or None,
                        "code": str(item.get("code") or "").strip() or None,
                        "description": str(item.get("description") or "").strip() or None,
                        "snapshot_version": version,
                        "is_active": 1 if bool(item.get("is_active", True)) else 0,
                    }
                )

            if invalid_groups_when_changed:
                logger.warning(
                    "directory_snapshot.bulk_upsert normalized invalid groups.when_changed to NULL",
                    extra={
                        "snapshot_id": int(snapshot_id),
                        "invalid_when_changed_count": int(invalid_groups_when_changed),
                    },
                )

            if group_rows:
                self.db.execute(
                    text(
                        """
                        INSERT INTO directory_snapshot_groups (
                            snapshot_id,
                            identity_source_id,
                            external_id,
                            dn,
                            when_changed,
                            usn_changed,
                            name,
                            code,
                            description,
                            snapshot_version,
                            is_active,
                            created_at,
                            updated_at
                        ) VALUES (
                            :snapshot_id,
                            :identity_source_id,
                            :external_id,
                            :dn,
                            :when_changed,
                            :usn_changed,
                            :name,
                            :code,
                            :description,
                            :snapshot_version,
                            :is_active,
                            LOCALTIMESTAMP,
                            LOCALTIMESTAMP
                        )
                        ON CONFLICT (snapshot_id, external_id) DO UPDATE SET
                            dn = EXCLUDED.dn,
                            when_changed = EXCLUDED.when_changed,
                            usn_changed = EXCLUDED.usn_changed,
                            name = EXCLUDED.name,
                            code = EXCLUDED.code,
                            description = EXCLUDED.description,
                            snapshot_version = EXCLUDED.snapshot_version,
                            is_active = EXCLUDED.is_active,
                            updated_at = LOCALTIMESTAMP
                        """
                    ),
                    group_rows,
                )

        if memberships:
            touched_groups = {
                str(item.get("group_external_id") or "").strip()
                for item in memberships
                if str(item.get("group_external_id") or "").strip()
            }
            if touched_groups:
                self.db.execute(
                    text(
                        """
                        DELETE FROM directory_snapshot_memberships
                        WHERE snapshot_id = :snapshot_id
                          AND group_external_id = :group_external_id
                        """
                    ),
                    [
                        {
                            "snapshot_id": int(snapshot_id),
                            "group_external_id": gid,
                        }
                        for gid in sorted(touched_groups)
                    ],
                )

            self.db.execute(
                text(
                    """
                    INSERT INTO directory_snapshot_memberships (
                        snapshot_id,
                        identity_source_id,
                        group_external_id,
                        member_external_id,
                        member_type,
                        created_at,
                        updated_at
                    ) VALUES (
                        :snapshot_id,
                        :identity_source_id,
                        :group_external_id,
                        :member_external_id,
                        :member_type,
                        LOCALTIMESTAMP,
                        LOCALTIMESTAMP
                    )
                    ON CONFLICT (snapshot_id, group_external_id, member_external_id, member_type) DO UPDATE SET
                        member_type = EXCLUDED.member_type,
                        updated_at = LOCALTIMESTAMP
                    """
                ),
                [
                    {
                        "snapshot_id": int(snapshot_id),
                        "identity_source_id": source_id,
                        "group_external_id": str(item.get("group_external_id") or "").strip(),
                        "member_external_id": str(item.get("member_external_id") or "").strip(),
                        "member_type": str(item.get("member_type") or "user").strip().lower() or "user",
                    }
                    for item in memberships
                    if str(item.get("group_external_id") or "").strip() and str(item.get("member_external_id") or "").strip()
                ],
            )

        self.db.commit()

        count_row = self.db.execute(
            text(
                """
                SELECT
                    (SELECT COUNT(*) FROM directory_snapshot_users WHERE snapshot_id = :snapshot_id) AS users,
                    (SELECT COUNT(*) FROM directory_snapshot_groups WHERE snapshot_id = :snapshot_id) AS groups,
                    (SELECT COUNT(*) FROM directory_snapshot_memberships WHERE snapshot_id = :snapshot_id) AS memberships
                """
            ),
            {"snapshot_id": int(snapshot_id)},
        ).mappings().first() or {}

        return {
            "snapshot_id": int(snapshot_id),
            "users": int(count_row.get("users") or 0),
            "groups": int(count_row.get("groups") or 0),
            "memberships": int(count_row.get("memberships") or 0),
        }

    def activate(self, *, snapshot_id: int, activated_by: str | None = None) -> dict[str, Any] | None:
        snapshot = self.get(snapshot_id)
        if not snapshot:
            return None

        sid = int(snapshot_id)
        source_id = int(snapshot["identity_source_id"])
        version = int(snapshot["version"])
        source_label = str(snapshot.get("snapshot_source") or "snapshot")

        self.db.execute(
            text(
                """
                UPDATE directory_snapshots
                SET status = 'ARCHIVED',
                    archived_at = COALESCE(archived_at, LOCALTIMESTAMP),
                    updated_at = LOCALTIMESTAMP
                WHERE identity_source_id = :identity_source_id
                  AND id <> :snapshot_id
                  AND status = 'ACTIVE'
                """
            ),
            {
                "identity_source_id": source_id,
                "snapshot_id": sid,
            },
        )

        self.db.execute(
            text(
                """
                UPDATE directory_snapshots
                SET status = 'ACTIVE',
                    initiated_by = COALESCE(:activated_by, initiated_by),
                    activated_at = COALESCE(activated_at, LOCALTIMESTAMP),
                    finished_at = COALESCE(finished_at, LOCALTIMESTAMP),
                    updated_at = LOCALTIMESTAMP
                WHERE id = :snapshot_id
                """
            ),
            {
                "snapshot_id": sid,
                "activated_by": str(activated_by or "").strip() or None,
            },
        )

        self.db.execute(
            text(
                """
                INSERT INTO directory_groups (
                    identity_source_id,
                    external_id,
                    dn,
                    when_changed,
                    usn_changed,
                    name,
                    code,
                    description,
                    snapshot_version,
                    snapshot_source,
                    snapshot_hash,
                    last_snapshot_at,
                    captured_at,
                    created_at,
                    updated_at,
                    deleted_at
                )
                SELECT
                    sg.identity_source_id,
                    sg.external_id,
                    sg.dn,
                    sg.when_changed,
                    sg.usn_changed,
                    COALESCE(NULLIF(TRIM(sg.name), ''), NULLIF(TRIM(sg.code), ''), sg.external_id) AS name,
                    sg.code,
                    sg.description,
                    :version AS snapshot_version,
                    :snapshot_source AS snapshot_source,
                    NULL AS snapshot_hash,
                    LOCALTIMESTAMP AS last_snapshot_at,
                    LOCALTIMESTAMP AS captured_at,
                    LOCALTIMESTAMP AS created_at,
                    LOCALTIMESTAMP AS updated_at,
                    NULL AS deleted_at
                FROM directory_snapshot_groups sg
                WHERE sg.snapshot_id = :snapshot_id
                ON CONFLICT (identity_source_id, external_id) DO UPDATE SET
                    dn = EXCLUDED.dn,
                    when_changed = EXCLUDED.when_changed,
                    usn_changed = EXCLUDED.usn_changed,
                    name = EXCLUDED.name,
                    code = EXCLUDED.code,
                    description = EXCLUDED.description,
                    snapshot_version = EXCLUDED.snapshot_version,
                    snapshot_source = EXCLUDED.snapshot_source,
                    last_snapshot_at = EXCLUDED.last_snapshot_at,
                    updated_at = LOCALTIMESTAMP,
                    deleted_at = NULL
                """
            ),
            {
                "snapshot_id": sid,
                "version": version,
                "snapshot_source": source_label,
            },
        )
        # Every reading is complete: a group it no longer holds was removed from the directory. Never on a reading
        # without any group (an empty or broken reading must not wipe the directory).
        self.db.execute(
            text(
                """
                UPDATE directory_groups
                SET deleted_at = LOCALTIMESTAMP, updated_at = LOCALTIMESTAMP
                WHERE identity_source_id = :identity_source_id
                  AND deleted_at IS NULL
                  AND (snapshot_version IS NULL OR snapshot_version <> :version)
                  AND EXISTS (SELECT 1 FROM directory_snapshot_groups sg WHERE sg.snapshot_id = :snapshot_id)
                """
            ),
            {"identity_source_id": source_id, "version": version, "snapshot_id": sid},
        )

        self.db.execute(
            text(
                """
                INSERT INTO directory_users (
                    identity_source_id,
                    external_id,
                    object_guid,
                    object_sid,
                    upn,
                    dn,
                    when_changed,
                    usn_changed,
                    username,
                    display_name,
                    email,
                    snapshot_version,
                    snapshot_source,
                    snapshot_hash,
                    last_snapshot_at,
                    captured_at,
                    created_at,
                    updated_at,
                    ou_id
                )
                SELECT
                    su.identity_source_id,
                    su.external_id,
                    su.object_guid,
                    su.object_sid,
                    su.upn,
                    su.dn,
                    su.when_changed,
                    su.usn_changed,
                    su.username,
                    COALESCE(NULLIF(TRIM(su.display_name), ''), NULLIF(TRIM(su.username), ''), su.external_id) AS display_name,
                    su.email,
                    :version AS snapshot_version,
                    :snapshot_source AS snapshot_source,
                    NULL AS snapshot_hash,
                    LOCALTIMESTAMP AS last_snapshot_at,
                    LOCALTIMESTAMP AS captured_at,
                    LOCALTIMESTAMP AS created_at,
                    LOCALTIMESTAMP AS updated_at,
                    NULL AS ou_id
                FROM directory_snapshot_users su
                WHERE su.snapshot_id = :snapshot_id
                    ON CONFLICT (identity_source_id, external_id) DO UPDATE SET
                        object_guid = EXCLUDED.object_guid,
                        object_sid = EXCLUDED.object_sid,
                        upn = EXCLUDED.upn,
                        dn = EXCLUDED.dn,
                        when_changed = EXCLUDED.when_changed,
                        usn_changed = EXCLUDED.usn_changed,
                        username = EXCLUDED.username,
                        display_name = EXCLUDED.display_name,
                        email = EXCLUDED.email,
                    snapshot_version = EXCLUDED.snapshot_version,
                    snapshot_source = EXCLUDED.snapshot_source,
                    last_snapshot_at = EXCLUDED.last_snapshot_at,
                    updated_at = LOCALTIMESTAMP
                """
            ),
            {
                "snapshot_id": sid,
                "version": version,
                "snapshot_source": source_label,
            },
        )

        # Project discovered OUs (best effort) from users/groups DNs.
        snapshot_dns_rows = self.db.execute(
            text(
                """
                SELECT dn
                FROM directory_snapshot_users
                WHERE snapshot_id = :snapshot_id
                  AND dn IS NOT NULL
                UNION
                SELECT dn
                FROM directory_snapshot_groups
                WHERE snapshot_id = :snapshot_id
                  AND dn IS NOT NULL
                """
            ),
            {"snapshot_id": sid},
        ).mappings().all()

        ou_rows_by_key: dict[str, dict[str, Any]] = {}
        for row in snapshot_dns_rows:
            for ou_dn in _iter_ou_ancestor_dns(row.get("dn")):
                key = ou_dn.lower()
                if key in ou_rows_by_key:
                    continue
                ou_rows_by_key[key] = {
                    "identity_source_id": source_id,
                    "external_id": ou_dn,
                    "dn": ou_dn,
                    "name": _extract_ou_name(ou_dn),
                }

        if ou_rows_by_key:
            self.db.execute(
                text(
                    """
                    INSERT INTO directory_ous (
                        identity_source_id,
                        external_id,
                        dn,
                        name,
                        captured_at,
                        created_at,
                        updated_at
                    ) VALUES (
                        :identity_source_id,
                        :external_id,
                        :dn,
                        :name,
                        LOCALTIMESTAMP,
                        LOCALTIMESTAMP,
                        LOCALTIMESTAMP
                    )
                    ON CONFLICT (identity_source_id, external_id) DO UPDATE SET
                        dn = EXCLUDED.dn,
                        name = EXCLUDED.name,
                        captured_at = LOCALTIMESTAMP,
                        updated_at = LOCALTIMESTAMP
                    """
                ),
                list(ou_rows_by_key.values()),
            )

        # Attach projected users to their parent OU when resolvable.
        self.db.execute(
            text(
                """
                UPDATE directory_users du
                SET ou_id = CASE
                    WHEN du.dn IS NULL
                      OR strpos(du.dn, ',') = 0
                      OR LOWER(TRIM(SUBSTRING(du.dn, strpos(du.dn, ',') + 1))) NOT LIKE 'ou=%'
                        THEN NULL
                    ELSE (
                        SELECT dou.id
                        FROM directory_ous dou
                        WHERE dou.identity_source_id = du.identity_source_id
                          AND LOWER(dou.external_id) = LOWER(TRIM(SUBSTRING(du.dn, strpos(du.dn, ',') + 1)))
                        LIMIT 1
                    )
                END,
                    updated_at = LOCALTIMESTAMP
                WHERE du.identity_source_id = :identity_source_id
                """
            ),
            {"identity_source_id": source_id},
        )

        self.db.execute(
            text(
                """
                UPDATE identity_sources
                SET
                    last_snapshot_at = LOCALTIMESTAMP,
                    last_snapshot_version = :snapshot_version,
                    snapshot_mode = COALESCE(
                        NULLIF((
                            SELECT (CAST(ds.summary_json AS JSONB) #>> '{mode}')
                            FROM directory_snapshots ds
                            WHERE ds.id = :snapshot_id
                            LIMIT 1
                        ), ''),
                        snapshot_mode,
                        'full'
                    ),
                    updated_at = LOCALTIMESTAMP
                WHERE id = :identity_source_id
                """
            ),
            {
                "identity_source_id": source_id,
                "snapshot_version": version,
                "snapshot_id": sid,
            },
        )

        self.db.execute(
            text(
                """
                UPDATE identity_sources i
                SET last_usn_changed = COALESCE((
                    SELECT MAX(usn_changed)
                    FROM (
                        SELECT su.usn_changed
                        FROM directory_snapshot_users su
                        WHERE su.snapshot_id = :snapshot_id
                          AND su.usn_changed IS NOT NULL
                        UNION ALL
                        SELECT sg.usn_changed
                        FROM directory_snapshot_groups sg
                        WHERE sg.snapshot_id = :snapshot_id
                          AND sg.usn_changed IS NOT NULL
                    ) x
                ), i.last_usn_changed),
                    updated_at = LOCALTIMESTAMP
                WHERE i.id = :identity_source_id
                """
            ),
            {
                "snapshot_id": sid,
                "identity_source_id": source_id,
            },
        )

        self.db.execute(
            text(
                """
                DELETE FROM directory_group_members
                WHERE id IN (
                  SELECT dgm.id
                  FROM directory_group_members dgm
                JOIN directory_groups dg ON dg.id = dgm.group_id
                WHERE dg.identity_source_id = :identity_source_id
                )
                """
            ),
            {"identity_source_id": source_id},
        )

        self.db.execute(
            text(
                """
                INSERT INTO directory_group_members (group_id, directory_user_id, created_at, updated_at, deleted_at)
                SELECT
                    dg.id,
                    du.id,
                    LOCALTIMESTAMP,
                    LOCALTIMESTAMP,
                    NULL
                FROM directory_snapshot_memberships sm
                JOIN directory_groups dg
                  ON dg.identity_source_id = sm.identity_source_id
                 AND dg.external_id = sm.group_external_id
                JOIN directory_users du
                  ON du.identity_source_id = sm.identity_source_id
                 AND du.external_id = sm.member_external_id
                WHERE sm.snapshot_id = :snapshot_id ON CONFLICT DO NOTHING
"""
            ),
            {"snapshot_id": sid},
        )

        self._sync_identities_with_directory(source_id=source_id, snapshot_id=sid)
        self.purge_archived_details(identity_source_id=source_id)
        self.db.commit()
        return self.get(sid)

    def _sync_identities_with_directory(self, *, source_id: int, snapshot_id: int) -> None:
        """Every reading is complete (as for the groups): a user it no longer holds left the directory. Its identity is
        disabled (status « left_directory »: it can no longer be chosen nor sign in), and enabled again if the user
        comes back. Never on a reading without any user (an empty or broken reading must not disable everyone); an
        identity disabled by an administrator stays so."""
        params = {"identity_source_id": source_id, "snapshot_id": snapshot_id}
        present = (
            "SELECT 1 FROM directory_snapshot_users su WHERE su.snapshot_id = :snapshot_id AND su.external_id = i.external_id"
        )
        self.db.execute(
            text(
                f"""
                UPDATE identities i
                SET is_active = 0, status = 'left_directory', updated_at = LOCALTIMESTAMP
                WHERE i.source_id = :identity_source_id
                  AND i.type = 'user'
                  AND i.is_active = 1
                  AND i.external_id IS NOT NULL
                  AND NOT EXISTS ({present})
                  AND EXISTS (SELECT 1 FROM directory_snapshot_users su WHERE su.snapshot_id = :snapshot_id)
                """
            ),
            params,
        )
        self.db.execute(
            text(
                f"""
                UPDATE identities i
                SET is_active = 1, status = 'active', updated_at = LOCALTIMESTAMP
                WHERE i.source_id = :identity_source_id
                  AND i.status = 'left_directory'
                  AND EXISTS ({present})
                """
            ),
            params,
        )

    def purge_archived_details(self, *, identity_source_id: int, keep_archived: int = SNAPSHOT_DETAIL_KEEP_ARCHIVED) -> int:
        """Delete users/groups/memberships of old ARCHIVED snapshots (retention).

        Keeps the snapshot header rows (access requests reference them) and the detail of the
        ACTIVE snapshot plus the `keep_archived` most recent archived ones. Returns the number
        of snapshots purged. The caller commits.
        """
        rows = self.db.execute(
            text(
                """
                SELECT id
                FROM directory_snapshots
                WHERE identity_source_id = :identity_source_id
                  AND status = 'ARCHIVED'
                ORDER BY COALESCE(archived_at, updated_at) DESC, id DESC
                """
            ),
            {"identity_source_id": int(identity_source_id)},
        ).scalars().all()
        purge_ids = [int(x) for x in rows[max(0, int(keep_archived)):]]
        if not purge_ids:
            return 0
        for table in ("directory_snapshot_memberships", "directory_snapshot_users", "directory_snapshot_groups"):
            self.db.execute(
                text(f"DELETE FROM {table} WHERE snapshot_id IN :ids").bindparams(bindparam("ids", expanding=True)),
                {"ids": purge_ids},
            )
        return len(purge_ids)

    def search(
        self,
        *,
        snapshot_id: int,
        query: str | None,
        principal_type: str,
        base_dn: str | None,
        search_scope: str,
        limit: int,
        enabled_only: bool = False,
    ) -> list[dict[str, Any]]:
        q = str(query or "").strip()
        like = f"%{q}%" if q else "%"
        ptype = str(principal_type or "all").strip().lower()
        scope = str(search_scope or "subtree").strip().lower()
        if scope not in {"subtree", "onelevel", "base"}:
            scope = "subtree"
        base = _normalize_dn_for_match(base_dn)
        base_like = f"%,{base}" if base else ""

        def _dn_norm_expr(column_expr: str) -> str:
            return (
                f"LOWER(REPLACE(REPLACE(TRIM(COALESCE({column_expr}, '')), ', ', ','), ' ,', ','))"
            )

        def _dn_clause(column: str) -> str:
            if not base:
                return "1=1"
            if scope == "base":
                return f"{_dn_norm_expr(column)} = LOWER(:base_dn)"
            if scope == "onelevel":
                parent_expr = f"SUBSTRING({column}, strpos({column}, ',') + 1)"
                return (
                    f"strpos({column}, ',') > 0 "
                    f"AND {_dn_norm_expr(parent_expr)} = LOWER(:base_dn)"
                )
            return (
                f"{_dn_norm_expr(column)} = LOWER(:base_dn) "
                f"OR {_dn_norm_expr(column)} LIKE LOWER(:base_like)"
            )

        lim = max(1, min(int(limit or 25), 200))
        users_enabled_clause = "AND is_active = 1" if bool(enabled_only) else ""

        out: list[dict[str, Any]] = []
        if ptype in {"all", "user"}:
            users = self.db.execute(
                text(
                    f"""
                    SELECT
                        'user' AS principal_type,
                        external_id,
                        COALESCE(NULLIF(TRIM(display_name), ''), NULLIF(TRIM(username), ''), external_id) AS display_name,
                        username,
                        email,
                        dn,
                        object_sid,
                        upn,
                        is_active
                    FROM directory_snapshot_users
                    WHERE snapshot_id = :snapshot_id
                      {users_enabled_clause}
                      AND ({_dn_clause('dn')})
                      AND (
                        :q = ''
                        OR external_id LIKE :like
                        OR username LIKE :like
                        OR display_name LIKE :like
                        OR email LIKE :like
                        OR dn LIKE :like
                        OR upn LIKE :like
                        OR object_sid LIKE :like
                      )
                    ORDER BY display_name, external_id
                    LIMIT :limit
                    """
                ),
                {
                    "snapshot_id": int(snapshot_id),
                    "q": q,
                    "like": like,
                    "base_dn": base or None,
                    "base_like": base_like or None,
                    "limit": lim,
                },
            ).mappings().all()
            out.extend(dict(r) for r in users)

        if ptype in {"all", "group"}:
            groups = self.db.execute(
                text(
                    f"""
                    SELECT
                        'group' AS principal_type,
                        external_id,
                        COALESCE(NULLIF(TRIM(name), ''), NULLIF(TRIM(code), ''), external_id) AS display_name,
                        code AS username,
                        NULL AS email,
                        dn,
                        NULL AS object_sid,
                        NULL AS upn
                    FROM directory_snapshot_groups
                    WHERE snapshot_id = :snapshot_id
                      AND ({_dn_clause('dn')})
                      AND (
                        :q = ''
                        OR external_id LIKE :like
                        OR name LIKE :like
                        OR code LIKE :like
                        OR dn LIKE :like
                      )
                    ORDER BY display_name, external_id
                    LIMIT :limit
                    """
                ),
                {
                    "snapshot_id": int(snapshot_id),
                    "q": q,
                    "like": like,
                    "base_dn": base or None,
                    "base_like": base_like or None,
                    "limit": lim,
                },
            ).mappings().all()
            out.extend(dict(r) for r in groups)

        if ptype in {"all", "ou"}:
            ous = self.db.execute(
                text(
                    f"""
                    SELECT
                        'ou' AS principal_type,
                        external_id,
                        COALESCE(NULLIF(TRIM(name), ''), external_id) AS display_name,
                        NULL AS username,
                        NULL AS email,
                        dn,
                        NULL AS object_sid,
                        NULL AS upn
                    FROM directory_ous
                    WHERE identity_source_id = (
                        SELECT identity_source_id
                        FROM directory_snapshots
                        WHERE id = :snapshot_id
                        LIMIT 1
                    )
                      AND ({_dn_clause('dn')})
                      AND (
                        :q = ''
                        OR external_id LIKE :like
                        OR name LIKE :like
                        OR dn LIKE :like
                      )
                    ORDER BY display_name, external_id
                    LIMIT :limit
                    """
                ),
                {
                    "snapshot_id": int(snapshot_id),
                    "q": q,
                    "like": like,
                    "base_dn": base or None,
                    "base_like": base_like or None,
                    "limit": lim,
                },
            ).mappings().all()
            out.extend(dict(r) for r in ous)

        if len(out) > lim:
            out = out[:lim]
        return out
