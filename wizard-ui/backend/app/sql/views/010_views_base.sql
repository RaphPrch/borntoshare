-- ============================================================
-- BornToShare — Views BASE (tables only)
-- ============================================================
-- ============================================================
-- Zones
-- ============================================================
-- Capsules views removed in V1 contract

-- Every view is dropped, then the packs of views create them again, in order (make deploy replays them in one
-- transaction): a changed definition, or column types changed by a restore, never block CREATE VIEW
DO $$ DECLARE v record; BEGIN
  FOR v IN SELECT viewname FROM pg_views WHERE schemaname = 'public' LOOP
    EXECUTE format('DROP VIEW IF EXISTS %I CASCADE', v.viewname);
  END LOOP;
END $$;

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
