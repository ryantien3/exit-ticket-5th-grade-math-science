# Credentials come from Application Default Credentials. No key files.
provider "google" {
  project = var.project_id
}

# The ci layer's outputs (trigger IDs), read from its state in the same bucket. Read-only, and
# nothing reads this layer, so it can be destroyed at any time (first, in a full teardown).
data "terraform_remote_state" "ci" {
  backend = "gcs"
  config = {
    bucket = "${var.project_id}-tfstate"
    prefix = "ci"
  }
}

locals {
  trigger_ids = data.terraform_remote_state.ci.outputs.trigger_ids

  # The entry Cloud Build writes to the Admin Activity audit log when a build ENDS, green or red.
  # It's the build's result, not its text: a build whose only reason is in statusDetail (7C) ends
  # its log with DONE, but its closing entry is still ERROR (docs/phase-8a-plan.md, section 2.1).
  # CreateBuild only: builds started by hand also write a RunBuildTrigger entry.
  build_ended = [
    "logName=\"projects/${var.project_id}/logs/cloudaudit.googleapis.com%2Factivity\"",
    "protoPayload.methodName=\"google.devtools.cloudbuild.v1.CloudBuild.CreateBuild\"",
    "operation.last=true",
    "resource.type=\"build\"",
  ]
}
