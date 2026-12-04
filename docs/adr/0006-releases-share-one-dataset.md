# ADR 0006 — Releases share one dataset, told apart by a `release` column

- **Status:** Accepted
- **Date:** 2026-12-04
- **Supersedes:** the "one BigQuery dataset per release" decision recorded
  in `docs/phase-3-plan.md` on 2026-11-22, before any second-release data
  was collected
- **Affects:** every table's schema, the raw archive layout, the replay
  publisher, the Dataflow row builder, every reporting view, how jobs are
  pointed at a release

## Context

A second release, GTA VI, joins Clair Obscur. The first plan gave each
release its own Terraform composition (`name_prefix`) and so its own
bucket, datasets, jobs and CI. That keeps every view unchanged, but it
duplicates the whole environment per game and makes comparing two games a
cross-dataset query. The team chose comparison: both games in the same
tables.

Event tags are not unique across releases — both games have `launch`.
Everything that groups by `event_tag` would silently merge the two.

## Decision

**All releases live in one environment's tables. Every record carries a
`release` column**: the name of its config directory under
`collectors/config/` (`clair_obscur`, `gta6`).

- **Schema.** `release STRING NULLABLE`, appended as the last column of
  `raw_landing`, `raw_staging`, `events_landing`, `events` and the perf
  copies. Last, because a trailing column is an in-place change; NULLABLE,
  because a column added to a populated table cannot be REQUIRED.
- **Collectors** stamp it from `RELEASE` (`build_record`), validated
  against the config directories.
- **Raw archive** objects are written under
  `{release}/{source}/{event_id}/YYYY/MM/DD/HH/`, so one game's archive can
  be inspected or removed on its own. Objects written before this sit at
  `{source}/...` and are all Clair Obscur.
- **Staging.** The publisher's landing → staging MERGE fills a missing
  `release` with `clair_obscur`. That is a fact about the archive, not a
  guess: every object without the field predates the second release. It
  keeps staging deterministic — a fresh environment loading the same
  archive arrives at the same values — and a second MATCHED clause fills
  rows staged before the column existed.
- **Replay is always one release.** The publisher filters on its `RELEASE`
  (`AND release = @release`). Two lifecycles years apart through one time
  compression would mean nothing, and an `EVENT_ID` filter alone can match
  both games.
- **Reporting views** carry `release` as their leading dimension and group
  by it; `v_sentiment_by_period` builds its calendar per release so one
  game is not padded with the other's years.
- **Jobs.** `RELEASE` on each Cloud Run Job is a default
  (`clair_obscur`); an execution for another game overrides it. The
  Bluesky job, whose queries name one game, has its own default
  (`bluesky_release = "gta6"`).

## Consequences

- One salt and one `author_hash` space across releases: the same person
  commenting on both games hashes the same. That enables cross-release
  author overlap as an analysis, and is no weaker than before — the hash
  is the same salted SHA-256 either way.
- `name_prefix` no longer names a release. The environment keeps `co` —
  renaming it would replace every resource — and `co_analytics_dev` holds
  both games. The prefix is now just the environment's name.
- Rows promoted into `events` before the column existed are NULL there
  until filled once by
  `UPDATE events SET release = 'clair_obscur' WHERE release IS NULL`
  (and the same on `events_landing`); any later replay carries the value
  from staging anyway.
- Looker Studio charts need a `release` filter or breakdown, or they mix
  games.
- Clustering stays `(source, event_tag)`: at this volume adding `release`
  buys nothing, and changing a populated table's clustering is not worth
  the risk.

## Alternatives considered

- **A composition per release** (the 2026-11-22 plan). Simplest views,
  but duplicates buckets, jobs, CI and alerting per game, and makes
  comparison a cross-dataset query.
- **Release-prefixed event tags** (`gta6/launch`) with no new column.
  No schema change, but it overloads one field with two meanings and
  every "which game" question becomes string parsing.
