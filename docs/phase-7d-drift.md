# Phase 7D — The daily Terraform drift check

Phase 7D adds the last piece of the pipeline designed in [7A](phase-7a-design.md): every day at 05:00 New York time,
Cloud Scheduler publishes a message to Pub/Sub topic **`ci-drift`**, and the Pub/Sub trigger **`drift`** runs a
read-only `terraform plan` in all six layers as **`ci-drift`**. The build is green when every layer is as expected
*for what is running at that moment*, and red, naming the layer, when it isn't. Before any build ran, every layer was
planned as `ci-drift` from the Mac (impersonation) to prove its roles; that found three missing ones, all for the
`ci` layer, which the design predates. Then the check ran green from Cloud Build, went red on a deliberate drift
drill, and went green again after the revert. Finally the impersonation grant that made the testing possible was
removed.

| Part | What | PR |
|---|---|---|
| Pre-check | Starting state; decisions (a)–(h) | #34, #35 |
| 7A | Design | #36 |
| 7B | `ci` layer, GitHub connection, `pr-check`, ruleset on `main` | #37 |
| 7C | `build-push`, `deploy-on-push`, `deploy-manual` | #39, #40, #41 |
| **7D** | Drift check; impersonation grant removed | #42 (code), #43 (grant removed), this PR (docs) |

> **About the commands in this doc.** Every block is 📖 **REFERENCE**: what was run, for rerunning later. Code blocks
> contain commands only, no `#` comments (zsh). Run them from the repo root. No project ID, project number, email or
> project URL is committed: `PROJECT_ID` is a placeholder (`gcloud config get project`).

**Contents**

1. [Concepts](#1-concepts)
2. [The code](#2-the-code)
3. [Proving ci-drift's roles](#3-proving-ci-drifts-roles)
4. [The session](#4-the-session)
5. [Verified](#5-verified)
6. [Where 7D differs from the design](#6-where-7d-differs-from-the-design)
7. [Results](#7-results)
8. [Running and reading it](#8-running-and-reading-it)
9. [Troubleshooting](#9-troubleshooting)
10. [Known gaps and open items](#10-known-gaps-and-open-items)
11. [Lessons learned](#11-lessons-learned)
12. [Interview talking points](#12-interview-talking-points)
13. [ACE exam notes](#ace-exam-notes)
14. [Sources](#sources)

---

## 1. Concepts

### Drift

**Drift** is any difference between what the Terraform code describes and what really exists in Google Cloud: a
setting changed in the Console, a grant added with gcloud, a resource deleted by hand. Terraform only finds out when
someone runs `plan`. With six layers and plans run only when a layer is being changed, a Console click could sit
unnoticed for weeks. A daily plan of everything turns "someday" into "by tomorrow morning".

Once found, there are two ways to resolve drift ([runbook §7](phase-5-terraform.md#7-drift)):

| | When | How |
|---|---|---|
| **Revert** | The code is right; the change was a mistake | `terraform apply` puts the cloud back |
| **Adopt** | The change was right | Edit the code to match, plan shows `No changes`, PR |

### `plan -detailed-exitcode`

A normal `plan` exits 0 whether or not it found changes. With `-detailed-exitcode` the exit code carries the answer,
which is what a script needs:

| Exit | Meaning |
|---|---|
| 0 | No changes: the cloud matches the code |
| 2 | Changes: something differs |
| 1 | Error: denied, network, bad config |

### State-aware expectations

This project is usually **off**: the cluster is destroyed and Cloud SQL stopped between sessions, on purpose. A naive
drift check would be red every day ("the cluster is missing!"). So the build first **looks** at what is running,
then decides what each layer *should* show:

| Layer | Nothing running | Session in progress |
|---|---|---|
| bootstrap, foundation, analytics, ci | 0 | 0 |
| data | 0, planned with the default `NEVER` | 0, planned with `-var=activation_policy=ALWAYS` |
| cluster | **2, and exactly `1 to add`**: the cluster itself | 0 |

For `cluster` while it's down, "some change" isn't enough to be green: the plan must be exactly `Plan: 1 to add, 0 to
change, 0 to destroy` **and** that one addition must be `google_container_cluster.main`. Any other change in that
plan is drift in the cluster code.

### Read-only, really

| Setting | Why |
|---|---|
| `plan -lock=false` | The lock stops two *writers*; a plan never writes state. Without the lock, `ci-drift` needs no write access to the state bucket at all (7A §5) |
| No `-out` | A saved plan file can contain sensitive values, and there is nothing to apply |
| No `apply`, ever | `ci-drift` has viewer roles only; even a modified script couldn't change anything |
| Config read from `main` | Only reviewed code runs as `ci-drift` (the ruleset on `main` from 7B) |

### A Pub/Sub trigger

Cloud Build triggers can fire on a GitHub event (7B, 7C), by hand (`deploy-manual`), or on a **message arriving on a
Pub/Sub topic**. The chain here:

```
Cloud Scheduler job ci-drift ──publishes──▶ topic ci-drift ──▶ trigger drift ──▶ build as ci-drift
  "0 5 * * *", America/New_York      (Cloud Build's own subscription)       (source: main)
```

- **Nobody needs permission to start builds.** Scheduler publishes a message (as its own service agent); Cloud Build
  turns the message into a build. `ci-drift` itself can't start builds.
- A message has no commit, so the trigger names what to build (`source_to_build`: `refs/heads/main`) and where the
  config comes from (`git_file_source`: `cloudbuild/drift.yaml` on `main`), exactly like `deploy-manual`.
- Cloud Build creates and owns the subscription on the topic. It isn't in Terraform, so it isn't checked for drift.
- Scheduler's `time_zone` follows daylight saving: 05:00 on the wall clock in New York, all year.

### Impersonation, to test an identity's roles

Waiting for a full build to find each missing permission is slow. Instead, Terraform on the Mac can act **as**
`ci-drift`: with `GOOGLE_IMPERSONATE_SERVICE_ACCOUNT` set, it asks Google for a short-lived `ci-drift` access token
(using **your** credentials) and makes every call with that token. Each denied call names the missing permission.
That needs `roles/iam.serviceAccountTokenCreator` **on the `ci-drift` service account** for you, granted in 7B for
this phase only and removed at the end of it. No key file is ever created.

### IAM propagation

A grant or a removal is accepted at once but takes effect gradually. In this session: new grants worked after about
**2 minutes**, the removal of the impersonation grant after about **5**. "Denied right after a grant" usually means
*wait and retry*, not *wrong role*.

---

## 2. The code

| File | What |
|---|---|
| [`infra/terraform/ci/drift.tf`](../infra/terraform/ci/drift.tf) | Topic `ci-drift`; Scheduler job `ci-drift` (`0 5 * * *`, `America/New_York`); Pub/Sub trigger `drift` as `ci-drift`, building `main` |
| [`infra/terraform/ci/iam.tf`](../infra/terraform/ci/iam.tf) | Three read roles for the `ci` layer itself (§3); the impersonation grant removed (#43) |
| [`cloudbuild/drift.yaml`](../cloudbuild/drift.yaml) | Step `look` (gcloud image): Cloud SQL activation policy, cluster present? → two files in `/workspace`. Step `plan` (Terraform image) runs the script |
| [`cloudbuild/scripts/drift.sh`](../cloudbuild/scripts/drift.sh) | POSIX `sh` (the Terraform image is Alpine, no bash). Per layer: `init -lockfile=readonly`, `plan -lock=false -detailed-exitcode`, compare with the expected code; summary table; exit 1 on any drift or error |

**Inputs that aren't in git.** In Cloud Build there are no tfvars files (they're gitignored), so the trigger carries
the values the plans need as **substitutions**, set by the `ci` layer from its own tfvars:

| Substitution | Becomes | Needed by |
|---|---|---|
| `$PROJECT_ID` (built in) | `TF_VAR_project_id`, and the state bucket name | every layer |
| `_ADMIN_MEMBER` | `TF_VAR_admin_member` | foundation |
| `_GITHUB_APP_INSTALLATION_ID` | `TF_VAR_github_app_installation_id` | ci |
| `_GITHUB_REPO_URI` | `TF_VAR_github_repo_uri` | ci |

None is a credential. Substitutions are visible to principals of this project (who can already read the same values
in IAM and in the connection), never to the public, and never sent to GitHub. The script never prints them, and fails
at once if one is empty.

**Why the look step has no `$` in it.** Cloud Build substitutes `$NAME` anywhere in the YAML, so shell syntax like
`$(cat file)` inside a build config is a trap. The look step prints its files with plain `cat`; everything with shell
variables lives in `drift.sh`, where normal shell rules apply.

**`DRIFT_WORKSPACE`.** The script reads and writes under `/workspace`; setting `DRIFT_WORKSPACE` points it somewhere
else, which is how it was tested on the Mac (§3).

---

## 3. Proving ci-drift's roles

Before any build, every layer was planned **as `ci-drift`** from the Mac:

```bash
SA=$(terraform -chdir=infra/terraform/ci output -json sa_emails | python3 -c 'import json,sys; print(json.load(sys.stdin)["drift"])')
cd infra/terraform/bootstrap
GOOGLE_IMPERSONATE_SERVICE_ACCOUNT=$SA terraform plan -lock=false -detailed-exitcode
```

(and the same in each other layer).

| Layer | First run as `ci-drift` | After the 7D roles |
|---|---|---|
| bootstrap | 0 ✅ | 0 |
| foundation | 0 ✅ | 0 |
| data | 0 ✅ | 0 |
| cluster | 2 ✅ (`1 to add`: the cluster, which is down) | 2 |
| analytics | 0 ✅ | 0 |
| ci | **1**: `Permission 'cloudbuild.connections.get' denied` | 0 |

**`storage.legacyBucketReader` under uniform access: proven.** 7B left this open: does a *legacy* bucket role still
work on a bucket with uniform bucket-level access? The `bootstrap` plan refreshes the state bucket itself, which
needs `storage.buckets.get`. Of `ci-drift`'s two bucket roles, `objectViewer` doesn't have it; `legacyBucketReader`
does. The refresh succeeded, so the role is effective.

**The 7A list held for the five layers it was written for**, including the 7C worry about Container Analysis
(`foundation` reads the list of enabled APIs, not their data).

**The `ci` layer needed three more roles.** The design predates the `ci` layer (7B added it). Terraform stops a layer
at the first denial, and the repository and triggers depend on the connection, so one error hid the rest; after the
first fix, the next denial was the new Scheduler job:

| Role | Level | Reads |
|---|---|---|
| `roles/cloudbuild.connectionViewer` | **The `exit-ticket-github` connection only** | The connection and its repository link. The connection holds only the *name* of the token's secret version, never the token |
| `roles/cloudbuild.builds.viewer` | Project (triggers have no IAM of their own) | Triggers and build metadata; not logs (those are Cloud Logging) |
| `roles/cloudscheduler.viewer` | Project (jobs have no IAM of their own) | The Scheduler job |

Right after the apply, the plan was still denied on both new permissions; 2½ minutes later: `No changes`. That was
IAM propagation (§1), not a wrong role.

**The script, rehearsed.** `drift.sh` ran on the Mac as `ci-drift` with `DRIFT_WORKSPACE` and hand-written look files:

| Look files said | Result |
|---|---|
| Cloud SQL `NEVER`, no cluster (the truth) | Exit 0, all six `ok` |
| A cluster exists (a lie) | Exit 1, `cluster  0  2  DRIFT`, the rest `ok` |

So both the green and the red paths worked before Cloud Build ever ran it.

---

## 4. The session

| # | Step | Who | Result |
|---|---|---|---|
| 1 | Impersonation plans, all layers (§3) | Claude | 5 of 6 as expected; `ci` denied |
| 2 | Write `drift.tf`, roles, `drift.yaml`, `drift.sh`; plan as you | Claude | `6 to add` |
| 3 | `terraform apply` in `ci` | You | `6 added` |
| 4 | Impersonation plan of `ci` again | Claude | Denied, then `No changes` after propagation |
| 5 | `drift.sh` rehearsed, green and red | Claude | As expected |
| 6 | PR #42, `pr-check` green, merged | Claude / you | |
| 7 | First run, through the whole chain: `gcloud scheduler jobs run` | You | `SUCCESS`, 1m34s |
| 8 | Drift drill: description changed with gcloud, check run with `gcloud builds triggers run` | You | `FAILURE`, `ci` = DRIFT |
| 9 | Revert: `terraform apply` in `ci` | You | `1 changed`; re-plan `No changes` |
| 10 | Remove your TokenCreator on `ci-drift`; apply from the branch | Claude / you | `1 destroyed`; impersonation denied ~5 min later |
| 11 | PR #43 merged (so `main`'s code matches) | Claude / you | |
| 12 | Final run on the final code; policy on `ci-drift` | You | `SUCCESS`, 1m45s; no bindings |

**Why step 11 had to come before step 12.** The drift build plans the code on `main`. Until #43 merged, `main` still
contained the impersonation grant that step 10 had removed from the cloud, so a run would have reported that grant as
drift: "the code says it exists, the cloud says it doesn't". Code and cloud must agree on `main` before the check can
be green.

---

## 5. Verified

### The first run: the whole chain

```bash
gcloud scheduler jobs run ci-drift --location=us-east4
gcloud builds list --region=us-east4 --filter="buildTriggerId=$(gcloud builds triggers describe drift --region=us-east4 --format='value(id)')" --limit=1 --format="table(id,createTime,status)"
```

A build was `WORKING` 30 seconds after the job ran, which proves all three links: Scheduler may publish to the topic
(**its service agent needed no extra grant**, as 7A expected), the trigger subscribes, and the session-start filter
works as written. The build ended `SUCCESS`:

```
=== Drift summary (Cloud SQL NEVER, cluster absent)
layer       expected  got   result  note
bootstrap   0         0     ok
foundation  0         0     ok
data        0         0     ok
cluster     2         2     ok      cluster absent, as expected
analytics   0         0     ok
ci          0         0     ok

OK: every layer matches its code.
```

That run proved what the rehearsal couldn't: the look step's gcloud calls work as `ci-drift`, and the trigger's
substitutions reach Terraform (no tfvars in Cloud Build).

### The drift drill

A deliberate change outside Terraform, the way real drift happens, but harmless: the Scheduler job's description.

```bash
gcloud scheduler jobs update pubsub ci-drift --location=us-east4 --description="DRIFT DRILL: changed outside Terraform"
gcloud builds triggers run drift --region=us-east4 --branch=main
```

`FAILURE`, and only the drifted layer:

```
  # google_cloud_scheduler_job.drift will be updated in-place
      ~ description      = "DRIFT DRILL: changed outside Terraform" -> "Daily: start the Terraform drift check (Pub/Sub ci-drift -> trigger drift)"
Plan: 0 to add, 1 to change, 0 to destroy.
...
ci          0         2     DRIFT   plan differs from the code, see above

FAILED: drift or errors above. Read that layer's plan; revert or adopt (docs/phase-5-terraform.md, section 7).
```

It also answered the design's open question: **`gcloud builds triggers run` works on a Pub/Sub trigger**, so no
twin manual trigger is needed.

**Reverted** with `terraform apply` in `ci`: the plan showed the same diff the build had reported (`0 to add, 1 to
change, 0 to destroy`), then `Apply complete! Resources: 0 added, 1 changed, 0 destroyed.`; re-plan `No changes`.

### The impersonation grant, gone

After the apply (`1 destroyed`) and ~5 minutes of propagation, impersonating `ci-drift` fails:

```
impersonate: status code 403: ... Permission 'iam.serviceAccounts.getAccessToken' denied
```

So being project **Owner** doesn't let you act as a service account; only the TokenCreator grant did. And the policy
**on** `ci-drift` (who may act as it) is empty:

```bash
gcloud iam service-accounts get-iam-policy ci-drift@PROJECT_ID.iam.gserviceaccount.com
```
```
etag: ...
version: 1
```

### The final run

On the final code (after #43), started with `gcloud builds triggers run drift --region=us-east4 --branch=main`:
`SUCCESS` in 1m45s, the same all-`ok` table as the first run.

---

## 6. Where 7D differs from the design

| Design (7A) | Built | Why |
|---|---|---|
| Plans "all five layers" | **Six**: bootstrap, foundation, data, cluster, analytics, **ci** | The `ci` layer came in 7B; leaving it out would leave the pipeline's own config unchecked (7B §10) |
| `ci-drift`'s roles: the 7A list | **+3** for the `ci` layer (§3) | Same reason. One of them at the connection, not the project |
| Trigger substitution `_ADMIN_MEMBER` | **+2**: `_GITHUB_APP_INSTALLATION_ID`, `_GITHUB_REPO_URI` | The `ci` layer's inputs. Neither is a credential |
| "~4 min" per run | **~1m40s** | Six inits with a shared plugin cache are quicker than estimated: ~50 build-minutes a month, not ~120 |
| By hand: `triggers run drift`, "if not, a twin manual trigger" | `triggers run drift` works | Confirmed in the drill |
| A Scheduler publish grant "if 7D sees a publish denied" | Not needed | The first run went through |

Everything else is as designed: schedule, path, `-lock=false`, `-lockfile=readonly`, no `-out`, the look step, the
expected exit codes, the summary table, red on anything unexpected.

---

## 7. Results

| # | Check | Result | Evidence |
|---|---|---|---|
| 1 | `legacyBucketReader` effective under uniform access | ✅ | `bootstrap` plan as `ci-drift`, exit 0 |
| 2 | `ci-drift` can plan every layer | ✅ | Impersonation plans: 0, 0, 0, 2, 0, 0 |
| 3 | `ci` layer: topic, job, trigger, 3 roles | ✅ | `6 added`; re-plan `No changes` |
| 4 | Scheduler → Pub/Sub → trigger | ✅ | `scheduler jobs run` → build `WORKING` in 30 s |
| 5 | Green with nothing running | ✅ | `SUCCESS`, 1m34s, six `ok` |
| 6 | Red on real drift, only that layer | ✅ | Drill: `ci 0 2 DRIFT`, plan names the description |
| 7 | Revert = what the check reported | ✅ | Apply `1 changed`, same diff |
| 8 | `triggers run` on a Pub/Sub trigger | ✅ | The drill and the final run |
| 9 | Impersonation grant removed | ✅ | `getAccessToken denied`; empty policy on `ci-drift` |
| 10 | Green on the final code | ✅ | `SUCCESS`, 1m45s |
| 11 | Red with a session in progress? | ⏭️ Not run in the cloud | Rehearsed locally (a cluster "up" when it isn't → DRIFT). The first session after 7D will show the green "session" case; see §10 |

---

## 8. Running and reading it

**It runs every day at 05:00 New York time on its own.** By hand:

| Command | Tests |
|---|---|
| `gcloud builds triggers run drift --region=us-east4 --branch=main` | The check |
| `gcloud scheduler jobs run ci-drift --location=us-east4` | The check **and** the Scheduler → Pub/Sub path |

**Last result** (part of the session-start checks in [phase-7-cicd.md](phase-7-cicd.md)):

```bash
gcloud builds list --region=us-east4 --filter="buildTriggerId=$(gcloud builds triggers describe drift --region=us-east4 --format='value(id)')" --limit=3 --format="table(id,createTime,status)"
```

**The summary of a build:**

```bash
gcloud builds log BUILD_ID --region=us-east4 | tail -14
```

**When it's red:**

1. Read the summary: which layer, `DRIFT` or `ERROR`?
2. `ERROR` (exit 1): read that layer's output above the summary. Usually a `403` (a new resource type `ci-drift` can't
   read), or a plan that ran while you were applying (rerun).
3. `DRIFT`: read that layer's plan in the log, or run `terraform plan` in the layer on the Mac. Then **revert**
   (`terraform apply`) or **adopt** (change the code, PR), [runbook §7](phase-5-terraform.md#7-drift).
4. Rerun the check by hand to see it green.

**Did the 05:00 run happen at all?** If the newest build in the list is more than a day old:

```bash
gcloud scheduler jobs describe ci-drift --location=us-east4 --format="value(state,lastAttemptTime,status)"
```

`state: ENABLED` and a recent `lastAttemptTime` with an empty `status` mean the job fired.

---

## 9. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `403 … cloudbuild.connections.get denied` (or any new permission) right after a grant | IAM propagation | Wait 2–5 minutes and rerun |
| A layer `ERROR` with a `403` | A resource type `ci-drift` can't read (new in the code) | Add the narrowest viewer role in `ci/iam.tf`. To test before a build: add a temporary TokenCreator for yourself on `ci-drift`, plan with `GOOGLE_IMPERSONATE_SERVICE_ACCOUNT`, remove it |
| `ci` layer DRIFT right after a change you applied from a branch | The check plans `main`; the branch isn't merged | Merge the PR, rerun |
| `FAILED: TF_VAR_… is empty` | Build started without the trigger's substitutions (e.g. `gcloud builds submit`) | Run it through the trigger |
| `FAILED: unexpected Cloud SQL activation policy ''` | The instance doesn't exist, or the look step couldn't read it | Check `data/`; the look step's log |
| `cluster  2  2` but `DRIFT` with "more than creating it" | The cluster is down **and** something else in the `cluster` layer differs from the code | Read the `cluster` plan: everything in it except the cluster itself is drift; revert or adopt as usual |
| `Error: Inconsistent dependency lock file` | A layer's lock file lacks `linux_amd64` hashes (`-lockfile=readonly`) | `terraform providers lock -platform=linux_amd64 -platform=darwin_arm64` in that layer, PR |
| Impersonation still works minutes after removing the grant | Propagation | Wait ~5 minutes |
| No build at 05:00 | Job paused, or the trigger's subscription broke | `scheduler jobs describe` (§8); `gcloud builds triggers describe drift --region=us-east4 --format="yaml(pubsubConfig)"` should show `state: OK` |

---

## 10. Known gaps and open items

| Item | Why it's acceptable now | When |
|---|---|---|
| A red drift build pings nobody | Session start checks the last result (§8) | **Phase 8**: alert on drift `FAILURE` (Cloud Build status in Pub/Sub `cloud-builds`, or a log-based alert) |
| The "session in progress" case not yet seen in the cloud | The logic is the same branch as the deploy skip check, rehearsed locally | The first session after 7D: run the check by hand while everything is up; expect all `0`, cluster `0` |
| `cloudbuild.builds.viewer` lets `ci-drift` read every build's metadata (including substitutions) | Read-only; the same values are readable in the project anyway | Phase 8 IAM review |
| A plan during your own `apply` can show an odd diff | `-lock=false` (7A §5); 05:00 is outside sessions | Rerun |
| Cloud Build's subscription on `ci-drift` isn't in Terraform | Cloud Build creates and owns it | Accepted |
| A drift check can't see resources that aren't in Terraform at all (e.g. something created by hand) | Plan compares code with **managed** resources only | Phase 8: Cloud Asset Inventory / audit logs if needed |

---

## 11. Lessons learned

| Lesson | From |
|---|---|
| Prove an identity's roles by impersonating it before writing the pipeline that uses them | §3: one 403 found in seconds instead of one build per missing role |
| Terraform stops a layer at the first denial; dependent resources hide further ones. Fix, rerun, repeat | `ci`: connection first, then the Scheduler job |
| "Denied" right after a grant is usually propagation, not a wrong role | §3, §5 |
| A check that plans `main` must run after the code is on `main` | §4, step 11 |
| A drift check is only trustworthy once you've seen it go red on purpose | §5, the drill |
| Project Owner ≠ permission to impersonate a service account | §5 |
| In a build config, every `$` is Cloud Build's; keep shell logic in a script | §2 |

---

## 12. Interview talking points

1. **"Daily drift detection that knows the difference between drift and a session."** A read-only plan of all six
   layers every morning; it first looks at what's running, so a destroyed cluster or a running database is
   *expected*, and only real differences turn it red, naming the layer.
2. **"Read-only by construction."** Its identity has viewer roles and read access to state, no lock writes
   (`-lock=false` is safe for plans), no saved plans; the config comes only from reviewed code on `main`.
3. **"Event-driven, with no identity allowed to start builds."** Scheduler publishes a message; Cloud Build's
   Pub/Sub trigger turns it into a build as a dedicated service account.
4. **"I proved least privilege instead of guessing it."** I planned every layer while impersonating the drift
   identity, added only the three roles it was denied (one scoped to a single resource), then removed my own
   impersonation grant.
5. **"I tested the alarm."** A deliberate out-of-band change turned it red on exactly that layer; reverting with the
   same plan it reported turned it green.

---

## ACE exam notes

**Cloud Scheduler**
- Cron syntax (`0 5 * * *`), `--time-zone` (follows daylight saving), targets: **HTTP, Pub/Sub, App Engine HTTP**.
- `gcloud scheduler jobs create pubsub NAME --location=… --schedule=… --topic=… --message-body=…`; `jobs run` fires
  now; `jobs pause` / `resume`; `jobs update pubsub … --description=…`.
- Jobs are regional (`--location`). 3 jobs per billing account are free.
- For a Pub/Sub target in the same project, Scheduler's service agent publishes without an extra grant.

**Pub/Sub**
- Topic → subscriptions; a subscription is **pull** or **push**. Cloud Build's Pub/Sub trigger creates and owns its
  own subscription on the topic.

**Cloud Build**
- Trigger events: GitHub push / PR, **Pub/Sub message**, webhook, manual. Event-less triggers name
  `source_to_build` and `git_file_source`.
- `gcloud builds triggers run NAME --branch=…` works for Pub/Sub triggers too.
- Substitutions: built-in (`$PROJECT_ID`, `$SHORT_SHA`), user (`_NAME`, set on the trigger, defaults in the config).
  `$` in a build config is substituted; write `$$` for a literal.
- Step exit code ≠ 0 → build `FAILURE`.

**IAM**
- **Service account impersonation**: `roles/iam.serviceAccountTokenCreator` on the SA →
  `iam.serviceAccounts.getAccessToken`. Used by `gcloud --impersonate-service-account`, Terraform's
  `GOOGLE_IMPERSONATE_SERVICE_ACCOUNT`, `cloud-sql-proxy --impersonate-service-account`. Short-lived tokens, no keys.
- A service account is both an **identity** (what it may do: the project's policy) and a **resource** (who may act as
  it: the SA's own policy, `gcloud iam service-accounts get-iam-policy`).
- Grant at the lowest level the resource supports (here: a Cloud Build connection); some resources (triggers,
  Scheduler jobs) only take project-level roles.
- Changes **propagate**: allow a few minutes before concluding a role is wrong.
- Basic roles: Owner did not include `getAccessToken` on this SA (observed).

**Terraform** (for the operations domain)
- `plan -detailed-exitcode` (0 / 1 / 2), `-lock=false` for read-only plans, `-lockfile=readonly` in CI,
  `TF_IN_AUTOMATION`, `TF_VAR_*`.

---

## Sources

From this session's runs (2026-12-24): every output quoted in §3–§5.

Background, from the design (not re-read for 7D):
- Pub/Sub triggers: https://cloud.google.com/build/docs/automate-builds-pubsub-events
- Cloud Scheduler jobs: https://cloud.google.com/scheduler/docs/creating
- Pricing: https://cloud.google.com/build/pricing · https://cloud.google.com/scheduler/pricing
- Terraform `plan -detailed-exitcode`: https://developer.hashicorp.com/terraform/cli/commands/plan
- Service account impersonation: https://cloud.google.com/iam/docs/service-account-impersonation
