-- What a new installation starts with: the roles, the global naming rule, the components checked by the health check,
-- the scheduled tasks, and the automatic tags with their policies. Idempotent: a row already there is left as it is
-- (changed or switched off by an administrator).

INSERT INTO roles (code, label, description) VALUES
  ('user', 'User', 'Standard application access within BornToShare'),
  ('platform_admin', 'Platform administrator', 'Full administrative access within BornToShare')
ON CONFLICT (code) DO UPDATE SET label = EXCLUDED.label, description = EXCLUDED.description;

-- The global rule (the zone view joins it)
INSERT INTO naming_policies (scope_type, scope_id, override_enabled, group_prefix, template, normalize_uppercase, max_sam_length, rootcode_strategy)
VALUES ('global', 0, 1, 'B2S', '{PREFIX}_{ROOTCODE}_{PERM}', 1, 64, 'BASENAME')
ON CONFLICT DO NOTHING;

-- Redis replaced by Valkey: the built-in component of an older installation goes, with its last result
DELETE FROM infra_services WHERE component_key = 'redis' AND is_builtin = 1;
DELETE FROM infra_component_status WHERE component = 'service:redis';

INSERT INTO infra_services (component_key, label, category, check_kind, target, is_builtin) VALUES
  ('web', 'Web interface', 'web', 'http', 'http://frontend-service:3000/login', 1),
  ('auth', 'Authentication service', 'service', 'http', 'http://auth-service:8000/health', 1),
  ('core', 'Core service', 'service', 'http', 'http://core-service:8000/health', 1),
  ('valkey', 'Job queue (Valkey)', 'queue', 'tcp', 'valkey:6379', 1)
ON CONFLICT DO NOTHING;

INSERT INTO infra_schedules (task, is_enabled, interval_minutes, options_json, next_run_at) VALUES
  ('health_check', 1, 5, NULL, NULL),
  ('data_sync', 1, 360, '{"snapshots": true, "shares": true, "acl_drift": true}', LOCALTIMESTAMP + INTERVAL '360 minutes'),
  ('access_expiry', 1, 15, NULL, NULL),
  ('dfs_read', 1, 360, NULL, NULL),
  ('policies', 1, 15, NULL, NULL)
ON CONFLICT DO NOTHING;

-- Automatic tags: smart policies (Politiques) that put a tag on the folders matching a condition and remove it when
-- they no longer match (action remove_tag). Created once, then theirs to change or switch off: a policy or a tag of
-- the same name is left as it is.
INSERT INTO tags (name, color, family)
SELECT seed.name, seed.color, 'Automatique'
FROM (VALUES
  ('Mots de passe', '#dc2626'),
  ('Clés et jetons', '#b91c1c'),
  ('Données personnelles', '#9333ea'),
  ('Données bancaires', '#7c3aed'),
  ('Fichiers à risque', '#d97706'),
  ('Ressources humaines', '#16a34a'),
  ('Finance', '#2563eb'),
  ('Juridique', '#b45309')
) AS seed (name, color)
WHERE NOT EXISTS (SELECT 1 FROM tags t WHERE t.name = seed.name AND t.deleted_at IS NULL);

INSERT INTO governance_policies (name, description, enabled, condition_query, actions_json, created_by, updated_by)
SELECT seed.name, seed.description, 1, seed.query,
       json_build_object('add_tag', (SELECT t.id FROM tags t WHERE t.name = seed.tag AND t.deleted_at IS NULL ORDER BY t.id LIMIT 1),
                         'remove_tag', TRUE, 'alert', NULL, 'notify_guardians', FALSE, 'jobs', NULL)::text,
       'BornToShare', 'BornToShare'
FROM (VALUES
  ('Tag automatique · Mots de passe', 'Dossiers où l''analyse a trouvé des mots de passe, des fichiers ou des coffres de mots de passe.',
   'est:mot-de-passe', 'Mots de passe'),
  ('Tag automatique · Clés et jetons', 'Dossiers où l''analyse a trouvé des clés privées, des clés d''API ou des jetons.',
   'est:cle-ou-jeton', 'Clés et jetons'),
  ('Tag automatique · Données personnelles', 'Dossiers où l''analyse a trouvé des numéros de sécurité sociale (vérifiés par leur clé).',
   'est:donnees-personnelles', 'Données personnelles'),
  ('Tag automatique · Données bancaires', 'Dossiers où l''analyse a trouvé des IBAN ou des numéros de carte (vérifiés par leur clé).',
   'est:bancaire', 'Données bancaires'),
  ('Tag automatique · Fichiers à risque', 'Dossiers qui contiennent des sauvegardes ou bases de données, des boîtes mail ou des programmes.',
   'est:fichiers-a-risque', 'Fichiers à risque'),
  ('Tag automatique · Ressources humaines', 'Dossiers dont le chemin contient le mot RH.', 'chemin:rh', 'Ressources humaines'),
  ('Tag automatique · Finance', 'Dossiers dont le chemin contient le mot Finance.', 'chemin:finance', 'Finance'),
  ('Tag automatique · Juridique', 'Dossiers dont le chemin contient le mot Juridique.', 'chemin:juridique', 'Juridique')
) AS seed (name, description, query, tag)
WHERE NOT EXISTS (SELECT 1 FROM governance_policies p WHERE p.name = seed.name);
