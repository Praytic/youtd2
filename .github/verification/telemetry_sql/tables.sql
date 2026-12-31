-- GoogleSQL (BigQuery Standard SQL) reference for a selected telemetry_preview dataset.
-- The local pilot does not execute this script.
-- All dates are first-ingestion UTC dates. Retried content retains its first date.
-- The ingest boundary owns global match_id uniqueness and atomic projection.
-- Logical keys are match_id; (match_id, tick, action_index);
-- (match_id, tick); (match_id, seat); and (match_id, kind), respectively.
-- Per-wave rows require an explicit wave observation in a later contract.

CREATE TABLE IF NOT EXISTS `telemetry_preview.matches` (
  ingest_date DATE NOT NULL,
  match_id STRING NOT NULL,
  provenance STRING NOT NULL,
  build_sha STRING NOT NULL,
  schema_version INT64 NOT NULL,
  asset_sha256 STRING NOT NULL,
  seed INT64 NOT NULL,
  tick_hz INT64 NOT NULL,
  turn_length INT64 NOT NULL,
  last_tick INT64 NOT NULL,
  complete BOOL NOT NULL,
  action_count INT64 NOT NULL,
  checkpoint_count INT64 NOT NULL,
  normalized_wire_bytes INT64 NOT NULL,
  content_sha256 STRING NOT NULL
)
PARTITION BY ingest_date
CLUSTER BY build_sha, match_id
OPTIONS (require_partition_filter = TRUE);

CREATE TABLE IF NOT EXISTS `telemetry_preview.actions` (
  ingest_date DATE NOT NULL,
  match_id STRING NOT NULL,
  provenance STRING NOT NULL,
  build_sha STRING NOT NULL,
  tick INT64 NOT NULL,
  action_index INT64 NOT NULL,
  seat INT64 NOT NULL,
  kind STRING NOT NULL,
  builder_id INT64,
  wisdom_ids ARRAY<INT64>
)
PARTITION BY ingest_date
CLUSTER BY build_sha, match_id, kind
OPTIONS (require_partition_filter = TRUE);

CREATE TABLE IF NOT EXISTS `telemetry_preview.checkpoints` (
  ingest_date DATE NOT NULL,
  match_id STRING NOT NULL,
  provenance STRING NOT NULL,
  build_sha STRING NOT NULL,
  tick INT64 NOT NULL,
  state_sha256 STRING NOT NULL
)
PARTITION BY ingest_date
CLUSTER BY build_sha, match_id
OPTIONS (require_partition_filter = TRUE);

CREATE TABLE IF NOT EXISTS `telemetry_preview.seats` (
  ingest_date DATE NOT NULL,
  match_id STRING NOT NULL,
  provenance STRING NOT NULL,
  build_sha STRING NOT NULL,
  seat INT64 NOT NULL,
  action_count INT64 NOT NULL,
  first_action_tick INT64,
  last_action_tick INT64
)
PARTITION BY ingest_date
CLUSTER BY build_sha, match_id
OPTIONS (require_partition_filter = TRUE);

CREATE TABLE IF NOT EXISTS `telemetry_preview.action_kinds` (
  ingest_date DATE NOT NULL,
  match_id STRING NOT NULL,
  provenance STRING NOT NULL,
  build_sha STRING NOT NULL,
  kind STRING NOT NULL,
  action_count INT64 NOT NULL
)
PARTITION BY ingest_date
CLUSTER BY build_sha, match_id, kind
OPTIONS (require_partition_filter = TRUE);
