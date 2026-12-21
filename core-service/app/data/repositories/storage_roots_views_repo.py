from __future__ import annotations

import json
from typing import Any

from sqlalchemy import text
from sqlalchemy.orm import Session

from app.data.repositories.sql_view_repo import SQLViewRepo
from app.services.activity_bridge import list_activity_by_target
from app.services.naming_policy import resolve_storage_root_group_name


ACCESS_LEVELS: tuple[str, str] = ("READ", "WRITE")


# Extensions counted as media (videos, photos, music) for « medias>N% » (same list in the frontend folder-query.ts)
MEDIA_EXTENSIONS = frozenset({
    "mp4", "mkv", "avi", "mov", "wmv", "m4v", "mpg", "mpeg", "flv", "webm", "ts", "3gp", "vob",
    "jpg", "jpeg", "png", "gif", "heic", "heif", "raw", "cr2", "nef", "arw", "dng", "tif", "tiff", "bmp", "webp",
    "mp3", "flac", "wav", "aac", "m4a", "ogg", "wma",
})


class StorageRootsViewsRepo(SQLViewRepo):
    """
    Read-model repository for Storage Roots (v4 minimal)

    Backed by SQL sources:
      - storage_roots/storage_endpoints/zones (list + detail)
    """

    def __init__(self, db: Session):
        super().__init__(db)

    def _load_tags_map(self, storage_root_ids: list[int]) -> dict[int, list[dict]]:
        normalized_ids = sorted({int(v) for v in (storage_root_ids or []) if int(v) > 0})
        if not normalized_ids:
            return {}

        bind_keys = [f"id_{idx}" for idx, _ in enumerate(normalized_ids)]
        params = {key: value for key, value in zip(bind_keys, normalized_ids)}
        in_clause = ", ".join(f":{key}" for key in bind_keys)

        rows = self._all(
            f"""
            SELECT
              srt.storage_root_id,
              t.id AS tag_id,
              t.name AS tag_name,
              t.color AS tag_color
            FROM storage_root_tags srt
            JOIN tags t ON t.id = srt.tag_id
            WHERE srt.storage_root_id IN ({in_clause})
              AND srt.deleted_at IS NULL
              AND t.deleted_at IS NULL
            ORDER BY srt.storage_root_id, t.name, t.id
            """,
            params,
        )

        policy_of = self._policy_tags(in_clause, params)
        out: dict[int, list[dict]] = {rid: [] for rid in normalized_ids}
        for row in rows:
            storage_root_id = int(row.get("storage_root_id") or 0)
            if storage_root_id <= 0:
                continue
            tag_id = int(row.get("tag_id") or 0)
            if tag_id <= 0:
                continue
            name = str(row.get("tag_name") or "").strip()
            color = str(row.get("tag_color") or "").strip() or None
            out.setdefault(storage_root_id, []).append(
                {
                    "id": tag_id,
                    "tag_id": tag_id,
                    "name": name or None,
                    "label": name or None,
                    "color": color,
                    "color_rgb": color,
                    # Set by a policy the folder matches: its name, and whether the tag follows the condition
                    **policy_of.get((storage_root_id, tag_id), {}),
                }
            )
        return out

    def _policy_tags(self, in_clause: str, params: dict) -> dict[tuple[int, int], dict]:
        """{(folder, tag): {policy, policy_id, automatic}} for the tags a policy sets on the folders it matches now."""
        import json

        try:
            rows = self._all(
                f"""
                SELECT h.storage_root_id, p.id, p.name, p.actions_json FROM governance_policy_hits h
                JOIN governance_policies p ON p.id = h.policy_id
                WHERE h.storage_root_id IN ({in_clause}) AND p.enabled = 1
                ORDER BY p.name
                """,
                params,
            )
        except Exception:  # policies not installed yet (pack 150)
            self.db.rollback()
            return {}
        out: dict[tuple[int, int], dict] = {}
        for row in rows:
            try:
                actions = json.loads(row.get("actions_json") or "{}")
            except ValueError:
                continue
            tag_id = int(actions.get("add_tag") or 0) if isinstance(actions, dict) else 0
            if tag_id > 0:
                out.setdefault((int(row["storage_root_id"]), tag_id),
                               {"policy": row.get("name"), "policy_id": int(row["id"]), "automatic": bool(actions.get("remove_tag"))})
        return out

    @staticmethod
    def _normalize_effective_availability(status: Any) -> str:
        key = str(status or "").strip().lower()
        if key == "success":
            return "reachable"
        if key == "running":
            return "checking"
        if key == "failed":
            return "unreachable"
        return "unknown"

    @staticmethod
    def _coerce_int(value: Any) -> int | None:
        try:
            if value is None or value == "":
                return None
            return int(value)
        except Exception:
            return None

    @classmethod
    def _format_size_label(cls, value: Any) -> str | None:
        size_bytes = cls._coerce_int(value)
        if size_bytes is None or size_bytes < 0:
            return None
        units = ("B", "KB", "MB", "GB", "TB", "PB")
        scaled = float(size_bytes)
        unit = units[0]
        for candidate in units[1:]:
            if scaled < 1024.0:
                break
            scaled /= 1024.0
            unit = candidate
        if unit == "B":
            return f"{int(scaled)} {unit}"
        precision = 0 if scaled >= 100 else 1 if scaled >= 10 else 2
        text_value = f"{scaled:.{precision}f}".rstrip("0").rstrip(".")
        return f"{text_value} {unit}"

    def _content_metrics_from_payload(self, payload: dict[str, Any] | None) -> dict[str, Any]:
        raw = dict(payload or {})
        # The first size given, 0 included (an empty folder that was measured is not « not measured yet »)
        size_bytes = next(
            (
                value
                for value in (
                    self._coerce_int(raw.get(key))
                    for key in ("content_size_bytes", "estimated_size_bytes", "size_bytes", "folder_size_bytes")
                )
                if value is not None
            ),
            None,
        )
        scanned_at = (
            str(raw.get("content_updated_at") or "").strip()
            or str(raw.get("last_content_scan_at") or "").strip()
            or str(raw.get("size_scanned_at") or "").strip()
            or str(raw.get("discovered_at") or "").strip()
            or None
        )
        label = (
            str(raw.get("content_size_label") or "").strip()
            or str(raw.get("estimated_size_label") or "").strip()
            or self._format_size_label(size_bytes)
        )
        return {
            "content_size_bytes": size_bytes,
            "estimated_size_bytes": size_bytes,
            "content_size_label": label or None,
            "estimated_size_label": label or None,
            "content_updated_at": scanned_at,
            "last_content_scan_at": scanned_at,
        }

    def _augment_root_payload(self, row: dict[str, Any] | None) -> dict[str, Any]:
        payload = dict(row or {})
        acl_payload = self._json_dict(payload.get("discovered_permissions_json"))
        payload.update(self._content_metrics_from_payload(acl_payload))
        # Age of the data and clutter of the last measure (5S, reports, express search)
        stats = acl_payload.get("content_stats") if isinstance(acl_payload.get("content_stats"), dict) else {}
        cold = stats.get("cold") if isinstance(stats.get("cold"), dict) else {}
        junk = stats.get("junk") if isinstance(stats.get("junk"), dict) else {}
        payload["content_files"] = stats.get("files")
        payload["content_folders"] = stats.get("folders")
        payload["cold_1y_bytes"] = (cold.get("1y") or {}).get("bytes") if cold else None
        payload["cold_3y_bytes"] = (cold.get("3y") or {}).get("bytes") if cold else None
        payload["junk_files"] = junk.get("files") if junk else None
        payload["junk_bytes"] = junk.get("bytes") if junk else None
        payload["last_modified_at"] = stats.get("last_modified")
        # Probable duplicates inside the folder (found on the server: same size and fingerprint)
        dups = stats.get("duplicates") if isinstance(stats.get("duplicates"), dict) else {}
        payload["dup_wasted_bytes"] = dups.get("wasted_bytes") if dups else None
        payload["dup_groups"] = dups.get("groups") if dups else None
        # Videos, photos and music among the types of the measure (« medias>50% »: a share full of personal media)
        types = stats.get("types") if isinstance(stats.get("types"), list) else None
        payload["media_bytes"] = (sum(int(item.get("bytes") or 0) for item in types if isinstance(item, dict)
                                      and str(item.get("ext") or "").lower() in MEDIA_EXTENSIONS) if types is not None else None)
        payload["effective_availability"] = self._compute_effective_availability(payload)
        # NTFS inheritance of the folder (PD in the CONTROL flags of the last ACL read); None until read
        control = str(acl_payload.get("control") or "").upper()
        payload["inheritance_broken"] = ("PD" in control.split("|")) if control else None
        return payload

    def _compute_effective_availability(self, row: dict[str, Any] | None) -> str:
        payload = dict(row or {})
        backend_effective = str(payload.get("effective_availability") or "").strip().lower()
        if backend_effective in {
            "reachable",
            "checking",
            "unreachable",
            "unknown",
            "blocked_by_endpoint",
            "needs_revalidation",
            "root_unreachable",
            "needs_root_probe",
            "not_provisioned",
        }:
            return backend_effective
        if bool(payload.get("needs_revalidation")):
            return "needs_revalidation"
        endpoint_status = str(payload.get("storage_endpoint_last_probe_status") or "").strip().lower()
        root_status = str(payload.get("last_probe_status") or "").strip().lower()
        provisioning_status = str(
            payload.get("provisioning_status")
            or payload.get("effective_provisioning_status")
            or ""
        ).strip().lower()
        if root_status == "success":
            return "reachable"
        if root_status == "running":
            return "checking"
        if provisioning_status and provisioning_status not in {"ready", "success", "succeeded", "active"}:
            return "not_provisioned"
        if endpoint_status == "failed":
            return "blocked_by_endpoint"
        if endpoint_status == "running":
            return "checking"
        if endpoint_status == "success":
            if root_status == "failed":
                return "root_unreachable"
            if root_status == "success":
                return "reachable"
            if root_status == "running":
                return "checking"
            return "needs_root_probe"
        return self._normalize_effective_availability(
            endpoint_status or root_status
        )

    def _load_revalidation_map(self, storage_root_ids: list[int]) -> dict[int, dict[str, Any]]:
        normalized_ids = sorted({int(v) for v in (storage_root_ids or []) if int(v) > 0})
        if not normalized_ids:
            return {}

        bind_keys = [f"root_reval_id_{idx}" for idx, _ in enumerate(normalized_ids)]
        params = {key: value for key, value in zip(bind_keys, normalized_ids)}
        in_clause = ", ".join(f":{key}" for key in bind_keys)

        rows = self._all(
            f"""
            SELECT
              id AS storage_root_id,
              needs_revalidation,
              revalidation_reason
            FROM storage_roots
            WHERE id IN ({in_clause})
            """,
            params,
        )
        return {
            int(row.get("storage_root_id") or 0): {
                "needs_revalidation": bool(row.get("needs_revalidation")),
                "revalidation_reason": row.get("revalidation_reason"),
            }
            for row in rows
            if int(row.get("storage_root_id") or 0) > 0
        }

    def _load_pending_validation_counts(self, storage_root_ids: list[int]) -> dict[int, int]:
        normalized_ids = sorted({int(v) for v in (storage_root_ids or []) if int(v) > 0})
        if not normalized_ids:
            return {}

        bind_keys = [f"root_id_{idx}" for idx, _ in enumerate(normalized_ids)]
        params = {key: value for key, value in zip(bind_keys, normalized_ids)}
        in_clause = ", ".join(f":{key}" for key in bind_keys)

        rows = self._all(
            f"""
            SELECT
              storage_root_id,
              COUNT(*) AS pending_validation_count
            FROM v_access_requests
            WHERE LOWER(COALESCE(status, '')) = 'pending'
              AND storage_root_id IN ({in_clause})
            GROUP BY storage_root_id
            """,
            params,
        )

        return {
            int(row.get("storage_root_id") or 0): int(row.get("pending_validation_count") or 0)
            for row in rows
            if int(row.get("storage_root_id") or 0) > 0
        }

    def _load_guardian_counts(self, storage_root_ids: list[int]) -> dict[int, int]:
        """Guardians assigned to each storage root (same count as the « guardian missing » alert)."""
        normalized_ids = sorted({int(v) for v in (storage_root_ids or []) if int(v) > 0})
        if not normalized_ids:
            return {}
        bind_keys = [f"root_id_{idx}" for idx, _ in enumerate(normalized_ids)]
        params = {key: value for key, value in zip(bind_keys, normalized_ids)}
        in_clause = ", ".join(f":{key}" for key in bind_keys)
        rows = self._all(
            f"""
            SELECT root_id, COUNT(*) AS guardians_count
            FROM storage_root_roles
            WHERE LOWER(role) = 'guardian' AND root_id IN ({in_clause})
            GROUP BY root_id
            """,
            params,
        )
        return {int(row.get("root_id") or 0): int(row.get("guardians_count") or 0) for row in rows}

    def _load_guardian_names(self, storage_root_ids: list[int]) -> tuple[dict[int, list[str]], dict[int, list[dict[str, Any]]]]:
        """Guardians of each storage root: their names and logins mixed (express search « guardian: »), and one entry
        per guardian (identity_id, login, name: the lists of Raphaël)."""
        normalized_ids = sorted({int(v) for v in (storage_root_ids or []) if int(v) > 0})
        if not normalized_ids:
            return {}, {}
        bind_keys = [f"root_id_{idx}" for idx, _ in enumerate(normalized_ids)]
        params = {key: value for key, value in zip(bind_keys, normalized_ids)}
        in_clause = ", ".join(f":{key}" for key in bind_keys)
        rows = self._all(
            f"""
            SELECT r.root_id, i.id AS identity_id, COALESCE(NULLIF(i.display_name, ''), i.username) AS name, i.username,
              -- A backup guardian in force stands in for them now
              EXISTS (SELECT 1 FROM guardian_substitutes gs WHERE gs.identity_id = i.id AND gs.revoked_at IS NULL
                      AND gs.starts_at <= LOCALTIMESTAMP AND gs.ends_at > LOCALTIMESTAMP) AS has_backup
            FROM storage_root_roles r JOIN identities i ON i.id = r.identity_id
            WHERE LOWER(r.role) = 'guardian' AND r.root_id IN ({in_clause})
            """,
            params,
        )
        names: dict[int, list[str]] = {}
        guardians: dict[int, list[dict[str, Any]]] = {}
        for row in rows:
            root_id = int(row.get("root_id") or 0)
            entry = names.setdefault(root_id, [])
            for value in (row.get("name"), row.get("username")):
                if value and str(value) not in entry:
                    entry.append(str(value))
            guardians.setdefault(root_id, []).append(
                {"identity_id": int(row.get("identity_id") or 0), "login": row.get("username"), "name": row.get("name"),
                 "has_backup": bool(row.get("has_backup"))}
            )
        return names, guardians

    @staticmethod
    def _read_backend_pending_validation_count(row: dict[str, Any] | None) -> int | None:
        payload = dict(row or {})
        raw = payload.get("pending_validation_count")
        try:
            value = int(raw)
        except (TypeError, ValueError):
            return None
        return max(0, value)

    def _load_open_alerts_map(self, storage_root_ids: list[int]) -> dict[int, dict[str, Any]]:
        normalized_ids = sorted({int(v) for v in (storage_root_ids or []) if int(v) > 0})
        if not normalized_ids:
            return {}

        bind_keys = [f"root_id_{idx}" for idx, _ in enumerate(normalized_ids)]
        params = {key: value for key, value in zip(bind_keys, normalized_ids)}
        in_clause = ", ".join(f":{key}" for key in bind_keys)

        rows = self._all(
            f"""
            SELECT
              storage_root_id,
              COUNT(*) AS open_alerts_count,
              SUM(CASE WHEN LOWER(severity) IN ('critical', 'high') THEN 1 ELSE 0 END) AS open_alerts_error_count,
              string_agg(DISTINCT CAST(alert_type AS TEXT), ',' ORDER BY CAST(alert_type AS TEXT)) AS open_alert_types
            FROM governance_alerts
            WHERE status = 'open'
              AND storage_root_id IN ({in_clause})
            GROUP BY storage_root_id
            """,
            params,
        )
        return {
            int(row.get("storage_root_id") or 0): {
                "open_alerts_count": int(row.get("open_alerts_count") or 0),
                "open_alerts_error_count": int(row.get("open_alerts_error_count") or 0),
                "open_alert_types": str(row.get("open_alert_types") or ""),
            }
            for row in rows
            if int(row.get("storage_root_id") or 0) > 0
        }

    def _load_open_alerts_for_root(self, storage_root_id: int) -> list[dict[str, Any]]:
        return self._all_dicts(
            """
            SELECT
              id,
              alert_key,
              scope_type,
              scope_id,
              alert_type,
              severity,
              status,
              title,
              message,
              source_type,
              source_id,
              zone_id,
              storage_endpoint_id,
              storage_root_id,
              identity_source_id,
              correlation_id,
              first_seen_at,
              last_seen_at,
              resolved_at,
              acknowledged_at,
              metadata_json
            FROM governance_alerts
            WHERE status = 'open'
              AND storage_root_id = :storage_root_id
            ORDER BY
              CASE LOWER(severity)
                WHEN 'critical' THEN 1
                WHEN 'high' THEN 2
                WHEN 'warning' THEN 3
                ELSE 4
              END,
              last_seen_at DESC,
              id DESC
            """,
            {"storage_root_id": int(storage_root_id)},
        )

    def _load_discovered_tree_map(self, storage_root_ids: list[int]) -> dict[int, Any]:
        normalized_ids = sorted({int(v) for v in (storage_root_ids or []) if int(v) > 0})
        if not normalized_ids:
            return {}

        bind_keys = [f"root_id_{idx}" for idx, _ in enumerate(normalized_ids)]
        params = {key: value for key, value in zip(bind_keys, normalized_ids)}
        in_clause = ", ".join(f":{key}" for key in bind_keys)

        rows = self._all(
            f"""
            SELECT id AS storage_root_id, discovered_tree_json
            FROM storage_roots
            WHERE id IN ({in_clause})
            """,
            params,
        )

        return {
            int(row.get("storage_root_id") or 0): row.get("discovered_tree_json")
            for row in rows
            if int(row.get("storage_root_id") or 0) > 0 and row.get("discovered_tree_json") is not None
        }

    @staticmethod
    def _load_recent_activity_for_root(storage_root_id: int, *, limit: int = 5) -> list[dict[str, Any]]:
        if int(storage_root_id) <= 0:
            return []
        rows = list_activity_by_target(
            target_type="storage_root",
            target_id=int(storage_root_id),
            limit=int(limit),
        )
        return rows if isinstance(rows, list) else []

    # ============================================================
    # CONTEXT (LIST)
    # ============================================================

    def list_context(
        self,
        *,
        zone_id: int | None = None,
        storage_endpoint_id: int | None = None,
        storage_root_id: int | None = None,
    ) -> list[dict]:
        """Global contextual list (tree / browsing); one folder only with storage_root_id.

        Backed by base tables (v4 minimal).
        """

        where: list[str] = []
        params: dict = {}

        if zone_id is not None:
            where.append("zone_id = :zone_id")
            params["zone_id"] = int(zone_id)
        if storage_endpoint_id is not None:
            where.append("storage_endpoint_id = :storage_endpoint_id")
            params["storage_endpoint_id"] = int(storage_endpoint_id)
        if storage_root_id is not None:
            where.append("storage_root_id = :storage_root_id")
            params["storage_root_id"] = int(storage_root_id)

        sql = """
            SELECT
              storage_root_id,
              storage_root_name,
              root_path,
              normalized_root_path,
              parent_storage_root_id,
              parent_storage_root_name,
              parent_root_path,
              inherit_owners,
              inherit_tags,
              storage_root_status AS status,
              created_at,
              last_probe_status,
              last_probe_at,
              last_probe_message,
              last_discovery_at,
              last_scan_at,
              discovered_permissions_json,
              discovered_permissions,
              storage_endpoint_id,
              storage_endpoint_name,
              storage_endpoint_type,
              storage_endpoint_host,
              storage_endpoint_port,
              storage_endpoint_last_probe_status,
              storage_endpoint_last_probe_at,
              storage_endpoint_last_probe_message,
              zone_id,
              zone_name
            FROM v_storage_roots_context
        """
        if where:
            sql += "\nWHERE " + " AND ".join(where)

        sql += "\nORDER BY zone_name, storage_root_name"

        rows = self._all(sql, params)
        storage_root_ids = [int(r.get("storage_root_id") or 0) for r in rows if int(r.get("storage_root_id") or 0) > 0]
        from app.services.folder_tags import names_by_root

        subfolder_tags = names_by_root(self.db)
        tags_by_root_id = self._load_tags_map(storage_root_ids)
        pending_counts_by_root_id = self._load_pending_validation_counts(storage_root_ids)
        guardian_counts_by_root_id = self._load_guardian_counts(storage_root_ids)
        guardian_names_by_root_id, guardians_by_root_id = self._load_guardian_names(storage_root_ids)
        from app.services.sensitivity import flagged_by_root

        sensitive_by_root_id = flagged_by_root(self.db, storage_root_ids)
        from app.services.quotas import by_root as quotas_by_root
        from app.services.sensitivity import FILE_GROUPS, file_groups_by_root

        file_groups_by_root_id = file_groups_by_root(self.db, storage_root_ids)
        quota_by_root_id = quotas_by_root(self.db, storage_root_ids)
        from app.services.remediations import counts_by_root as remediations_by_root
        from app.services.scans import states_by_root

        scan_state_by_root_id = states_by_root(self.db, storage_root_ids)

        # Sensitivity scan per folder: running, done, failed (None: never asked)

        sensitivity_state_by_root_id: dict[int, str] = {}

        if storage_root_ids:

            try:

                from sqlalchemy import bindparam as _bp, text as _text


                sensitivity_state_by_root_id = {int(r): str(st) for r, st in self.db.execute(

                    _text("SELECT storage_root_id, status FROM storage_root_sensitivity WHERE storage_root_id IN :ids")

                    .bindparams(_bp("ids", expanding=True)), {"ids": [int(i) for i in storage_root_ids]}).all()}

            except Exception:

                self.db.rollback()
        remediation_by_root_id = remediations_by_root(self.db, storage_root_ids)
        alerts_by_root_id = self._load_open_alerts_map(storage_root_ids)
        discovered_tree_by_root_id = self._load_discovered_tree_map(storage_root_ids)
        revalidation_by_root_id = self._load_revalidation_map(storage_root_ids)

        out: list[dict] = []
        for row in rows:
            payload = self._augment_root_payload(row)
            storage_root_id = int(payload.get("storage_root_id") or 0)
            payload["tags"] = tags_by_root_id.get(storage_root_id, [])
            backend_pending = self._read_backend_pending_validation_count(payload)
            payload["pending_validation_count"] = (
                backend_pending
                if backend_pending is not None
                else int(pending_counts_by_root_id.get(storage_root_id, 0))
            )
            payload.update(revalidation_by_root_id.get(storage_root_id, {}))
            payload["guardians_count"] = int(guardian_counts_by_root_id.get(storage_root_id, 0))
            payload["guardian_names"] = guardian_names_by_root_id.get(storage_root_id, [])
            payload["guardians"] = guardians_by_root_id.get(storage_root_id, [])
            # Covered: someone can decide when a guardian is away (a second guardian, or a backup in force)
            payload["backup_covered"] = payload["guardians_count"] >= 2 or any(g["has_backup"] for g in payload["guardians"])
            # Files flagged by the last sensitivity scan; None when the folder was never scanned
            payload["sensitive_files"] = sensitive_by_root_id.get(storage_root_id)
            # Files per group (passwords, keys, personal data, bank data, risky files); None when never scanned
            groups = file_groups_by_root_id.get(storage_root_id)
            for group in FILE_GROUPS:
                payload[group] = groups.get(group) if groups is not None else None
            payload["remediation_status"] = remediation_by_root_id.get(storage_root_id)
            payload["measure_status"] = scan_state_by_root_id.get(storage_root_id)
            payload["sensitivity_status"] = sensitivity_state_by_root_id.get(storage_root_id)
            # FSRM quota of the folder (None: no quota known)
            payload.update(quota_by_root_id.get(storage_root_id) or {"quota_status": None, "quota_limit_bytes": None, "quota_used_bytes": None,
                                                                      "quota_used_percent": None, "quota_pending_requests": 0})
            alert_summary = alerts_by_root_id.get(storage_root_id, {})
            payload["open_alerts_count"] = int(alert_summary.get("open_alerts_count") or 0)
            payload["open_alerts_error_count"] = int(alert_summary.get("open_alerts_error_count") or 0)
            payload["open_alert_types"] = str(alert_summary.get("open_alert_types") or "")
            payload["discovered_tree_json"] = discovered_tree_by_root_id.get(storage_root_id)
            # Tags of its sub-folders (policies « also on the sub-folders »): « tag:… » finds the folder too
            payload["subfolder_tags"] = subfolder_tags.get(storage_root_id, [])
            out.append(payload)
        return out

    # ============================================================
    # OVERVIEW (DETAIL)
    # ============================================================

    def get_overview(
        self,
        storage_root_id: int,
    ) -> dict | None:
        """Single storage root overview (v4 minimal).

        Backed by base tables (v4 minimal).
        """

        row = self._one_dict(
            """
            SELECT
              c.storage_root_id,
              c.storage_root_name,
              c.root_path,
              c.normalized_root_path,
              c.parent_storage_root_id,
              c.parent_storage_root_name,
              c.parent_root_path,
              c.inherit_owners,
              c.inherit_tags,
              c.storage_root_status AS status,
              c.created_at,
              c.last_probe_status,
              c.last_probe_at,
              c.last_probe_message,
              c.last_discovery_at,
              c.last_scan_at,
              c.discovered_permissions_json,
              c.discovered_permissions,
              c.storage_endpoint_id,
              se.identity_source_id AS storage_endpoint_identity_source_id,
              c.storage_endpoint_name,
              c.storage_endpoint_type,
              c.storage_endpoint_host,
              c.storage_endpoint_port,
              c.storage_endpoint_last_probe_status,
              c.storage_endpoint_last_probe_at,
              c.storage_endpoint_last_probe_message,
              c.zone_id,
              c.zone_name
            FROM v_storage_roots_context c
            LEFT JOIN storage_endpoints se ON se.id = c.storage_endpoint_id
            WHERE c.storage_root_id = :id
            """,
            {"id": storage_root_id},
        )
        if row is None:
            return None

        row = self._augment_root_payload(row)

        tags_by_root_id = self._load_tags_map([int(storage_root_id)])
        row["tags"] = tags_by_root_id.get(int(storage_root_id), [])
        backend_pending = self._read_backend_pending_validation_count(row)
        row["pending_validation_count"] = (
            backend_pending
            if backend_pending is not None
            else int(self._load_pending_validation_counts([int(storage_root_id)]).get(int(storage_root_id), 0))
        )
        row.update(self._load_revalidation_map([int(storage_root_id)]).get(int(storage_root_id), {}))
        alerts = self._load_open_alerts_for_root(int(storage_root_id))
        row["governance_alerts"] = alerts
        row["open_alerts_count"] = int(len(alerts))
        row["open_alerts_error_count"] = sum(
            1 for alert in alerts if str(alert.get("severity") or "").strip().lower() in {"critical", "high"}
        )
        row["discovered_tree_json"] = self._load_discovered_tree_map([int(storage_root_id)]).get(int(storage_root_id))
        row["recent_activity"] = self._load_recent_activity_for_root(int(storage_root_id), limit=5)
        return row


    # ============================================================
    # APPLIED ACCESS (READ-ONLY)
    # ============================================================

    def list_applied_access(self) -> list[dict]:
        """
        Global applied access from storage_root_roles.
        """

        return (
            self.db.execute(
                text(
                    """
                    SELECT
                      srr.root_id AS storage_root_id,
                      srr.identity_id,
                      LOWER(srr.role) AS role,
                      srr.assigned_at AS granted_at,
                      NULL AS granted_by_job_id,
                      NULL AS revoked_at,
                      NULL AS revoked_by_job_id
                    FROM storage_root_roles srr
                    WHERE LOWER(srr.role) = 'guardian'
                    """
                )
            )
            .mappings()
            .all()
        )

    def list_owners(self, storage_root_id: int) -> list[dict]:
        # Read directly from base tables instead of depending on SQL view shape.
        # This avoids stale-view drift in long-lived environments where views may
        # not have been rebuilt yet, while keeping the exact same output contract.
        rows = self._all_dicts(
            """
            SELECT
              srr.root_id AS storage_root_id,
              srr.identity_id AS identity_id,
              LOWER(srr.role) AS role,
              i.display_name AS display_name,
              i.username AS username,
              i.email AS email,
              i.type AS identity_type
            FROM storage_root_roles srr
            LEFT JOIN identities i ON i.id = srr.identity_id
            WHERE srr.root_id = :storage_root_id
              AND LOWER(srr.role) = 'guardian'
            ORDER BY COALESCE(i.display_name, i.username, i.email, CAST(srr.identity_id AS TEXT))
            """,
            {"storage_root_id": int(storage_root_id)},
        )

        deduped: list[dict[str, Any]] = []
        seen: set[tuple[int, int, str]] = set()
        for row in rows:
            root_id = int(row.get("storage_root_id") or 0)
            identity_id = int(row.get("identity_id") or 0)
            role = str(row.get("role") or "").strip().lower()
            if root_id <= 0 or identity_id <= 0 or role != "guardian":
                continue

            key = (root_id, identity_id, role)
            if key in seen:
                continue
            seen.add(key)

            deduped.append(
                {
                    "storage_root_id": root_id,
                    "identity_id": identity_id,
                    "role": role,
                    "display_name": row.get("display_name"),
                    "username": row.get("username"),
                    "email": row.get("email"),
                    "identity_type": row.get("identity_type"),
                }
            )

        return deduped

    # ============================================================
    # EFFECTIVE ACCESS (READ/WRITE users)
    # ============================================================

    @staticmethod
    def _json_dict(value: Any) -> dict[str, Any]:
        if isinstance(value, dict):
            return value
        if isinstance(value, str):
            try:
                parsed = json.loads(value)
            except (TypeError, ValueError):
                return {}
            return parsed if isinstance(parsed, dict) else {}
        return {}

    @staticmethod
    def _acl_principal_candidates(value: Any) -> list[str]:
        raw = str(value or "").strip()
        if not raw:
            return []

        candidates = [raw]
        normalized = raw.replace("/", "\\")
        if "\\" in normalized:
            candidates.append(normalized.split("\\")[-1].strip())
        if "@" in raw:
            candidates.append(raw.split("@", 1)[0].strip())
        if raw.upper().startswith("CN="):
            cn = raw.split(",", 1)[0].split("=", 1)[-1].strip()
            candidates.append(cn)

        out: list[str] = []
        seen: set[str] = set()
        for item in candidates:
            key = item.strip().lower()
            if not key or key in seen:
                continue
            seen.add(key)
            out.append(item.strip())
        return out

    @staticmethod
    def _acl_principal_namespace(value: Any) -> str:
        raw = str(value or "").strip().replace("/", "\\")
        if "\\" not in raw:
            return ""
        return raw.split("\\", 1)[0].strip().upper()

    @classmethod
    def _is_well_known_acl_principal(cls, value: Any) -> bool:
        raw = str(value or "").strip().upper()
        namespace = cls._acl_principal_namespace(raw)
        return namespace in {"BUILTIN", "NT AUTHORITY", "AUTORITE NT", "AUTORITÉ NT"} or raw in {"EVERYONE", "TOUT LE MONDE", "AUTHENTICATED USERS"}

    def _root_acl_context(self, storage_root_id: int) -> tuple[list[dict[str, Any]], int | None, str | None]:
        row = self._one_dict(
            """
            SELECT
              sr.discovered_permissions_json,
              se.identity_source_id
            FROM storage_roots sr
            LEFT JOIN storage_endpoints se ON se.id = sr.storage_endpoint_id
            WHERE sr.id = :storage_root_id
            LIMIT 1
            """,
            {"storage_root_id": int(storage_root_id)},
        )
        if not row:
            return [], None, None

        payload = self._json_dict(row.get("discovered_permissions_json"))
        raw_permissions = payload.get("permissions")
        permissions = [dict(item) for item in raw_permissions if isinstance(item, dict)] if isinstance(raw_permissions, list) else []
        identity_source_id = int(row.get("identity_source_id") or 0) or None
        discovered_at = str(payload.get("discovered_at") or "").strip() or None
        return permissions, identity_source_id, discovered_at

    def _resolve_acl_members(
        self,
        *,
        principal: str,
        identity_source_id: int | None,
    ) -> tuple[list[dict[str, Any]], bool]:
        if self._is_well_known_acl_principal(principal):
            return [], False

        group_found = False
        members: list[dict[str, Any]] = []
        for candidate in self._acl_principal_candidates(principal):
            if not group_found and self._ad_group_exists_for_identity_source(
                group_ref=candidate,
                identity_source_id=identity_source_id,
            ):
                group_found = True

            if not members:
                members = self._list_group_members_from_effective_memberships(
                    group_ref=candidate,
                    identity_source_id=identity_source_id,
                )
            if not members:
                members = self._list_group_members_from_directory_group_members(
                    group_ref=candidate,
                    identity_source_id=identity_source_id,
                )
            if not members:
                members = self._list_group_members_from_active_snapshot_payload(
                    group_ref=candidate,
                    identity_source_id=identity_source_id,
                )
            if members:
                group_found = True
                break

        return self._dedupe_group_member_rows(members), group_found

    def _build_acl_effective_access_rows(self, storage_root_id: int) -> list[dict[str, Any]]:
        permissions, identity_source_id, discovered_at = self._root_acl_context(storage_root_id)
        out: list[dict[str, Any]] = []
        seen: set[tuple[str, str, str]] = set()

        for permission in permissions:
            principal = str(permission.get("principal") or permission.get("name") or "").strip()
            if not principal:
                continue
            level = str(permission.get("access_level") or "read").strip().lower()
            if level not in {"read", "write"}:
                level = "write" if level in {"full", "modify", "rw"} else "read"
            raw_rights = str(permission.get("raw") or permission.get("rights") or "").strip()
            key = (principal.lower(), level, raw_rights.lower())
            if key in seen:
                continue
            seen.add(key)

            members, group_found = self._resolve_acl_members(
                principal=principal,
                identity_source_id=identity_source_id,
            )
            candidates = self._acl_principal_candidates(principal)
            display_name = candidates[-1] if candidates else principal
            principal_type = "well_known" if self._is_well_known_acl_principal(principal) else (
                "ad_group" if group_found else "acl_principal"
            )
            member_rows = [
                {
                    **member,
                    "row_id": f"acl-member:{principal.lower()}:{level}:{idx}:{member.get('identity_id') or member.get('upn') or member.get('username')}",
                    "access_level": level,
                    "source": "acl",
                    "access_source": "acl",
                    "principal": principal,
                    "acl_parent_principal": principal,
                    "granted_at": discovered_at,
                    "granted_by": principal,
                    "granted_by_display_name": display_name,
                    "raw_acl": raw_rights,
                }
                for idx, member in enumerate(members)
            ]

            out.append(
                {
                    "row_id": f"acl:{principal.lower()}:{level}:{len(out)}",
                    "identity_id": None,
                    "display_name": display_name,
                    "username": principal,
                    "email": None,
                    "upn": principal,
                    "identity_source_id": identity_source_id,
                    "directory_snapshot_id": self._active_snapshot_id_for_source(identity_source_id=identity_source_id),
                    "access_level": level,
                    "source": "acl",
                    "access_source": "acl",
                    "created_at": discovered_at,
                    "assigned_at": discovered_at,
                    "granted_at": discovered_at,
                    "expires_at": None,
                    "granted_by": "filesystem_acl",
                    "granted_by_display_name": "Filesystem ACL",
                    "source_entries": 1,
                    "principal": principal,
                    "principal_type": principal_type,
                    "is_acl_group": bool(group_found),
                    "members_count": len(member_rows),
                    "members": member_rows,
                    "raw_acl": raw_rights,
                }
            )
        return out

    def _acl_principal_index(self, storage_root_id: int) -> dict[str, dict[str, Any]]:
        permissions, _, discovered_at = self._root_acl_context(storage_root_id)
        out: dict[str, dict[str, Any]] = {}
        for permission in permissions:
            principal = str(permission.get("principal") or "").strip()
            if not principal:
                continue
            keys = self._acl_principal_candidates(principal)
            for key in keys:
                out[key.lower()] = {
                    "principal": principal,
                    "access_level": str(permission.get("access_level") or "").strip().lower() or None,
                    "raw": permission.get("raw"),
                    "discovered_at": discovered_at,
                }
        return out

    @staticmethod
    def _acl_alignment_for_group(group_name: str | None, acl_index: dict[str, dict[str, Any]]) -> dict[str, Any]:
        raw = str(group_name or "").strip()
        if not raw or not acl_index:
            return {
                "acl_alignment": "unknown",
                "acl_principal": None,
                "acl_access_level": None,
                "acl_raw": None,
            }
        for candidate in StorageRootsViewsRepo._acl_principal_candidates(raw):
            match = acl_index.get(candidate.lower())
            if match:
                return {
                    "acl_alignment": "present",
                    "acl_principal": match.get("principal"),
                    "acl_access_level": match.get("access_level"),
                    "acl_raw": match.get("raw"),
                    "acl_discovered_at": match.get("discovered_at"),
                }
        return {
            "acl_alignment": "missing",
            "acl_principal": None,
            "acl_access_level": None,
            "acl_raw": None,
        }

    def get_acl_freshness(self, storage_root_id: int) -> dict[str, Any]:
        row = self._one_dict(
            """
            SELECT
              sr.discovered_permissions_json,
              se.identity_source_id,
              ds.id AS active_snapshot_id,
              COALESCE(ds.activated_at, ds.completed_at, ds.finished_at, ds.updated_at) AS active_snapshot_at
            FROM storage_roots sr
            LEFT JOIN storage_endpoints se ON se.id = sr.storage_endpoint_id
            LEFT JOIN directory_snapshots ds
              ON ds.id = (
                SELECT ds2.id
                FROM directory_snapshots ds2
                WHERE ds2.identity_source_id = se.identity_source_id
                  AND UPPER(COALESCE(ds2.status, '')) = 'ACTIVE'
                ORDER BY ds2.version DESC, ds2.id DESC
                LIMIT 1
              )
            WHERE sr.id = :storage_root_id
            LIMIT 1
            """,
            {"storage_root_id": int(storage_root_id)},
        )
        if not row:
            return {
                "state": "unknown",
                "reason": "storage_root_not_found",
                "permissions_count": 0,
            }

        payload = self._json_dict(row.get("discovered_permissions_json"))
        permissions = payload.get("permissions") if isinstance(payload.get("permissions"), list) else []
        scanned_at = str(payload.get("discovered_at") or "").strip() or None
        snapshot_at = row.get("active_snapshot_at")
        snapshot_id = int(row.get("active_snapshot_id") or 0) or None

        if not scanned_at:
            state = "not_scanned"
            reason = "acl_not_scanned"
        elif snapshot_at and str(snapshot_at) > str(scanned_at).replace("T", " ").replace("+00:00", ""):
            state = "stale"
            reason = "identity_snapshot_newer_than_acl_scan"
        else:
            state = "fresh"
            reason = "acl_scan_current"

        return {
            "state": state,
            "reason": reason,
            "scanned_at": scanned_at,
            "source": payload.get("source"),
            "probe_job_id": payload.get("probe_job_id"),
            "permissions_count": int(payload.get("permissions_count") or len(permissions) or 0),
            "active_snapshot_id": snapshot_id,
            "active_snapshot_at": snapshot_at,
            "identity_source_id": int(row.get("identity_source_id") or 0) or None,
        }

    def get_effective_access_details(self, storage_root_id: int) -> dict:
        users = self._all_dicts(
            """
            SELECT
              actor_id AS identity_id,
              MAX(actor_display_name) AS display_name,
              COALESCE(MAX(actor_external_id), MAX(actor_display_name)) AS username,
              CAST(NULL AS TEXT) AS email,
              MAX(actor_external_id) AS upn,
              MAX(identity_source_id) AS identity_source_id,
              MAX(directory_snapshot_id) AS directory_snapshot_id,
              CASE
                WHEN SUM(CASE WHEN LOWER(access_level) = 'write' THEN 1 ELSE 0 END) > 0 THEN 'write'
                ELSE 'read'
              END AS access_level,
              CASE
                WHEN SUM(CASE WHEN LOWER(COALESCE(source, '')) = 'request' THEN 1 ELSE 0 END) > 0 THEN 'request'
                WHEN SUM(CASE WHEN LOWER(COALESCE(source, '')) = 'inherited' THEN 1 ELSE 0 END) > 0 THEN 'inherited'
                WHEN SUM(CASE WHEN LOWER(COALESCE(source, '')) = 'manual' THEN 1 ELSE 0 END) > 0 THEN 'manual'
                ELSE 'unknown'
              END AS source,
              MAX(granted_at) AS granted_at,
              MAX(expires_at) AS expires_at,
              COUNT(*) AS source_entries
            FROM v_storage_root_effective_access
            WHERE storage_root_id = :storage_root_id
              AND actor_id IS NOT NULL
            GROUP BY actor_id
            ORDER BY LOWER(MAX(actor_display_name)), actor_id
            """,
            {"storage_root_id": int(storage_root_id)},
        )
        acl_rows = self._build_acl_effective_access_rows(int(storage_root_id))
        if acl_rows:
            users = [*users, *acl_rows]

        read_users = sum(1 for u in users if str(u.get("access_level") or "").lower() == "read")
        write_users = sum(1 for u in users if str(u.get("access_level") or "").lower() == "write")

        return {
            "read_users": read_users,
            "write_users": write_users,
            "total_users": len(users),
            "users": users,
        }

    def get_effective_provisioning_policy(self, storage_root_id: int) -> dict | None:
        return self._one_dict(
            """
            SELECT *
            FROM v_storage_root_provisioning_effective
            WHERE storage_root_id = :storage_root_id
            LIMIT 1
            """,
            {"storage_root_id": int(storage_root_id)},
        )

    def list_access_groups(self, *, storage_root_id: int) -> list[dict[str, Any]]:
        """AD groups already created for this storage root (at most one per access level)."""
        return self._all_dicts(
            """
            SELECT
              srap.id,
              srap.access_level_code,
              srap.group_name,
              srap.group_external_id,
              srap.status,
              srap.error_message,
              srap.created_at,
              srap.updated_at,
              (
                SELECT pj.correlation_id
                FROM provisioning_jobs pj
                WHERE pj.storage_root_access_profile_id = srap.id
                ORDER BY pj.id DESC
                LIMIT 1
              ) AS correlation_id
            FROM storage_root_access_profiles srap
            WHERE srap.storage_root_id = :storage_root_id
            ORDER BY srap.access_level_code ASC
            """,
            {"storage_root_id": int(storage_root_id)},
        )

    def _active_snapshot_id_for_source(self, *, identity_source_id: int | None) -> int | None:
        if identity_source_id is None or int(identity_source_id) <= 0:
            return None

        row = self._one_dict(
            """
            SELECT ds.id
            FROM directory_snapshots ds
            WHERE ds.identity_source_id = :identity_source_id
              AND UPPER(COALESCE(ds.status, '')) = 'ACTIVE'
            ORDER BY ds.version DESC, ds.id DESC
            LIMIT 1
            """,
            {"identity_source_id": int(identity_source_id)},
        )
        out = int((row or {}).get("id") or 0)
        return out if out > 0 else None

    @staticmethod
    def _dedupe_group_member_rows(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
        out: list[dict[str, Any]] = []
        seen: set[str] = set()
        for row in rows:
            identity_id = int(row.get("identity_id") or 0)
            email = str(row.get("email") or "").strip().lower()
            username = str(row.get("username") or "").strip().lower()
            upn = str(row.get("upn") or "").strip().lower()
            key = f"id:{identity_id}" if identity_id > 0 else f"mail:{email}|user:{username}|upn:{upn}"
            if key in seen:
                continue
            seen.add(key)
            out.append(row)
        return out

    # ---- members of a group named in an ACL ----
    # The columns compare without case already (utf8mb4_unicode_ci): plain equalities, one per column, keep the indexes
    # (LOWER()/COALESCE() and OR between columns made MariaDB read every group and membership for each name).
    def _rows(self, sql: str, params: dict[str, Any], *expanding: str) -> list[dict[str, Any]]:
        from sqlalchemy import bindparam

        statement = text(sql)
        if expanding:
            statement = statement.bindparams(*(bindparam(name, expanding=True) for name in expanding))
        return [dict(row) for row in self.db.execute(statement, params).mappings().all()]

    def _group_ids_for_ref(self, *, group_ref: str, identity_source_id: int | None) -> list[int]:
        ref = str(group_ref or "").strip()
        if not ref:
            return []
        source = "AND dg.identity_source_id = :identity_source_id" if identity_source_id else ""
        params = {"group_ref": ref, "identity_source_id": int(identity_source_id) if identity_source_id else None}
        ids: list[int] = []
        for column in ("name", "external_id", "dn"):
            for row in self._rows(f"SELECT dg.id FROM directory_groups dg WHERE dg.{column} = :group_ref {source} AND dg.deleted_at IS NULL", params):
                if int(row["id"]) not in ids:
                    ids.append(int(row["id"]))
        return ids

    def _ad_group_exists_for_identity_source(
        self,
        *,
        group_ref: str,
        identity_source_id: int | None,
    ) -> bool:
        return bool(self._group_ids_for_ref(group_ref=group_ref, identity_source_id=identity_source_id))

    @staticmethod
    def _member_rows(rows: list[dict[str, Any]], *, with_snapshot: bool) -> list[dict[str, Any]]:
        rows = sorted(rows, key=lambda row: str(row.get("display_name") or row.get("username") or row.get("email") or row.get("identity_id") or "").lower())
        return [
            {
                "identity_id": int(row.get("identity_id") or 0),
                "display_name": row.get("display_name"),
                "username": row.get("username"),
                "email": row.get("email"),
                "upn": row.get("upn"),
                "snapshot_id": (int(row.get("snapshot_id") or 0) or None) if with_snapshot else None,
                "source": "inherited",
            }
            for row in rows
            if int(row.get("identity_id") or 0) > 0
        ]

    def _list_group_members_from_effective_memberships(
        self,
        *,
        group_ref: str,
        identity_source_id: int | None,
    ) -> list[dict[str, Any]]:
        ids = self._group_ids_for_ref(group_ref=group_ref, identity_source_id=identity_source_id)
        if not ids:
            return []
        rows = self._rows(
            """
            SELECT DISTINCT
              i.id AS identity_id,
              i.display_name AS display_name,
              i.username AS username,
              i.email AS email,
              du.upn AS upn,
              dem.snapshot_id AS snapshot_id
            FROM directory_effective_memberships dem
            JOIN directory_groups dg
              ON dg.id = dem.directory_group_id
             AND dg.identity_source_id = dem.identity_source_id
            JOIN directory_users du
              ON du.id = dem.directory_user_id
            JOIN identity_bindings ib
              ON ib.directory_user_id = du.id
             AND ib.deleted_at IS NULL
            JOIN identities i
              ON i.id = ib.identity_id
            LEFT JOIN directory_snapshots ds
              ON ds.id = dem.snapshot_id
            WHERE dem.directory_group_id IN :ids
              AND (dem.snapshot_id IS NULL OR ds.status = 'ACTIVE')
            """,
            {"ids": ids},
            "ids",
        )
        return self._member_rows(rows, with_snapshot=True)

    def _list_group_members_from_directory_group_members(
        self,
        *,
        group_ref: str,
        identity_source_id: int | None,
    ) -> list[dict[str, Any]]:
        ids = self._group_ids_for_ref(group_ref=group_ref, identity_source_id=identity_source_id)
        if not ids:
            return []
        rows = self._rows(
            """
            SELECT DISTINCT
              i.id AS identity_id,
              i.display_name AS display_name,
              i.username AS username,
              i.email AS email,
              du.upn AS upn
            FROM directory_group_members dgm
            JOIN directory_users du
              ON du.id = dgm.directory_user_id
            JOIN identity_bindings ib
              ON ib.directory_user_id = du.id
             AND ib.deleted_at IS NULL
            JOIN identities i
              ON i.id = ib.identity_id
            WHERE dgm.group_id IN :ids
              AND dgm.deleted_at IS NULL
            """,
            {"ids": ids},
            "ids",
        )
        return self._member_rows(rows, with_snapshot=False)

    def _list_group_members_from_active_snapshot_payload(
        self,
        *,
        group_ref: str,
        identity_source_id: int | None,
    ) -> list[dict[str, Any]]:
        """Last resort: the members as the active snapshot keeps them (group and members named by id, DN or login)."""
        ref = str(group_ref or "").strip()
        if not ref:
            return []
        source = "AND ds.identity_source_id = :identity_source_id" if identity_source_id else ""
        params: dict[str, Any] = {"group_ref": ref, "identity_source_id": int(identity_source_id) if identity_source_id else None}
        groups: list[dict[str, Any]] = []
        for column in ("name", "external_id", "dn"):
            groups += self._rows(
                f"""
                SELECT sg.snapshot_id, sg.identity_source_id, sg.external_id, sg.dn, sg.name
                FROM directory_snapshots ds
                JOIN directory_snapshot_groups sg ON sg.snapshot_id = ds.id AND sg.{column} = :group_ref
                WHERE ds.status = 'ACTIVE' {source}
                """,
                params,
            )
        out: list[dict[str, Any]] = []
        seen: set[tuple[int, str]] = set()
        for group in groups:
            snapshot_id = int(group["snapshot_id"])
            # A membership names its group by id, DN or name
            names = [value for value in {group.get("external_id"), group.get("dn"), group.get("name")} if value]
            members = [row["member_external_id"] for row in self._rows(
                """SELECT DISTINCT member_external_id FROM directory_snapshot_memberships
                   WHERE snapshot_id = :snapshot_id AND group_external_id IN :names AND member_type = 'user'""",
                {"snapshot_id": snapshot_id, "names": names}, "names")]
            if not members:
                continue
            users: dict[str, dict[str, Any]] = {}
            for column in ("external_id", "dn", "username", "upn", "email"):
                for user in self._rows(
                    f"""SELECT external_id, dn, username, upn, email, display_name FROM directory_snapshot_users
                        WHERE snapshot_id = :snapshot_id AND {column} IN :members""",
                    {"snapshot_id": snapshot_id, "members": members}, "members"):
                    users.setdefault(str(user.get("external_id") or user.get("dn") or user.get("username")), user)
            if not users:
                continue
            bound = {str(row["external_id"]).lower(): row for row in self._rows(
                """SELECT du.external_id, i.id AS identity_id, i.display_name, i.username, i.email
                   FROM directory_users du
                   JOIN identity_bindings ib ON ib.directory_user_id = du.id AND ib.deleted_at IS NULL
                   JOIN identities i ON i.id = ib.identity_id
                   WHERE du.identity_source_id = :source AND du.external_id IN :ids""",
                {"source": int(group["identity_source_id"]), "ids": [u["external_id"] for u in users.values() if u.get("external_id")] or [""]}, "ids")}
            for user in users.values():
                identity = bound.get(str(user.get("external_id") or "").lower()) or {}
                key = (snapshot_id, str(user.get("external_id") or user.get("dn") or user.get("username")))
                if key in seen:
                    continue
                seen.add(key)
                identity_id = int(identity.get("identity_id") or 0)
                out.append({
                    "identity_id": identity_id if identity_id > 0 else None,
                    "display_name": identity.get("display_name") or user.get("display_name") or user.get("username") or user.get("upn") or user.get("email") or user.get("external_id"),
                    "username": identity.get("username") or user.get("username"),
                    "email": identity.get("email") or user.get("email"),
                    "upn": user.get("upn"),
                    "snapshot_id": snapshot_id,
                    "source": "inherited",
                })
        return sorted(out, key=lambda row: str(row.get("display_name") or "").lower())

    def list_ad_group_members(
        self,
        *,
        storage_root_id: int,
        group_ref: str,
    ) -> tuple[list[dict[str, Any]], int | None, str]:
        root_row = self._one_dict(
            """
            SELECT se.identity_source_id
            FROM storage_roots sr
            JOIN storage_endpoints se ON se.id = sr.storage_endpoint_id
            WHERE sr.id = :storage_root_id
            LIMIT 1
            """,
            {"storage_root_id": int(storage_root_id)},
        )

        identity_source_id = int((root_row or {}).get("identity_source_id") or 0) or None
        active_snapshot_id = self._active_snapshot_id_for_source(identity_source_id=identity_source_id)

        rows = self._list_group_members_from_effective_memberships(
            group_ref=group_ref,
            identity_source_id=identity_source_id,
        )
        source = "inherited"

        if not rows:
            rows = self._list_group_members_from_directory_group_members(
                group_ref=group_ref,
                identity_source_id=identity_source_id,
            )
            source = "inherited"

        if not rows:
            rows = self._list_group_members_from_active_snapshot_payload(
                group_ref=group_ref,
                identity_source_id=identity_source_id,
            )
            source = "inherited"

        deduped = self._dedupe_group_member_rows(rows)
        return deduped, active_snapshot_id, source

    def project_ad_groups(
        self,
        *,
        storage_root_id: int,
        include_members: bool = False,
        include_expected: bool = False,
    ) -> list[dict[str, Any]]:
        """AD groups of a storage root for the UI.

        Created groups come from storage_root_access_profiles; with include_expected, levels
        without a group yet are shown with the name the naming policy will give them.
        """
        root_row = self._one_dict(
            """
            SELECT
              sr.id AS storage_root_id,
              sr.root_path AS root_path,
              sr.storage_endpoint_id AS storage_endpoint_id,
              se.zone_id AS zone_id,
              se.identity_source_id AS identity_source_id,
              z.code AS zone_code
            FROM storage_roots sr
            JOIN storage_endpoints se ON se.id = sr.storage_endpoint_id
            LEFT JOIN zones z ON z.id = se.zone_id
            WHERE sr.id = :storage_root_id
            LIMIT 1
            """,
            {"storage_root_id": int(storage_root_id)},
        )
        if root_row is None:
            return []

        identity_source_id = int(root_row.get("identity_source_id") or 0) or None
        acl_index = self._acl_principal_index(int(storage_root_id))

        def _entry(*, group_name: str, level: str, status: str, created: bool, expected_only: bool, row: dict) -> dict:
            members, active_snapshot_id, members_source = self.list_ad_group_members(
                storage_root_id=int(storage_root_id),
                group_ref=group_name,
            )
            return {
                "group_name": group_name,
                "access_level": level,
                "profile_id": int(row.get("id") or 0) or None,
                "profile_status": status,
                "error_message": str(row.get("error_message") or "").strip() or None,
                "correlation_id": row.get("correlation_id"),
                "group_external_id": str(row.get("group_external_id") or "").strip() or None,
                "is_created": created,
                "expected_only": expected_only,
                "members_count": len(members),
                "active_snapshot_id": active_snapshot_id,
                "members_source": members_source,
                "members": members if include_members else None,
                **self._acl_alignment_for_group(group_name, acl_index),
            }

        out: list[dict[str, Any]] = []
        present_levels: set[str] = set()
        for row in self.list_access_groups(storage_root_id=int(storage_root_id)):
            group_name = str(row.get("group_name") or "").strip()
            level = str(row.get("access_level_code") or "").upper()
            if not group_name or level not in ACCESS_LEVELS:
                continue
            present_levels.add(level)
            status_value = str(row.get("status") or "PENDING").upper()
            created = status_value == "SUCCEEDED" or (
                status_value != "FAILED"
                and self._ad_group_exists_for_identity_source(group_ref=group_name, identity_source_id=identity_source_id)
            )
            out.append(_entry(group_name=group_name, level=level, status=status_value, created=created, expected_only=False, row=row))

        if include_expected:
            for level in ACCESS_LEVELS:
                if level in present_levels:
                    continue
                expected_group_name = resolve_storage_root_group_name(
                    self.db,
                    storage_root_id=int(storage_root_id),
                    access_level=level,
                )
                if not expected_group_name:
                    continue
                created = self._ad_group_exists_for_identity_source(
                    group_ref=expected_group_name,
                    identity_source_id=identity_source_id,
                )
                out.append(
                    _entry(
                        group_name=expected_group_name,
                        level=level,
                        status="SUCCEEDED" if created else "NOT_CREATED",
                        created=created,
                        expected_only=True,
                        row={},
                    )
                )

        out.sort(key=lambda item: (str(item.get("access_level") or ""), str(item.get("group_name") or "").lower()))
        return out
