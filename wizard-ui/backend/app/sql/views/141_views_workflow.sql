-- views/141_views_workflow.sql
-- Vues UI pour écran Requests
-- IMPORTANT: requiert tables core:
-- identities (id, display_name, type, source_id, external_id)
-- storage_roots (id, name) ; zones (id, name)

/* views/141_views_workflow.sql */
/* Vues UI pour écran Requests */
/* IMPORTANT: requiert tables core: */
/* identities (id, display_name, type, source_id, external_id) */
/* storage_roots (id, name) ; zones (id, name) */
CREATE OR REPLACE VIEW v_access_requests AS
SELECT
  ar.id AS request_id,
  ar.code AS request_code,
  ar.justification AS justification,
  ar.decision_comment AS decision_comment,
  COALESCE(
    (CAST(ar.requested_principal_json AS JSONB) ->> 'display_name'),
    (CAST(ar.requested_principal_json AS JSONB) ->> 'username'),
    req.display_name,
    'Unknown'
  ) AS requested_for_display,
  ar.status AS status,
  ar.status AS status_label,
  ar.created_at AS created_at,
  ar.updated_at AS updated_at,
  COALESCE(ari.target_type, 'storage_root') AS scope_type,
  COALESCE(
    sr.name,
    '/' || COALESCE(ari.target_type, 'resource') || '/' || COALESCE(ari.target_id, 0)
  ) AS scope_display,
  sr.id AS storage_root_id,
  sr.storage_endpoint_id AS storage_endpoint_id,
  sr.name AS storage_root_name,
  sr.root_path AS target_path,
  COALESCE(ari.permission, 'read') AS access_profile_name,
  ari.expires_at AS expires_at,
  (CAST(ar.requested_principal_json AS JSONB) ->> 'type') AS requested_principal_type,
  (CAST(ar.requested_principal_json AS JSONB) ->> 'dn') AS requested_principal_dn,
  (CAST(ar.requested_principal_json AS JSONB) ->> 'external_id') AS requested_principal_external_id,
  (
    SELECT
      e.status
    FROM access_request_item_executions AS e
    WHERE
      e.access_request_id = ar.id
    ORDER BY
      e.id DESC NULLS LAST
    LIMIT 1
  ) AS latest_execution_status,
  (
    SELECT
      CAST(e.id AS VARCHAR(64))
    FROM access_request_item_executions AS e
    WHERE
      e.access_request_id = ar.id
    ORDER BY
      e.id DESC NULLS LAST
    LIMIT 1
  ) AS latest_execution_job_id,
  0 AS impact_direct_users_count,
  0 AS impact_snapshot_users_count,
  NULL AS impact_snapshot_taken_at
FROM access_requests AS ar
LEFT JOIN identities AS req
  ON req.id = ar.requester_identity_id
LEFT JOIN access_request_items AS ari
  ON ari.id = (
    SELECT
      x.id
    FROM access_request_items AS x
    WHERE
      x.access_request_id = ar.id
    ORDER BY
      x.id ASC NULLS FIRST
    LIMIT 1
  )
LEFT JOIN storage_roots AS sr
  ON (
    LOWER(COALESCE(ari.target_type, '')) = 'storage_root' AND sr.id = ari.target_id
  );

CREATE OR REPLACE VIEW v_access_request_timeline AS
SELECT
  ar.id AS request_id,
  CAST('submit' AS VARCHAR(255)) AS event_type,
  (
    COALESCE(req.display_name, 'Unknown')
  ) AS actor_display,
  (
    ar.justification
  ) AS message,
  ar.created_at AS created_at
FROM access_requests AS ar
LEFT JOIN identities AS req
  ON req.id = ar.requester_identity_id
UNION ALL
SELECT
  e.access_request_id AS request_id,
  (
    CASE
      WHEN UPPER(COALESCE(e.status, '')) IN ('DONE')
      THEN 'enforce'
      WHEN UPPER(COALESCE(e.status, '')) IN ('FAILED')
      THEN 'enforce_failed'
      ELSE 'provision'
    END
  ) AS event_type,
  CAST('system' AS VARCHAR(255)) AS actor_display,
  (
    COALESCE(
      e.error_message,
      'execution=' || COALESCE(CAST(e.id AS VARCHAR(64)), 'n/a') || ' status=' || e.status
    )
  ) AS message,
  COALESCE(e.finished_at, e.started_at, e.created_at) AS created_at
FROM access_request_item_executions AS e;

CREATE OR REPLACE VIEW v_access_request_provisioning AS
SELECT
  e.id AS execution_id,
  e.access_request_id,
  e.access_request_item_id,
  e.status,
  CAST(e.id AS VARCHAR(64)) AS job_id,
  NULL AS poll_url,
  e.error_message,
  e.started_at,
  e.finished_at,
  e.created_at,
  e.updated_at
FROM access_request_item_executions AS e;
