variable "project_id" {
  description = "GCP project ID."
  type        = string
}

variable "name_prefix" {
  description = "Short release prefix prepended to Workbench and Endpoint names (e.g. 'co' for Clair Obscur)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*[a-z0-9]$", var.name_prefix)) && length(var.name_prefix) <= 8
    error_message = "name_prefix must be 2-8 chars, lowercase alphanumeric or hyphen, start with a letter, end alphanumeric."
  }
}

variable "env" {
  description = "Environment name (e.g. 'dev', 'prod'). Suffixed into resource names."
  type        = string
}

variable "region" {
  description = "GCP region for the Vertex AI Endpoint. Project standard is europe-central2. Workbench lives in a zone of this region (see workbench_zone)."
  type        = string
}

variable "labels" {
  description = "Labels applied to every resource that supports them."
  type        = map(string)
}

variable "trainer_sa_email" {
  description = "Email of the ML trainer SA — attached to Workbench, granted roles/aiplatform.user so it can upload models and (when the endpoint is up) deploy them."
  type        = string
}

variable "dataflow_worker_sa_email" {
  description = "Email of the Dataflow worker SA — granted roles/aiplatform.user so ClassifyBatch can call Endpoint.predict. Always granted; the endpoint itself stays gated."
  type        = string
}

variable "network_id" {
  description = "Fully-qualified VPC resource ID the Workbench instance attaches to (Private Google Access, no public IP)."
  type        = string
}

variable "subnet_id" {
  description = "Fully-qualified subnet resource ID the Workbench instance attaches to."
  type        = string
}

variable "enable_workbench" {
  description = <<-EOT
    Create the Workbench instance. Default false so `terraform apply`
    never starts a training VM. Flip to true for a session, then stop
    the instance (or set enable_workbench back to false) when finished.
    Even when true, workbench_desired_state defaults to STOPPED so the
    VM exists without burning hours until an operator starts it.
    Machine is CPU-only; leave workbench_accelerator_count at 0.
  EOT
  type        = bool
  default     = false
}

variable "workbench_zone" {
  description = <<-EOT
    Zone for the Workbench VM. Default europe-central2-b. Restricted to
    europe-central2-b or europe-central2-c.
  EOT
  type        = string
  default     = "europe-central2-b"

  validation {
    condition     = can(regex("^europe-central2-[bc]$", var.workbench_zone))
    error_message = "workbench_zone must be europe-central2-b or europe-central2-c."
  }
}

variable "workbench_machine_type" {
  description = "GCE machine type for Workbench. Default e2-standard-4 (CPU). Use n2-standard-16 for XLM-R v2."
  type        = string
  default     = "e2-standard-4"
}

variable "workbench_accelerator_type" {
  description = <<-EOT
    Guest accelerator type. Leave empty — serving and training are
    CPU-only. Required only if workbench_accelerator_count > 0.
  EOT
  type        = string
  default     = ""
}

variable "workbench_accelerator_count" {
  description = <<-EOT
    Guest accelerator count. Keep at 0 (omits accelerator_configs,
    CPU-only). Do not raise this for the DistilBERT path.
  EOT
  type        = number
  default     = 0

  validation {
    condition     = var.workbench_accelerator_count >= 0
    error_message = "workbench_accelerator_count must be >= 0."
  }
}

variable "workbench_idle_timeout_seconds" {
  description = <<-EOT
    Idle shutdown in seconds. 0 omits the metadata key and disables auto-stop
    (GCP rejects the value 0; empty/absent is the documented off switch).
    Enabled values must be 600–86400 (10 min–24 h). 10800 is 3 hours.
  EOT
  type        = number
  default     = 0

  validation {
    condition = (
      var.workbench_idle_timeout_seconds == 0 ||
      (var.workbench_idle_timeout_seconds >= 600 && var.workbench_idle_timeout_seconds <= 86400)
    )
    error_message = "workbench_idle_timeout_seconds must be 0 (disabled) or 600–86400."
  }
}

variable "workbench_desired_state" {
  description = "ACTIVE or STOPPED. Default STOPPED so enabling the resource still does not start the VM until an operator opts in."
  type        = string
  default     = "STOPPED"

  validation {
    condition     = contains(["ACTIVE", "STOPPED"], var.workbench_desired_state)
    error_message = "workbench_desired_state must be ACTIVE or STOPPED."
  }
}

variable "workbench_owners" {
  description = "IAM emails granted instance owner on the Workbench VM (can open Jupyter). Empty is valid when the instance is gated off; set this before enable_workbench=true."
  type        = list(string)
  default     = []
}

variable "enable_endpoint" {
  description = <<-EOT
    Create the Vertex AI Endpoint resource. Default false so `terraform apply`
    does not expose a serving endpoint. Model versions are training artifacts
    and are *not* stored in Terraform state — this flag only creates the
    empty Endpoint. Deploying a model onto it (the CPU replica) is a
    runbook step, not an apply.
  EOT
  type        = bool
  default     = false
}

variable "deployer_sa_email" {
  description = "SA that deploys and undeploys serving replicas around a replay (the Cloud Build SA running dataflow/replay.cloudbuild.yaml with _DEPLOY_MODEL). Granted roles/aiplatform.user. Null skips the grant."
  type        = string
  default     = null
}
