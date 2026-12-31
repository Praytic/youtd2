-- Inspect checkpoint hashes from one synthetic match on its ingestion date.
-- Parameters: @ingest_date DATE, @build_sha STRING, @match_id STRING.
SELECT tick, state_sha256
FROM `telemetry_preview.checkpoints`
WHERE ingest_date = @ingest_date
  AND provenance = 'synthetic'
  AND build_sha = @build_sha
  AND match_id = @match_id
ORDER BY tick;
