# Phase 8B — Monitoring and access

Until now, a failed build, a stuck pipeline or a forgotten cluster told nobody. This part makes each of them send an
email, and proves it by breaking things on purpose. Then it reviews who can do what in the project. No cluster and no
Cloud SQL were needed. The design and decisions are in [phase-8a-plan.md](phase-8a-plan.md).

| Part | What | PR |
|---|---|---|
| **Monitoring** | `monitoring` layer: email channel, alerts, dashboard; drills | [#48](https://github.com/ryantien3/exit-ticket-5th-grade-math-science/pull/48) |
| **Access review** | Every IAM grant, audit logs, default network, Data Studio | [#49](https://github.com/ryantien3/exit-ticket-5th-grade-math-science/pull/49) |

> **Every command in this doc is 📖 REFERENCE.** `PROJECT_ID` stands for your project ID, `BUILD_ID` for a build's.

**Contents**

1. [How an alert works](#1-how-an-alert-works)
2. [What was built](#2-what-was-built)
3. [The drills](#3-the-drills)
4. [Results](#4-results)
5. [What each email means](#5-what-each-email-means)
6. [Changing the alerts](#6-changing-the-alerts)
7. [Lessons](#7-lessons)

**Access review**

8. [Who can do what](#8-who-can-do-what)
9. [Audit logs](#9-audit-logs)
10. [The default network](#10-the-default-network)
11. [Data Studio](#11-data-studio)
12. [What exists outside Terraform](#12-what-exists-outside-terraform)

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
| Custom role `logMetricReader` (only `logging.logMetrics.get`) | The log-based metric. The ready-made `logging.viewer` can also read **every log**. On its own this didn't keep `ci-drift` out of the logs: see [§8.2](#82-the-fix-ci-drift-could-read-every-log) |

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
| Dead-letter queue is not empty | ✅ 4:00 PM | Published 3:52 PM; 5 attempts; *"STRING(1) has maximum length 1"*. Recovered 4:58 PM, after the message was acked |
| Answer events are not reaching BigQuery | ✅ 4:45 PM | Published 4:04 PM into `RESOURCE_ERROR`; 30 min + 5 min + a few. Recovered soon after the grant was restored |
| Red build (`build-push`, `deploy-*`) | Not drilled | Same policy as `drift` with another trigger ID. Its filter matched both real red `build-push` builds in the saved logs ([8A §5.2](phase-8a-plan.md#52-the-alerts)) |
| Answer event not published | ⏭️ 8C | Needs the running app |
| Session still running after 6 hours | ⏭️ 8C | Needs Cloud SQL and the cluster; tested with a 10-minute limit |

| Also checked | Result |
|---|---|
| The message sent while the connection was broken | Delivered after the repair with the **same `message_id`**. Nothing lost, nothing dead-lettered |
| `ci-drift` can read the new layer | All seven layers planned as `ci-drift`; impersonation grant removed |
| Drill resources | `1 added, 4 destroyed`; dead-letter message acked |
| Drill rows in `answer_events` | 2 deleted; the 513 `answer_submitted` rows untouched |
| Temporary impersonation grants | Both removed: `ci` applies with `1 destroyed` |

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
| **Read what a role contains, not what it's called.** "Security Reviewer" can read every log | §8.2 |
| **After removing a role, wait before testing.** For a few minutes the old one may still work, and the test passes for the wrong reason | §8.2 |

---

## 8. Who can do what

Reviewed 2026-12-26: every grant on the project and on each resource, compared with Terraform. They matched.

### 8.1 Every identity

| Identity | Can do | Verdict |
|---|---|---|
| You | Owner, the only human. Also `serviceAccountTokenCreator` on `exit-ticket-api`, to seed data as the app | Keep; the second goes with the database in 8D |
| `ci-pr-check` | Write logs | Nothing to remove. It runs code from pull requests |
| `ci-build` | Write logs; push images to one repository | Fine |
| `ci-deploy` | Write logs; `container.developer`; view Cloud SQL; read images | Accepted (§8.3) |
| `ci-drift` | Read settings and IAM policies in every layer, and the Terraform state | **Changed** (§8.2) |
| `exit-ticket-api` | Log in to the database; read two secrets; publish to one topic | Fine |
| `exit-ticket-nodes` | Run nodes; read images | Fine |
| Compute Engine default account | Nothing | Fine: Editor was removed in 5B |

No service account has a key. No CI account can act as another service account directly. Nobody but Owner can read
`postgres-admin-password`. Only Cloud Build's own service agent can read the GitHub token.

### 8.2 The fix: `ci-drift` could read every log

`roles/iam.securityReviewer` sounds like "look at permissions". It holds 2,629 of them, including
`logging.logEntries.list` and `logging.privateLogEntries.list`: **every log, Data Access logs included**. That
mattered more with §9 about to record who reads which secret.

It was replaced by a custom role, `iamPolicyReader`, with 10 permissions: the `getIamPolicy` permission of each kind of
resource Terraform manages, plus reading service accounts and custom roles.

**Proven by impersonation**, seven minutes after the old role was removed: `cluster` planned `2` (the cluster is
torn down), the other six `0`.

**The cost of a narrow role:** Google won't add permissions to it. A new kind of IAM grant in Terraform may turn the
drift check red with `denied` until its `getIamPolicy` permission is added in [`ci/iam.tf`](../infra/terraform/ci/iam.tf).

### 8.3 What was accepted

| Accepted | Why |
|---|---|
| `ci-deploy` can run code as the app: it can create pods that use the app's identity | Part of letting CI deploy the app. Only `main` deploys, and `main` is protected |
| `ci-deploy`'s roles cover the whole project | GKE and Cloud SQL roles can't be granted on one resource. There is one of each |
| `ci-drift` reads every build's details | `cloudbuild.builds.viewer` has 9 permissions, and triggers have none of their own |
| The api and the migration share one identity | Decided in [8A](phase-8a-plan.md) |
| The legacy Cloud Build account keeps `cloudbuild.builds.builder` | Google's own, and still used when triggers start builds |

---

## 9. Audit logs

*Admin Activity* logs, for changes, are always on. *Data Access* logs, for reads, are off by default except in
BigQuery. Three are now on, in [`foundation/iam.tf`](../infra/terraform/foundation/iam.tf):

| Service | Type | Records |
|---|---|---|
| Secret Manager | `DATA_READ` | Who read a secret's value |
| Cloud SQL | `DATA_WRITE` | Who logged in with IAM (Google files a login under "write") |
| IAM | `DATA_READ` | Who made a token to act as a service account |

Entries stay 30 days in the `_Default` log bucket. Expected cost: $0, inside the free 50 GiB a month. To read them:

```bash
gcloud logging read 'logName:"cloudaudit.googleapis.com%2Fdata_access" AND protoPayload.serviceName="secretmanager.googleapis.com"' --freshness=1d --limit=10 --format="table(timestamp,protoPayload.authenticationInfo.principalEmail,protoPayload.methodName)"
```

They haven't been read back yet: a real secret read, login and token are checked in the live session, 8C.

---

## 10. The default network

Google creates it in every new project, with a subnet in each region and SSH and RDP open to `0.0.0.0/0`.

**Confirmed unused:** no VMs, templates, clusters, routers, VPNs, forwarding rules or NEGs, and Cloud SQL's private
address is on `exit-ticket-vpc`. Its four firewall rules were deleted, then the network. The project now has one
network and, between sessions, **no firewall rules at all**.

It was never in Terraform, so the drift check doesn't notice. `gcloud compute networks create default
--subnet-mode=auto` would bring the network back, without its firewall rules.

---

## 11. Data Studio

The report's one data source now uses **viewer's credentials**: BigQuery is asked as whoever is looking, not as you.
To share it, share the report **and** grant that person BigQuery Data Viewer on the dataset and BigQuery Job User on
the project.

| Checked | Result |
|---|---|
| The owner's view | Unchanged: 508 attempts, 71.26%, 24 students |
| A private window, signed out | Sign-in page |
| A signed-in viewer without BigQuery access | **Not tested**: it would mean sharing a private report |

---

## 12. What exists outside Terraform

The drift check only knows what's in Terraform. Everything else, listed by hand:

| What | Whose | Decision |
|---|---|---|
| `default` network and four firewall rules | Google's | Deleted (§10) |
| Secret values; the `postgres` user and password; the database GRANTs | Yours | By hand on purpose: values would sit in the state in plain text |
| One on-demand Cloud SQL backup | Yours | Goes with the instance in 8D |
| Data Studio report; GitHub ruleset and app | Yours | No Google Cloud resource to manage |
| Container images; BigQuery rows | CI and the app | Data, not infrastructure |
| `gcb-drift` subscription | Cloud Build | Made by the `drift` trigger |
| Service agents and their roles; the legacy Cloud Build account | Google's | Leave |
| `_Default` and `_Required` log buckets and sinks; BigQuery's default dataset access | Google's | Leave: nobody holds the project Editor or Viewer role |
| Enabled APIs beyond the 19 in `foundation` | Google's, or dependencies | Leave: an enabled API costs nothing |

Nothing else was found: one storage bucket (the state), no VMs, disks, snapshots, load balancers or worker pools.

---

## ACE exam notes

- **Custom role:** when every predefined role is too broad. You maintain it; Google doesn't add new permissions.
- **`roles/iam.securityReviewer`** lists resources and reads IAM policies, and can list log entries too.
- **Data Access logs** are set per service, as part of the project's IAM policy.
- **`roles/logging.privateLogViewer`** is the predefined role for reading Data Access logs; `logging.viewer` isn't
  enough.
- **An auto mode network** can't be deleted while firewall rules or resources use it; its subnets go with it.
