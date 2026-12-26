# Phase 8B — Monitoring and access

Until now, a failed build, a stuck pipeline or a forgotten cluster told nobody. This part makes each of them send an
email, and proves it by breaking things on purpose. Then it reviews who can do what in the project. No cluster and no
Cloud SQL were needed. The design and decisions are in [phase-8a-plan.md](phase-8a-plan.md).

| Part | What | PR |
|---|---|---|
| **Monitoring** | `monitoring` layer: email channel, alerts, dashboard; drills | (this PR) |
| **Access review** | Every IAM grant, audit logs, default network, Data Studio | (next PR) |

> **Every command in this doc is 📖 REFERENCE.** `PROJECT_ID` stands for your project ID, `BUILD_ID` for a build's.

**Contents**

1. [How an alert works](#1-how-an-alert-works)
2. [What was built](#2-what-was-built)
3. [The drills](#3-the-drills)
4. [Results](#4-results)
5. [What each email means](#5-what-each-email-means)
6. [Changing the alerts](#6-changing-the-alerts)
7. [Lessons](#7-lessons)

---

## 1. How an alert works

```
 a signal ──▶ alert policy: "is this condition true?" ──▶ incident opens ──▶ notification channel ──▶ email
 (metric or log line)                                       └─ closes when the condition stops being true
```

- A **signal** is a number over time (a **metric**) or a line in the logs.
- An **alert policy** is the rule. It opens an **incident** when its condition is met.
- A **notification channel** is where the message goes. It's separate, so many policies share one.

Three kinds of condition are used here:

| Kind | Asks | Used for |
|---|---|---|
| **Log match** | Did this line appear? | Red builds; events the api couldn't publish |
| **Metric threshold** | Is this number too high, for long enough? | Backlog; dead-letter queue; a session left running |
| **PromQL query** | Anything you can calculate | No drift check in 25 hours |

**Why does the last one need a query?** It has to notice something that *didn't* happen. The built-in "metric
absence" condition stops at 23.5 hours, too short for a daily job. PromQL can look back 25 hours over a log-based
metric, a counter fed by log lines.

**Why did the drift check move to UTC?** When New York's clocks go back, 5 AM to 5 AM is 25 hours, the whole window,
so every November would bring a false alarm. In UTC the gap is always 24 hours. It runs at 10:00 UTC: 05:00 in New
York in winter, 06:00 in summer.

---

## 2. What was built

A seventh Terraform layer, [`infra/terraform/monitoring`](../infra/terraform/monitoring/). It reads the trigger IDs from
`ci`, and nothing reads it.

| File | What |
|---|---|
| `channel.tf` | The email channel. The address comes from `admin_member` in the gitignored tfvars, so it's never in git |
| `builds.tf` | **Red build** (4 policies, one per trigger), **No drift check in 25 hours**, and its log-based metric `drift_build_finished` |
| `pipeline.tf` | **BigQuery subscription backlog**, **Dead-letter queue not empty**, **Answer event not published** |
| `session.tf` | **Session still running after 6 hours**, with a reminder every 2 hours |
| `dashboard.tf` | One dashboard, six tiles: open alerts, drift checks per day, backlog age, dead-letter count, what's billing by the hour, red builds |

**Changes in `ci`:** the trigger IDs as an output, the UTC schedule, and what `ci-drift` needs to read the new layer:

| Grant to `ci-drift` | Reads |
|---|---|
| `roles/monitoring.alertPolicyViewer` | Alert policies |
| `roles/monitoring.notificationChannelViewer` | The email channel |
| `roles/monitoring.dashboardViewer` | The dashboard |
| Custom role `logMetricReader` (only `logging.logMetrics.get`) | The log-based metric. The ready-made `logging.viewer` could also read **every log** |

**Proven as in [7D §3](phase-7d-drift.md#3-proving-ci-drifts-roles):** with a temporary grant, all seven layers were
planned as `ci-drift` from the Mac: `0, 0, 0, 2, 0, 0, 0`, where the 2 is the cluster that's torn down. No role was
missing. The grant was removed the same hour and never reached `main`.

---

## 3. The drills

2026-12-26. Each alert that doesn't need the app was made to fire for real.

### 3.1 No drift check in 25 hours

No sabotage needed. The metric counts only from the moment it's created, so a brand-new policy sees zero runs and
fires. That proved the email path, that Google accepts a full `25h` window, and that the query handles "no data at
all".

### 3.2 A red build

The [7D drill](phase-7d-drift.md#the-drift-drill): change the Scheduler job's description outside Terraform, then run
the check.

```bash
gcloud scheduler jobs update pubsub ci-drift --location=us-east4 --description="DRIFT DRILL: changed outside Terraform"
gcloud builds triggers run drift --region=us-east4 --branch=main
```

The build ran about two minutes and the email arrived a minute or so after it ended. `terraform apply` in `ci` put the
description back.

### 3.3 The dead-letter queue: one bad message

`dlq_drill=true` ([6D §5.3](phase-6d-gke-pipeline.md#53-a-message-bigquery-rejects-dead-letter)) adds a temporary table
that accepts one character for `chosen_choice`. A message with `"AB"` is rejected five times, then moved to the
dead-letter queue. **A copy also lands in the real `answer_events` table**, which has no length limit. It's marked
`dlq_drill`, the reporting views leave it out, and it's deleted afterwards.

### 3.4 The backlog: the whole connection broken

The [6D §5.2](phase-6d-gke-pipeline.md#52-the-subscription-breaks-error-state-drift) drill: remove Pub/Sub's write
grant on the table by hand, then publish one valid message. The subscription goes to `RESOURCE_ERROR` and the message
waits. Restoring the grant with `terraform apply` lets it through.

---

## 4. Results

Times are New York, 2026-12-26.

| Alert | Fired? | Evidence |
|---|---|---|
| No drift check in 25 hours | ✅ 3:47 PM | Closed by itself at 4:02 PM, after the drill's drift run |
| Red build (`drift`) | ✅ 3:47 PM | About 3 minutes after the build was started |
| Dead-letter queue is not empty | ✅ 4:00 PM | Published 3:52 PM; 5 attempts; *"STRING(1) has maximum length 1"* |
| Answer events are not reaching BigQuery | ✅ 4:45 PM | Published 4:04 PM into `RESOURCE_ERROR`; 30 min + 5 min + a few |
| Red build (`build-push`, `deploy-*`) | Not drilled | Same policy as `drift` with another trigger ID. Its filter matched both real red `build-push` builds in the saved logs ([8A §5.2](phase-8a-plan.md#52-the-alerts)) |
| Answer event not published | ⏭️ 8C | Needs the running app |
| Session still running after 6 hours | ⏭️ 8C | Needs Cloud SQL and the cluster; tested with a 10-minute limit |

| Also checked | Result |
|---|---|
| The message sent while the connection was broken | Delivered after the repair with the **same `message_id`**. Nothing lost, nothing dead-lettered |
| `ci-drift` can read the new layer | All seven layers planned as `ci-drift`; impersonation grant removed |
| Drill resources | `1 added, 4 destroyed`; dead-letter message acked |

**Not needed: the overnight pause** planned in [8A §5.4](phase-8a-plan.md#54-proving-it). Creating the policy with an empty
metric showed the same thing: it fires with no runs and closes after one.

---

## 5. What each email means

Every email also carries its own steps and commands.

| Email | First thing to do |
|---|---|
| **Red build: …** | `gcloud builds describe BUILD_ID --region=us-east4 --format="yaml(status,statusDetail,failureInfo)"`. If the log ends in `DONE`, the reason is in `statusDetail` ([7C §5.1](phase-7c-deploy.md#51-build-push-pushed-then-failed)) |
| **No drift check in 25 hours** | Is the Scheduler job `ENABLED`? Then run `drift` by hand, which also closes the alert |
| **Answer events are not reaching BigQuery** | `gcloud pubsub subscriptions describe answer-events-to-bq --format="value(state)"`, then plan `analytics`. Messages wait 7 days |
| **Dead-letter queue is not empty** | Pull **without** `--auto-ack` and read the reason. Ack only once it's dealt with: that deletes the message and closes the alert |
| **Answer event not published** | Check `PUBSUB_TOPIC` and the topic's grant, then run `republish-answers.py` |
| **Session still running after 6 hours** | [End the session](phase-5-terraform.md#5-ending-a-session) |

**Expected red:** rerunning `build-push` for a commit that already has images fails at the push
([7C](phase-7c-deploy.md#the-expected-red-rerun)), and now emails you too.

---

## 6. Changing the alerts

| Want to | Do |
|---|---|
| Silence everything for planned work | Monitoring → Alerting → **Snooze** in the console. It ends by itself and isn't drift |
| Test the session alert | `terraform apply -var="session_alert_after=600s"` in `monitoring`, then a plain apply. Not across 10:00 UTC, or the drift check goes red |
| Send alerts elsewhere | Add a channel in `channel.tf` |
| Turn it all off | `terraform destroy` in `monitoring`. Nothing depends on it, but the drift check goes red until the layer leaves `LAYERS` in `drift.sh` |

**Cost: $0 today.** Google says alerting stays free until 2027-09-01 at the earliest. After that it's $0.35 a month per
metric used in a policy: five here, so about $1.75 a month.

---

## 7. Lessons

| Lesson | From |
|---|---|
| **Alert on the result, not the text.** The audit log marks a failed build `ERROR` even when its own log ends in `DONE` | §2 |
| **"Zero" and "no data" are different.** A sum over nothing isn't 0, it's nothing, and nothing is never below a threshold. `or vector(0)` fixes that | §3.1 |
| **Read your own alert emails.** The first ones said *"No severity"* and *"on `__missing__`"*. A subject and a severity took five minutes | §3 |
| **Alert on the way things fail.** One bad message and a broken connection look nothing alike, so each needs its own alert | §3.3, §3.4 |
| **A checker needs rights to check the checker.** Each new kind of resource means a new read role for `ci-drift` | §2 |
