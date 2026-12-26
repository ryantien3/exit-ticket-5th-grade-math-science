output "dashboard_url" {
  description = "The Exit Ticket dashboard in the Cloud console."
  value       = "https://console.cloud.google.com/monitoring/dashboards/builder/${reverse(split("/", google_monitoring_dashboard.main.id))[0]}?project=${var.project_id}"
}
