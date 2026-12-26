# Cloud Build alerts: a red build, and a drift check that never ran.

# One policy per trigger, so the email's title names the build. pr-check is left out on purpose: a
# red PR check already shows on the PR. A deploy with no cluster ends green (SKIPPED), so none of
# these fire because things are down.
resource "google_monitoring_alert_policy" "red_build" {
  for_each = { for name in ["build-push", "deploy-on-push", "deploy-manual", "drift"] : name => local.trigger_ids[name] }

  display_name = "Red build: ${each.key}"
  combiner     = "OR"
  severity     = "ERROR"

  conditions {
    display_name = "${each.key} ended with an error"

    condition_matched_log {
      # severity, not status.code=9: only code 9 has been seen, other failures may use another.
      filter = join("\n", concat(local.build_ended, [
        "severity>=ERROR",
        "resource.labels.build_trigger_id=\"${each.value}\"",
      ]))

      label_extractors = {
        build_id = "EXTRACT(resource.labels.build_id)"
      }
    }
  }

  alert_strategy {
    auto_close = "86400s"

    # Required for log alerts: at most one email per 5 minutes.
    notification_rate_limit {
      period = "300s"
    }
  }

  documentation {
    subject   = "[Exit Ticket] Red build: ${each.key}"
    mime_type = "text/markdown"
    content   = <<-EOT
      The Cloud Build trigger **${each.key}** ended red. Build: $${log.extracted_label.build_id}

      1. Why: `gcloud builds describe BUILD_ID --region=us-east4 --format="yaml(status,statusDetail,failureInfo)"`
      2. The log: `gcloud builds log BUILD_ID --region=us-east4 | tail -20`

      If the log ends in DONE, the reason is in statusDetail. For drift, see docs/phase-7d-drift.md, section 8.
    EOT
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}

# Counts finished drift builds, green or red: a red run still ran (red has its own alert).
resource "google_logging_metric" "drift_finished" {
  name        = "drift_build_finished"
  description = "Drift builds that finished, any result. Used by the 'No drift check' alert."

  filter = join("\n", concat(local.build_ended, [
    "resource.labels.build_trigger_id=\"${local.trigger_ids["drift"]}\"",
  ]))

  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

# Metric-absence alerts stop at 23.5 h, too short for a daily job. PromQL can look back 25 h on a
# log-based metric, which works because the Scheduler job runs in UTC: always 24 h apart.
resource "google_monitoring_alert_policy" "no_drift_run" {
  display_name = "No drift check in 25 hours"
  combiner     = "OR"
  severity     = "WARNING"

  conditions {
    display_name = "no finished drift build"

    condition_prometheus_query_language {
      # "or vector(0)": with no data at all, sum() returns nothing, and nothing is never < 0.5.
      query               = "(sum(increase(logging_googleapis_com:user_${google_logging_metric.drift_finished.name}{monitored_resource=\"build\"}[25h])) or vector(0)) < 0.5"
      duration            = "0s"
      evaluation_interval = "300s"

      # The metric has no data until the first drift build after it's created.
      disable_metric_validation = true
    }
  }

  documentation {
    subject   = "[Exit Ticket] No drift check in 25 hours"
    mime_type = "text/markdown"
    content   = <<-EOT
      No drift build has finished in 25 hours. It should run every day at 10:00 UTC.

      1. Did the job fire? `gcloud scheduler jobs describe ci-drift --location=us-east4 --format="value(state,lastAttemptTime,status)"`
      2. Is the trigger listening? `gcloud builds triggers describe drift --region=us-east4 --format="yaml(pubsubConfig)"`
      3. Run it by hand, which also closes this alert: `gcloud builds triggers run drift --region=us-east4 --branch=main`
    EOT
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}
