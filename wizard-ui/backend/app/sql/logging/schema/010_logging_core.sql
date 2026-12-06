-- Audit trail of BornToShare (its own database)
-- PostgreSQL 17. Idempotent: make deploy applies it again (IF NOT EXISTS, CREATE OR REPLACE, triggers
-- dropped then created, foreign keys added once).

CREATE EXTENSION IF NOT EXISTS citext;

CREATE TABLE IF NOT EXISTS "audit_event" (
  "id" BYTEA NOT NULL,
  "event_time" TIMESTAMP(6) NOT NULL,
  "actor_type" CITEXT NOT NULL,
  "actor_id" CITEXT,
  "action" CITEXT NOT NULL,
  "entity_type" CITEXT,
  "entity_id" CITEXT,
  "zone_id" BIGINT,
  "root_id" BIGINT,
  "endpoint_id" BIGINT,
  "result" CITEXT NOT NULL DEFAULT 'success',
  "severity" CITEXT NOT NULL DEFAULT 'info',
  "correlation_id" CITEXT,
  "source_service" CITEXT NOT NULL DEFAULT 'unknown',
  "metadata_json" TEXT,
  "hash_prev" CITEXT,
  "hash_current" CITEXT NOT NULL,
  PRIMARY KEY ("id")
);

-- Unique keys (the ON CONFLICT targets of the services)


-- Foreign keys
