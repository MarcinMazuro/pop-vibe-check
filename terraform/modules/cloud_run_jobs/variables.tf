variable "project_id" {
  description = "GCP project ID."
  type        = string
}

variable "name_prefix" {
  description = "Short release prefix prepended to job names."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*[a-z0-9]$", var.name_prefix)) && length(var.name_prefix) <= 8
    error_message = "name_prefix must be 2-8 chars, lowercase alphanumeric or hyphen, start with a letter, end alphanumeric."
  }
}

variable "env" {
  description = "Environment name (e.g. 'dev', 'prod'). Suffixed into job names."
  type        = string
}

variable "region" {
  description = "Region the jobs run in."
  type        = string
}

variable "labels" {
  description = "Labels applied to every job."
  type        = map(string)
}

variable "raw_archive_bucket_name" {
  description = "Name of the GCS raw archive bucket. Wired into TARGET_BUCKET env var for both collectors."
  type        = string
}

variable "reddit_collector_sa_email" {
  description = "Email of the Reddit collector SA — used as the job's runtime identity."
  type        = string
}

variable "youtube_collector_sa_email" {
  description = "Email of the YouTube collector SA — used as the job's runtime identity."
  type        = string
}

variable "publisher_sa_email" {
  description = "Email of the replay publisher SA — used as the publisher job's runtime identity and granted read on the raw archive bucket."
  type        = string
}

variable "bq_dataset_id" {
  description = "Short BigQuery dataset id (e.g. 'co_analytics_dev'). Wired into the publisher's BQ_DATASET env var."
  type        = string
}

variable "bq_landing_table_id" {
  description = "Short table id of the truncate-and-load landing table. Wired into BQ_LANDING_TABLE."
  type        = string
}

variable "bq_staging_table_id" {
  description = "Short table id of the deduplicated staging table the publisher replays from. Wired into BQ_STAGING_TABLE."
  type        = string
}

variable "events_topic_name" {
  description = "Short Pub/Sub topic name the publisher replays into. Wired into PUBSUB_TOPIC."
  type        = string
}

variable "secret_names" {
  description = <<-EOT
    Map of short secret name → actual secret_id (with name_prefix and env)
    produced by the secrets module. Used by secret_key_ref blocks to bind
    Reddit / YouTube credentials and the author-hash salt into the
    container as env vars at runtime — values never appear in Terraform
    state, only the reference.
  EOT
  type        = map(string)
}

variable "reddit_image_uri" {
  description = "Full image URI for the Reddit collector container. Default is the public 'pause' image; override with the Artifact Registry URI once the real image is built."
  type        = string
  default     = "gcr.io/google-containers/pause"
}

variable "youtube_image_uri" {
  description = "Full image URI for the YouTube collector container. Default is the public 'pause' image; override with the Artifact Registry URI once the real image is built. Only used when the job is first created: afterwards Cloud Build deploys the image and Terraform ignores it."
  type        = string
  default     = "gcr.io/google-containers/pause"
}

variable "publisher_image_uri" {
  description = "Full image URI for the replay publisher container. Default is the public 'pause' image; override with the Artifact Registry URI once the real image is built. Only used when the job is first created: afterwards Cloud Build deploys the image and Terraform ignores it."
  type        = string
  default     = "gcr.io/google-containers/pause"
}

variable "memory" {
  description = "Container memory limit per task (Cloud Run units, e.g. '2Gi')."
  type        = string
  default     = "2Gi"
}

variable "cpu" {
  description = "Container CPU limit per task (Cloud Run units, e.g. '1' or '2')."
  type        = string
  default     = "1"
}

variable "task_timeout" {
  description = "Hard timeout per task execution. 3600s (1 hour) is enough for one collection window; bump in prod if needed."
  type        = string
  default     = "3600s"
}

variable "max_retries" {
  description = "Maximum number of automatic retries per task on failure."
  type        = number
  default     = 3
}

variable "publisher_task_timeout" {
  description = <<-EOT
    Hard timeout for one publisher replay execution. Wall time is
    bounded by records * MAX_SLEEP_SECONDS (the clamp dominates the long
    inter-event gaps): ~4.2k records * 5s is under 6 hours absolute
    worst case, and 10-25 minutes in practice. The Cloud Run Jobs
    platform ceiling is 24 hours — if the dataset grows, lower
    MAX_SLEEP_SECONDS or raise SPEEDUP rather than this timeout.
  EOT
  type        = string
  default     = "21600s"
}

variable "deployer_sa_email" {
  description = "Service account that deploys new images to the YouTube collector and publisher jobs (the per-env Cloud Build SA). Granted run.developer on those jobs and actAs on their runtime SAs. null skips the grants."
  type        = string
  default     = null
}

variable "steam_collector_sa_email" {
  description = "Runtime identity for the Steam collector job; granted objectAdmin on the raw archive and secretAccessor on the author-hash salt."
  type        = string
}

variable "steam_image_uri" {
  description = "Image the Steam collector job is created with; ignored afterwards (Cloud Build deploys it). Default is the public 'pause' placeholder."
  type        = string
  default     = "gcr.io/google-containers/pause"
}

variable "steam_task_timeout" {
  description = "Hard timeout per Steam collector execution. Longer than the other collectors: Steam can only be read newest-first, so a full history walk is thousands of pages (~30 minutes for ~280,000 reviews, and growing)."
  type        = string
  default     = "7200s"
}

variable "release" {
  description = "Default release for the jobs: a directory name under collectors/config/ (e.g. clair_obscur), set as the RELEASE env var. Releases share this environment's tables, so an execution collecting another game overrides it (--update-env-vars=RELEASE=gta6). The code has no default, so a wrong value fails loudly instead of tagging records with another game's events."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9_]*$", var.release))
    error_message = "release must be lowercase letters, digits and underscores (a directory name under collectors/config/)."
  }
}

variable "steam_appid" {
  description = "Steam application id the collector reads reviews for. Default 1903340 is Clair Obscur: Expedition 33."
  type        = string
  default     = "1903340"
}

variable "bluesky_collector_sa_email" {
  description = "Runtime identity for the Bluesky collector job; granted objectAdmin on the raw archive (always) and secretAccessor on its app password and the salt (secrets module)."
  type        = string
}

variable "enable_bluesky" {
  description = "Create the Bluesky collector job. Leave false until the bluesky-app-password secret has a version: Cloud Run validates secret references at job creation."
  type        = bool
  default     = false
}

variable "bluesky_handle" {
  description = "Bluesky account the collector logs in as (handle or DID). Not a secret; the app password is."
  type        = string
  default     = ""
}

variable "bluesky_queries" {
  description = "Search queries for this release, separated by ';' (e.g. '\"GTA 6\";GTA6;\"GTA VI\"'). A post matching several is written once."
  type        = string
  default     = ""
}

variable "bluesky_image_uri" {
  description = "Image the Bluesky collector job is created with; ignored afterwards (Cloud Build deploys it). Default is the public 'pause' placeholder."
  type        = string
  default     = "gcr.io/google-containers/pause"
}

variable "bluesky_task_timeout" {
  description = "Hard timeout per Bluesky collector execution. A live run (a short look-back window) takes seconds; a history backfill over months of sliced search takes much longer."
  type        = string
  default     = "7200s"
}

variable "bluesky_release" {
  description = "Default RELEASE for the Bluesky job, whose queries name one game. Empty falls back to release."
  type        = string
  default     = ""
}

variable "scheduler_sa_email" {
  description = "Identity Cloud Scheduler uses to run collector jobs for live collection; granted run-with-overrides on the scheduled jobs only."
  type        = string
}

variable "bluesky_live_schedule" {
  description = "Cron (UTC) for live Bluesky collection, e.g. '*/15 * * * *'. Empty (default) schedules nothing. Needs enable_bluesky."
  type        = string
  default     = ""
}

variable "bluesky_live_lookback_minutes" {
  description = "Window each scheduled run covers, ending at run time. Keep it longer than the schedule interval: overlaps are free (ids are stable), gaps lose posts."
  type        = number
  default     = 30

  validation {
    condition     = var.bluesky_live_lookback_minutes > 0
    error_message = "bluesky_live_lookback_minutes must be positive."
  }
}
