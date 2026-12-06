-- Effective naming policy read-models (V1 strict)

/* Effective naming policy read-models (V1 strict) */
CREATE OR REPLACE VIEW v_naming_policy_effective_zone AS
SELECT
  z.id AS zone_id,
  z.code AS zone_code,
  COALESCE(oz.override_enabled, 0) AS override_enabled,
  COALESCE(oz.group_prefix, g.group_prefix) AS group_prefix,
  COALESCE(oz.template, g.template) AS template,
  COALESCE(oz.normalize_uppercase, g.normalize_uppercase) AS normalize_uppercase,
  COALESCE(oz.max_sam_length, g.max_sam_length) AS max_sam_length,
  COALESCE(oz.replace_map_json, g.replace_map_json) AS replace_map_json,
  COALESCE(oz.rootcode_strategy, g.rootcode_strategy) AS rootcode_strategy,
  CASE
    WHEN NOT oz.scope_id IS NULL AND COALESCE(oz.override_enabled, 0) = 1
    THEN 'zone'
    ELSE 'global'
  END AS resolved_from_scope,
  COALESCE(oz.updated_at, g.updated_at) AS updated_at
FROM zones AS z
JOIN naming_policies AS g
  ON g.scope_type = 'global' AND g.scope_id = 0
LEFT JOIN naming_policies AS oz
  ON oz.scope_type = 'zone' AND oz.scope_id = z.id;
