# Emails of the four CI identities, for the triggers (later in 7B) and verification.

output "sa_emails" {
  description = "CI service account emails by job: pr, build, deploy, drift."
  value = {
    pr     = google_service_account.pr.email
    build  = google_service_account.build.email
    deploy = google_service_account.deploy.email
    drift  = google_service_account.drift.email
  }
}
