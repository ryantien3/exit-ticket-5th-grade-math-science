# The 2nd gen GitHub connection (decision a), created by hand because GitHub needs a human
# to authorize and install the app (7B):
#   gcloud builds connections create github exit-ticket-github --region=us-east4
# then adopted here with import blocks, the Phase 5 pattern. Cloud Build stored the OAuth
# token in a regional Secret Manager secret; Terraform manages that container and who may
# read it, never the token's value (no secret version resource anywhere).

locals {
  connection_name   = "exit-ticket-github"
  token_secret_id   = "exit-ticket-github-github-oauthtoken-27e599" # named by Cloud Build
  token_secret_path = "projects/${var.project_id}/locations/${var.region}/secrets/${local.token_secret_id}"
}

import {
  to = google_cloudbuildv2_connection.github
  id = "projects/${var.project_id}/locations/${var.region}/connections/${local.connection_name}"
}

resource "google_cloudbuildv2_connection" "github" {
  location = var.region
  name     = local.connection_name

  github_config {
    app_installation_id = var.github_app_installation_id
    authorizer_credential {
      oauth_token_secret_version = "${local.token_secret_path}/versions/latest"
    }
  }
}

# --- The token's secret: container and access only ---------------------------------------

import {
  to = google_secret_manager_regional_secret.github_token
  id = local.token_secret_path
}

resource "google_secret_manager_regional_secret" "github_token" {
  location  = var.region
  secret_id = local.token_secret_id

  # Terraform refuses to destroy it: deleting the secret breaks the connection.
  deletion_protection = true
}

import {
  to = google_secret_manager_regional_secret_iam_member.github_token_agent
  id = "${local.token_secret_path} roles/secretmanager.secretAccessor ${local.cloudbuild_service_agent}"
}

# The service agent reads the token whenever it talks to GitHub. It granted this to itself
# during the browser flow; this block adopts it, so a wider grant would show up as drift.
resource "google_secret_manager_regional_secret_iam_member" "github_token_agent" {
  location  = var.region
  secret_id = google_secret_manager_regional_secret.github_token.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.cloudbuild_service_agent
}

# --- The repository link ----------------------------------------------------------------

# Points the connection at this one repository; triggers hang off it.
resource "google_cloudbuildv2_repository" "exit_ticket" {
  location          = var.region
  name              = "exit-ticket-5th-grade-math-science"
  parent_connection = google_cloudbuildv2_connection.github.name
  remote_uri        = var.github_repo_uri
}
