-- Did every staged record make it through the pipeline?
--
-- Run before promoting. The publisher finishing means "all published",
-- not "all processed": Pub/Sub delivery and Beam's own lag trail the
-- publisher by seconds to minutes, so promoting too early silently
-- truncates the tail of a replay. When landed equals staged, the replay
-- has fully drained.
--
-- Placeholders are substituted by dataflow/promote.sh from terraform
-- output.
-- One line per release: releases share these tables (docs/adr/0006), and
-- a replay covers one of them, so the other's ids are not "missing".
WITH
  staged AS (
    SELECT release, COUNT(DISTINCT id) AS staged_ids
    FROM `${RAW_STAGING_TABLE}`
    GROUP BY release
  ),
  landed AS (
    SELECT release, COUNT(DISTINCT id) AS landed_ids, COUNT(*) AS landed_rows
    FROM `${EVENTS_LANDING_TABLE}`
    GROUP BY release
  )
SELECT
  release,
  IFNULL(staged_ids, 0)                          AS staged_ids,
  IFNULL(landed_ids, 0)                          AS landed_ids,
  IFNULL(landed_rows, 0)                         AS landed_rows,
  IFNULL(staged_ids, 0) - IFNULL(landed_ids, 0)  AS missing_ids
FROM staged
FULL OUTER JOIN landed USING (release)
ORDER BY release
