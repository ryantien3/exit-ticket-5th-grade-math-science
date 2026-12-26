# One small dashboard: is anything wrong, is anything running, is the pipeline moving?
locals {
  # Tiles, left to right, two per row on a 12-column grid.
  dashboard_widgets = [
    {
      title        = "Open alerts"
      incidentList = {}
    },
    {
      title = "Drift checks finished per day (expect 1)"
      xyChart = { dataSets = [{
        plotType = "STACKED_BAR"
        timeSeriesQuery = { timeSeriesFilter = {
          filter      = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.drift_finished.name}\" AND resource.type=\"build\""
          aggregation = { alignmentPeriod = "86400s", perSeriesAligner = "ALIGN_SUM", crossSeriesReducer = "REDUCE_SUM" }
        } }
      }] }
    },
    {
      title = "BigQuery subscription: oldest waiting message (seconds)"
      xyChart = {
        dataSets = [{
          plotType = "LINE"
          timeSeriesQuery = { timeSeriesFilter = {
            filter      = "metric.type=\"pubsub.googleapis.com/subscription/oldest_unacked_message_age\" AND resource.type=\"pubsub_subscription\" AND resource.labels.subscription_id=\"answer-events-to-bq\""
            aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MAX" }
          } }
        }]
        thresholds = [{ label = "alert", value = 1800 }]
      }
    },
    {
      title = "Dead-letter queue: messages waiting"
      xyChart = { dataSets = [{
        plotType = "LINE"
        timeSeriesQuery = { timeSeriesFilter = {
          filter      = "metric.type=\"pubsub.googleapis.com/subscription/num_undelivered_messages\" AND resource.type=\"pubsub_subscription\" AND resource.labels.subscription_id=\"answer-events-dlq-inspect\""
          aggregation = { alignmentPeriod = "60s", perSeriesAligner = "ALIGN_MAX" }
        } }
      }] }
    },
    {
      title = "Billing by the hour right now (no line = nothing running)"
      xyChart = { dataSets = [for name, filter in local.session_metrics : {
        plotType       = "LINE"
        legendTemplate = name
        timeSeriesQuery = { timeSeriesFilter = {
          filter      = filter
          aggregation = { alignmentPeriod = "300s", perSeriesAligner = "ALIGN_COUNT", crossSeriesReducer = "REDUCE_SUM" }
        } }
      }] }
    },
    {
      title     = "Red builds"
      logsPanel = { filter = join("\n", concat(local.build_ended, ["severity>=ERROR"])) }
    },
  ]
}

resource "google_monitoring_dashboard" "main" {
  dashboard_json = jsonencode({
    displayName = "Exit Ticket"
    mosaicLayout = {
      columns = 12
      # Google leaves out positions that are 0, so they're left out here too: otherwise every plan
      # would show a change.
      tiles = [for i, widget in local.dashboard_widgets : merge(
        { width = 6, height = 4, widget = widget },
        i % 2 == 0 ? {} : { xPos = 6 },
        i < 2 ? {} : { yPos = floor(i / 2) * 4 },
      )]
    }
  })
}
