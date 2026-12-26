variable "project_id" {
  description = "GCP project ID. Set it in terraform.tfvars (gitignored)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a project ID (6-30 lowercase letters, digits or hyphens), not a name or number."
  }
}

variable "admin_member" {
  description = "You, as an IAM member (\"user:EMAIL\"). Alerts go to this address. Set it in terraform.tfvars; the drift build gets it from its trigger."
  type        = string

  validation {
    condition     = startswith(var.admin_member, "user:")
    error_message = "admin_member must look like \"user:EMAIL\"."
  }
}

variable "session_alert_after" {
  description = "How long Cloud SQL or a cluster may run before the session alert fires. Lower it (\"600s\") only to test the alert."
  type        = string
  default     = "21600s" # 6 hours

  validation {
    condition     = can(regex("^[0-9]+s$", var.session_alert_after)) && try(tonumber(trimsuffix(var.session_alert_after, "s")) % 60 == 0, false)
    error_message = "session_alert_after must be whole minutes in seconds, like \"21600s\"."
  }
}
