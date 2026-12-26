# Phase 6 — The analytics pipeline on one page

Every graded answer is saved in Cloud SQL, then published as an event. The events land in BigQuery, and the reporting
views and a Data Studio report (Looker Studio's name since April 2026) show mastery by NY standard.

| Part | What | Doc | PR |
|---|---|---|---|
| **6A** (design) | Event contract, Avro schema, failure paths, privacy review, cost | [phase-6a-design.md](phase-6a-design.md) | #28 |
| **6B** | `analytics` Terraform layer: topic + schema, BigQuery subscription with DLQ, table, clean view | [phase-6b-analytics.md](phase-6b-analytics.md) | #29 |
| **6C** | The api publishes after commit; no names in any event | [phase-6c-publisher.md](phase-6c-publisher.md) | #30 |
| **6D** | The publisher on GKE, four drills, deterministic `event_id` | [phase-6d-gke-pipeline.md](phase-6d-gke-pipeline.md) | #31, #32 |
| **6E** | Clean data, history republished, reporting views, Data Studio report | [phase-6e-dashboard.md](phase-6e-dashboard.md) | #33 |
| **Phase page** | This page | (this doc) | #33 |

```
student ─▶ web (nginx) ─▶ api (GKE) ──commit──▶ Cloud SQL answers        (source of truth, has names)
                             │ after commit
                             ▼
                     Pub/Sub answer-events  (Avro schema, JSON encoding)
                             │ BigQuery subscription answer-events-to-bq
                             │   use_topic_schema, write_metadata; 5 tries ─▶ answer-events-dlq
                             ▼
                  BigQuery answer_events (raw, day-partitioned on answered_at, locked)
                             ▼
                  answer_events_clean (one row per event_id)
                             ▼
     reporting views (real answers only, labels, no names) ─▶ Data Studio report (private, viewer's credentials)

 repair: scripts/republish-answers.py   Cloud SQL ─▶ topic (source=republish), skips answers already in BigQuery
```

## What runs where

| Piece | Where | Lifetime | Managed by |
|---|---|---|---|
| Publisher (`app/events.py`) | api pod, as `exit-ticket-api` (Workload Identity) | Per session | k8s manifests |
| Topic, DLQ topic, schema, subscriptions | Pub/Sub, messages stored in us-east4 | **Long-lived** | `analytics` layer |
| Dataset, table (3 delete locks), clean view, 7 reporting/label views | BigQuery us-east4 | **Long-lived** | `analytics` layer |
| Labels | `labels/labels.json`, generated from `seed_data.py` | In git | `scripts/export-labels.py` + `test_labels.py` |
| Report | Data Studio, private | Long-lived, free | By hand (no API/Terraform for charts) |
| `seed-history.py`, `republish-answers.py` | The Mac, through `cloud-sql-proxy` on the public path, as the app | On demand | — |

**The rules:**
- **`event_id = uuid5(answer_id)`:** the app, a retry and a republish all produce the same ID, and the clean view keeps
  one row.
- **Reports read the views, never the raw table.**
- **Names never leave Cloud SQL.**

## Session additions

| When | Add to the runbook ([phase-5-terraform.md §4–6](phase-5-terraform.md#4-starting-a-session)) | Healthy |
|---|---|---|
| Start | `gcloud pubsub subscriptions describe answer-events-to-bq --format="value(state)"` | `ACTIVE`. Anything else: messages are held for at most 7 days ([6D §5.2](phase-6d-gke-pipeline.md#52-the-subscription-breaks-error-state-drift)) |
| Start | `gcloud pubsub subscriptions pull answer-events-dlq-inspect --limit=5` (no `--auto-ack`) | Empty. Otherwise read the reason attribute, fix, republish if needed, then ack |
| Start/end | Drift: `terraform -chdir=infra/terraform/analytics plan -detailed-exitcode -lock=false` | Exit 0 |
| After lost publishes | `republish-answers.py` dry run → `--publish` → rerun | Rerun: `to publish: 0`, reconciliation clean |
| End | The state and DLQ checks again | `ACTIVE`, empty |

**Since [8B](phase-8b-monitoring-access.md), a backlog over 30 minutes or anything in the dead-letter queue also sends an email**, session or
not. The checks above are now a double-check, not the only way to find out.

**Nothing in `analytics` is started or stopped.** It stays up between sessions, and so does the report.

## Costs

| Item | Model | This project |
|---|---|---|
| Pub/Sub | Per data volume, free tier | Kilobytes |
| BigQuery storage | Per GiB-month, free tier | ~100 KB |
| BigQuery queries | Per TiB scanned (10 MB minimum per table per query), free 1 TiB/month | A report load: a few × 10 MB |
| Views, label views | Free to keep | — |
| Data Studio | Free; 12 h cache keeps queries rare | — |
| **Hourly** | **None in Phase 6.** The hourly items are still the cluster and a running Cloud SQL | Torn down every session |

## Teardown order (end of project)

The full table is in [phase-5-terraform.md §9](phase-5-terraform.md#9-end-of-project-teardown):
**Kubernetes → monitoring → ci → cluster → data → analytics → foundation → bootstrap** (`ci` since Phase 7, [why](phase-7-cicd.md#teardown-order-end-of-project)).

**Why analytics goes before foundation:** it grants roles to foundation's `exit-ticket-api` and reads foundation's
state.

**Lift the analytics locks first:**
1. Optionally `bq extract` `answer_events` to Cloud Storage.
2. On the table: `deletion_protection = false`, and remove `prevent_destroy`.
3. On the dataset: `deletion_policy = "DELETE"`, and remove `prevent_destroy`.
4. `apply`, then `destroy`.

The views have no locks. The Data Studio report is deleted by hand (it then just shows errors anyway).

## Open items

- **The outbox gap.** An answer committed but never published, for example in a crash between the two, is recovered
  only by running the republisher. A transactional outbox would close it.
- **No transitive-dependency lock file** for the api (pinned direct requirements only).
- ~~**Data Studio on owner's credentials.**~~ Closed in [8B](phase-8b-monitoring-access.md#11-data-studio): each viewer
  now needs their own BigQuery access.
- **The clean view doesn't prune partitions** (a window function over `event_id`). Fine at this size; at scale,
  materialize (a scheduled query or a materialized table).
