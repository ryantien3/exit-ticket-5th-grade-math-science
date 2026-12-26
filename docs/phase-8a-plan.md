# Phase 8A — Plan: monitoring, access review, live session, teardown

The last phase starts with a plan. This doc has the read-only pre-check (2026-12-26), every open item from Phases
2–7 with a verdict, the decisions, and the design of the three parts that follow. **Nothing was built or changed.**

| Part | What | Needs Cloud SQL and the cluster? |
|---|---|---|
| **8A** | This plan | No |
| **8B** | Monitoring and access | No |
| **8C** | Live session: prove the alerts, network policy, rollback | **Yes** |
| **8D** | Wrap-up and teardown | No |

> **Every command in this doc is 📖 REFERENCE.** They were run during the pre-check (read-only) or are shown for a
> later session. No code block contains `#` comments (zsh treats `#` as an argument).

> **Placeholders:** `PROJECT_ID` is your GCP project ID, `PROJECT_NUMBER` its number, `TRIGGER_ID` a Cloud Build
> trigger's ID, `BUILD_ID` a build's.

**Contents**

1. [Pre-check results](#1-pre-check-results)
2. [What the evidence says about alerts](#2-what-the-evidence-says-about-alerts)
3. [Every open item](#3-every-open-item)
4. [Decisions](#4-decisions)
5. [8B — Monitoring and access](#5-8b--monitoring-and-access)
6. [8C — Live session](#6-8c--live-session)
7. [8D — Wrap-up and teardown](#7-8d--wrap-up-and-teardown)
8. [Known unknowns](#8-known-unknowns)
9. [ACE exam notes](#ace-exam-notes)
10. [Sources](#sources)

---

## 1. Pre-check results

✅ healthy · ⚠️ works, but note or decide · ❌ broken

| # | Check | Status | Found |
|---|---|---|---|
| 1.1 | Git and GitHub | ✅ | Clean `main` equal to `origin/main` (`395e8ed`, PR #46), no other branches, stashes or open PRs. Public, 0 forks, ruleset `protect-main` active |
| 1.2 | Tests | ✅ | **114 passed**, the same count as the [Phase 7 pre-check](phase-7-precheck.md#1-results) |
| 1.3 | Images for linux/amd64 | ✅ | Not rebuilt on the Mac. `build-push` has been green on every merge since its fix (7 green runs) |
| 1.4 | Terraform format and lock files | ✅ | `fmt` clean; all six lock files identical |
| 2 | Drift, `plan -detailed-exitcode -lock=false` | ✅ | bootstrap, foundation, data, analytics, ci: **0**. cluster: **2** (`1 to add`: destroyed by design) |
| 3.1 | Nothing billing by the hour | ✅ | No clusters, VMs, disks, forwarding rules, backend services or NEGs. Only `exit-ticket-psa` reserved. Cloud SQL `STOPPED NEVER`, delete protection on |
| 3.2 | Backups | ⚠️ | Still only the one `ON_DEMAND` backup from 2026-11-18. The daily ones have never run: the instance is always stopped at 07:00 UTC |
| 3.3 | The bill itself | ⚠️ | **Not checked**: gcloud doesn't show spend. Look at Billing → Reports in the console before 8B |
| 4.1 | Daily drift check | ✅ | 05:00 New York on 12-25 and 12-26, both `SUCCESS`, about 1m45s. Scheduler job `ENABLED` |
| 4.2 | Pub/Sub | ✅ | `answer-events-to-bq`, `answer-events-dlq-inspect` and Cloud Build's own `gcb-drift` all `ACTIVE` |
| 5.1 | Alerting today | ⚠️ | **None at all**: 0 alert policies, 0 notification channels, 0 log-based metrics |
| 5.2 | Logs | ✅ | `_Default` 30 days, `_Required` 400 days, no custom sinks, Observability Analytics off |
| 5.3 | Data Access audit logs | ⚠️ | No `auditConfigs`: off for everything (BigQuery's are always on) |
| 6.1 | Project IAM | ✅ | You are the only Owner. Every other grant is in Terraform or belongs to a Google service agent. No `editor` or `viewer` anywhere |
| 6.2 | Service account keys | ✅ | **0** user-made keys on all 7 accounts |
| 6.3 | Who can act as a service account | ✅ | Only `exit-ticket-api`: you (TokenCreator, for seeding) and its Kubernetes identity. Nobody can act as a CI account |
| 6.4 | Legacy Cloud Build account | ✅ | Still holds `cloudbuild.builds.builder`, and **it's in use**: the audit log names it as the caller that creates every triggered build. Leave it alone |
| 6.5 | Organization | ⚠️ | None. That rules out service account credentials in Data Studio (§4) |
| 7 | Default network | ⚠️ | 42 subnets and the four `default-allow-*` rules, SSH and RDP open to `0.0.0.0/0`. Nothing uses it: safe to delete |
| 8 | gcloud's Python | ❌ | 16 places in this repo mention `CLOUDSDK_PYTHON`, most pointing at `/opt/homebrew/bin/python3.13`, which **no longer exists** on this Mac. gcloud worked without it for the whole pre-check. Fix the docs (§3) |

**How it was collected.** You ran one read-only script (33 seconds, 63 files). The raw output has your email and
project ID, so it's in `~/exit-ticket-private/phase-8`, outside this public repo.

---

## 2. What the evidence says about alerts

An alert written from memory can look right and never fire. So each signal below was checked against what this
project really recorded.

### 2.1 Red builds

Every build writes **two** entries to the Admin Activity audit log, one when it starts and one when it ends
(`operation.last: true`). The closing entry of a failed build has severity `ERROR`:

```json
{
  "logName": "projects/PROJECT_ID/logs/cloudaudit.googleapis.com%2Factivity",
  "operation": { "last": true, "producer": "cloudbuild.googleapis.com" },
  "protoPayload": {
    "methodName": "google.devtools.cloudbuild.v1.CloudBuild.CreateBuild",
    "serviceName": "cloudbuild.googleapis.com",
    "status": { "code": 9 }
  },
  "resource": {
    "type": "build",
    "labels": { "build_id": "BUILD_ID", "build_trigger_id": "TRIGGER_ID" }
  },
  "severity": "ERROR",
  "timestamp": "2026-12-16T01:03:43.272180Z"
}
```

That is the `build-push` from [7C §5.1](phase-7c-deploy.md#51-build-push-pushed-then-failed), the hard case. All
five red builds so far, compared:

| Build | Why it was red | Last log lines | `statusDetail` | Audit entry |
|---|---|---|---|---|
| `build-push` 12-16 01:02 UTC | Provenance check failed after the push | `35fb953: digest: sha256:…`, then **`DONE`** | *"Failed to verify build…"* | `ERROR`, code 9 |
| `build-push` 12-16 02:06 UTC | Rerun, tag already exists | `ERROR: failed to push because we ran out of retries.` | empty | `ERROR`, code 9 |
| `deploy-manual` 12-16 02:09 UTC | Permission denied | `FAILED: ci-deploy can't read api in the registry` | empty | `ERROR`, code 9 |
| `drift` 12-24 18:30 UTC | The drill | `FAILED: drift or errors above.` | empty | `ERROR`, code 9 |
| `pr-check` 12-04 03:07 UTC | BuildKit | (not saved) | empty | `ERROR`, code 9 |

- **Log text would have missed the first one.** Its log ends in `DONE`, like a green build.
- **The audit entry caught 5 of 5**, and all 34 green builds closed with `NOTICE`. It's the build's result, not
  its text.
- **It doesn't say why.** The email has to tell you to look at both the log and `statusDetail`.
- **Two entries for builds started by hand.** `gcloud builds triggers run` also writes a `RunBuildTrigger` entry.
  Matching only `CreateBuild` gives one alert per red build.
- **It outlives the logs.** Build text is kept 30 days; Admin Activity is kept 400 days, free.

The complete logs of four of these builds (all but `pr-check`) are saved in the private folder.
The `build-push` ones would have expired around **2027-01-14**.

### 2.2 Signals that exist only while something runs

"None may fire just because the cluster or Cloud SQL is down" depends on which metrics go quiet between sessions.
Hours with data over the last 40 days:

| Metric | Hours with data | When | Use |
|---|---|---|---|
| `cloudsql.googleapis.com/database/up` | 10 | Exactly the four sessions (11-18, 11-19, 12-02, 12-16 UTC) | ✅ Cloud SQL is running |
| `cloudsql.googleapis.com/database/instance_state` | 960 | Always, one series per state | ❌ Present even while stopped |
| `kubernetes.io/cluster/version` (beta) | 9 | The same four sessions | ✅ A cluster exists, even with no nodes yet |
| `kubernetes.io/node/cpu/total_cores` | 1–3 per node | A new series per node | ❌ Nodes come and go, so no series lasts 6 hours |
| Pub/Sub `oldest_unacked_message_age`, `num_undelivered_messages` | 907 | Always, since the subscriptions were created | ✅ Quiet means 0, not missing |
| Cloud Scheduler metrics | — | There are none | ❌ |
| Cloud Build metrics | — | Quota metrics only, none with a build's result | ❌ |

### 2.3 The app's log line

The failure drill in 6D is older than 30 days, so no real `answer_event_publish_failed` entry is left. The success
line from 12-16 has the same shape (same logger, same code path): `resource.type="k8s_container"`,
`namespace_name="exit-ticket"`, and `jsonPayload.message="answer_event_published"`. The alert filter is based on
that, and 8C must prove it with a real failure.

### 2.4 Limits that shape the design

| Limit | Source | Consequence |
|---|---|---|
| Metric-absence alerts can't wait 26 h | [Absence alerts](https://docs.cloud.google.com/monitoring/alerts/metric-absence): 23.5 h | Not usable for a daily job |
| PromQL can look back 2 years, but only **25 hours** on log-based metrics | [PromQL alerting](https://docs.cloud.google.com/monitoring/promql/promql-in-alerting) | 25 h works for a daily job, if runs are exactly 24 h apart |
| Threshold alerts: alignment + duration ≤ 25 h | [Quotas](https://docs.cloud.google.com/monitoring/quotas) | 6 hours is fine |
| Log-match alerts: 20 a day per policy, 5 minutes between notifications, one condition each | [Quotas](https://docs.cloud.google.com/monitoring/quotas), [log-based alerts](https://docs.cloud.google.com/logging/docs/alerting/log-based-alerts) | Plenty here |
| Alerting is free until **2027-09-01 at the earliest**; then $0.35 a month per metric reference + $0.50 per million points | [Pricing](https://cloud.google.com/products/observability/pricing) | $0 for now; look again if the alerts outlive that date |

---

## 3. Every open item

Every "known gap", "open item" and "known limitation" in `docs/`, duplicates merged. Items the docs already mark
closed are left out.

**Do** = in this phase · **Accept** = stays as it is, with a reason · **Drop** = only makes sense for a real product

### Do

| Item | From | Part |
|---|---|---|
| No alert on a failed `build-push`, `deploy-*` or `drift` build | 7C, 7D | 8B |
| No alert when the drift check doesn't run, or the Scheduler job fails | 7D | 8B |
| Subscription backlog and dead-letter queue checked by hand | 6A, 6B, 6 | 8B |
| Default network with SSH and RDP open to the internet | 5, 5C | 8B |
| Data Access audit logs off | 4, 5 | 8B ([decision d](#4-decisions)) |
| Data Studio runs on your Owner access | 6, 6A, 6B, 6E | 8B ([decision g](#4-decisions)) |
| IAM review: `ci-drift`'s `builds.viewer`, `ci-deploy`'s project-level roles, `ci-deploy` able to run code as the app | 7, 7D | 8B, written up |
| No NetworkPolicy | 5, 5E | 8C ([decision f](#4-decisions)) |
| "Session in progress" drift case never seen in the cloud | 7, 7D | 8C |
| Rollback with `--sha` and `_SKIP_MIGRATE=true` never exercised | 7, 7C | 8C |
| Only one backup, from 2026-11-18 | 4, 5 | 8C, a fresh one at the start |
| Resources made outside Terraform are invisible to the drift check | 7, 7D | 8D: list once by hand. This pre-check already found only the default network and Google's own |
| Final teardown | 7 | 8D, Cloud SQL only ([decision h](#4-decisions)) |
| Commands that set `CLOUDSDK_PYTHON` to a path that no longer exists | **new** | 8D |

### Accept

| Item | From | Why |
|---|---|---|
| One identity for api and migrate, so the api can change tables | 4, 5, 5B | [Decision e](#4-decisions): synthetic data; the split is designed, not built |
| Events lost if the api dies between commit and publish (no outbox) | 6, 6A, 6C | Milliseconds wide; every answer is in Cloud SQL and `republish-answers.py` is safe to rerun |
| `ci-deploy` can run pods as the app's identity | 7 | Part of "CI deploys the app". The protection is the ruleset on `main` |
| `container.developer` and `cloudsql.viewer` at project level | 7 | GKE IAM can't name one cluster, and Cloud SQL has no per-instance IAM |
| Cloud SQL roles on the project, no IAM Conditions | 4, 5 | One instance |
| Cloud SQL public IP | 4, 5, 5D, 5E | No authorized networks, connector required; it's how the Mac seeds |
| Shared-core database, slow starts, no SLA | 4, 5 | Cost |
| Owner can read state and secrets | 5, 5A, 5B | One-person project; no secret values in state |
| `postgres` user, its password and the GRANTs outside Terraform | 5D | On purpose: a password in Terraform lands in state |
| Secret rotation is manual | 4, 5 | Pinned versions make it deliberate |
| One replica, no PodDisruptionBudget; nginx stops fast, not gracefully | 3, 3C, 5E | No real traffic |
| Build from scratch untested | 5 | A second project costs more than it teaches here |
| Transitive Python packages not locked | 6, 6C | What runs is pinned by image digest |
| The clean view reads every partition | 6, 6A | About 500 rows |
| Changing the event schema needs a fixed order | 6A | Documented; no change planned |
| Migrate Job deleted after an hour | 5E | Its logs stay in Cloud Logging |
| Single region, no Cloud NAT | 5C | Dev; no NAT also means pods can't reach the internet |
| Google-managed encryption, Dataplex metadata, old lock-file versions, different labels, unmanaged dependency APIs, `storage` API managed by a later layer | 5A, 5B, 5D | Harmless |
| Legacy Cloud Build account's role | 7 pre-check | Google says keep it, and §1 shows it in use |
| Unused custom role; `import` blocks; Cloud Build's own `gcb-drift` subscription | 7B, 7D | Harmless; owned or documented |
| Project ID in the GitHub check's name | 7, 7B | An ID isn't a credential |
| 3 GB image for a skipped deploy; 10 retries on a refused push; images not testable exactly on the Mac | 7, 7B, 7C | Free minutes; the PR build is the test |
| Don't merge during a manual deploy; an odd plan during your own apply | 7C, 7D | Rare, and a rerun fixes it |
| Synthetic data only; one submission per ticket; sign-in tokens can't be revoked early | 2 | Project rule; intended; short lifetimes |

### Drop

| Item | From | Why |
|---|---|---|
| HTTPS, static IP, managed certificate, IAP, Cloud Armor, explicit `BackendConfig`, Ingress on the new cluster | 2, 3, 3C, 4, 5, 5E | All need a public load balancer that bills by the hour. The app is used through `port-forward` |
| Point-in-time recovery; `retain_backups_on_delete`; `ssl_mode` | 4, 5, 5D | For a database worth keeping. This one is synthetic and re-seedable |
| `private_endpoint_enforcement_enabled` on the cluster | 5, 5E | Only this cluster is in the network |
| VPC flow logs, firewall logs | 5C | Debugging tools; nothing to debug |
| Live dashboard (Server-Sent Events), new-code endpoint, saved in-progress answers, retakes and `submission_id`, authoring screens, dark theme, other languages | 2, 6A | Product features, not cloud engineering |

---

## 4. Decisions

**Decided 2026-12-26.** Two rules run through them: use signals this project has already produced, and don't add a
service just to watch the others.

| | Question | Decision | Main reason |
|---|---|---|---|
| (a) | Cloud SQL until 8C | **Keep it stopped** | Its cost (estimated at ~$2–4 a month, really ~$9) against redoing locks, password, GRANTs and seed |
| (b) | Failed builds → email | **Log-based alert on the audit entry** | Caught 5 of 5 red builds, `statusDetail` case included (§2.1) |
| (c) | Missing drift run → email | **PromQL over 25 hours, schedule moved to UTC** | The only simple option that notices a build that never started |
| (d) | Data Access logs | **Secret Manager reads, Cloud SQL logins, IAM tokens** | They answer "who read, who logged in, who acted as whom" |
| (e) | Split api and migrate | **Accept the gap** | Synthetic, re-seedable data; the design is below |
| (f) | NetworkPolicy | **Ingress only** | Without NAT, pods can't reach the internet anyway |
| (g) | Data Studio | **Viewer's credentials** | A leaked link shows no data |
| (h) | End state | **Delete only Cloud SQL, keep the rest live** | Removes the main idle cost, keeps something to show |

### Options not taken

| | Option | Why not |
|---|---|---|
| (b) | `cloud-builds` Pub/Sub topic + backlog alert | Its messages carry only `buildId` and `status` as attributes, and filters can't read the body, so red PR checks would email too. Someone must also ack each message |
| (b) | Google's email notifier on Cloud Run | It can include the reason, but adds a service, a config bucket and an SMTP password |
| (c) | Pub/Sub's own metric over 26 hours | Proves the start message was delivered, not that a build ran |
| (c) | SQL alert on logs | Needs an upgraded log bucket, a linked dataset, more roles, and bills as BigQuery queries |
| (d) | All services | The daily drift check reads everything, every day |
| (f) | Default-deny egress | One missed rule breaks sign-in to Google. On this cluster type (Dataplane V2) the credentials server is `169.254.169.254` ports 80 and 8080, not the `169.254.169.252:988` in most examples ([docs](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/network-policy)). Google's APIs would still need port 443 open widely |
| (g) | A service account for the report | Needs a Google Workspace or Cloud Identity organization ([docs](https://docs.cloud.google.com/looker/docs/studio/set-up-a-google-cloud-service-account-for-looker-studio)) |
| (h) | Empty or deleted project | Nothing left to show. The full teardown order stays documented for later |

**Why UTC in (c).** On the night clocks go back, 05:00 New York comes **25 hours** after the previous 05:00: the
whole window, so a false alarm every November. In UTC, runs are always 24 hours apart, which leaves an hour of
slack.

### (e) How the split would work

Not built. For an interview, or real data:

1. A second Google service account (`exit-ticket-migrate`), Kubernetes account (`migrate`) and Cloud SQL IAM user,
   with the same three kinds of grant the api has today.
2. In Postgres: move table ownership to the migrate user. The api user keeps only `SELECT, INSERT, UPDATE, DELETE`,
   plus `ALTER DEFAULT PRIVILEGES` so tables from future migrations are covered.
3. `migrate-job.yaml` uses the new account. A hacked api could then change rows, but not drop tables.

---

## 5. 8B — Monitoring and access

**Needs:** no Cloud SQL, no cluster. Everything is Terraform except the default network and Data Studio.

### 5.1 Where it lives

A new Terraform layer, **`monitoring`**. It reads the trigger IDs from `ci`'s outputs, and nothing reads it, so it can
be destroyed at any time.

| File | Change |
|---|---|
| `infra/terraform/monitoring/` | New: email channel, log-based metric, alert policies |
| `ci/outputs.tf` | Add the four trigger IDs |
| `ci/drift.tf` | Schedule `0 10 * * *`, time zone `Etc/UTC`: 05:00 New York in winter (as now), 06:00 in summer |
| `ci/iam.tf` | Read access to alerting for `ci-drift` (below) |
| `foundation/iam.tf` | Three `google_project_iam_audit_config` |
| `cloudbuild/scripts/drift.sh` | `monitoring` joins the list of layers |

**Your email address** comes from `admin_member`, which the drift build already receives. So it stays out of git and
needs no new setting.

### 5.2 The alerts

| Policy | Condition | Fires after | Quiet when things are down because |
|---|---|---|---|
| **Red build** (one each for `build-push`, `deploy-on-push`, `deploy-manual`, `drift`) | Closing `CreateBuild` audit entry with `severity>=ERROR` | Minutes | A deploy with nothing to deploy to ends green (`SKIPPED`); drift expects a missing cluster |
| **No drift check in 25 hours** | Count of finished drift builds over 25 h is 0 | About 1 h after a missed run | It doesn't involve either one |
| **BigQuery backlog** | Oldest message in `answer-events-to-bq` over 30 min, for 5 min | ~35 min | No app, no messages: the age is 0 |
| **Dead-letter queue not empty** | More than 0 messages in `answer-events-dlq-inspect` | A few minutes | Same |
| **Answer event not published** | Log line `answer_event_publish_failed` from the api container | Minutes, at most one email an hour | No pod, no log line |
| **Session over 6 hours** | `database/up` **or** `cluster/version` has data for 6 h; reminder every 2 h | ~6 h | Both metrics disappear when their resource is down (§2.2) |

The red-build filter, one policy per trigger so the email's title names the build:
```
logName="projects/PROJECT_ID/logs/cloudaudit.googleapis.com%2Factivity"
protoPayload.methodName="google.devtools.cloudbuild.v1.CloudBuild.CreateBuild"
operation.last=true
severity>=ERROR
resource.type="build"
resource.labels.build_trigger_id="TRIGGER_ID"
```

The missing-run query, on a log-based metric that counts the same entry for `drift` at any severity (a red run still
ran):
```
(sum(increase(logging_googleapis_com:user_drift_build_finished[25h])) or vector(0)) < 0.5
```
`or vector(0)` matters: with no data at all, a plain `sum` returns nothing, and nothing is never below 0.5.

**Checked already, on paper:** a sketch of this layer passes `terraform validate` with the pinned provider. Run
against the saved audit log, the red-build filter matches all five red builds and no green one, and the metric counts
all five drift runs. **Not checked:** whether Google accepts the PromQL query. Only a real apply shows that.

**Choices worth knowing for the exam:**
- **`severity>=ERROR`, not `code=9`.** Only code 9 has been seen here. A timeout may well use another code.
- **30 minutes of backlog** rides out normal retries, and messages live 7 days, so there's time to act.
- **`ALIGN_COUNT` for the session alert.** It asks "is there any data?", so a database that is up but broken still
  counts as running, and billing.
- **Summed across series.** The cluster's version is a label, so an automatic upgrade starts a new series. Without
  the sum, the 6-hour clock would restart.
- **The 6 hours is a variable**, so 8C can test it with 10 minutes, the way `dlq_drill` works.

### 5.3 Access

| Step | Detail |
|---|---|
| Audit logs | `secretmanager` `DATA_READ`, `cloudsql` `DATA_WRITE` (the login), `iam` `DATA_READ` (tokens made to act as a service account). In `_Default`: 30 days, inside the free 50 GiB a month |
| `ci-drift` | Needs to read alert policies, channels and the log-based metric. Start with `monitoring.alertPolicyViewer` and `monitoring.notificationChannelViewer`, plus a custom role with only `logging.logMetrics.get`, because `logging.viewer` could read every log. Prove it as in [7D §3](phase-7d-drift.md), with a temporary impersonation grant |
| `ci-drift`'s `builds.viewer` | Look for a role that reads triggers but not builds. If there is none, accept it |
| Default network | Delete the four `default-allow-*` rules, then the network. By hand: it was never in Terraform. Then change the runbook's checklist, which expects those four rules |
| Data Studio | Switch each data source to viewer's credentials, then open the report in a private window: no data |
| Write-up | The IAM review: every identity, what it can do, why, and what was accepted |

### 5.4 Proving it

An alert that has never fired is a guess. Each one gets a drill:

| Alert | Drill in 8B |
|---|---|
| Red build | The 7D drill: change the Scheduler job's description with gcloud, run `drift`, revert with Terraform |
| Dead-letter queue | `dlq_drill=true` in `analytics`, publish the bad message, then ack it |
| Backlog | The 6D drill: remove Pub/Sub's write access to the table, publish one marked message, wait ~35 minutes, restore, delete the test row |
| No drift check | Pause the Scheduler job overnight; the email should come around 11:00 UTC. Then resume and run `drift` by hand |
| Not published; session | Need the app: 8C |

**Order matters for one of them.** The metric counts only from the moment it exists, so run `drift` once **before**
creating the "no drift check" policy, or it fires straight away.

---

## 6. 8C — Live session

**Needs Cloud SQL (about 12 minutes to start) and the cluster (about 5).** Earlier sessions with drills ran 2–3
hours. Book it in one sitting; both bill by the hour.

| # | Step | Healthy |
|---|---|---|
| 1 | Last drift result, then start Cloud SQL and the cluster in parallel ([runbook §4](phase-5-terraform.md#4-starting-a-session)) | `SUCCESS`; both applies complete |
| 2 | On-demand backup | `SUCCESSFUL` |
| 3 | `deploy-manual` | `DEPLOYED: <sha> …` |
| 4 | Session alert with a 10-minute limit; restore 6 hours once the email arrives | Email for Cloud SQL **and** the cluster |
| 5 | Run `drift` with everything up | `SUCCESS`, every layer expected **and got 0** |
| 6 | Network test **before** the policy: a pod in the `default` namespace calls the api | `200` |
| 7 | Merge the network policy; it deploys itself | `DEPLOYED`, smoke test green (proves web → api) |
| 8 | The same test again, then use the app through `port-forward` | Times out; the app works |
| 9 | Publish failure: point `PUBSUB_TOPIC` at a topic that doesn't exist, restart the api, submit one ticket | Email. The student still gets a score |
| 10 | Restore the topic, run `republish-answers.py` | The missing answers reach BigQuery |
| 11 | Rollback: `deploy-manual` with an older `--sha` and `_SKIP_MIGRATE=true`, then forward again | `DEPLOYED: <older sha>`, then the current one |
| 12 | Read the new audit logs | A secret read, a database login and a token, each with a name |
| 13 | End the session and verify ([runbook §5–6](phase-5-terraform.md#5-ending-a-session)) | Nothing billing by the hour, Cloud SQL `STOPPED NEVER` |

**The network policy** (`k8s/networkpolicy.yaml`, added to `kustomization.yaml`):
- **Deny all incoming traffic** to every pod in the namespace.
- **Allow `app: web` → `app: api` on port 8000.** Nothing else.
- It has no `app` label, so `deploy.sh` applies it with the setup objects, before the app.
- If an Ingress ever returns, web also needs Google's health-check ranges allowed.

| Risk in 8C | Plan |
|---|---|
| Google's docs don't say whether health probes and `port-forward` get through a deny-all policy | Steps 7 and 8 test exactly that. Way back: `kubectl delete networkpolicy --all -n exit-ticket` |
| `ci-deploy` may not be allowed to create a NetworkPolicy | Check before the session. If denied, the deploy goes red at step 5 and the running app is untouched |
| The rollback's image is gone | Only the 10 newest versions are kept, so pick the commit from the registry's list |

---

## 7. 8D — Wrap-up and teardown

**Needs:** nothing running. Deleting Cloud SQL can't be undone.

**The catch:** three things assume the database exists. Without a fix, the drift check would be red every day after
the deletion, and email you about it.

| Assumes a database | Fix |
|---|---|
| `drift.yaml`: `gcloud sql instances describe` fails if it's missing | Use `list` with a filter; empty means absent |
| `drift.sh`: expects `data` to plan 0 | When absent, expect 2 with exactly the instance, database and user to add |
| `deploy.sh`: the same `describe` | `SKIPPED: Cloud SQL absent`, green |
| `cluster/outputs.tf`: reads `data`'s outputs, which will be gone | `try(…, null)`, so the plan still works |

**Order:**

| # | Step | Why here |
|---|---|---|
| 1 | Merge the four fixes; run `drift` | They work with or without a database, so they're safe to merge first |
| 2 | On a branch, lift the three delete locks in `data`; apply | `main` never contains an unlocked database |
| 3 | `terraform destroy` in `data`: exactly `3 to destroy` | The backups go with it. The answers' history stays in BigQuery |
| 4 | Throw that branch away; run `drift` | Locks are back in the code for the next build. `SUCCESS`, `data` "absent, as expected" |
| 5 | List everything in the project once and compare with Terraform | The open item on resources outside Terraform |
| 6 | Fix the `CLOUDSDK_PYTHON` commands in the docs | §1, row 8 |
| 7 | Docs: phase page, README, docs index; a tested-by-reading "rebuild the database" section; `monitoring` first in the full teardown order | It reads `ci`, so it must go before it |

**What stays, and what it costs:**

| Stays | Cost |
|---|---|
| CI, drift check, alerts, BigQuery and the report, images, secrets, network, state bucket | Cents a month, mostly image storage |
| Alerting from **2027-09-01 at the earliest** | 5 metric references × $0.35 ≈ **$1.75 a month**, plus points read. Decide by then: keep, trim or delete |
| The $25 budget alert | Free, and the last line of defence |

**To demo the app later:** apply `data`, set the `postgres` password, redo the GRANTs, seed, then a normal session. The
full teardown stays documented in [phase-5-terraform.md §9](phase-5-terraform.md#9-end-of-project-teardown).

---

## 8. Known unknowns

| Not proven yet | Settled in |
|---|---|
| Google accepts the PromQL query with a full `25h`. If not, use `24h30m` | 8B, at apply |
| A build that **times out** closes with `ERROR` too (only plain failures seen) | Accepted; `severity>=ERROR` is the best guess |
| A build that can't even start (e.g. a broken config file) may leave no closing entry | Drift: the 25-hour alert catches it. Others: visible on GitHub or at the next deploy |
| Alert emails arrive, and not in spam | 8B, first drill |
| Locks can be lifted while the instance is stopped | 8D, step 2. If not, start it first (~12 minutes) |
| This month's real bill | You, in the console, before 8B |

---

## ACE exam notes

- **Three kinds of alert condition:** a *metric threshold* ("too high for this long"), *metric absence* ("no data"),
  and a *log match* ("this line appeared"). To count log lines, make a **log-based metric** first.
- **Absence isn't zero.** A stopped database sends no data; an empty queue sends 0. Pick the condition to match.
- **Four audit logs:** Admin Activity (always on, free, 400 days), System Event (same), Data Access (off by default
  except BigQuery, billed as log storage, 30 days in `_Default`), Policy Denied.
- **Data Access types:** `ADMIN_READ`, `DATA_READ`, `DATA_WRITE`, set per service in the project's IAM policy.
- **Acting as a service account** is logged under the **IAM API**; `iamcredentials` can't be switched on by itself.
- **Notification channels** (email, SMS, Pub/Sub, webhook) are separate from policies and reused by many.
- **NetworkPolicy** only adds permissions: once a pod is selected, whatever isn't allowed is denied. Dataplane V2,
  which Autopilot uses, always enforces it.
- **The default network** has a subnet in every region and open SSH and RDP rules. Deleting it is a standard
  hardening step.
- **Budgets alert, they don't cap.** The session alert here watches time; the budget watches money.

---

## Sources

Read 2026-12-26.

- Alerting: [metric-based policies](https://docs.cloud.google.com/monitoring/alerts/concepts-indepth) · [metric absence](https://docs.cloud.google.com/monitoring/alerts/metric-absence) · [PromQL](https://docs.cloud.google.com/monitoring/promql/promql-in-alerting) · [log-based alerts](https://docs.cloud.google.com/logging/docs/alerting/log-based-alerts) · [SQL alerts](https://docs.cloud.google.com/logging/docs/analyze/sql-in-alerting) · [quotas](https://docs.cloud.google.com/monitoring/quotas) · [pricing](https://cloud.google.com/products/observability/pricing)
- Metrics: [Cloud SQL and Cloud Build](https://docs.cloud.google.com/monitoring/api/metrics_gcp_c) · [Pub/Sub](https://docs.cloud.google.com/monitoring/api/metrics_gcp_p_z) · [Kubernetes](https://docs.cloud.google.com/monitoring/api/metrics_kubernetes)
- Cloud Build: [audit logs](https://docs.cloud.google.com/build/docs/securing-builds/audit-logs) · [build notifications](https://docs.cloud.google.com/build/docs/subscribe-build-notifications) · [Pub/Sub filters](https://docs.cloud.google.com/pubsub/docs/subscription-message-filter)
- Audit logs: [Data Access](https://docs.cloud.google.com/logging/docs/audit/configure-data-access) · [Secret Manager](https://docs.cloud.google.com/secret-manager/docs/audit-logging) · [Cloud SQL](https://docs.cloud.google.com/sql/docs/postgres/audit-logging) · [service account credentials](https://docs.cloud.google.com/iam/docs/audit-logging/audit-logging-iamcreds)
- GKE: [network policies](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/network-policy) · [Dataplane V2](https://docs.cloud.google.com/kubernetes-engine/docs/concepts/dataplane-v2)
- Data Studio: [service accounts](https://docs.cloud.google.com/looker/docs/studio/set-up-a-google-cloud-service-account-for-looker-studio)
