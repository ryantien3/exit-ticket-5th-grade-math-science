# A session left running: the two things that bill by the hour. Both metrics exist only while their
# resource runs (docs/phase-8a-plan.md, section 2.2), so "has data for 6 hours" means "has been up
# for 6 hours", and no data means nothing to alert on.
locals {
  session_metrics = {
    "Cloud SQL is running" = "resource.type=\"cloudsql_database\" AND metric.type=\"cloudsql.googleapis.com/database/up\""
    "a GKE cluster exists" = "resource.type=\"k8s_cluster\" AND metric.type=\"kubernetes.io/cluster/version\""
  }
}

resource "google_monitoring_alert_policy" "session" {
  display_name = "Session still running after 6 hours"
  combiner     = "OR"
  severity     = "WARNING"

  dynamic "conditions" {
    for_each = local.session_metrics

    content {
      display_name = conditions.key

      condition_threshold {
        filter                  = conditions.value
        comparison              = "COMPARISON_GT"
        threshold_value         = 0
        duration                = var.session_alert_after
        evaluation_missing_data = "EVALUATION_MISSING_DATA_INACTIVE"

        aggregations {
          alignment_period = "300s"
          # Any data at all, whatever its value: a database that is up but broken still bills.
          per_series_aligner = "ALIGN_COUNT"
          # The cluster's version is a label: without the sum, an automatic upgrade would start a
          # new series and restart the clock.
          cross_series_reducer = "REDUCE_SUM"
        }
      }
    }
  }

  alert_strategy {
    # Remind every 2 hours until it's torn down.
    notification_channel_strategy {
      notification_channel_names = [google_monitoring_notification_channel.email.id]
      renotify_interval          = "7200s"
    }
  }

  documentation {
    subject   = "[Exit Ticket] Session still running after 6 hours: bills by the hour"
    mime_type = "text/markdown"
    content   = <<-EOT
      Cloud SQL or a GKE cluster has been up for 6 hours, and both bill by the hour.

      Still working? Ignore this. Finished? End the session: docs/phase-5-terraform.md, section 5.
    EOT
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}
