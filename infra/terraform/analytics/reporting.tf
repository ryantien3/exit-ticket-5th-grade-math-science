# Reporting views for Looker Studio (Phase 6E). See docs/phase-6e-dashboard.md.
#
# Views are saved queries: they hold no data, cost nothing to keep, and are recreated in seconds. So no
# prevent_destroy and no deletion_protection, unlike the table they read.
#
# Every reporting view reads answer_events_clean (one row per event_id) and keeps only real answers
# (local.reporting_filter). NO student names here, ever: student_id is a pseudonymous UUID, and names stay in
# Cloud SQL, where the app's teacher dashboard shows per-student detail behind the teacher sign-in.

locals {
  dataset_ref = "${google_bigquery_dataset.analytics.project}.${google_bigquery_dataset.analytics.dataset_id}"
  clean_view  = "`${local.dataset_ref}.${google_bigquery_table.answer_events_clean.table_id}`"

  # Real answers only. Allowlist on source: none (published by the app) or "republish" (the backfill
  # from Cloud SQL). Any drill, any test event type and any other source (e.g. "synthetic-backfill")
  # is out, including sources nobody has invented yet.
  reporting_filter = <<-SQL
    event_type = "answer_submitted"
      AND JSON_VALUE(attributes, "$.drill") IS NULL
      AND IFNULL(JSON_VALUE(attributes, "$.source"), "republish") = "republish"
  SQL

  # Generated from scripts/seed_data.py by scripts/export-labels.py; tests/test_labels.py keeps it in sync.
  labels = jsondecode(file("${path.module}/labels/labels.json"))

  # jsonencode() gives a double-quoted string with backslash escapes, which GoogleSQL reads the same way,
  # so no label text (quotes, apostrophes) can break the SQL.
  classroom_rows = join(",\n  ", [for c in local.labels.classrooms :
    "STRUCT(${jsonencode(c.classroom_id)} AS classroom_id, ${jsonencode(c.classroom_label)} AS classroom_label)"
  ])
  standard_rows = join(",\n  ", [for s in local.labels.standards :
    "STRUCT(${jsonencode(s.standard_code)} AS standard_code, ${jsonencode(s.standard_domain)} AS standard_domain, ${jsonencode(s.subject)} AS subject, ${jsonencode(s.standard_label)} AS standard_label)"
  ])
  ticket_rows = join(",\n  ", [for t in local.labels.tickets :
    "STRUCT(${jsonencode(t.ticket_id)} AS ticket_id, ${jsonencode(t.ticket_title)} AS ticket_title)"
  ])
  question_rows = join(",\n  ", [for q in local.labels.questions :
    "STRUCT(${jsonencode(q.question_id)} AS question_id, ${jsonencode(q.question_key)} AS question_key, ${jsonencode(q.standard_code)} AS standard_code, ${jsonencode(q.prompt)} AS prompt, ${jsonencode(q.correct_choice)} AS correct_choice)"
  ])
}

# --- Labels: curriculum and class names, no personal data ---

resource "google_bigquery_table" "classroom_labels" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "classroom_labels"
  description         = "classroom_id -> readable class name. Generated from the seed data (labels/labels.json)."
  deletion_protection = false

  view {
    use_legacy_sql = false
    query          = "SELECT * FROM UNNEST([\n  ${local.classroom_rows}\n])"
  }
}

resource "google_bigquery_table" "standard_labels" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "standard_labels"
  description         = "standard_code -> short plain-language description (a paraphrase, not the official text)."
  deletion_protection = false

  view {
    use_legacy_sql = false
    query          = "SELECT * FROM UNNEST([\n  ${local.standard_rows}\n])"
  }
}

resource "google_bigquery_table" "ticket_labels" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "ticket_labels"
  description         = "ticket_id -> exit ticket title."
  deletion_protection = false

  view {
    use_legacy_sql = false
    query          = "SELECT * FROM UNNEST([\n  ${local.ticket_rows}\n])"
  }
}

resource "google_bigquery_table" "question_labels" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "question_labels"
  description         = "question_id -> key, prompt and correct choice."
  deletion_protection = false

  view {
    use_legacy_sql = false
    query          = "SELECT * FROM UNNEST([\n  ${local.question_rows}\n])"
  }
}

# --- Reporting views ---

# One row per real answer, with labels. Looker Studio's data source: any filter or date range aggregates
# correctly from here (COUNT_DISTINCT students, SUM(correct) / COUNT).
resource "google_bigquery_table" "reporting_answers" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "reporting_answers"
  description         = "One row per real answer (no drills or test data), with class, standard, ticket and question labels. No names."
  deletion_protection = false

  view {
    use_legacy_sql = false
    query          = <<-SQL
      SELECT
        e.answer_id,
        e.answered_at,
        DATE(e.answered_at, "America/New_York") AS answer_day,
        DATE_TRUNC(DATE(e.answered_at, "America/New_York"), ISOWEEK) AS answer_week,
        e.classroom_id,
        c.classroom_label,
        e.student_id,
        e.ticket_id,
        t.ticket_title,
        e.question_id,
        q.question_key,
        e.subject,
        e.standard_domain,
        e.standard_code,
        s.standard_label,
        e.chosen_choice,
        e.is_correct,
        IF(e.is_correct, 1, 0) AS correct
      FROM ${local.clean_view} AS e
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.classroom_labels.table_id}` AS c ON c.classroom_id = e.classroom_id
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.standard_labels.table_id}` AS s ON s.standard_code = e.standard_code
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.ticket_labels.table_id}` AS t ON t.ticket_id = e.ticket_id
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.question_labels.table_id}` AS q ON q.question_id = e.question_id
      WHERE ${local.reporting_filter}
    SQL
  }
}

# Mastery per class, standard and school day (New York time). Pre-aggregated: small and quick for SQL
# users and checks. Don't average pct_correct or sum students across rows: recompute from attempts/correct.
resource "google_bigquery_table" "mastery_by_standard_day" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "mastery_by_standard_day"
  description         = "Attempts, correct, % correct, distinct students and tickets per class, standard and day (America/New_York). Real answers only."
  deletion_protection = false

  view {
    use_legacy_sql = false
    query          = <<-SQL
      SELECT
        DATE(e.answered_at, "America/New_York") AS answer_day,
        DATE_TRUNC(DATE(e.answered_at, "America/New_York"), ISOWEEK) AS answer_week,
        e.classroom_id,
        c.classroom_label,
        e.subject,
        e.standard_domain,
        e.standard_code,
        s.standard_label,
        COUNT(*) AS attempts,
        COUNTIF(e.is_correct) AS correct,
        SAFE_DIVIDE(COUNTIF(e.is_correct), COUNT(*)) AS pct_correct,
        COUNT(DISTINCT e.student_id) AS students,
        COUNT(DISTINCT e.ticket_id) AS tickets
      FROM ${local.clean_view} AS e
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.classroom_labels.table_id}` AS c ON c.classroom_id = e.classroom_id
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.standard_labels.table_id}` AS s ON s.standard_code = e.standard_code
      WHERE ${local.reporting_filter}
      GROUP BY 1, 2, 3, 4, 5, 6, 7, 8
    SQL
  }
}

# Per class and question, all time: how often it's missed and the most common wrong choice (ties: the
# earlier letter). The wrong choices were written from common mistakes, so this points at the misconception.
resource "google_bigquery_table" "wrong_choices_by_question" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "wrong_choices_by_question"
  description         = "Per class and question: attempts, wrong, % wrong and the most common wrong choice. Real answers only."
  deletion_protection = false

  view {
    use_legacy_sql = false
    query          = <<-SQL
      WITH answers AS (
        SELECT classroom_id, question_id, standard_code, chosen_choice, is_correct
        FROM ${local.clean_view}
        WHERE ${local.reporting_filter}
      ),
      per_question AS (
        SELECT classroom_id, question_id, standard_code, COUNT(*) AS attempts, COUNTIF(NOT is_correct) AS wrong
        FROM answers
        GROUP BY 1, 2, 3
      ),
      per_choice AS (
        SELECT classroom_id, question_id, chosen_choice, COUNT(*) AS n
        FROM answers
        WHERE NOT is_correct
        GROUP BY 1, 2, 3
      ),
      top_wrong AS (
        SELECT classroom_id, question_id, ARRAY_AGG(STRUCT(chosen_choice, n) ORDER BY n DESC, chosen_choice LIMIT 1)[OFFSET(0)] AS top
        FROM per_choice
        GROUP BY 1, 2
      )
      SELECT
        p.classroom_id,
        c.classroom_label,
        p.question_id,
        q.question_key,
        p.standard_code,
        s.standard_label,
        q.prompt,
        q.correct_choice,
        p.attempts,
        p.wrong,
        SAFE_DIVIDE(p.wrong, p.attempts) AS pct_wrong,
        w.top.chosen_choice AS most_common_wrong_choice,
        w.top.n AS most_common_wrong_count
      FROM per_question AS p
      LEFT JOIN top_wrong AS w ON w.classroom_id = p.classroom_id AND w.question_id = p.question_id
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.classroom_labels.table_id}` AS c ON c.classroom_id = p.classroom_id
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.question_labels.table_id}` AS q ON q.question_id = p.question_id
      LEFT JOIN `${local.dataset_ref}.${google_bigquery_table.standard_labels.table_id}` AS s ON s.standard_code = p.standard_code
    SQL
  }
}
