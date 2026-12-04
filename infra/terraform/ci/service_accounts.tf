# One identity per pipeline job (Phase 7A design, section 4). Each trigger names exactly one
# of these; every step of its builds runs as it. No keys: Cloud Build's service agent mints
# short-lived tokens for them.

# Runs code from pull requests, including forks after an owner's /gcbrun. Holds nothing
# but log writing, on purpose.
resource "google_service_account" "pr" {
  account_id   = "ci-pr-check"
  display_name = "CI: pull request checks"
  description  = "pr-check trigger: tests, image builds without push, terraform fmt/validate"

  # A recreated SA gets a new unique_id, and every grant to the old one breaks.
  deletion_policy = "PREVENT"
}

# Builds both images on main and pushes them to the one repository.
resource "google_service_account" "build" {
  account_id   = "ci-build"
  display_name = "CI: build and push images"
  description  = "build-push trigger: tests, build api and web, push to exit-ticket"

  deletion_policy = "PREVENT"
}

# Deploys to GKE through the DNS endpoint. Can run pods as the app's identity (Workload
# Identity), so its config is read only from a protected main.
resource "google_service_account" "deploy" {
  account_id   = "ci-deploy"
  display_name = "CI: deploy to GKE"
  description  = "deploy triggers: render manifests, kubectl apply, rollout, smoke test"

  deletion_policy = "PREVENT"
}

# Runs terraform plan in every layer. Reads, never writes.
resource "google_service_account" "drift" {
  account_id   = "ci-drift"
  display_name = "CI: Terraform drift check"
  description  = "drift trigger: read-only terraform plan in every layer"

  deletion_policy = "PREVENT"
}
