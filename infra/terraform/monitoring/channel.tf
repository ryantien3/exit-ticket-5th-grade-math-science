# Where every alert goes. The address comes from admin_member, so it's never in git (it is in this
# layer's state, like your address in foundation's).
resource "google_monitoring_notification_channel" "email" {
  display_name = "Exit Ticket alerts (email)"
  type         = "email"

  labels = {
    email_address = trimprefix(var.admin_member, "user:")
  }
}
