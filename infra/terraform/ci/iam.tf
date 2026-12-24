# Every grant from the Phase 7A design, section 4, at the narrowest level each role allows.
# Only *_iam_member: it adds one member to one role and leaves every other member alone.
# Never *_iam_policy or *_iam_binding (they can silently remove grants made elsewhere).
#
# Deliberately NOT granted (design section 4): basic roles, cloudbuild.builds.editor,
# iam.serviceAccountUser to any CI SA, access to app secrets, Cloud SQL login, write on
# the state bucket, container.admin, and anything at all to the legacy Cloud Build SA.

# --- Project level: roles that can't be scoped to a single resource ----------------------

locals {
  project_roles = {
    # Every build writes its logs to Cloud Logging (CLOUD_LOGGING_ONLY). Log writing can't
    # be granted per log.
    "pr-logs"     = { sa = google_service_account.pr, role = "roles/logging.logWriter" }
    "build-logs"  = { sa = google_service_account.build, role = "roles/logging.logWriter" }
    "deploy-logs" = { sa = google_service_account.deploy, role = "roles/logging.logWriter" }
    "drift-logs"  = { sa = google_service_account.drift, role = "roles/logging.logWriter" }

    # Deploy: reach the cluster through the DNS endpoint (container.clusters.connect) and
    # manage namespaced objects. GKE IAM can't name one cluster; RBAC could, but RBAC
    # objects would vanish with the cluster every session.
    "deploy-gke" = { sa = google_service_account.deploy, role = "roles/container.developer" }
    # Deploy: read the instance state for the skip check. Cloud SQL has no per-instance IAM.
    "deploy-sql" = { sa = google_service_account.deploy, role = "roles/cloudsql.viewer" }

    # Drift: plan refreshes every resource, so it reads each one's settings and IAM.
    # Metadata only. Expected list; proven in 7D by planning as ci-drift.
    "drift-network"  = { sa = google_service_account.drift, role = "roles/compute.networkViewer" }
    "drift-gke"      = { sa = google_service_account.drift, role = "roles/container.clusterViewer" }
    "drift-sql"      = { sa = google_service_account.drift, role = "roles/cloudsql.viewer" }
    "drift-iam"      = { sa = google_service_account.drift, role = "roles/iam.securityReviewer" }
    "drift-secrets"  = { sa = google_service_account.drift, role = "roles/secretmanager.viewer" }
    "drift-pubsub"   = { sa = google_service_account.drift, role = "roles/pubsub.viewer" }
    "drift-services" = { sa = google_service_account.drift, role = "roles/serviceusage.serviceUsageViewer" }
    "drift-project"  = { sa = google_service_account.drift, role = "roles/browser" }
    # Added in 7D, when the drift check took in this ci layer. Triggers and Scheduler jobs
    # have no IAM of their own. builds.viewer reads triggers and build metadata, not logs.
    "drift-triggers"  = { sa = google_service_account.drift, role = "roles/cloudbuild.builds.viewer" }
    "drift-scheduler" = { sa = google_service_account.drift, role = "roles/cloudscheduler.viewer" }
  }
}

resource "google_project_iam_member" "this" {
  for_each = local.project_roles

  project = var.project_id
  role    = each.value.role
  member  = each.value.sa.member
}

# --- The image repository ---------------------------------------------------------------

# Build: push images to exit-ticket, and to no other repository.
resource "google_artifact_registry_repository_iam_member" "build_writer" {
  location   = var.region
  repository = local.repository_id
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.build.member
}

# Deploy: look up the digest of the image tagged with the commit's short SHA.
resource "google_artifact_registry_repository_iam_member" "deploy_reader" {
  location   = var.region
  repository = local.repository_id
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.deploy.member
}

# Drift: refresh the repository's settings and cleanup policy.
resource "google_artifact_registry_repository_iam_member" "drift_reader" {
  location   = var.region
  repository = local.repository_id
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.drift.member
}

# --- The Terraform state bucket ---------------------------------------------------------

# Drift: read every layer's state (terraform_remote_state too). No write: plans run with
# -lock=false, so no lock objects are ever created.
resource "google_storage_bucket_iam_member" "drift_state_objects" {
  bucket = local.state_bucket
  role   = "roles/storage.objectViewer"
  member = google_service_account.drift.member
}

# Drift: read the bucket's own settings (the bootstrap layer refreshes the bucket). Legacy
# roles can only be granted on a bucket. Its effect under uniform bucket-level access is
# proven in 7D.
resource "google_storage_bucket_iam_member" "drift_state_bucket" {
  bucket = local.state_bucket
  role   = "roles/storage.legacyBucketReader"
  member = google_service_account.drift.member
}

# --- The analytics dataset --------------------------------------------------------------

# Drift: read dataset, table and view definitions. metadataViewer can't read rows.
resource "google_bigquery_dataset_iam_member" "drift_metadata" {
  dataset_id = local.dataset_id
  role       = "roles/bigquery.metadataViewer"
  member     = google_service_account.drift.member
}

# Drift (7D): read the GitHub connection and its repository link, on this connection only.
# The connection holds only the name of the token's secret version, never the token.
resource "google_cloudbuildv2_connection_iam_member" "drift_viewer" {
  location = var.region
  name     = google_cloudbuildv2_connection.github.name
  role     = "roles/cloudbuild.connectionViewer"
  member   = google_service_account.drift.member
}

# --- You, on ci-drift only --------------------------------------------------------------

# Lets you run terraform plan as ci-drift from the Mac (GOOGLE_IMPERSONATE_SERVICE_ACCOUNT)
# to find missing roles without waiting for builds. Removable after 7D.
resource "google_service_account_iam_member" "admin_impersonates_drift" {
  service_account_id = google_service_account.drift.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = var.admin_member
}
