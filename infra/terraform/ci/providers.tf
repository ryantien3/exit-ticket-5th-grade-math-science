# Credentials come from Application Default Credentials. No key files.
provider "google" {
  project = var.project_id
  region  = var.region

  # Every resource this layer creates gets these labels (where the resource supports labels).
  default_labels = {
    app   = "exit-ticket"
    env   = "dev"
    layer = "ci"
  }
}

# Foundation's outputs (the image repository path), read from its state in the same bucket.
# Read-only: dependencies flow one way, and foundation never reads this layer.
data "terraform_remote_state" "foundation" {
  backend = "gcs"
  config = {
    bucket = "${var.project_id}-tfstate"
    prefix = "foundation"
  }
}

locals {
  foundation = data.terraform_remote_state.foundation.outputs

  # Names owned by other layers. Literal on purpose: reading analytics' or bootstrap's
  # state just for a name would add a dependency for no benefit.
  repository_id = "exit-ticket"               # foundation: Artifact Registry repository
  state_bucket  = "${var.project_id}-tfstate" # bootstrap: Terraform state bucket
  dataset_id    = "exit_ticket_analytics"     # analytics: BigQuery dataset

  # Google-managed account that runs Cloud Build for this project. Built from the project
  # number (a foundation output), never hard-coded.
  cloudbuild_service_agent = "serviceAccount:service-${local.foundation.project_number}@gcp-sa-cloudbuild.iam.gserviceaccount.com"
}
