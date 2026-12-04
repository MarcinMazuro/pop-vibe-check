# ----------------------------------------------------------------------------
# Analytics dataset.
#
# Owns the dataset container, the raw_landing / raw_staging tables the
# replay publisher uses, and the events_landing / events tables the
# Dataflow streaming pipeline writes and dedups into. Looker Studio
# authorized views land with the analytics PR.
#
# Location is the project region (europe-central2), not a multi-region —
# multi-region BigQuery is explicitly out of scope for the thesis.
#
# Dataset IDs in BigQuery must match ^[A-Za-z0-9_]+$ (no hyphens). The
# release prefix uses hyphens elsewhere in the project, so we replace
# them with underscores for this resource only.
# ----------------------------------------------------------------------------
locals {
  dataset_id = "${replace(var.name_prefix, "-", "_")}_analytics_${var.env}"

  # Raw record fields — the collector output shape, mirroring
  # collectors.common.records.build_record. Only the replay-critical
  # fields are REQUIRED; the rest stay NULLABLE so a load never fails on
  # genuinely optional data (parent_id and language are nullable by
  # design, text can be empty). BigQuery's JSON loader parses the
  # collectors' ISO 8601 "...Z" strings into TIMESTAMP natively, so no
  # transform step sits between GCS and the tables.
  #
  # Held as a list (not a pre-encoded string) so events_schema below can
  # extend it instead of re-declaring eleven fields that would then be
  # free to drift out of sync with raw_landing / raw_staging.
  raw_fields = [
    {
      name        = "id"
      type        = "STRING"
      mode        = "REQUIRED"
      description = "Source-prefixed unique id, e.g. 'youtube:Ugx...' or 'reddit:t3_...'."
    },
    {
      name        = "source"
      type        = "STRING"
      mode        = "REQUIRED"
      description = "Origin platform: 'youtube', 'steam' or 'bluesky' ('reddit' was never collected - API access refused)."
    },
    {
      name        = "parent_id"
      type        = "STRING"
      mode        = "NULLABLE"
      description = "Parent id for replies; NULL for top-level items."
    },
    {
      name        = "created_utc"
      type        = "TIMESTAMP"
      mode        = "REQUIRED"
      description = "Author-side creation time — the replay clock."
    },
    {
      name        = "collected_at"
      type        = "TIMESTAMP"
      mode        = "NULLABLE"
      description = "Collector run time; dedup tiebreaker (latest wins)."
    },
    {
      name        = "author_hash"
      type        = "STRING"
      mode        = "NULLABLE"
      description = "16-char salted author hash; raw handles never stored."
    },
    {
      name        = "text"
      type        = "STRING"
      mode        = "NULLABLE"
      description = "Post or comment body."
    },
    {
      name        = "language"
      type        = "STRING"
      mode        = "NULLABLE"
      description = "Best-effort two-letter language code."
    },
    {
      name        = "score"
      type        = "INT64"
      mode        = "NULLABLE"
      description = "Reddit upvotes or YouTube like count."
    },
    {
      name        = "context_id"
      type        = "STRING"
      mode        = "NULLABLE"
      description = "Subreddit name (without r/) or YouTube video id."
    },
    {
      name        = "event_tag"
      type        = "STRING"
      mode        = "NULLABLE"
      description = "Lifecycle event id the collection run targeted."
    },
    {
      name        = "voted_up"
      type        = "BOOLEAN"
      mode        = "NULLABLE"
      description = "The author's own thumbs up/down, where the source has one. Steam reviews do; YouTube comments do not and leave it NULL. A weak sentiment label straight from the author, used to evaluate the classifier at scale."
    },
  ]

  # Which release (game) a record is about. Several releases share these
  # tables, and their event tags overlap (both have 'launch'), so every
  # per-event aggregate groups by release first.
  #
  # Appended as the LAST column of every table, never spliced in among the
  # raw fields: adding a trailing column is an in-place schema change,
  # while a column in the middle risks the table being replaced. NULLABLE
  # because a column added to a populated table cannot be REQUIRED; the
  # publisher's staging MERGE fills it for archive objects written before
  # it existed (all Clair Obscur), so it is never NULL past raw_landing.
  release_field = {
    name        = "release"
    type        = "STRING"
    mode        = "NULLABLE"
    description = "Release (game) the record is about: a directory name under collectors/config/, e.g. 'clair_obscur' or 'gta6'. NULL only in raw_landing, for archive objects written before the column existed."
  }

  # Shared schema string for raw_landing and raw_staging.
  raw_schema = jsonencode(concat(local.raw_fields, [local.release_field]))

  # events / events_landing schema = the raw fields plus the four columns
  # the Dataflow pipeline adds. Two deliberate differences from the raw
  # tables, both encoded as field descriptions:
  #
  #   - language is re-described as authoritative. In raw_staging it is the
  #     collectors' advisory langdetect output, which proved unreliable on
  #     short comments (see docs/phase-0-youtube-first-collection.md); the
  #     value analysis trusts is the one Dataflow writes here. The column
  #     type/mode is unchanged, so the raw fields do not drift — only the
  #     documented meaning differs.
  #   - four enrichment columns are appended: sentiment label/score,
  #     the MLflow model version, and processed_at (the MERGE tiebreaker,
  #     see the events table below).
  events_fields = concat(
    [
      for f in local.raw_fields : (
        f.name == "language"
        ? merge(f, { description = "Authoritative language code written by the Dataflow pipeline; supersedes the advisory collector value carried in raw_staging." })
        : f.name == "collected_at"
        ? merge(f, { description = "Collector run time, carried from raw_staging. NOT the events dedup tiebreaker — that is processed_at (collected_at is identical across replays of the same staged data)." })
        : f
      )
    ],
    [
      {
        name        = "sentiment_label"
        type        = "STRING"
        mode        = "NULLABLE"
        description = "Sentiment class from the NLP model: 'pos', 'neg', or 'neu'. Written by Dataflow."
      },
      {
        name        = "sentiment_score"
        type        = "FLOAT64"
        mode        = "NULLABLE"
        description = "Model confidence for sentiment_label, 0..1. Written by Dataflow."
      },
      {
        name        = "model_version"
        type        = "STRING"
        mode        = "NULLABLE"
        description = "MLflow model version that produced the sentiment label. Written by Dataflow."
      },
      {
        name        = "processed_at"
        type        = "TIMESTAMP"
        mode        = "NULLABLE"
        description = "Dataflow-side processing time. MERGE tiebreaker into events (freshest wins); collected_at cannot serve that role because two replays over the same staged data produce identical collected_at values."
      },
    ],
    [local.release_field],
  )

  events_schema = jsonencode(local.events_fields)
}

resource "google_bigquery_dataset" "analytics" {
  project    = var.project_id
  dataset_id = local.dataset_id
  location   = var.region

  friendly_name = "${var.name_prefix} analytics (${var.env})"
  description   = "Sentiment analytics for release ${var.name_prefix}, ${var.env} environment. Hosts raw_staging and events tables (Phase 1) plus Looker Studio authorized views."

  delete_contents_on_destroy = var.delete_contents_on_destroy

  labels = var.labels
}

# ----------------------------------------------------------------------------
# Landing table for raw archive loads.
#
# A permanent table truncated by every load (the publisher runs the BQ
# load job with WRITE_TRUNCATE), so each load deterministically reflects
# the current bucket contents and the table can be inspected between the
# load and the MERGE while debugging. Unpartitioned on purpose — it is
# rewritten wholesale and never queried by time.
#
# deletion_protection is off: the table holds no state of its own (the
# raw archive bucket is the durable copy) and dev teardowns must not
# require console clicky-work.
# ----------------------------------------------------------------------------
resource "google_bigquery_table" "raw_landing" {
  project    = var.project_id
  dataset_id = google_bigquery_dataset.analytics.dataset_id
  table_id   = "raw_landing"

  description = "Truncate-and-load target for GCS raw archive loads. Rewritten on every load; raw_staging is the deduplicated table downstream reads."

  schema = local.raw_schema

  deletion_protection = false

  labels = var.labels
}

# ----------------------------------------------------------------------------
# Staging table — the deduplicated, chronologically queryable copy of
# the raw archive that the replay publisher reads with ORDER BY
# created_utc.
#
# Day partitioning on created_utc plus (source, event_tag) clustering is
# overkill at the current row count, but it establishes the cost-control
# pattern the thesis discusses, and the replay query's window filters
# prune on the partition column. Note the publisher's MERGE matches on
# id without a partition predicate — a full-table scan that is fine at
# this scale; revisit if the dataset grows past millions of rows.
# ----------------------------------------------------------------------------
resource "google_bigquery_table" "raw_staging" {
  project    = var.project_id
  dataset_id = google_bigquery_dataset.analytics.dataset_id
  table_id   = "raw_staging"

  description = "Deduplicated raw records (one row per id, freshest collected_at wins). Source of truth for the replay publisher."

  schema = local.raw_schema

  time_partitioning {
    type  = "DAY"
    field = "created_utc"
  }

  clustering = ["source", "event_tag"]

  deletion_protection = false

  labels = var.labels
}

# ----------------------------------------------------------------------------
# Events landing table — the Dataflow streaming write target.
#
# Append-only and duplicate-tolerant by design: the Beam pipeline streams
# enriched rows straight in, and a run that is retried (or a replay run a
# second time) writes the same id more than once. Nothing dedups on the
# way in — the events table below is promoted from here by a post-run
# MERGE keyed on id, mirroring the raw_landing -> raw_staging split the
# publisher already uses. This keeps "same replay twice -> identical
# events" true without demanding exactly-once semantics from Pub/Sub or
# Beam (see this module's README).
#
# DAY-partitioned on created_utc so it never becomes a growing
# unpartitioned scan target. deletion_protection is off for the same
# reason as raw_landing: it holds no state of its own — it is
# regenerable by replaying the raw archive through the pipeline — and dev
# teardowns must not require console clicky-work.
# ----------------------------------------------------------------------------
resource "google_bigquery_table" "events_landing" {
  project    = var.project_id
  dataset_id = google_bigquery_dataset.analytics.dataset_id
  table_id   = "events_landing"

  description = "Append-only Dataflow write target. May hold duplicate and multi-pass rows per id; the events table is MERGE-promoted from here (freshest processed_at wins)."

  schema = local.events_schema

  time_partitioning {
    type  = "DAY"
    field = "created_utc"
  }

  deletion_protection = false

  labels = var.labels
}

# ----------------------------------------------------------------------------
# Events table — the analytical source of truth (CLAUDE.md §9).
#
# One row per id, written only by the dedup MERGE out of events_landing
# (never by the pipeline directly). Same partition + clustering shape as
# raw_staging: DAY partition on created_utc for cost-bounded time-window
# scans, (source, event_tag) clustering for the dashboard's filter axes.
# The single denormalised table is deliberate — the dashboard layer does
# no joins.
#
# The MERGE SQL is documented in this module's README, not executed from
# Terraform: it must run *after* Dataflow has drained a replay, which
# Terraform has no way to know. deletion_protection is off, consistent
# with the rest of this module — the dataset-level
# delete_contents_on_destroy flag is the real teardown guard.
# ----------------------------------------------------------------------------
resource "google_bigquery_table" "events" {
  project    = var.project_id
  dataset_id = google_bigquery_dataset.analytics.dataset_id
  table_id   = "events"

  description = "Analytical source of truth: one row per id, promoted from events_landing by the dedup MERGE. Partitioned by DATE(created_utc), clustered by (source, event_tag). See module README for the MERGE."

  schema = local.events_schema

  time_partitioning {
    type  = "DAY"
    field = "created_utc"
  }

  clustering = ["source", "event_tag"]

  deletion_protection = false

  labels = var.labels
}

# ----------------------------------------------------------------------------
# Dataset access entries — deliberately NOT google_bigquery_dataset_iam_*.
#
# The IAM resources write the dataset's access list through setIamPolicy,
# which cannot express authorized views: applying one strips every view
# authorization from the dataset. Since the reporting views below are
# authorized on this dataset, every grant here has to go through
# google_bigquery_dataset_access, which speaks the same access list the
# view entries live in. The provider documents the two as incompatible.
#
# roles/bigquery.jobUser stays an ordinary project IAM member: it is a
# project-scope permission (BigQuery bills the querying project) and has
# nothing to do with the dataset's access list.
# ----------------------------------------------------------------------------

# ----------------------------------------------------------------------------
# Publisher access.
#
# Dataset-level dataEditor lets the publisher SA truncate raw_landing,
# MERGE into raw_staging, and read for replay. jobUser is only grantable
# at project scope, but it exists solely so the publisher can run its
# load/query jobs against this dataset — kept here, next to the data it
# serves, rather than in the iam module.
# ----------------------------------------------------------------------------
resource "google_bigquery_dataset_access" "publisher_data_editor" {
  project       = var.project_id
  dataset_id    = google_bigquery_dataset.analytics.dataset_id
  role          = "roles/bigquery.dataEditor"
  user_by_email = var.publisher_sa_email
}

resource "google_project_iam_member" "publisher_job_user" {
  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${var.publisher_sa_email}"
}

# ----------------------------------------------------------------------------
# Dataflow worker access.
#
# Dataset-level dataEditor lets the Dataflow worker SA stream enriched
# rows into events_landing (and, if a RUN_MERGE step later runs under the
# same identity, promote them into events). jobUser is grantable only at
# project scope but exists solely for this dataset's write/MERGE jobs —
# kept here next to the data, following the publisher precedent above.
# ----------------------------------------------------------------------------
resource "google_bigquery_dataset_access" "dataflow_worker_data_editor" {
  project       = var.project_id
  dataset_id    = google_bigquery_dataset.analytics.dataset_id
  role          = "roles/bigquery.dataEditor"
  user_by_email = var.dataflow_worker_sa_email
}

resource "google_project_iam_member" "dataflow_worker_job_user" {
  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${var.dataflow_worker_sa_email}"
}

# ----------------------------------------------------------------------------
# ML trainer access (read-only).
#
# dataViewer is enough to pull gold / own-domain text out of raw_staging
# (and later events) for fine-tuning; the trainer must not write analytical
# tables. jobUser is project-scope because that is the only place it can
# be granted, and exists solely so Workbench can run SELECT jobs.
# ----------------------------------------------------------------------------
# ----------------------------------------------------------------------------
# Replay promoter (Cloud Build).
#
# The replay pipeline runs the events_landing -> events MERGE and the
# coverage / fingerprint queries after a drain, so it needs to write to
# the dataset and to run query jobs. dataEditor, not dataOwner: it never
# changes table schemas.
# ----------------------------------------------------------------------------
resource "google_bigquery_dataset_access" "promoter_data_editor" {
  count = var.promoter_sa_email == null ? 0 : 1

  project       = var.project_id
  dataset_id    = google_bigquery_dataset.analytics.dataset_id
  role          = "roles/bigquery.dataEditor"
  user_by_email = var.promoter_sa_email
}

resource "google_project_iam_member" "promoter_job_user" {
  count = var.promoter_sa_email == null ? 0 : 1

  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${var.promoter_sa_email}"
}

resource "google_bigquery_dataset_access" "ml_trainer_data_viewer" {
  project       = var.project_id
  dataset_id    = google_bigquery_dataset.analytics.dataset_id
  role          = "roles/bigquery.dataViewer"
  user_by_email = var.ml_trainer_sa_email
}

resource "google_project_iam_member" "ml_trainer_job_user" {
  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${var.ml_trainer_sa_email}"
}

# ----------------------------------------------------------------------------
# Reporting dataset.
#
# The Looker Studio report reads from here, never from the
# analytics dataset. The views themselves — their SQL, descriptions and
# data tests — are a Dataform project in the repository root
# (definitions/reporting/), deployed on merge to main by
# cloudbuild.dataform.yaml. Terraform owns the dataset, who may read it,
# and its authorization on analytics.
#
# Two analytics columns never reach a reporting view: author_hash
# (pseudonymous personal data under GDPR — author counts are computed
# inside the aggregates) and text (what individuals wrote). A Dataform
# assertion fails the deploy if either shows up here.
# ----------------------------------------------------------------------------
locals {
  reporting_dataset_id = "${replace(var.name_prefix, "-", "_")}_reporting_${var.env}"
}

resource "google_bigquery_dataset" "reporting" {
  project    = var.project_id
  dataset_id = local.reporting_dataset_id
  location   = var.region

  friendly_name = "${var.name_prefix} reporting (${var.env})"
  description   = "Presentation layer for release ${var.name_prefix}, ${var.env}. Authorized views over the events table; the only dataset a dashboard reader needs access to."

  delete_contents_on_destroy = var.delete_contents_on_destroy

  labels = var.labels
}

# The four views Terraform used to create now come from Dataform. Forget
# them without dropping them: Dataform's deploy replaces each in place.
# In prod, where Dataform does not run yet, they stay as last applied.
removed {
  from = google_bigquery_table.v_events

  lifecycle {
    destroy = false
  }
}

removed {
  from = google_bigquery_table.v_sentiment_daily

  lifecycle {
    destroy = false
  }
}

removed {
  from = google_bigquery_table.v_sentiment_by_event

  lifecycle {
    destroy = false
  }
}

removed {
  from = google_bigquery_table.v_source_coverage

  lifecycle {
    destroy = false
  }
}

# Authorization. Every view in the reporting dataset may read the
# analytics dataset — which is what lets a reader query a view without
# holding access to `events`, and lets Dataform create and replace views
# there without a Terraform apply per view. The price is that anything
# able to create a view in reporting can expose any analytics column, so
# no workload but the Dataform SA may write to reporting (the runner and
# project owners/editors aside), and a Dataform assertion fails the deploy
# if author_hash or text ever shows up as a reporting column.
resource "google_bigquery_dataset_access" "authorized_reporting_dataset" {
  project    = var.project_id
  dataset_id = google_bigquery_dataset.analytics.dataset_id

  dataset {
    dataset {
      project_id = var.project_id
      dataset_id = google_bigquery_dataset.reporting.dataset_id
    }
    target_types = ["VIEWS"]
  }
}

# ----------------------------------------------------------------------------
# Dataform.
#
# The Dataform SA builds the reporting views (definitions/reporting/ in the
# repository root) and runs their assertions:
#   - dataViewer on analytics — the views' SELECTs, and the assertions
#     that query through them;
#   - dataEditor on reporting — CREATE OR REPLACE VIEW;
#   - dataEditor on its own assertions dataset — assertion views.
# Project-level bigquery.user rather than jobUser: on top of running jobs
# it may create datasets, which a run started from a web IDE workspace
# does (co_reporting_dev_<workspace>, see modules/dataform). It becomes
# the owner of those datasets and of nothing else.
# ----------------------------------------------------------------------------
resource "google_bigquery_dataset" "dataform_assertions" {
  count = var.dataform_sa_email == null ? 0 : 1

  project    = var.project_id
  dataset_id = "${replace(var.name_prefix, "-", "_")}_dataform_assertions_${var.env}"
  location   = var.region

  friendly_name = "${var.name_prefix} Dataform assertions (${var.env})"
  description   = "Dataform assertion views for the reporting layer. Each returns the rows that break its rule; an empty result is a pass. Rebuilt on every deploy."

  delete_contents_on_destroy = true

  labels = var.labels
}

resource "google_bigquery_dataset_access" "dataform_analytics_viewer" {
  count = var.dataform_sa_email == null ? 0 : 1

  project       = var.project_id
  dataset_id    = google_bigquery_dataset.analytics.dataset_id
  role          = "roles/bigquery.dataViewer"
  user_by_email = var.dataform_sa_email
}

resource "google_bigquery_dataset_access" "dataform_reporting_editor" {
  count = var.dataform_sa_email == null ? 0 : 1

  project       = var.project_id
  dataset_id    = google_bigquery_dataset.reporting.dataset_id
  role          = "roles/bigquery.dataEditor"
  user_by_email = var.dataform_sa_email
}

resource "google_bigquery_dataset_access" "dataform_assertions_editor" {
  count = var.dataform_sa_email == null ? 0 : 1

  project       = var.project_id
  dataset_id    = google_bigquery_dataset.dataform_assertions[0].dataset_id
  role          = "roles/bigquery.dataEditor"
  user_by_email = var.dataform_sa_email
}

resource "google_project_iam_member" "dataform_bigquery_user" {
  count = var.dataform_sa_email == null ? 0 : 1

  project = var.project_id
  role    = "roles/bigquery.user"
  member  = "serviceAccount:${var.dataform_sa_email}"
}

# ----------------------------------------------------------------------------
# Dashboard readers.
#
# dataViewer on the reporting dataset only. Running a query also needs
# project-level jobUser — BigQuery bills the querying project, so the
# permission is necessarily project-scoped even though the data access is
# not.
# ----------------------------------------------------------------------------
resource "google_bigquery_dataset_access" "report_viewer" {
  for_each = toset(var.report_viewer_emails)

  project       = var.project_id
  dataset_id    = google_bigquery_dataset.reporting.dataset_id
  role          = "roles/bigquery.dataViewer"
  user_by_email = each.value
}

resource "google_project_iam_member" "report_viewer_job_user" {
  for_each = toset(var.report_viewer_emails)

  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "user:${each.value}"
}
