-- Recorded action distribution for a synthetic build, using summary rows.
-- Parameters: @start_date DATE, @build_sha STRING. Scans up to seven dates.
SELECT
  kind,
  COUNT(*) AS matches_with_action,
  SUM(action_count) AS recorded_actions
FROM `telemetry_preview.action_kinds`
WHERE ingest_date >= @start_date
  AND ingest_date < DATE_ADD(@start_date, INTERVAL 7 DAY)
  AND provenance = 'synthetic'
  AND build_sha = @build_sha
GROUP BY kind
ORDER BY recorded_actions DESC, kind;
