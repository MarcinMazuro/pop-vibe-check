locals {
  env = "dev"

  # Project-wide labels applied to every resource that supports them.
  # Kept here (not duplicated in each module call) so the composition root
  # is the single source of truth for environment-wide tagging. The
  # `project` label is the umbrella initiative (repo name), intentionally
  # release-agnostic — `name_prefix` differentiates Clair Obscur from a
  # future Witcher 4 study.
  labels = {
    project    = "pop-vibe-check"
    env        = local.env
    owner      = "team-198019-198265-198223"
    managed_by = "terraform"
  }
}

module "storage" {
  source = "../../modules/storage"

  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  # Worker SA gets objectAdmin on the dataflow-temp bucket (staging/temp
  # writes). The binding lives in the storage module, next to the bucket.
  dataflow_worker_sa_email = module.iam.dataflow_worker_sa_email

  # Trainer SA writes dataset caches / MLflow runs under nlp/ on the
  # artifacts bucket. The binding lives next to the bucket.
  ml_trainer_sa_email = module.iam.ml_trainer_sa_email

  # The MLflow server reads run artifacts under nlp/mlruns/ for its UI.
  # Literal: the SA is new in this apply, and its computed email would
  # leave the grant's count unknown at plan time.
  mlflow_sa_email = "${var.name_prefix}-mlflow-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com"

  # Cloud Build publishes Flex Template specs under templates/ (grant is
  # conditioned to that prefix).
  cloud_build_sa_email = module.iam.cloud_build_sa_email

  # Manual `gcloud builds submit --gcs-source-staging-dir=gs://<artifacts>/cloudbuild/source`
  # runs as one of these and reads its source from there. Literals: the
  # CI SA lives in bootstrap, and a computed email would make the for_each
  # set unplannable.
  cloud_build_source_reader_emails = [
    "${var.name_prefix}-cloud-build-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com",
    local.terraform_ci_sa_email,
  ]

  # Raw archive grows indefinitely in dev; flip to a positive number
  # before a tear-down if you want Terraform to clean up the bucket
  # contents on the next apply.
  raw_archive_autodelete_days = 0

  # The mlflow_sa_email literal above carries no dependency on the SA
  # resource. Without this the bucket grant raced the SA's creation on the
  # first apply ("Service account ... does not exist").
  depends_on = [module.iam]
}

module "iam" {
  source = "../../modules/iam"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
}

module "secrets" {
  source = "../../modules/secrets"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  labels      = local.labels

  collector_reddit_sa_email  = module.iam.collector_reddit_sa_email
  collector_youtube_sa_email = module.iam.collector_youtube_sa_email
  collector_steam_sa_email   = module.iam.collector_steam_sa_email
  collector_bluesky_sa_email = module.iam.collector_bluesky_sa_email
}

module "artifact_registry" {
  source = "../../modules/artifact_registry"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  writer_sa_emails = [
    module.iam.cloud_build_sa_email,
    # Literal: module.iam.ml_trainer_sa_email is computed and would make
    # this for_each set unplannable. Account id is deterministic.
    "${var.name_prefix}-ml-trainer-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com",
  ]

  reader_sa_emails = [
    module.iam.collector_reddit_sa_email,
    module.iam.collector_youtube_sa_email,
    # Literal for the same reason as the dataflow-worker entry below: the
    # Steam SA is created in this apply, so its computed email would make
    # the whole for_each set unplannable.
    "${var.name_prefix}-collector-steam-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com",
    # Literal for the same reason.
    "${var.name_prefix}-collector-bsky-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com",
    module.iam.publisher_sa_email,
    # Dataflow workers pull the Flex Template image at launch; no public
    # IPs, so they read Artifact Registry over Private Google Access.
    #
    # Built as a literal, not module.iam.dataflow_worker_sa_email: that
    # output is the *new* SA's computed .email, unknown at plan time, and
    # an unknown value in this reader for_each set makes the whole set
    # unplannable ("Invalid for_each argument"). The account_id is
    # deterministic, so the email is known here; depends_on below still
    # orders the SA's creation before this grant.
    "${var.name_prefix}-dataflow-worker-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com",
    # Literal for the same reason.
    "${var.name_prefix}-mlflow-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com",
  ]

  # The dataflow-worker reader entry above is a literal string, so it
  # carries no implicit dependency on the SA resource. Order the whole iam
  # module (which creates that SA) ahead of these grants explicitly.
  depends_on = [module.iam]
}

module "network" {
  source = "../../modules/network"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region

  # Default /24 is plenty; override only if a workload needs more IPs
  # than ~250.
  # subnet_cidr = "10.10.0.0/24"
}

module "bigquery" {
  source = "../../modules/bigquery"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  publisher_sa_email       = module.iam.publisher_sa_email
  dataflow_worker_sa_email = module.iam.dataflow_worker_sa_email
  ml_trainer_sa_email      = module.iam.ml_trainer_sa_email

  # The replay pipeline runs the events_landing -> events MERGE as the
  # Cloud Build SA.
  promoter_sa_email = module.iam.cloud_build_sa_email

  # Who may read the Looker Studio views. Deliberately not the analytics
  # dataset: the views carry the read permission themselves.
  report_viewer_emails = var.report_viewer_emails

  # Builds the reporting views (modules/dataform). Literal: the SA is new
  # in this apply, and its computed email would leave the grants' count
  # unknown at plan time.
  dataform_sa_email = "${var.name_prefix}-dataform-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com"

  # The literal above carries no dependency on the SA resource.
  depends_on = [module.iam]
}

module "pubsub" {
  source = "../../modules/pubsub"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  labels      = local.labels

  publisher_sa_email       = module.iam.publisher_sa_email
  dataflow_worker_sa_email = module.iam.dataflow_worker_sa_email

  # perf/ prefill build publishes as the Cloud Build SA (dev only).
  perf_publisher_emails = [module.iam.cloud_build_sa_email]
}

module "dataflow" {
  source = "../../modules/dataflow"

  project_id = var.project_id
  region     = var.region

  dataflow_worker_sa_email = module.iam.dataflow_worker_sa_email

  # The launcher is the Cloud Build SA — the roadmap's eventual CI launcher
  # of Flex Template jobs. A manual dev launch impersonates it (see the
  # dataflow module README), the same way applies impersonate the runner SA.
  launcher_sa_email = module.iam.cloud_build_sa_email

  # Launch parameters, composed from the modules that own each resource.
  subnetwork_self_link     = module.network.subnet_self_link
  network_self_link        = module.network.network_self_link
  worker_network_tag       = module.network.dataflow_worker_tag
  dataflow_temp_bucket_url = module.storage.dataflow_temp_bucket_url
  bq_dataset_id            = module.bigquery.dataset_id
  events_landing_table_id  = module.bigquery.events_landing_table_id
  events_table_id          = module.bigquery.events_table_id
  dataflow_subscription_id = module.pubsub.dataflow_subscription_id
  dlq_topic_id             = module.pubsub.dlq_topic_id
}

module "budgets" {
  source = "../../modules/budgets"

  project_id         = var.project_id
  name_prefix        = var.name_prefix
  env                = local.env
  billing_account_id = var.billing_account_id

  monthly_amount      = var.monthly_budget_amount
  notification_emails = var.notification_emails
}

module "cloud_run_jobs" {
  source = "../../modules/cloud_run_jobs"

  # Ordering, not data: a job's secret_key_ref is validated by Cloud Run at
  # create time, so the workload SA must already hold secretAccessor on the
  # secret. Passing secret_names carries no dependency on the accessor
  # bindings, and without this the Steam job's creation lost that race
  # ("Permission denied on secret ... for Revision service account").
  depends_on = [module.secrets]

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  release                    = var.release
  raw_archive_bucket_name    = module.storage.raw_archive_bucket_name
  reddit_collector_sa_email  = module.iam.collector_reddit_sa_email
  youtube_collector_sa_email = module.iam.collector_youtube_sa_email
  steam_collector_sa_email   = module.iam.collector_steam_sa_email
  bluesky_collector_sa_email = module.iam.collector_bluesky_sa_email
  publisher_sa_email         = module.iam.publisher_sa_email

  enable_bluesky  = var.enable_bluesky
  bluesky_handle  = var.bluesky_handle
  bluesky_queries = var.bluesky_queries
  bluesky_release = var.bluesky_release

  scheduler_sa_email            = module.iam.scheduler_sa_email
  bluesky_live_schedule         = var.bluesky_live_schedule
  bluesky_live_lookback_minutes = var.bluesky_live_lookback_minutes
  secret_names                  = module.secrets.secret_names

  bq_dataset_id       = module.bigquery.dataset_id
  bq_landing_table_id = module.bigquery.raw_landing_table_id
  bq_staging_table_id = module.bigquery.raw_staging_table_id
  events_topic_name   = module.pubsub.events_topic_name

  # reddit_image_uri stays on the public 'pause' placeholder until the
  # Reddit container is built and pushed — e.g.:
  #   reddit_image_uri = "${module.artifact_registry.repository_url}/reddit-collector:<sha>"
  #
  # The YouTube and publisher images below only seed a freshly created job.
  # After that Cloud Build deploys every merge to main by digest and the
  # module ignores the image field — see modules/cloud_run_jobs/README.md.
  youtube_image_uri   = "europe-central2-docker.pkg.dev/pop-vibe-check/co-images-dev/youtube-collector:729b1fdc5d8250915d0a59fa68d2408489b0a1f4"
  publisher_image_uri = "europe-central2-docker.pkg.dev/pop-vibe-check/co-images-dev/publisher:2e209f7c654dca317b49a4afeb4d2b402193846e"

  deployer_sa_email = module.iam.cloud_build_sa_email
}

# Cloud Build CI/CD: GitHub connection, Python checks, image build/deploy,
# and terraform plan (PR) / apply (main, approval-gated) for this env.
# The connection and triggers stay count = 0 until
# github_app_installation_id is set — see modules/cloud_build/README.md.
module "cloud_build" {
  source = "../../modules/cloud_build"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  github_owner               = "MarcinMazuro"
  github_repo                = "pop-vibe-check"
  github_app_installation_id = var.github_app_installation_id

  cloud_build_sa_email      = module.iam.cloud_build_sa_email
  terraform_ci_sa_email     = local.terraform_ci_sa_email
  terraform_runner_sa_email = local.terraform_runner_sa_email
  terraform_env_dir         = "terraform/envs/${local.env}"
  approver_emails           = var.cloud_build_approver_emails

  artifact_registry_repository_id = module.artifact_registry.repository_id
  youtube_job_name                = module.cloud_run_jobs.youtube_job_name
  steam_job_name                  = module.cloud_run_jobs.steam_job_name
  bluesky_job_name                = module.cloud_run_jobs.bluesky_job_name
  publisher_job_name              = module.cloud_run_jobs.publisher_job_name
  mlflow_service_name             = module.mlflow.service_name
  dataform_repository_name        = module.dataform.repository_name
  template_spec_dir               = module.dataflow.template_spec_dir

  # Replay pipeline: the launch parameters a laptop reads from
  # `terraform output`, baked into the manual trigger instead.
  dataflow_worker_sa_email      = module.dataflow.worker_sa_email
  dataflow_subnetwork           = module.dataflow.subnetwork
  dataflow_temp_location        = module.dataflow.temp_location
  dataflow_staging_location     = module.dataflow.staging_location
  dataflow_input_subscription   = module.dataflow.input_subscription
  dataflow_events_landing_table = module.dataflow.events_landing_table
  dataflow_dlq_topic            = module.dataflow.dlq_topic
  vertex_endpoint_id            = module.vertex_nlp.endpoint_resource_name
  vertex_project                = var.project_id
  vertex_location               = module.vertex_nlp.location
  bq_dataset_id                 = module.bigquery.dataset_id
  raw_staging_table_id          = module.bigquery.raw_staging_table_id
  events_landing_table_id       = module.bigquery.events_landing_table_id
  events_table_id               = module.bigquery.events_table_id
}

# The Streamlit dashboard (modules/dashboard) was retired on 2026-11-02 for
# the Looker Studio report over the same views. Its Cloud Run service, SA
# and grants go with it, except the people's IAP grant: MLflow relied on
# it, so it moves there instead of being destroyed and created again.
moved {
  from = module.dashboard.google_project_iam_member.viewer
  to   = module.mlflow.google_project_iam_member.viewer
}

# MLflow tracking server on Cloud Run, Cloud SQL Postgres behind it, IAP in
# front. Artifacts stay under nlp/mlruns/ on the artifacts bucket. IAP is
# switched on with gcloud after the first apply — see
# modules/mlflow/README.md.
module "mlflow" {
  source = "../../modules/mlflow"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  mlflow_sa_email = module.iam.mlflow_sa_email
  artifact_root   = "${module.storage.tf_artifacts_bucket_url}/nlp/mlruns"

  # Workbench logs runs through IAP. Literal, as everywhere a for_each
  # takes an SA email.
  client_sa_emails = [
    "${var.name_prefix}-ml-trainer-sa-${local.env}@${var.project_id}.iam.gserviceaccount.com",
  ]

  # People: the reporting views' readers, the same list the dashboard let
  # through IAP before it was retired.
  viewer_emails = var.report_viewer_emails

  deployer_sa_email = module.iam.cloud_build_sa_email
}

# Dataform repository for the reporting views. The SQL lives in the repo
# root (definitions/); merges to main are compiled and run by Cloud Build.
# The GitHub token secret needs a version before the repository can fetch
# — see modules/dataform/README.md.
module "dataform" {
  source = "../../modules/dataform"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  github_owner = "MarcinMazuro"
  github_repo  = "pop-vibe-check"

  dataform_sa_email = module.iam.dataform_sa_email
  deployer_sa_email = module.iam.cloud_build_sa_email
  editor_emails     = var.dataform_editor_emails
}

# Alert policies for the streaming path: job failure, a job left running
# (the cost guard), an ageing replay backlog, and dead-lettered records.
# Notification channels come from the budgets module so alerts reach the
# same recipients as budget notifications.
module "monitoring" {
  source = "../../modules/monitoring"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region

  notification_channel_ids = values(module.budgets.notification_channel_ids)

  dataflow_subscription_name = module.pubsub.dataflow_subscription_name
  dlq_subscription_name      = module.pubsub.dlq_subscription_name

  max_job_runtime_hours     = var.dataflow_max_job_runtime_hours
  backlog_age_alert_seconds = var.replay_backlog_age_alert_seconds
}

# Vertex AI Workbench + Endpoint for DistilBERT. Both gates default OFF
# (count = 0) so a routine apply does not start a training VM — the same
# shape reddit_image_uri uses to keep the Reddit job on a placeholder.
# Workbench and Endpoint serving are CPU-only (keep accelerator_count at
# 0). Flip enable_nlp_workbench / enable_nlp_endpoint via -var for a
# training or serving session; see terraform/modules/vertex_nlp/README.md.
module "vertex_nlp" {
  source = "../../modules/vertex_nlp"

  project_id  = var.project_id
  name_prefix = var.name_prefix
  env         = local.env
  region      = var.region
  labels      = local.labels

  trainer_sa_email         = module.iam.ml_trainer_sa_email
  dataflow_worker_sa_email = module.iam.dataflow_worker_sa_email
  # Replays with _DEPLOY_MODEL run as the Cloud Build SA.
  deployer_sa_email = module.iam.cloud_build_sa_email
  network_id        = module.network.network_id
  subnet_id         = module.network.subnet_id

  enable_workbench               = var.enable_nlp_workbench
  workbench_desired_state        = var.nlp_workbench_desired_state
  workbench_owners               = var.nlp_workbench_owners
  workbench_machine_type         = var.nlp_workbench_machine_type
  workbench_accelerator_type     = var.nlp_workbench_accelerator_type
  workbench_accelerator_count    = var.nlp_workbench_accelerator_count
  workbench_idle_timeout_seconds = var.nlp_workbench_idle_timeout_seconds
  enable_endpoint                = var.enable_nlp_endpoint
}
