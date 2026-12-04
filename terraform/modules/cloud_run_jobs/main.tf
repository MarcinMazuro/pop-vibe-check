# ----------------------------------------------------------------------------
# Reddit collector Cloud Run Job.
#
# Image defaults to the public 'pause' placeholder so the job can be
# provisioned and validated before the real collector image is built.
# Override `reddit_image_uri` to the Artifact Registry URI once the
# Python container exists.
#
# Runtime env vars split into two layers:
# - Deploy-time literals (TARGET_BUCKET) — set here, baked into the
#   template, identical across every execution.
# - Deploy-time secret references (REDDIT_CLIENT_ID, REDDIT_CLIENT_SECRET,
#   REDDIT_USER_AGENT, AUTHOR_HASH_SALT) — resolved by Cloud Run at
#   container start, never visible in Terraform state.
# - Execution-time params (EVENT_ID, WINDOW_FROM, WINDOW_TO) — NOT set
#   here. Operator supplies them per run via
#   `gcloud run jobs execute --update-env-vars=EVENT_ID=...,WINDOW_FROM=...,WINDOW_TO=...`.
# ----------------------------------------------------------------------------
resource "google_cloud_run_v2_job" "reddit_collector" {
  project  = var.project_id
  location = var.region
  name     = "${var.name_prefix}-reddit-collector-${var.env}"

  labels = var.labels

  template {
    template {
      service_account = var.reddit_collector_sa_email
      timeout         = var.task_timeout
      max_retries     = var.max_retries

      containers {
        image = var.reddit_image_uri

        resources {
          limits = {
            memory = var.memory
            cpu    = var.cpu
          }
        }

        env {
          name  = "TARGET_BUCKET"
          value = var.raw_archive_bucket_name
        }

        env {
          name  = "RELEASE"
          value = var.release
        }

        env {
          name = "REDDIT_CLIENT_ID"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["reddit-client-id"]
              version = "latest"
            }
          }
        }

        env {
          name = "REDDIT_CLIENT_SECRET"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["reddit-client-secret"]
              version = "latest"
            }
          }
        }

        env {
          name = "REDDIT_USER_AGENT"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["reddit-user-agent"]
              version = "latest"
            }
          }
        }

        env {
          name = "AUTHOR_HASH_SALT"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["author-hash-salt"]
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    # The pause image has no env vars to validate, so on the first apply
    # Cloud Run records the secret references as "latest" without
    # resolving them. Subsequent reapplies see no diff. Ignore launch
    # stage to avoid spurious diffs from Google's beta-channel rollouts.
    ignore_changes = [launch_stage]
  }
}

# ----------------------------------------------------------------------------
# YouTube collector Cloud Run Job.
#
# Same shape as the Reddit job. Different SA, different image, and the
# only credential secret is the YouTube API key (plus the shared
# author-hash salt for username hashing).
# ----------------------------------------------------------------------------
resource "google_cloud_run_v2_job" "youtube_collector" {
  project  = var.project_id
  location = var.region
  name     = "${var.name_prefix}-youtube-collector-${var.env}"

  labels = var.labels

  template {
    template {
      service_account = var.youtube_collector_sa_email
      timeout         = var.task_timeout
      max_retries     = var.max_retries

      containers {
        image = var.youtube_image_uri

        resources {
          limits = {
            memory = var.memory
            cpu    = var.cpu
          }
        }

        env {
          name  = "TARGET_BUCKET"
          value = var.raw_archive_bucket_name
        }

        env {
          name  = "RELEASE"
          value = var.release
        }

        env {
          name = "YOUTUBE_API_KEY"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["youtube-api-key"]
              version = "latest"
            }
          }
        }

        env {
          name = "AUTHOR_HASH_SALT"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["author-hash-salt"]
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    # The image is deployed by Cloud Build (`gcloud run jobs update
    # --image=...@sha256:...`) on every merge to main, not by Terraform.
    # youtube_image_uri only seeds the job on first create. gcloud also
    # stamps client / client_version on each update.
    ignore_changes = [
      launch_stage,
      client,
      client_version,
      template[0].template[0].containers[0].image,
    ]
  }
}

# ----------------------------------------------------------------------------
# Steam reviews collector Cloud Run Job.
#
# Same shape as the YouTube job with one simplification: the store review
# endpoint needs no credentials, so the author-hash salt is the only
# secret bound here. STEAM_APPID is a deploy-time literal because one job
# serves one release (a second case study gets its own composition).
# ----------------------------------------------------------------------------
resource "google_cloud_run_v2_job" "steam_collector" {
  project  = var.project_id
  location = var.region
  name     = "${var.name_prefix}-steam-collector-${var.env}"

  labels = var.labels

  template {
    template {
      service_account = var.steam_collector_sa_email
      timeout         = var.steam_task_timeout
      max_retries     = var.max_retries

      containers {
        image = var.steam_image_uri

        resources {
          limits = {
            memory = var.memory
            cpu    = var.cpu
          }
        }

        env {
          name  = "TARGET_BUCKET"
          value = var.raw_archive_bucket_name
        }

        env {
          name  = "RELEASE"
          value = var.release
        }

        env {
          name  = "STEAM_APPID"
          value = var.steam_appid
        }

        env {
          name = "AUTHOR_HASH_SALT"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["author-hash-salt"]
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    # Image deployed by Cloud Build, see the YouTube job above.
    ignore_changes = [
      launch_stage,
      client,
      client_version,
      template[0].template[0].containers[0].image,
    ]
  }
}

# ----------------------------------------------------------------------------
# Bluesky posts collector Cloud Run Job.
#
# Off unless enable_bluesky is set: Cloud Run checks a job's secret
# references when the job is created, and a composition that has not put
# an app password into the bluesky-app-password secret yet would fail its
# apply on this job. Turn it on once the secret has a version.
#
# The account handle and the search queries are deploy-time literals —
# neither is a secret, and both belong to one release. The window
# (WINDOW_FROM/WINDOW_TO or WINDOW_LOOKBACK_MINUTES) and EVENT_ID are
# execution-time overrides, as for the other collectors.
# ----------------------------------------------------------------------------
locals {
  # Releases share this environment's tables, so the jobs' RELEASE is only
  # a default: any execution can override it. The Bluesky job gets its own
  # default because its queries name one game.
  bluesky_release = var.bluesky_release != "" ? var.bluesky_release : var.release
}

resource "google_cloud_run_v2_job" "bluesky_collector" {
  count = var.enable_bluesky ? 1 : 0

  project  = var.project_id
  location = var.region
  name     = "${var.name_prefix}-bluesky-collector-${var.env}"

  labels = var.labels

  template {
    template {
      service_account = var.bluesky_collector_sa_email
      timeout         = var.bluesky_task_timeout
      max_retries     = var.max_retries

      containers {
        image = var.bluesky_image_uri

        resources {
          limits = {
            memory = var.memory
            cpu    = var.cpu
          }
        }

        env {
          name  = "TARGET_BUCKET"
          value = var.raw_archive_bucket_name
        }

        env {
          name  = "RELEASE"
          value = local.bluesky_release
        }

        env {
          name  = "BLUESKY_HANDLE"
          value = var.bluesky_handle
        }

        env {
          name  = "BLUESKY_QUERIES"
          value = var.bluesky_queries
        }

        env {
          name = "BLUESKY_APP_PASSWORD"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["bluesky-app-password"]
              version = "latest"
            }
          }
        }

        env {
          name = "AUTHOR_HASH_SALT"
          value_source {
            secret_key_ref {
              secret  = var.secret_names["author-hash-salt"]
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    # Image deployed by Cloud Build, see the YouTube job above.
    ignore_changes = [
      launch_stage,
      client,
      client_version,
      template[0].template[0].containers[0].image,
    ]

    precondition {
      condition     = var.bluesky_handle != "" && var.bluesky_queries != ""
      error_message = "enable_bluesky needs bluesky_handle and bluesky_queries."
    }
  }
}

# ----------------------------------------------------------------------------
# Replay publisher Cloud Run Job.
#
# Loads the GCS raw archive into BigQuery (landing → MERGE → staging)
# and replays the staged records to Pub/Sub in global chronological
# order with time compression, simulating a live stream for the
# downstream Dataflow pipeline.
#
# Runtime env vars split into two layers:
# - Deploy-time literals (PROJECT_ID, BQ_*, RAW_ARCHIVE_BUCKET,
#   PUBSUB_TOPIC, SPEEDUP, MAX_SLEEP_SECONDS) — set here, identical
#   across executions. SPEEDUP=86400 replays one simulated day per wall
#   second; MAX_SLEEP_SECONDS clamps the inter-record sleep so months of
#   dead air between lifecycle events are skipped.
# - Execution-time params (RUN_LOAD, EVENT_ID, WINDOW_FROM, WINDOW_TO,
#   plus SPEEDUP / MAX_SLEEP_SECONDS overrides) — NOT set here. Operator
#   supplies them per run via
#   `gcloud run jobs execute --update-env-vars=RUN_LOAD=only` etc.,
#   identical to the collector interface.
#
# max_retries = 0 on purpose: an automatic retry of a partially
# completed replay would double-publish the records already sent.
# Reruns are a manual decision (the staging table is deduplicated, and
# downstream consumers dedup by id).
# ----------------------------------------------------------------------------
resource "google_cloud_run_v2_job" "publisher" {
  project  = var.project_id
  location = var.region
  name     = "${var.name_prefix}-publisher-${var.env}"

  labels = var.labels

  template {
    template {
      service_account = var.publisher_sa_email
      timeout         = var.publisher_task_timeout
      max_retries     = 0

      containers {
        image = var.publisher_image_uri

        resources {
          limits = {
            memory = var.memory
            cpu    = var.cpu
          }
        }

        env {
          name  = "PROJECT_ID"
          value = var.project_id
        }

        env {
          name  = "BQ_DATASET"
          value = var.bq_dataset_id
        }

        env {
          name  = "BQ_LANDING_TABLE"
          value = var.bq_landing_table_id
        }

        env {
          name  = "BQ_STAGING_TABLE"
          value = var.bq_staging_table_id
        }

        env {
          name  = "RAW_ARCHIVE_BUCKET"
          value = var.raw_archive_bucket_name
        }

        env {
          name  = "RELEASE"
          value = var.release
        }

        env {
          name  = "PUBSUB_TOPIC"
          value = var.events_topic_name
        }

        env {
          name  = "SPEEDUP"
          value = "86400"
        }

        env {
          name  = "MAX_SLEEP_SECONDS"
          value = "5"
        }
      }
    }
  }

  lifecycle {
    # Image deployed by Cloud Build, see the YouTube job above.
    ignore_changes = [
      launch_stage,
      client,
      client_version,
      template[0].template[0].containers[0].image,
    ]
  }
}

# ----------------------------------------------------------------------------
# Bucket-level write IAM for the collectors on the raw archive.
#
# The storage module did not grant these because the collector SAs did not
# exist when it was applied. Lives here, in the consumer module, so the
# binding cycle (collector → bucket) is co-located with the job that
# actually needs it. `objectAdmin` rather than `objectCreator` so the
# collectors can also list / delete their own output on cleanup.
# ----------------------------------------------------------------------------
resource "google_storage_bucket_iam_member" "reddit_raw_archive_writer" {
  bucket = var.raw_archive_bucket_name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${var.reddit_collector_sa_email}"
}

resource "google_storage_bucket_iam_member" "youtube_raw_archive_writer" {
  bucket = var.raw_archive_bucket_name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${var.youtube_collector_sa_email}"
}

resource "google_storage_bucket_iam_member" "steam_raw_archive_writer" {
  bucket = var.raw_archive_bucket_name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${var.steam_collector_sa_email}"
}

resource "google_storage_bucket_iam_member" "bluesky_raw_archive_writer" {
  bucket = var.raw_archive_bucket_name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${var.bluesky_collector_sa_email}"
}

# The publisher only reads: BigQuery load jobs fetch the JSONL.gz
# objects from GCS with the caller's identity, so objectViewer is
# sufficient — unlike the collectors, it never writes to the archive.
resource "google_storage_bucket_iam_member" "publisher_raw_archive_reader" {
  bucket = var.raw_archive_bucket_name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${var.publisher_sa_email}"
}

# ----------------------------------------------------------------------------
# Image deployer (Cloud Build).
#
# The Cloud Build SA swaps the image on the YouTube collector and publisher
# jobs after every merge to main. Two grants per job:
#   - roles/run.developer on the job itself: jobs.get + jobs.update, scoped
#     to exactly these jobs rather than the whole project;
#   - roles/iam.serviceAccountUser on the job's runtime SA: updating a job
#     re-attaches its service account, which requires actAs on it.
# The Reddit job keeps its placeholder image and gets no deployer; the
# Bluesky job gets one only when it exists.
# ----------------------------------------------------------------------------
locals {
  always_deployed_jobs = {
    youtube-collector = {
      job_name   = google_cloud_run_v2_job.youtube_collector.name
      runtime_sa = var.youtube_collector_sa_email
    }
    steam-collector = {
      job_name   = google_cloud_run_v2_job.steam_collector.name
      runtime_sa = var.steam_collector_sa_email
    }
    publisher = {
      job_name   = google_cloud_run_v2_job.publisher.name
      runtime_sa = var.publisher_sa_email
    }
  }

  # Opt-in jobs, keyed on their flag so the set is known at plan time.
  optional_deployed_jobs = var.enable_bluesky ? {
    bluesky-collector = {
      job_name   = google_cloud_run_v2_job.bluesky_collector[0].name
      runtime_sa = var.bluesky_collector_sa_email
    }
  } : {}

  deployed_jobs = var.deployer_sa_email == null ? {} : merge(
    local.always_deployed_jobs,
    local.optional_deployed_jobs,
  )
}

resource "google_cloud_run_v2_job_iam_member" "deployer" {
  for_each = local.deployed_jobs

  project  = var.project_id
  location = var.region
  name     = each.value.job_name
  role     = "roles/run.developer"
  member   = "serviceAccount:${var.deployer_sa_email}"
}

resource "google_service_account_iam_member" "deployer_act_as" {
  for_each = local.deployed_jobs

  service_account_id = "projects/${var.project_id}/serviceAccounts/${each.value.runtime_sa}"
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${var.deployer_sa_email}"
}

# ----------------------------------------------------------------------------
# Live collection: Cloud Scheduler runs the Bluesky job every few minutes
# with a look-back window ending "now" (docs/phase-3-plan.md, real-time).
#
# A scheduler can only send a fixed request, which is why the collector
# takes WINDOW_LOOKBACK_MINUTES rather than "since the last run". Make the
# look-back longer than the interval: overlapping windows are free, because
# ids are stable and the staging MERGE keys on them, while a gap between
# windows would silently lose posts.
#
# YouTube is deliberately not scheduled: its collector reads every comment
# of every curated video per run, a few thousand quota units each time, and
# the daily quota is 10,000.
# ----------------------------------------------------------------------------
locals {
  bluesky_live = var.enable_bluesky && var.bluesky_live_schedule != ""
}

resource "google_cloud_run_v2_job_iam_member" "scheduler_bluesky" {
  count = local.bluesky_live ? 1 : 0

  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_job.bluesky_collector[0].name
  # Run with overrides (the look-back window), nothing more.
  role   = "roles/run.jobsExecutorWithOverrides"
  member = "serviceAccount:${var.scheduler_sa_email}"
}

resource "google_cloud_scheduler_job" "bluesky_live" {
  count = local.bluesky_live ? 1 : 0

  project     = var.project_id
  region      = var.region
  name        = "${var.name_prefix}-bluesky-live-${var.env}"
  description = "Live collection: runs the Bluesky collector over the last ${var.bluesky_live_lookback_minutes} minutes."
  schedule    = var.bluesky_live_schedule
  time_zone   = "Etc/UTC"

  # A missed run is covered by the next one's overlapping window, so a
  # failure is not worth hammering the API with retries.
  retry_config {
    retry_count = 0
  }

  http_target {
    http_method = "POST"
    uri         = "https://run.googleapis.com/v2/projects/${var.project_id}/locations/${var.region}/jobs/${google_cloud_run_v2_job.bluesky_collector[0].name}:run"
    headers = {
      "Content-Type" = "application/json"
    }
    body = base64encode(jsonencode({
      overrides = {
        containerOverrides = [{
          env = [
            { name = "EVENT_ID", value = "auto" },
            { name = "WINDOW_LOOKBACK_MINUTES", value = tostring(var.bluesky_live_lookback_minutes) },
            # Short windows: one slice is enough.
            { name = "BLUESKY_SLICE_MINUTES", value = tostring(var.bluesky_live_lookback_minutes) },
          ]
        }]
      }
    }))

    oauth_token {
      service_account_email = var.scheduler_sa_email
      scope                 = "https://www.googleapis.com/auth/cloud-platform"
    }
  }

  depends_on = [google_cloud_run_v2_job_iam_member.scheduler_bluesky]
}
