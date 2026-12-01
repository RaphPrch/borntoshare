-- ============================================================
-- BornToShare — Views BASE (tables only)
-- ============================================================
-- ============================================================
-- Zones
-- ============================================================
-- Capsules views removed in V1 contract

/* ============================================================ */
/* BornToShare — Views BASE (tables only) */
/* ============================================================ */
/* ============================================================ */
/* Zones */
/* ============================================================ */
CREATE OR REPLACE VIEW v_zones AS
SELECT
  z.id AS id,
  z.name AS name,
  z.code AS code,
  1 AS is_active,
  (
    SELECT
      COUNT(*)
    FROM storage_endpoints AS se
    WHERE
      se.zone_id = z.id
  ) AS storage_endpoints_count,
  (
    SELECT
      COUNT(*)
    FROM storage_roots AS sr
    JOIN storage_endpoints AS se
      ON se.id = sr.storage_endpoint_id
    WHERE
      se.zone_id = z.id
  ) AS storage_roots_count
FROM zones AS z;

/* Capsules views removed in V1 contract */;
