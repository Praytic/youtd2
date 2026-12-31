-- Synthetic match and recorded-checkpoint coverage for a build.
-- Parameters: @start_date DATE, @build_sha STRING. Scans up to seven dates.
SELECT
  ingest_date,
  COUNT(*) AS synthetic_matches,
  COUNTIF(complete) AS complete_matches,
  SUM(action_count) AS recorded_actions,
  SUM(checkpoint_count) AS recorded_checkpoints,
  SUM(normalized_wire_bytes) AS normalized_wire_bytes
FROM `telemetry_preview.matches`
WHERE ingest_date >= @start_date
  AND ingest_date < DATE_ADD(@start_date, INTERVAL 7 DAY)
  AND provenance = 'synthetic'
  AND build_sha = @build_sha
GROUP BY ingest_date
ORDER BY ingest_date;
