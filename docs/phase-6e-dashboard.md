# Phase 6E — Clean data, the fix in production, reporting views, Data Studio

Phase 6E closes Phase 6. It finishes the leftovers from [6D §9](phase-6d-gke-pipeline.md#9-moved-to-6e), puts the
deterministic `event_id` ([#31](https://github.com/ryantien3/exit-ticket-5th-grade-math-science/pull/31)) into
production, and builds the reporting layer:

- **Clean data.** BigQuery now holds only real answers, each one also in Cloud SQL: **508 = 508** (§2, §4).
- **The unknown-key question is answered.** An extra JSON key is dropped and the row lands (§3).
- **Cloud SQL is the source of truth.** A synthetic history went into Cloud SQL first, then was republished from it.
  The republisher also repaired the 3 answers lost in the 6D drill (§4).
- **The fix is live on GKE.** `event_id == answer_event_id(answer_id)`, checked in Cloud SQL, the app's logs and
  BigQuery (§5).
- **Reporting views in Terraform,** with readable labels generated from the seed data and no names (§6).
- **A Data Studio report** (Looker Studio's name since April 2026) on owner's credentials, kept private, with a
  portfolio PDF (§7).

Everything billable was torn down at the end (§8).

| Part | What | PR |
|---|---|---|
| 6A | Design, contract, Avro schema | #28 |
| 6B | `analytics` Terraform layer | #29 |
| 6C | Publisher in the API | #30 |
| 6D | GKE, drills, `event_id` fix (#31) | #32 |
| **6E** | Cleanup, unknown-key test, Cloud SQL history + republish, the fix on GKE, reporting views, Data Studio | (this PR) |

The whole pipeline on one page: [phase-6-pipeline.md](phase-6-pipeline.md).

> **About the commands in this doc.** Code blocks contain commands only, no `#` comments (zsh). Blocks start with
> `export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13` where they call gcloud. No project ID, project number, report
> URL or login code is committed: `$PROJECT` comes from `gcloud config get project` at run time.

**Contents**

1. [Concepts](#1-concepts)
2. [Start-up and cleanup](#2-start-up-and-cleanup)
3. [The unknown-key test](#3-the-unknown-key-test)
4. [Cloud SQL history and the republish](#4-cloud-sql-history-and-the-republish)
5. [The fix on GKE](#5-the-fix-on-gke)
6. [Reporting views](#6-reporting-views)
7. [Data Studio (formerly Looker Studio)](#7-data-studio-formerly-looker-studio)
8. [End of session](#8-end-of-session)
9. [Lessons learned](#9-lessons-learned)
10. [Interview talking points](#10-interview-talking-points)
11. [ACE exam notes](#ace-exam-notes)
12. [Sources](#sources)

---

## 1. Concepts

**A view is a saved query.**
- **No data of its own.** It runs its SQL against the tables underneath every time it's queried, and you pay for the
  bytes those tables scan.
- **So it can be deleted and recreated in seconds.** That's why the views have no `prevent_destroy` and
  `deletion_protection = false`, unlike `answer_events`, which holds the only copy of the data in BigQuery.

**DML and the streaming buffer.**
- **`DELETE`, `UPDATE` and `MERGE` work in BigQuery,** but each statement rewrites storage blocks. They're built for
  occasional corrections, not row-by-row edits.
- **Rows that arrived by streaming can't be changed by DML for a short while.** The BigQuery subscription writes with
  the Storage Write API, and such rows sit in a write buffer at first. A `DELETE` that hits them fails with a
  "streaming buffer" error.
- **That's why the drill row was deleted at the end of the session,** not right after it landed.

**`--dry_run`.**
- **What it does:** BigQuery validates the query and reports the bytes it **would** scan, without running it, for
  free.
- **"Upper bound":** the dry run says *upper bound* on a clustered table. Clustering can skip blocks, but only at run
  time; partition pruning, by contrast, is known up front.
- **The minimum bill:** on-demand pricing bills at least 10 MB per table read in a query.

**Data Studio credentials and freshness** (§7):
- **Owner's credentials:** every viewer sees the data as the owner does.
- **Viewer's credentials:** each viewer needs their own BigQuery access.
- **Freshness:** results are cached for up to 12 hours by default for BigQuery. Every uncached query is a billed
  BigQuery query.

---

## 2. Start-up and cleanup

**Git:** #31 and #32 merged; branch `infra/phase-6e-dashboard`.

**Drift**, every layer, with `plan -detailed-exitcode -lock=false`:

| Layer | Exit | Meaning |
|---|---|---|
| bootstrap, foundation, data, analytics | 0 | No changes |
| cluster | 2 | `1 to add`, destroyed at the end of 6D by design |

**Cloud state:** Cloud SQL `STOPPED NEVER True`, no clusters, the BigQuery subscription `ACTIVE`, the DLQ empty.

**What was in `answer_events`**, grouped before deleting anything:

```bash
bq --project_id="$PROJECT" --dataset_id=exit_ticket_analytics query --use_legacy_sql=false 'SELECT event_type, JSON_VALUE(attributes, "$.source") AS source, JSON_VALUE(attributes, "$.drill") AS drill, COUNT(*) AS n FROM answer_events GROUP BY 1, 2, 3 ORDER BY n DESC'
```

| `event_type` | source | drill | n |
|---|---|---|---|
| `answer_submitted` | `synthetic-backfill` | — | 490 |
| `answer_submitted` | — | — | **10** (7 expected) |
| `dlq_drill` | — | `dlq` | 1 |
| `smoke_test` | — | — | 1 |
| `error_state_drill` | — | — | 1 |
| `answer_submitted` | — | `duplicate` | 1 |

**The 3 extra rows were real.**
- **What they are:** in 6D §5.1, the **first** missing-topic attempt reached the **old** pod during the rollout, and it
  published normally. So the 10 plain rows are 3 from 6D §4, 3 from that first attempt, and the 4 laptop rows from
  6C.
- **Which are real:** only the laptop rows aren't in Cloud SQL (they came from local Postgres). The other 6 are kept.

**Count, then delete, then count.** This is 6D §9's statement without `unknown_key_drill`, because that row didn't
exist yet:

| Step | Result |
|---|---|
| `SELECT COUNT(*)` with the `WHERE` | **498** (490 backfill + 4 test + 4 laptop) |
| The complement, wrapped in `NOT IFNULL(…, FALSE)` | **6** real GKE rows, including `04bc4c18…`, `6adb0db1…`, `8d387251…` |
| `DELETE` | `Number of affected rows: 498` |
| Recount / table total / the three 6D §4 rows | 0 / 6 / 3 |

**Why `IFNULL(…, FALSE)`:** `JSON_VALUE` returns `NULL` for a missing key, and `NOT NULL` is still `NULL`, which
`WHERE` treats as false. Without it, the real rows would silently fall out of the complement.

The rows were 12 days old, far past the streaming buffer.

---

## 3. The unknown-key test

**The question** ([6A §7](phase-6a-design.md#7-to-verify-in-6b6e)): with `use_topic_schema = true` and
`drop_unknown_fields = false`, what happens to a message carrying a key the schema doesn't declare?

| Reading | Prediction |
|---|---|
| 6A §3.3 | "Messages with extra fields are not written" → 5 attempts → DLQ |
| 6A §3.10 | Only schema fields are written → the key is ignored, the row lands |

**The message:**
- **Contents:** all 14 contract fields, with random UUIDs matching nothing in Cloud SQL.
- **Markers:** `event_type = "unknown_key_drill"`, the attribute `drill=unknown_key`, plus `"login_code":"ZZZ999"`.
- **How it was built:** Python built the JSON, so the zsh quoting stayed safe.

```bash
MSG="$(python3.13 -c 'import json, time, uuid; u = lambda: str(uuid.uuid4()); print(json.dumps({"event_id": u(), "event_type": "unknown_key_drill", "schema_version": 2, "answered_at": time.time_ns() // 1000, "answer_id": u(), "student_id": u(), "classroom_id": u(), "ticket_id": u(), "question_id": u(), "standard_code": "NY-5.NF.4", "standard_domain": "NY-5.NF", "subject": "math", "chosen_choice": "C", "is_correct": True, "login_code": "ZZZ999"}, separators=(",", ":")))')"
gcloud pubsub topics publish answer-events --attribute=drill=unknown_key --message="$MSG"
sleep 300
bq --project_id="$PROJECT" --dataset_id=exit_ticket_analytics query --use_legacy_sql=false --format=prettyjson 'SELECT TO_JSON_STRING(t) AS row_json FROM answer_events AS t WHERE JSON_VALUE(attributes, "$.drill") = "unknown_key"'
bq --project_id="$PROJECT" --dataset_id=exit_ticket_analytics query --use_legacy_sql=false 'SELECT COUNTIF(CONTAINS_SUBSTR(TO_JSON_STRING(t), "login_code")) AS has_key_name, COUNTIF(CONTAINS_SUBSTR(TO_JSON_STRING(t), "ZZZ999")) AS has_key_value, COUNT(*) AS total FROM answer_events AS t'
gcloud pubsub subscriptions pull answer-events-dlq-inspect --limit=5 --format="yaml(message.messageId,message.attributes,message.data)"
gcloud pubsub subscriptions describe answer-events-to-bq --format="value(state)"
```

**Why five minutes is enough:** the retry policy backs off from 10 s, so 5 attempts take about 2.5 minutes.

| Check | Result |
|---|---|
| The row | **Landed**: the 14 fields, then the metadata. `attributes` = `drill` + the 3 `googclient_schema*` keys |
| `login_code` / `ZZZ999` anywhere in the table (`TO_JSON_STRING` of every row) | **0 / 0** |
| DLQ | Empty |
| Subscription | `ACTIVE` |

**§3.10 was right.**
- **Why:** the subscription decodes the message with the topic's **Avro schema** first. The decode reads only declared
  fields, so `login_code` is gone before the record is compared with the table.
- **What `drop_unknown_fields` is really for:** fields that are in the *decoded message* but missing from the *table*,
  for example a schema revision that adds a field the table hasn't got yet.
- **Two consequences:**
  - The pipeline is not a field filter for privacy. The raw message, key included, stays in Pub/Sub until it's acked,
    and in any DLQ copy.
  - So the app's guarantee from 6C still matters: `extra="forbid"` on `AnswerEvent`, plus the contract test.

The row was deleted at the end of the session (§8).

---

## 4. Cloud SQL history and the republish

### 4.1 Session start

The runbook order ([phase-5-terraform.md §4](phase-5-terraform.md#4-starting-a-session)):
- **Tab 1:** Cloud SQL `apply -var="activation_policy=ALWAYS"`.
- **Tab 2:** the cluster `apply` + `get-credentials --dns-endpoint`.
- **Tab 3, meanwhile:** the image build, then §2 and §3, which need only BigQuery and Pub/Sub.

| Item | Result |
|---|---|
| Cloud SQL plan | Only `activation_policy NEVER -> ALWAYS`; ~12 min |
| Cluster plan | `1 to add` |
| `scripts/push-images.sh` at `180a139` | api `sha256:c75e97d2…`, web `sha256:7c7c146f…` |

**The web digest changed** even though every layer was cached.
- **The cause:** the script sets the label `org.opencontainers.image.revision=<commit>`. Labels live in the image
  config, and the config is part of the digest.
- **So a new commit means a new digest,** even with identical files.
- **What was deployed:** only the api digest went into `k8s/api.yaml` and `k8s/migrate-job.yaml`. The web code hadn't
  changed, so `web.yaml` keeps its old digest.

### 4.2 seed-history.py (into Cloud SQL)

The proxy on the Mac, on the **public** path, as the app:

```bash
cloud-sql-proxy --auto-iam-authn --impersonate-service-account=exit-ticket-api@$(gcloud config get project).iam.gserviceaccount.com --port=15432 $(gcloud config get project):us-east4:exit-ticket-db
```

```bash
export DATABASE_URL="postgresql+psycopg://exit-ticket-api%40$(gcloud config get project).iam@127.0.0.1:15432/exitticket"
app/api/.venv/bin/python scripts/seed-history.py
app/api/.venv/bin/python scripts/seed-history.py --apply
app/api/.venv/bin/python scripts/seed-history.py
```

**The `%40`** encodes the `@` in the IAM user name. Without it, the URL parser would end the user at the first `@`.

| Run | Result |
|---|---|
| Dry run | Already in the database: **18** (9 from 6D + 9 earlier tests). Planned 505, skipped 18 (pairs already submitted) → **487 answers, 122 submissions**, Nov 3 → Nov 27 |
| `--apply` | `inserted 487 answers; answers in the database now: 505` |
| Rerun | `skipped 505`, `(nothing new to write)` |

By standard (inserted): NF.4 50.9%, NF.1 62.5%, 5-PS1-3 68.2%, 5-PS1-2 / NBT.7 73.8%, NBT.4 77.8%, 5-PS1-4 81.8%,
5-PS1-1 / NBT.3 83.3%.

**A synthetic-data quirk:** the calendar skips weekends but not holidays, so a few answers fall on Thanksgiving. A real
system would use a school calendar.

### 4.3 republish-answers.py (Cloud SQL → Pub/Sub → BigQuery)

**The `source=republish` attribute.**
- **What it is:** the republisher marks every message with it.
- **The problem it created:** a view rule of "no `source` attribute" would hide 499 of the 505 answers.
- **The fix:** the reporting views use an **allowlist** instead (§6), which keeps the provenance.

```bash
app/api/.venv/bin/python scripts/republish-answers.py --topic "projects/$PROJECT/topics/answer-events"
app/api/.venv/bin/python scripts/republish-answers.py --topic "projects/$PROJECT/topics/answer-events" --publish
sleep 60
app/api/.venv/bin/python scripts/republish-answers.py --topic "projects/$PROJECT/topics/answer-events"
```

| Run | Result |
|---|---|
| Dry run | `database answers: 505; already in BigQuery: 6; to publish: 499`. Reconciliation: missing **499**, extra 0, doubled 0 → exit 2 |
| `--publish` | `published 499, failed 0, unconfirmed 0` |
| Second run | `to publish: 0`. Reconciliation **505 / 505 (rows 505) / 0 / 0 / 0** → exit 0 |

**The 499 to publish:**
- 487 seeded answers
- the 3 answers from the 6D §5.1 second attempt (the publish failed, `NotFound`)
- the 9 earlier test answers from Phases 4–5 (before any publisher existed)

The seeded `answer_id`s are uuid**5** (a `5` starts the third group), and the app's are uuid**4**.

**The 6D gap, repaired:**

| `answer_id` | `event_id` | source | `answered_at` | `publish_time` |
|---|---|---|---|---|
| `4472c513…` | `279e0fe9-…-5a23-…` | republish | 2026-11-19 02:23:34 | 2026-12-02 02:19:55 |
| `606d2505…` | `b3fc9e71-…-56db-…` | republish | 2026-11-19 02:23:34 | 2026-12-02 02:19:55 |
| `9b5868fc…` | `38832126-…-5a74-…` | republish | 2026-11-19 02:23:34 | 2026-12-02 02:19:55 |

**Event time vs arrival time:** 12 days apart. The table is partitioned on `answered_at`, so the rows landed in the Nov
19 partition, where they belong.

---

## 5. The fix on GKE

**The deploy:** the runbook order, with the new digest. The migrate Job ran the new image (no new migrations). Result:
api `2/2`, web `1/1`, migrate `0/2 Completed`, no restarts, `Publishing answer events to …/answer-events`.

**My image check failed, and taught something.**
- **The command:** `{.spec.template.spec.containers[1].image}` → `array index out of bounds: index 1, length 1`.
- **Why:** the Cloud SQL proxy is a **native sidecar**, an entry in `initContainers` with `restartPolicy: Always`. It
  starts before the app and stops after it, and it isn't in `containers` at all.
- **The robust form selects by name:**

```bash
kubectl -n exit-ticket get deployment api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}{"\n"}'
```

**One submission through `port-forward svc/web 8080:80`:**
- **The student and ticket:** a synthetic student who still had an open ticket, found with a `NOT EXISTS` query run
  inside the pod. Score: 2/3.
- **The forwarded port:** it showed `-> 8080`, because the Service's port 80 targets nginx's non-root port 8080.

```bash
kubectl -n exit-ticket exec deployment/api -c api -- python -c '
from sqlalchemy import text
from app.db import get_engine
from app.events import answer_event_id
with get_engine().connect() as c:
    rows = c.execute(text("SELECT a.id FROM answers a WHERE a.answered_at > now() - make_interval(mins => 60) ORDER BY a.id")).all()
    total = c.execute(text("SELECT count(*) FROM answers")).scalar()
for r in rows:
    print("answer", r.id, "expected event_id", answer_event_id(r.id))
print("cloud sql answers total:", total)
'
kubectl -n exit-ticket logs deployment/api -c api | grep -E "answer_event_publish"
```

| `answer_id` (Cloud SQL = BigQuery) | Expected `event_id` (computed in the pod) | Logged | BigQuery | `message_id` (log = BigQuery) |
|---|---|---|---|---|
| `1e3fe879…` (A, true) | `6530c73a…` | `6530c73a…` | `6530c73a…` | `…6090` |
| `41dc4950…` (A, false) | `47a8a3d1…` | `47a8a3d1…` | `47a8a3d1…` | `…6089` |
| `e5f66541…` (C, true) | `a9a1a391…` | `a9a1a391…` | `a9a1a391…` | `…6091` |

**What the check shows:**
- **The source:** `source` is `NULL`, because the app published these, not the republisher.
- **The latency:** `latency_ms = 757`, the first publish from a fresh pod (connection + Workload Identity token), like
  6D's 667.
- **The count:** Cloud SQL **508** = the clean view's `answer_submitted` rows **508** = distinct `answer_id`s **508**.

**What it means:** the app and the republisher now build **the same** `event_id` for an answer, so a republish can't
double-count. The flaw from 6D §7 is closed in production.

**Teardown:**
1. `kubectl delete namespace exit-ticket`.
2. Cluster `destroy`: `1 to destroy`, 4m53s.
3. A plain `apply` in `data/`: only `ALWAYS -> NEVER`, 51 s.

The verify block was clean (§8). From here, nothing billed by the hour.

---

## 6. Reporting views

[reporting.tf](../infra/terraform/analytics/reporting.tf). Plan `7 to add`, apply ~1 s, re-plan exit 0.

### 6.1 The rule every reporting view follows

**Each view reads `answer_events_clean`** and pastes in the same filter, `local.reporting_filter`:

```sql
event_type = "answer_submitted"
  AND JSON_VALUE(attributes, "$.drill") IS NULL
  AND IFNULL(JSON_VALUE(attributes, "$.source"), "republish") = "republish"
```

**What it keeps:** app-published rows (no `source`) and republished rows (`source = republish`).

**What it drops:**
- any drill
- any test event type
- any other source (such as `synthetic-backfill`)
- **including sources nobody has invented yet.** That's why it's an allowlist, not a blocklist.

### 6.2 The views

| View | Rows | Purpose |
|---|---|---|
| `classroom_labels` | 1 | `classroom_id` → "Class 5-201" |
| `standard_labels` | 9 | Code → domain, subject, short description (a paraphrase, not the official text) |
| `ticket_labels` | 6 | Ticket → title |
| `question_labels` | 45 | Question → key, prompt, correct choice |
| **`reporting_answers`** | 1 per real answer | Labels joined in, `answer_day` and `answer_week` in New York time, `correct` as 0/1. **The Data Studio source** |
| **`mastery_by_standard_day`** | Class × standard × day | Attempts, correct, `pct_correct`, distinct students, distinct tickets |
| `wrong_choices_by_question` | Class × question | Attempts, wrong, % wrong, the most common wrong choice (ties: the earlier letter) |

**Design choices:**
- **`LEFT JOIN` to the labels.** A standard without a label still counts, with a `NULL` label, instead of
  disappearing.
- **The day is `DATE(answered_at, "America/New_York")`.** The school day, not the UTC day.
- **The week is `DATE_TRUNC(…, ISOWEEK)`**, the Monday.

### 6.3 Labels: a literal array, generated from the seed data

```
scripts/seed_data.py --(scripts/export-labels.py)--> infra/terraform/analytics/labels/labels.json
                                                          | jsondecode(file(...)), jsonencode() per value
                                                          v
                      SELECT * FROM UNNEST([STRUCT("NY-5.NF.4" AS standard_code, ...), ...])
```

| Option | Why not |
|---|---|
| A labels **table** loaded with `bq load` | Terraform manages tables, not the rows in them: a manual step no plan can check |
| `EXTERNAL_QUERY` into Cloud SQL | Needs Cloud SQL running for every report load, and opens a path from BigQuery to the table with names |
| `CASE` formulas in Data Studio | Lives inside one report: not in git, not reviewed, copied into every report |
| **A literal array in a view** (chosen) | The labels are code: in git, in `plan`, reviewed, free to query, rebuilt in seconds |

**`jsonencode()` builds each SQL string,** so a prompt with quotes or apostrophes can't break the SQL (or inject into
it). It writes a double-quoted string with backslash escapes, which GoogleSQL reads the same way.

**[tests/test_labels.py](../app/api/tests/test_labels.py) has three checks:**
1. The file equals the script's output. To fix a failure: `app/api/.venv/bin/python scripts/export-labels.py`, then
   plan.
2. Every standard and question has a label.
3. No student's full name, and no `display_name`, `login_code` or `student`, appears in the file.

**The first version of test 3 was too strict:**
- **What it checked:** first names as well as full names.
- **Why it failed:** three word problems use roster first names ("Maya ran 2/3 of a mile").
- **Why that's fine:** those are characters in questions, not students. So the test checks full display names.

### 6.4 No names in BigQuery, and why that split is right

**BigQuery is the shared analytics copy.**
- **Who reaches it:** reports, exports, future analysts, and Data Studio's caches. Each one is another path out.
- **What it needs to answer:** "how is the class doing on each standard", and that needs no names.
- **So it gets the minimum:** a pseudonymous `student_id`.

**The app answers "who needs help".**
- **Where:** from **Cloud SQL**, behind the teacher sign-in, the one system that must hold names.
- **The principle:** data minimization, with each system holding only what its question needs.

**`student_id` is pseudonymous, not anonymous.** Anyone who can also read Cloud SQL can join it back to a name. So the
dataset stays private, and Data Studio stays unshared.

### 6.5 Sanity checks

```bash
bq --project_id="$PROJECT" --dataset_id=exit_ticket_analytics query --use_legacy_sql=false --dry_run 'SELECT SUM(attempts) FROM mastery_by_standard_day'
bq --project_id="$PROJECT" --dataset_id=exit_ticket_analytics query --use_legacy_sql=false 'SELECT (SELECT SUM(attempts) FROM mastery_by_standard_day) AS mastery_attempts, (SELECT COUNT(*) FROM reporting_answers) AS reporting_rows, (SELECT COUNTIF(event_type = "answer_submitted") FROM answer_events_clean) AS clean_submitted, (SELECT COUNT(*) FROM answer_events_clean) AS all_clean'
```

| Check | Result |
|---|---|
| Dry run | `upper bound of 113585 bytes` (~111 KB; billed as the 10 MB minimum) |
| `mastery_attempts` / `reporting_rows` / `clean_submitted` / Cloud SQL | **508 / 508 / 508 / 508** |
| `all_clean` | 509: the unknown-key row, filtered out by the views |
| Rows with no class / standard / question label | 0 / 0 / 0 |
| NY-5.NF.4 from the view | 69 attempts, 37 correct, **53.6%** |
| NY-5.NF.4 from the raw table (`COUNT(DISTINCT answer_id)`) | 69 / 37. By hand: 37 ÷ 69 = 0.5362 ✓ |

**Where NF.4's 69 attempts come from:** 57 seeded + 12 real (6D §4: 3, §5.1: 3 + 3, the 6E submission: 3).

**The most-missed questions:**

| Question | Correct | Attempts | % wrong | Most common wrong |
|---|---|---|---|---|
| nf4-3 | C | 23 | 52.2 | D (6) |
| nf1-2 | C | 22 | 50.0 | A (5) |
| nf4-2 | A | 23 | 47.8 | D (6) |
| nbt7-4 | D | 20 | 45.0 | B (4) |
| nf4-1 | B | 23 | 39.1 | A (4) |

---

## 7. Data Studio (formerly Looker Studio)

**The name.** Google renamed Looker Studio back to **Data Studio** in April 2026. It's at `datastudio.google.com`,
and existing reports carried over. The help pages now say "Data Studio".

**This part is browser-only.** There's no CLI or Terraform resource for report charts.

### 7.1 Data source

1. **Create the report:** **Create → Report**, then **Add data to report**, then **BigQuery** (authorize once).
2. **Pick the view:** **MY PROJECTS** → the project → `exit_ticket_analytics` → **`reporting_answers`**.
3. **Credentials:** **Data credentials** → **Owner's Credentials**, then **Add**.
4. **Open the editor:** **Resource → Manage added data sources → Edit**. Check that `answer_day` and `answer_week`
   are **Date**, `answered_at` is **Date & Time**, and `correct` is a **Number** with **Sum**.
5. **Add calculated fields:**

| Field | Formula | Type |
|---|---|---|
| `Attempts` | `COUNT(answer_id)` | Number |
| `Students` | `COUNT_DISTINCT(student_id)` | Number |
| `Pct correct` | `SUM(correct) / COUNT(answer_id)` | Percent |

6. **Names:** the data source is "Exit ticket answers (synthetic)", the report "Exit Ticket Mastery: synthetic
   data".

**Why `reporting_answers`, not the mastery view.** Pre-aggregated rows can't be re-aggregated correctly:
- **Students:** the daily distinct counts would add Blake on Monday and Blake on Tuesday as 2 students.
- **% correct:** averaging daily percentages weights a 3-answer day like a 40-answer day.

With one row per answer, the aggregation is written **in the formula**, so it's correct for any filter. The mastery
view is for SQL users and checks.

### 7.2 Charts and controls

| Element | Setup | Result |
|---|---|---|
| Scorecards | `Attempts`, `Pct correct`, `Students` | **508**, **71.26%**, **24** |
| Bar chart | Dimension `standard_code`, breakdown `subject`, metric `Pct correct`, **Stacked bars** | 9 bars coloured by subject; fractions lowest; NF.4 ≈ 54% |
| Time series | Dimension `answer_week` at **ISO Year Week**, breakdown `subject`, metric `Pct correct`; Style → **Missing data: Line breaks** | Math 100 → 58 → 80 → 73 (→ 67), science 50 → 77 |
| Drop-down controls | `subject`, `classroom_label`, `standard_domain` | Math only: 332 attempts, 68.67%. Class shows "Class 5-201" |
| Date range control | Default **Custom**, Oct 26 – Dec 1, 2026; every chart's **Date range dimension** = `answer_day` | Nov 9–13: 90 attempts |

**The first time series was all spikes.**
- **Cause 1: the axis counted in days.** `answer_week` has a value only on Mondays, and empty days were drawn as 0%.
- **Cause 2: each week tests mostly one subject,** so the other subject's line fell to 0.
- **The fix:** weekly granularity, plus **Line breaks** for missing data.

**An honest caveat:** week-to-week movement mostly reflects which ticket was given, not learning. Improvement needs the
**same standard** over time, which only makes sense once standards repeat. Also, the first week (Oct 26: 100%) is the
9 early test answers, and the last (Nov 30) is 3 answers. **Show the sample size next to a percentage.**

**A fixed default date range** keeps all 508 answers visible and makes the PDF reproducible. A rolling "last 28 days"
would quietly drop old and current days.

### 7.3 Credentials, freshness, sharing

| | Owner's credentials (until 8B) | Viewer's credentials (since 8B) |
|---|---|---|
| Who needs BigQuery access | Only the owner (Data Viewer + Job User; the project Owner has both) | Every viewer |
| What a viewer sees | The data as the owner sees it, without their own access | What their own IAM allows |
| Risk | Sharing the report shares the data | Per-person access, in BigQuery's audit logs |
| Use when | Private report, or trusted viewers | Real student data, shared with teachers (grant to a group) |

**Decision:** owner's credentials, with the report **private** (never shared). **Changed in
[Phase 8B](phase-8b-monitoring-access.md#11-data-studio)** to viewer's credentials.

**Freshness:**
- **The default:** BigQuery data sources cache for **12 hours** (options: 1–12 hours, or 1–50 minutes).
- **Manual refresh:** **More options → Refresh data**, for editors, with a one-minute cooldown.
- **Cost:** every uncached query and every refresh is a billed BigQuery query.
- **Kept at 12 hours:** nothing arrives between sessions. Refresh by hand after one.

### 7.4 Portfolio PDF

**Share → Download report.**

**The first PDF contained a hidden link** to the private report: an "Open in Data Studio" bookmark,
`…/reporting/<REPORT-ID>/…`. The fix was to download again with **"Add link back to report"** off.

**The scan** checks the raw bytes and the decompressed streams:

```bash
python3.13 - ~/Downloads/Exit_Ticket_Mastery__synthetic_data.pdf <<'EOF'
import sys, zlib, re
data = open(sys.argv[1], "rb").read()
text = data
for m in re.finditer(rb"stream\r?\n(.*?)\r?\nendstream", data, re.S):
    try: text += zlib.decompress(m.group(1))
    except Exception: pass
for pat in [b"/URI", b"datastudio", b"reporting/", b"exit_ticket_analytics"]:
    print(pat.decode(), text.count(pat))
EOF
```

Add the project ID and number to the pattern list at run time, and don't commit them.

| Check | First PDF | Final PDF |
|---|---|---|
| Project ID / number / dataset | 0 / 0 / 0 | 0 / 0 / 0 |
| Links (`/URI`), report URL | **1** | **0** |

**What's in the report** is a text box saying the data is synthetic. **The report URL is not committed anywhere.**

---

## 8. End of session

| Check | Result |
|---|---|
| Unknown-key row | Count 1 → `DELETE` (1 row, ~1.5 h after it landed) → table **508**, all `answer_submitted`, = `reporting_answers` 508 |
| DLQ | Empty |
| BigQuery subscription | `ACTIVE` |
| Cloud SQL | `STOPPED NEVER True` |
| Clusters, forwarding rules, backend services, NEGs, disks | None |
| Addresses / firewall | Only `exit-ticket-psa` / only the four `default-allow-*` |
| Cluster state, processes | `0`, none |
| Drift | bootstrap 0, foundation 0, data 0, **analytics 0** (with the 7 views), cluster 2 |

**Final numbers:**

| Place | Answers |
|---|---|
| Cloud SQL | 508 |
| `answer_events` (raw) | 508, nothing else in the table |
| `answer_events_clean`, `reporting_answers` | 508 |
| `mastery_by_standard_day` (sum of attempts) | 508 |
| Data Studio "Attempts" | 508 |

---

## 9. Lessons learned

| Lesson | Where |
|---|---|
| **Count with the exact `WHERE` before a `DELETE`, and look at the complement.** The 3 "unexpected" rows were real | §2 |
| **`NOT` over a `NULL` is `NULL`.** Wrap optional JSON checks in `IFNULL(…, FALSE)` | §2 |
| **A schema-decoded pipeline drops unknown keys silently;** `drop_unknown_fields` is about the table, and privacy belongs in the producer | §3 |
| **An image label changes the digest.** Same files, different metadata, different image | §4.1 |
| **Provenance attributes and filters must be designed together.** An allowlist keeps both | §4.3, §6.1 |
| **Event time ≠ arrival time.** Repaired rows arrived 12 days late, into the right partition | §4.3 |
| **Native sidecars live in `initContainers`.** Select containers by name, not position | §5 |
| **Pre-aggregated data can't feed `COUNT_DISTINCT` or a ratio.** Give BI one row per fact; aggregate in the formula | §7.1 |
| **A time series needs the right granularity and a missing-data rule,** or empty buckets look like zeros | §7.2 |
| **A test that fails can be too strict.** "Maya" in a word problem isn't a student | §6.3 |
| **Exports carry metadata.** The PDF hid the report URL; scan the bytes, not just the page | §7.4 |
| **Check the docs for the current UI.** Looker Studio had been renamed | §7 |

---

## 10. Interview talking points

- *"How do you know BigQuery matches the application database?"* A reconciliation by `answer_id` between Cloud SQL
  and the deduplicated view: missing, extra, doubled. It found 499 missing, the republisher sent them, the rerun sent 0,
  and the numbers ended 505 = 505 with nothing extra or doubled. After a live submission: 508 everywhere, down to the
  dashboard.
- *"How do you recover lost events?"* Cloud SQL is the source of truth. An idempotent republisher rebuilds the same
  event the app would, with a deterministic `event_id`, and skips answers already in BigQuery. It repaired 3 answers a
  drill had lost 12 days earlier, and they landed in the right partition because the table is partitioned on event
  time.
- *"Did you check your fix in production, not just in tests?"* Yes: one live submission, with the expected `event_id`
  computed inside the pod by the deployed code, matched against the app's log and the BigQuery row.
- *"Does a schema keep sensitive fields out?"* I tested it: an extra `login_code` key was dropped silently and the row
  landed. So the schema isn't a filter you can rely on to reject; the producer's model forbids extra fields, and a
  contract test enforces it.
- *"How did you design the reporting layer?"* Views in Terraform over the deduplicated view, one shared allowlist
  filter, labels as a literal array generated from the seed data with a sync test, no names, and one row per answer
  for the BI tool so distinct counts and ratios are right under any filter.
- *"Why aren't student names in your warehouse?"* Data minimization: the warehouse answers class-level questions and
  is reachable by more tools and people. Names stay in Cloud SQL behind the teacher sign-in, where the app shows
  per-student detail.
- *"Owner's or viewer's credentials?"* Owner's for a private report. For real student data shared with teachers,
  viewer's credentials so access is per person and audited, granted to a group.

---

## ACE exam notes

- **Views:** a saved query. No storage; queries bill the base tables' scanned columns. `bq mk --view`, or
  `google_bigquery_table` with a `view {}` block in Terraform.
- **`bq query --dry_run`:** validates and estimates bytes, for free. Clustering shows an "upper bound"; partition
  pruning is known up front. On-demand pricing has a 10 MB minimum per table.
- **DML on streamed rows:** rows just written by streaming (legacy `insertAll` or the Storage Write API) can't be
  changed by DML for a while; retry later.
- **BigQuery subscription:** `use_topic_schema` decodes with the Avro schema, so undeclared keys are dropped;
  `drop_unknown_fields` handles schema fields the table lacks; `write_metadata` adds `message_id`, `publish_time`,
  `attributes`.
- **Data Studio + BigQuery:** the owner needs **BigQuery Data Viewer** + **BigQuery Job User**. Owner's credentials:
  viewers need no access. Viewer's credentials: every viewer does. Freshness default 12 h for BigQuery.
- **`DATE(ts, "America/New_York")`** for local-day reporting; `DATE_TRUNC(d, ISOWEEK)` for Monday weeks.
- **Native sidecar:** an `initContainers` entry with `restartPolicy: Always` (Kubernetes 1.29+).
- **`kubectl get … -o jsonpath='{…containers[?(@.name=="api")].image}'`** selects by name.

---

## Sources

- [Looker Studio is Data Studio (Google Cloud blog, April 2026)](https://cloud.google.com/blog/products/data-analytics/looker-studio-is-data-studio)
- [Data Studio documentation](https://docs.cloud.google.com/data-studio/welcome?hl=en)
- [Connect to Google BigQuery](https://docs.cloud.google.com/looker/docs/studio/connect-to-google-bigquery)
- [Data credentials](https://docs.cloud.google.com/looker/docs/studio/data-credentials-article)
- [Manage data freshness](https://docs.cloud.google.com/looker/docs/studio/manage-data-freshness)
- [Function list](https://docs.cloud.google.com/data-studio/function-list), [COUNT_DISTINCT](https://docs.cloud.google.com/data-studio/countdistinct)
- [Date range control](https://support.google.com/looker-studio/answer/6291067?hl=en), [Set report date ranges](https://docs.cloud.google.com/looker/docs/studio/set-report-date-ranges)
- [Add charts and controls](https://docs.cloud.google.com/looker/docs/studio/add-charts-and-controls-to-your-report), [Time series reference](https://support.google.com/looker-studio/answer/7059697?hl=en)
- [Download a report as a PDF](https://support.google.com/looker-studio/answer/9125317?hl=en)
