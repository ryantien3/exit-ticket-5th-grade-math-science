# Every API the project uses: Phase 1's thirteen, plus what later phases needed.
locals {
  services = toset([
    "artifactregistry.googleapis.com",
    "bigquery.googleapis.com",
    # BigQuery subscriptions write through the Storage Write API (Phase 6). Enabled automatically
    # as a dependency of bigquery.googleapis.com; listed so the pipeline doesn't rely on that.
    "bigquerystorage.googleapis.com",
    "cloudbuild.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    # Cloud Scheduler starts the daily Terraform drift check (Phase 7, via Pub/Sub).
    "cloudscheduler.googleapis.com",
    "compute.googleapis.com",
    # Container Analysis stores the SLSA build provenance that build-push requests with
    # requestedVerifyOption: VERIFIED (Phase 7C). Without it the images push but the build
    # fails ("Failed to verify build"). Metadata storage only, free; vulnerability scanning is
    # a different API (containerscanning), deliberately not enabled because it bills per image.
    "containeranalysis.googleapis.com",
    "container.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "pubsub.googleapis.com",
    "secretmanager.googleapis.com",
    "servicenetworking.googleapis.com",
    "serviceusage.googleapis.com",
    "sqladmin.googleapis.com",
    "storage.googleapis.com",
  ])
}

resource "google_project_service" "this" {
  for_each = local.services
  service  = each.key

  # Removing an API from this list (or destroying this layer) only stops Terraform managing
  # it; the API stays on. Turning an API off can break everything that uses it, including
  # resources in other layers and the state bucket itself.
  disable_on_destroy         = false
  disable_dependent_services = false
}
