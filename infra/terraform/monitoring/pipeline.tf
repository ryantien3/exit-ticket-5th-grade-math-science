# Answer-event pipeline alerts. Both subscriptions report all the time, session or not: a quiet
# pipeline is 0, not missing, so neither fires because the app is down.

resource "google_monitoring_alert_policy" "backlog" {
  display_name = "BigQuery subscription backlog"
  combiner     = "OR"
  severity     = "ERROR"

  conditions {
    display_name = "oldest unwritten message is over 30 minutes old"

    condition_threshold {
      filter          = "resource.type=\"pubsub_subscription\" AND resource.labels.subscription_id=\"answer-events-to-bq\" AND metric.type=\"pubsub.googleapis.com/subscription/oldest_unacked_message_age\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1800 # past normal retries; messages live 7 days, so there's time to act
      duration        = "300s"

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }

  documentation {
    subject   = "[Exit Ticket] Answer events are not reaching BigQuery"
    mime_type = "text/markdown"
    content   = <<-EOT
      Answer events aren't reaching BigQuery. They wait up to 7 days, then they're lost from the
      pipeline (the answers stay in Cloud SQL).

      1. State: `gcloud pubsub subscriptions describe answer-events-to-bq --format="value(state)"`
      2. RESOURCE_ERROR usually means the table or its grant changed: `terraform plan` in infra/terraform/analytics.

      Once it's fixed, the backlog drains by itself (docs/phase-6d-gke-pipeline.md, section 5.2).
    EOT
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}

resource "google_monitoring_alert_policy" "dead_letter" {
  display_name = "Dead-letter queue not empty"
  combiner     = "OR"
  severity     = "ERROR"

  conditions {
    display_name = "at least one message in answer-events-dlq-inspect"

    condition_threshold {
      filter          = "resource.type=\"pubsub_subscription\" AND resource.labels.subscription_id=\"answer-events-dlq-inspect\" AND metric.type=\"pubsub.googleapis.com/subscription/num_undelivered_messages\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "0s"

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }

  documentation {
    subject   = "[Exit Ticket] Dead-letter queue is not empty"
    mime_type = "text/markdown"
    content   = <<-EOT
      BigQuery rejected an answer event 5 times, so it was moved aside. It's kept for 7 days.

      1. Read it, and the reason: `gcloud pubsub subscriptions pull answer-events-dlq-inspect --limit=5 --format="yaml(message.attributes)"`
      2. Fix the cause, then republish if the answer is missing: scripts/republish-answers.py
      3. Only then remove it, which closes this alert: the same pull with `--auto-ack`
    EOT
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}

resource "google_monitoring_alert_policy" "publish_failed" {
  display_name = "Answer event not published"
  combiner     = "OR"
  severity     = "ERROR"

  conditions {
    display_name = "the api logged answer_event_publish_failed"

    condition_matched_log {
      filter = join("\n", [
        "resource.type=\"k8s_container\"",
        "resource.labels.namespace_name=\"exit-ticket\"",
        "resource.labels.container_name=\"api\"",
        "jsonPayload.message=\"answer_event_publish_failed\"",
      ])

      label_extractors = {
        error_type = "EXTRACT(jsonPayload.error_type)"
      }
    }
  }

  alert_strategy {
    auto_close = "86400s"

    # One failure usually means many: one email an hour is enough.
    notification_rate_limit {
      period = "3600s"
    }
  }

  documentation {
    subject   = "[Exit Ticket] Answer event not published"
    mime_type = "text/markdown"
    content   = <<-EOT
      The api saved an answer but couldn't publish its event. Error: $${log.extracted_label.error_type}

      The answer is safe in Cloud SQL and the student saw their score. Only BigQuery is missing it.

      1. NotFound or PermissionDenied: check PUBSUB_TOPIC in k8s/configmap.yaml and the topic's grant.
      2. After the fix, fill the gap: scripts/republish-answers.py (safe to run twice).
    EOT
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}
