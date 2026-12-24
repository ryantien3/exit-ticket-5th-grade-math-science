variable "project_id" {
  description = "GCP project ID. Set it in terraform.tfvars (gitignored)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a project ID (6-30 lowercase letters, digits or hyphens), not a name or number."
  }
}

variable "region" {
  description = "Region of the Cloud Build connection and triggers. Same as everything else."
  type        = string
  default     = "us-east4"
}

variable "admin_member" {
  description = "You, as an IAM member (\"user:EMAIL\"). Passed to the drift trigger as _ADMIN_MEMBER, for planning the foundation layer. Set it in terraform.tfvars."
  type        = string

  validation {
    condition     = startswith(var.admin_member, "user:")
    error_message = "admin_member must look like \"user:EMAIL\"."
  }
}

variable "connection_setup" {
  description = "true only while creating the GitHub connection: grants the Cloud Build service agent the custom setup role."
  type        = bool
  default     = false
}

variable "github_app_installation_id" {
  description = "Installation ID of the Cloud Build GitHub App (github.com/settings/installations/ID). Set it in terraform.tfvars."
  type        = number
}

variable "github_repo_uri" {
  description = "HTTPS clone URI of this repository (https://github.com/OWNER/REPO.git). Set it in terraform.tfvars."
  type        = string

  validation {
    condition     = can(regex("^https://github\\.com/[^/]+/[^/]+\\.git$", var.github_repo_uri))
    error_message = "github_repo_uri must look like https://github.com/OWNER/REPO.git."
  }
}
