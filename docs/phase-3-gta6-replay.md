# Phase 3 — GTA VI, collected and classified

The second release through the whole pipeline: YouTube and Bluesky,
collected for the launch period, classified by the same model as Clair
Obscur and promoted into the shared `events` table
([ADR 0006](adr/0006-releases-share-one-dataset.md)).

Date: 2026-12-05. Commit: `ca7a906`. Build: `a87c808e`.

---

## Result

| | |
|---|---|
| Records replayed | **444,211** — 200,710 Bluesky + 243,501 YouTube |
| Rows in `events` (`release = 'gta6'`) | 444,211 — one per `id` |
| Missing ids (coverage check) | 0 |
| Rows without sentiment | 0 |
| `model_version` values | **1** — `xlmr-sent-v2.1`, the Clair Obscur model |
| Reproducibility fingerprint (gta6) | `-4015054071337229619256` |
| Clair Obscur fingerprint, re-checked in the same run | `1362546813658964988819` — unchanged |
| Wall clock | 4h12m: replicas up 22 min, classification 3h41m (~33 records/s) |

The replay deployed its own serving replicas (`_DEPLOY_MODEL`: one
`n2-standard-8` and one `n2d-standard-8`, 50% traffic each) and took them
down after the drain; the Endpoint was empty when the build finished.

## What was collected

| Source | Window | How |
|---|---|---|
| Bluesky | 2026-11-16 → 2026-12-05 | Search for `"GTA 6"`, `GTA6`, `"GTA VI"`, `"Grand Theft Auto VI"`, one-hour slices, no slice hit the page cap; then live, every 15 minutes |
| YouTube | 2026-10-12 → 2026-12-04 | Nine launch-period videos (launch trailer, *Out Now*, IGN and GameSpot reviews, review-bombing reactions), every comment tagged by its own date |

Two official trailers are curated but not collected: their comment
counts (hundreds of thousands each) would cost more than a day's YouTube
quota on their own.

## Sentiment by source

| release | source | records | positive | negative | net |
|---|---|---|---|---|---|
| clair_obscur | steam | 251,639 | 77.3% | 6.2% | 0.710 |
| clair_obscur | youtube | 12,254 | 48.4% | 18.7% | 0.296 |
| gta6 | bluesky | 200,710 | 37.7% | 16.7% | 0.210 |
| gta6 | youtube | 243,501 | 43.1% | 13.6% | 0.295 |

YouTube lands at almost exactly the same net for both games (0.296 vs
0.295). The gap between the releases is the second source: Steam reviews
are written by buyers, Bluesky posts by anyone talking about the game.
Neither GTA VI source carries an author verdict like Steam's `voted_up`,
so there is no independent check of the model for this release beyond the
hand-labelled gold set.

## Sentiment across the launch

| event | records | net | Bluesky net | YouTube net |
|---|---|---|---|---|
| `launch_trailer` (2026-10-15) | 109,054 | **0.411** | — | 0.411 |
| `review_embargo` (2026-11-18, Metascore 99) | 28,407 | 0.235 | 0.167 | 0.364 |
| `launch` (2026-11-19) | 43,875 | 0.228 | 0.206 | 0.286 |
| `user_review_bombing` (2026-11-20) | 120,349 | **0.133** | 0.205 | **0.045** |
| `general` | 142,526 | 0.257 | 0.226 | 0.302 |

The trailer is the high point; the review-bombing window is the low one,
and almost all of the drop is YouTube (0.045, near neutral) — the
reaction videos about the bombing collect the argument. Bluesky barely
moves (0.17–0.23 throughout). The same shape as Clair Obscur's awards
controversy: one platform swings with the controversy, the other does
not, and a single-source study would report whichever it collected.

## What it cost, and what went wrong on the way

About 4.2 hours of two serving replicas and the Dataflow workers — well
inside the 100 PLN budget set for the run.

- A first YouTube run read every curated video, Trailer 1 included, and
  spent 40 minutes and much of the day's quota on comments outside its
  window. `YOUTUBE_VIDEO_IDS` now narrows a run.
- The first replay with `_DEPLOY_MODEL` failed creating a Python venv in
  the build image, before deploying anything. `serve.sh` now installs the
  missing package.
- A 12-day-old pending Terraform apply was approved by mistake, re-applied
  an old commit and destroyed the Bluesky job, its schedule and secret,
  and dropped the `release` column. Main was applied again, the column
  refilled from the archive (the Clair Obscur fingerprint above proves no
  row changed), and the approval procedure in `terraform/envs/dev/README.md`
  now selects the build by commit.

## Reproduce

```bash
gcloud builds triggers run co-replay-dev --region=europe-central2 --branch=main \
  --substitutions=_MODEL=vertex,_RELEASE=gta6,_MAX_WORKERS=4,\
_DEPLOY_MODEL=projects/pop-vibe-check/locations/europe-central2/models/406814904230608896,\
_VERTEX_MODEL_VERSION=xlmr-sent-v2.1
```

Live Bluesky collection keeps adding records to the archive, so a later
replay (after a `RUN_LOAD`) covers more rows. The newest record in this
run was created 2026-12-05 09:44:34 UTC; `_WINDOW_TO=2026-12-05T09:45:00Z`
bounds a replay to the same period. It can still differ by a handful of
posts: the run that backfilled the outage (written 10:xx, window from
09:15) may have found posts in that quarter-hour the live runs had not
yet seen, and those were staged after this replay's load.
