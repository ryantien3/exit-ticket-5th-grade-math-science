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
    "drift-secrets"  = { sa = google_service_account.drift, role = "roles/secretmanager.viewer" }
    "drift-pubsub"   = { sa = google_service_account.drift, role = "roles/pubsub.viewer" }
    "drift-services" = { sa = google_service_account.drift, role = "roles/serviceusage.serviceUsageViewer" }
    "drift-project"  = { sa = google_service_account.drift, role = "roles/browser" }
    # Added in 7D, when the drift check took in this ci layer. Triggers and Scheduler jobs
    # have no IAM of their own. builds.viewer reads triggers and build metadata, not logs.
    "drift-triggers"  = { sa = google_service_account.drift, role = "roles/cloudbuild.builds.viewer" }
    "drift-scheduler" = { sa = google_service_account.drift, role = "roles/cloudscheduler.viewer" }
    # Added in 8B for the monitoring layer: its alert policies, email channel and dashboard.
    "drift-alerts"     = { sa = google_service_account.drift, role = "roles/monitoring.alertPolicyViewer" }
    "drift-channels"   = { sa = google_service_account.drift, role = "roles/monitoring.notificationChannelViewer" }
    "drift-dashboards" = { sa = google_service_account.drift, role = "roles/monitoring.dashboardViewer" }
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

# Drift (8B): read the definition of a log-based metric. The predefined role with this permission,
# logging.viewer, could also read every log, so this custom role holds just the one permission.
resource "google_project_iam_custom_role" "log_metric_reader" {
  role_id     = "logMetricReader"
  title       = "Log-based metric reader"
  description = "Read log-based metric definitions, not logs. For the drift check."
  stage       = "GA"
  permissions = ["logging.logMetrics.get"]
}

resource "google_project_iam_member" "drift_log_metrics" {
  project = var.project_id
  role    = google_project_iam_custom_role.log_metric_reader.name
  member  = google_service_account.drift.member
}

# Drift (8B): read who has access to what, plus service accounts and custom roles. Replaces
# iam.securityReviewer, which has over 2,600 permissions, including reading every log. Project
# and secret IAM policies are missing here on purpose: browser and secretmanager.viewer read them.
# A new kind of *_iam_member in any layer may need its getIamPolicy permission added here.
resource "google_project_iam_custom_role" "iam_policy_reader" {
  role_id     = "iamPolicyReader"
  title       = "IAM policy reader"
  description = "Read the IAM policies, service accounts and custom roles Terraform manages. For the drift check."
  stage       = "GA"
  permissions = [
    "artifactregistry.repositories.getIamPolicy",
    "bigquery.datasets.getIamPolicy",
    "bigquery.tables.getIamPolicy",
    "cloudbuild.connections.getIamPolicy",
    "iam.roles.get",
    "iam.serviceAccounts.get",
    "iam.serviceAccounts.getIamPolicy",
    "pubsub.subscriptions.getIamPolicy",
    "pubsub.topics.getIamPolicy",
    "storage.buckets.getIamPolicy",
  ]
}

resource "google_project_iam_member" "drift_iam_policies" {
  project = var.project_id
  role    = google_project_iam_custom_role.iam_policy_reader.name
  member  = google_service_account.drift.member
}

# No human can impersonate ci-drift. During 7D you had serviceAccountTokenCreator on it, to
# plan every layer as ci-drift from the Mac (GOOGLE_IMPERSONATE_SERVICE_ACCOUNT) and find
# missing roles without waiting for builds; removed once its roles were proven. To test new
# roles again: add a google_service_account_iam_member for var.admin_member back, temporarily.
