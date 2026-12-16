# Cloud Build triggers (Phase 7A design, section 3). Each names exactly one service account;
# a serviceAccount written in a build config is ignored for triggered builds. All in the
# connection's region. No included/ignored-file filters, on purpose: a required status check
# that a filter skipped would never report, and GitHub would block that PR forever.
#
# include_build_logs is left unset on every trigger: INCLUDE_BUILD_LOGS_WITH_STATUS would copy
# build logs into the GitHub check, which on a public repo makes them public.

# Every pull request to main. The config is read from the PR's own commit, so this runs as
# ci-pr-check, which can only write logs.
resource "google_cloudbuild_trigger" "pr_check" {
  location        = var.region
  name            = "pr-check"
  description     = "PR to main: tests, image builds without push, terraform fmt/validate"
  service_account = google_service_account.pr.id
  filename        = "cloudbuild/pr-check.yaml"

  repository_event_config {
    repository = google_cloudbuildv2_repository.exit_ticket.id

    pull_request {
      branch = "^main$"
      # Owner and collaborators: builds start at once. Anyone else (a fork): the build waits
      # until an owner or collaborator comments /gcbrun on the PR, after reading the diff.
      comment_control = "COMMENTS_ENABLED_FOR_EXTERNAL_CONTRIBUTORS_ONLY"
    }
  }
}

# Every push to main (in practice: every merged PR), as ci-build. Tests, then both images
# tagged with the commit's short SHA, pushed with provenance. The config is read from main.
resource "google_cloudbuild_trigger" "build_push" {
  location        = var.region
  name            = "build-push"
  description     = "Push to main: tests, build api and web, push as :SHORT_SHA with provenance"
  service_account = google_service_account.build.id
  filename        = "cloudbuild/build-push.yaml"

  repository_event_config {
    repository = google_cloudbuildv2_repository.exit_ticket.id

    push {
      branch = "^main$"
    }
  }
}

# The same push, as ci-deploy. Not chained to build-push on purpose: ci-build can't start
# builds as ci-deploy. The deploy checks whether the cluster and Cloud SQL are up (else a green
# "SKIPPED"), then waits for this commit's images to appear.
resource "google_cloudbuild_trigger" "deploy_on_push" {
  location        = var.region
  name            = "deploy-on-push"
  description     = "Push to main: deploy that commit if the cluster and Cloud SQL are up, else SKIPPED"
  service_account = google_service_account.deploy.id
  filename        = "cloudbuild/deploy.yaml"

  repository_event_config {
    repository = google_cloudbuildv2_repository.exit_ticket.id

    push {
      branch = "^main$"
    }
  }
}

# Run by hand at session start (gcloud builds triggers run deploy-manual --region=us-east4
# --branch=main), or with --sha=OLDER and _SKIP_MIGRATE=true for a rollback. A manual trigger
# has no event, so it names its source (main) and where its config comes from (main as well).
resource "google_cloudbuild_trigger" "deploy_manual" {
  location        = var.region
  name            = "deploy-manual"
  description     = "Manual: deploy main (or --sha) to the cluster; session start and rollback"
  service_account = google_service_account.deploy.id

  source_to_build {
    repository = google_cloudbuildv2_repository.exit_ticket.id
    ref        = "refs/heads/main"
    repo_type  = "GITHUB"
  }

  git_file_source {
    repository = google_cloudbuildv2_repository.exit_ticket.id
    path       = "cloudbuild/deploy.yaml"
    revision   = "refs/heads/main"
    repo_type  = "GITHUB"
  }

  substitutions = {
    _SKIP_MIGRATE = "false"
  }
}
