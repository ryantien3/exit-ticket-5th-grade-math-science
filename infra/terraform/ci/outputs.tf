# Emails of the four CI identities and the trigger names, for gcloud and verification.

output "sa_emails" {
  description = "CI service account emails by job: pr, build, deploy, drift."
  value = {
    pr     = google_service_account.pr.email
    build  = google_service_account.build.email
    deploy = google_service_account.deploy.email
    drift  = google_service_account.drift.email
  }
}

output "pr_check_trigger" {
  description = "pr-check trigger name, for gcloud builds triggers describe/list."
  value       = google_cloudbuild_trigger.pr_check.name
}

output "triggers" {
  description = "Phase 7C trigger names: build-push, deploy-on-push, deploy-manual."
  value = [
    google_cloudbuild_trigger.build_push.name,
    google_cloudbuild_trigger.deploy_on_push.name,
    google_cloudbuild_trigger.deploy_manual.name,
  ]
}

output "trigger_ids" {
  description = "Trigger name -> ID. The monitoring layer filters build results by ID."
  value = {
    for trigger in [
      google_cloudbuild_trigger.pr_check,
      google_cloudbuild_trigger.build_push,
      google_cloudbuild_trigger.deploy_on_push,
      google_cloudbuild_trigger.deploy_manual,
      google_cloudbuild_trigger.drift,
    ] : trigger.name => trigger.trigger_id
  }
}

output "drift_trigger" {
  description = "Phase 7D drift trigger and the Scheduler job that starts it daily."
  value = {
    trigger   = google_cloudbuild_trigger.drift.name
    scheduler = google_cloud_scheduler_job.drift.name
    topic     = google_pubsub_topic.drift.name
  }
}
