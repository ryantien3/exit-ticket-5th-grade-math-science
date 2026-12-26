# The daily drift check (Phase 7A design, section 8):
#   Cloud Scheduler, 10:00 UTC --> Pub/Sub topic ci-drift --> trigger drift, as ci-drift
# The build runs a read-only terraform plan in every layer and goes red if any layer differs
# from what is expected (cloudbuild/drift.yaml, cloudbuild/scripts/drift.sh).
#
# Nobody needs permission to start builds: Scheduler only publishes a message, and Cloud Build
# itself turns the message into a build. ci-drift can't start builds either.

# The message's content doesn't matter; its arrival is the signal.
resource "google_pubsub_topic" "drift" {
  name = "ci-drift"
}

# Three Scheduler jobs per billing account are free; this is the only one.
resource "google_cloud_scheduler_job" "drift" {
  region      = var.region
  name        = "ci-drift"
  description = "Daily: start the Terraform drift check (Pub/Sub ci-drift -> trigger drift)"
  schedule    = "0 10 * * *"
  # UTC, so runs are always exactly 24 h apart: the "No drift check in 25 hours" alert (monitoring
  # layer) depends on it. 05:00 in New York in winter, 06:00 in summer; outside sessions.
  time_zone = "Etc/UTC"

  pubsub_target {
    topic_name = google_pubsub_topic.drift.id
    data       = base64encode("drift")
  }
}

# A Pub/Sub trigger has no commit of its own, so it names what to build (main) and where its
# config comes from (main as well), like deploy-manual. Only reviewed code runs as ci-drift.
resource "google_cloudbuild_trigger" "drift" {
  location        = var.region
  name            = "drift"
  description     = "Daily (Scheduler -> Pub/Sub ci-drift): read-only terraform plan in every layer"
  service_account = google_service_account.drift.id

  pubsub_config {
    topic = google_pubsub_topic.drift.id
  }

  source_to_build {
    repository = google_cloudbuildv2_repository.exit_ticket.id
    ref        = "refs/heads/main"
    repo_type  = "GITHUB"
  }

  git_file_source {
    repository = google_cloudbuildv2_repository.exit_ticket.id
    path       = "cloudbuild/drift.yaml"
    revision   = "refs/heads/main"
    repo_type  = "GITHUB"
  }

  # Inputs the plans need that aren't in git (the layers' tfvars are gitignored). None is a
  # credential: they're readable by principals of this project, never by the public, and
  # never sent to GitHub (design, section 5). The build never echoes them.
  substitutions = {
    _ADMIN_MEMBER               = var.admin_member
    _GITHUB_APP_INSTALLATION_ID = tostring(var.github_app_installation_id)
    _GITHUB_REPO_URI            = var.github_repo_uri
  }
}
