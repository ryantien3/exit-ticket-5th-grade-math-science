# Creating a 2nd gen GitHub connection (the browser flow) makes the Cloud Build service agent
# create a Secret Manager secret for the OAuth token and grant itself secretAccessor on it.
# It needs a handful of project-level secret permissions for that, found one error at a time:
#   "could not assert Secret Manager permissions ... secretmanager.secrets.create and
#    secretmanager.secrets.setIamPolicy" (the gcloud create, 7B), then in the browser
#   callback "secretmanager.versions.add" and "secretmanager.secrets.getIamPolicy" denied.
# None of them can read a secret's value.
#
# roles/secretmanager.admin would also let it read every app secret's value, so this is a
# custom role with exactly those permissions. The grant exists only while
# connection_setup = true: switch it on, create the connection, switch it off. The agent
# keeps only secretAccessor on its own secret.

# Kept even when unused: a deleted custom role lingers and its ID can't be reused for weeks.
resource "google_project_iam_custom_role" "connection_setup" {
  role_id     = "cloudBuildConnectionSetup"
  title       = "Cloud Build connection setup"
  description = "Create the GitHub token secret and set its IAM policy. Granted only while creating a connection."
  stage       = "GA"
  permissions = [
    "secretmanager.secrets.create",
    "secretmanager.secrets.setIamPolicy",
    # Not in the create-time error: the browser callback stores the token as a version,
    # then edits the secret's IAM policy read-modify-write (get before set). secrets.get
    # reads metadata only (name, labels, replication), never a value.
    "secretmanager.versions.add",
    "secretmanager.secrets.getIamPolicy",
    "secretmanager.secrets.get",
  ]
}

resource "google_project_iam_member" "connection_setup" {
  count = var.connection_setup ? 1 : 0

  project = var.project_id
  role    = google_project_iam_custom_role.connection_setup.name
  member  = local.cloudbuild_service_agent
}
