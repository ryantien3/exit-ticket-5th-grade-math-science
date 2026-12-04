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
