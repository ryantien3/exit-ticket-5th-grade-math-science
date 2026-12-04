# Phase 7 — Pre-check: a known-good start for Cloud Build CI/CD

Before writing any `cloudbuild.yaml`, we checked the repo, the local tools, every Terraform layer for drift, the
bill, what Cloud Build already has in this project, the APIs, the GitHub repository, the app's tests and images, and
the Terraform lock files. Everything was read-only. This doc records what was found (2026-12-03), the options for
each decision before 7A, and (§5) **what was decided and why**.

| Part | What | PR |
|---|---|---|
| **Pre-check** | Git, tools, drift, billing, Cloud Build today, APIs, GitHub, tests, lock files; options (a)–(h) | #34 |
| **Decisions** | (a)–(h) decided, with the reasoning to remember for the exam | (this PR) |

> **Every command in this doc is 📖 REFERENCE.** They were run during the pre-check (read-only) or are shown for a
> later session. No code block contains `#` comments (zsh treats `#` as an argument). Any block that calls gcloud
> starts with `export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13` ([5A §8](phase-5a-bootstrap.md#8-troubleshooting)).

> **Placeholders**
>
> | Placeholder | Meaning |
> |---|---|
> | `PROJECT_ID` | Your GCP project ID (`gcloud config get project`) |
> | `PROJECT_NUMBER` | The numeric project number |

**Contents**

1. [Results](#1-results)
2. [Things to fix or watch](#2-things-to-fix-or-watch)
3. [What Phase 7 will add](#3-what-phase-7-will-add)
4. [Decisions before building](#4-decisions-before-building)
5. [Decisions](#5-decisions)
6. [ACE exam notes](#ace-exam-notes)
7. [Sources](#sources)

---

## 1. Results

✅ healthy · ⚠️ works, but note or decide · ❌ broken

| # | Check | Status | Found |
|---|---|---|---|
| 1.1 | Git | ✅ | Clean `main`, equal to `origin/main` (`7465ab4`, PR #33); no other branches (local or remote), no stashes, no open PRs |
| 1.2 | Local tools | ✅ | terraform **1.17.2** (1.17.3 exists; `versions.tf` pins `~> 1.17.0`), gcloud SDK 590.0.0 (component updates available, **deferred**: an update can change the bundled Python), kubectl 1.35.9 (gcloud's dispatcher; Kustomize v5.7.1 built in), gke-gcloud-auth-plugin 0.5.20, Docker 29.8.2 + buildx 0.37.2 (`desktop-linux` builder lists `linux/amd64`) |
| 1.3 | gcloud configuration | ✅ | `exit-ticket` active, `us-east4`, `us-east4-a` |
| 2 | Drift, `plan -detailed-exitcode -lock=false` | ✅ | bootstrap **0**, foundation **0**, data **0**, cluster **2** (`1 to add`: destroyed by design), analytics **0**. No drift anywhere |
| 3 | Nothing billing | ✅ | No clusters, forwarding rules, backend services, NEGs or disks; only `exit-ticket-psa`; Cloud SQL `STOPPED NEVER True`; only the four `default-allow-*` rules; BigQuery subscription `ACTIVE`; DLQ empty; cluster state `0`; no local processes |
| 4.1 | `cloudbuild.googleapis.com` | ✅ | **Already enabled**, since Phase 1, and managed in [`foundation/apis.tf`](../infra/terraform/foundation/apis.tf) |
| 4.2 | Default build service account | ⚠️ | The **Compute Engine default SA**, globally and in `us-east4` (the default for projects since May–June 2024). It has **no project roles** (Editor removed in [5B](phase-5b-foundation.md#7-removing-editor-from-the-compute-engine-default-sa)), so a build that doesn't name its own SA can't even write logs. See [§2](#2-things-to-fix-or-watch) |
| 4.3 | Triggers, connections, private pools, builds | ✅ | None, global or `us-east4`. Cloud Build has **never run** in this project |
| 4.4 | Cloud Build service agent | ✅ | `service-PROJECT_NUMBER@gcp-sa-cloudbuild.iam.gserviceaccount.com` has `roles/cloudbuild.serviceAgent`. Google's own robot: leave it |
| 4.5 | Legacy Cloud Build SA | ⚠️ | `PROJECT_NUMBER@cloudbuild.gserviceaccount.com` holds **`roles/cloudbuild.builds.builder`** on the project, granted automatically when the API was enabled; **not in Terraform**, never seen before (the Phase 5 pre-check only listed our own SAs). `describe` → `PERMISSION_DENIED` (it lives in Google-managed space). See [§2](#2-things-to-fix-or-watch) |
| 5.1 | APIs Phase 7 needs | ✅ | `cloudbuild`, `secretmanager`, `artifactregistry`, `iamcredentials`, `logging`: **on** |
| 5.2 | APIs Phase 7 may need | ⚠️ | **Off:** `cloudscheduler` (only for a scheduled drift check), `developerconnect` (only if chosen in (a)), `clouddeploy` (not planned). Not enabled during the pre-check |
| 5.3 | Image scanning | ✅ | `containeranalysis`, `containerscanning`, `ondemandscanning` **off**: no per-image scanning charges once CI pushes images |
| 5.4 | APIs on but not in Terraform | ✅ | 43 enabled, 17 in Terraform; the other 26 are **dependencies** Google switched on with BigQuery, GKE, Compute and the budget (e.g. `bigqueryconnection`, `dataplex`, `containerfilesystem`, `dns`, `gkebackup`, `oslogin`, `billingbudgets`). Includes `containerregistry` (legacy `gcr.io`), see [§2](#2-things-to-fix-or-watch) |
| 6.1 | GitHub repo visibility | ⚠️ | **Public**, 0 forks. Anyone can fork and open a PR: matters for PR triggers ([§4b](#b-identities-one-ci-service-account-or-several)) |
| 6.2 | Branch protection on `main` | ⚠️ | **None**: no classic protection, no rulesets. Rule 4 is kept by habit only |
| 6.3 | Competing CI | ✅ | No `.github/`, 0 Actions workflows, 0 webhooks |
| 7.1 | pytest | ✅ | **114 passed** (91 in the Phase 5 pre-check), one harmless Starlette deprecation warning. Includes the Avro **contract test** (`test_model_fields_match_the_avro_schema_exactly`), the 18 event tests and the 3 `test_labels.py` tests. Needs the compose Postgres (`docker compose up -d db`), stopped afterwards |
| 7.2 | Images for linux/amd64 | ✅ | Built with `push-images.sh`'s flags (`--platform linux/amd64 --provenance=false --sbom=false`), no push: api `linux/amd64`, `x86_64` at runtime, `uid=10001(app)`, ~89 MB; web `linux/amd64`, `x86_64`, `uid=101(nginx)`, ~90 MB. Test images removed |
| 8 | Lock files | ✅ | All five tracked, **byte-identical**, `google 8.11.0`, 2 `h1:` + 12 `zh:` hashes each. **Proven** on a scratch copy: `terraform providers lock -platform=linux_amd64` → *"All checksums for this platform were already tracked"*, file unchanged (same for `darwin_arm64`) |

---

## 2. Things to fix or watch

Nothing is broken and nothing blocks 7A. In rough order of when they matter:

| Item | Why it matters | Action | When |
|---|---|---|---|
| **Default build SA has no roles** | Good news, and a trap. A trigger without `--service-account` either fails at creation (`INVALID_ARGUMENT`) or runs as a powerless identity. Older tutorials assume a default SA that "just works" | Every trigger names its own SA ([§4b](#b-identities-one-ci-service-account-or-several)), and every build sets a logging option ([§4g](#g-logs-with-a-user-specified-service-account)) | 7A |
| **Public repo + PR triggers** | A PR from a fork runs the fork's code as the trigger's SA | Comment control on the PR trigger; a PR-check SA that holds almost nothing | 7A |
| **No branch protection** | Nothing stops a direct push to `main`, which would also fire the `main` trigger | A GitHub ruleset on `main`: require a PR and the Cloud Build status check. Possible only once a trigger has reported a check | After the first green PR build |
| **Tests need Postgres** | `conftest.py` connects to `localhost:5432` | In Cloud Build: start `postgres:16` as a detached container on the `cloudbuild` network in one step; tests use `TEST_DATABASE_URL` pointing at it | 7A |
| **Immutable tags** | Re-running a build for the same commit fails at push (the tag exists) | Do what `push-images.sh` already does: skip the push if `imagetools inspect` finds the tag | 7A |
| **Cleanup policy vs CI** | `keep-5-most-recent` plus "delete tagged after 30 days". Once CI pushes on every merge, older images age out, and so does the ability to roll back to them | Decide with (e); maybe raise `keep_count` | 7A |
| **Deploy also needs Cloud SQL running** | The `migrate` Job needs the database; with the cluster up and Cloud SQL stopped, a deploy hangs until the Job times out | Part of (d) | 7A |
| **Legacy Cloud Build SA grant** | Unmanaged `roles/cloudbuild.builds.builder`. Google's own page says **"Don't remove the IAM roles from the Cloud Build legacy service account"**, and projects without an organization (this one) can't select it as a build identity anyway | **Leave it**; record it here; look again in the Phase 8 IAM review | Phase 8 |
| **`gcr.io` examples** | Many Cloud Build samples push to `gcr.io/$PROJECT_ID/…` (Container Registry, replaced by Artifact Registry; its API is on only as a GKE dependency) | Push only to `us-east4-docker.pkg.dev/PROJECT_ID/exit-ticket/…`. Pulling Google's `gcr.io/cloud-sql-connectors/…` proxy image is fine | 7A |
| **Terraform version in CI** | Mac and CI must agree (`~> 1.17.0`) or one writes state the other refuses | Pin the CI image to an exact tag (`hashicorp/terraform:1.17.2`); upgrade Mac and CI together | 7A (if (f) is used) |
| **Docker Hub pulls** | Images like `hashicorp/terraform` and `postgres` come from Docker Hub, which rate-limits anonymous pulls by IP; Cloud Build workers share IPs | Pin exact tags; consider Google's Docker Hub mirror (`mirror.gcr.io/…`) if pulls fail | 7A |
| **Default pool → DNS endpoint untested** | Documented in principle, not specifically for Cloud Build ([§4c](#c-default-pool-or-private-pool-for-the-private-cluster)) | A one-step test build (`kubectl get namespaces`) the first time the cluster is up | 7A |
| gcloud component updates | Can swap the bundled Python | Update between phases | Any time |
| zsh `$VAR:l` | In zsh, `:l` after a variable is a modifier (lowercase): `precheck-$I:local` became `precheck-apiocal` during this pre-check | Write `${VAR}` before a colon | Always |
| `buildx ls` shows `default … error` | That builder looks for `/var/run/docker.sock`, which Docker Desktop doesn't create | Harmless; the active builder is `desktop-linux` | — |

---

## 3. What Phase 7 will add

Nothing below exists yet. The resource types are from the Google provider docs; recheck them on the day.

| Piece | Terraform type | Notes |
|---|---|---|
| GitHub host connection (2nd gen) | `google_cloudbuildv2_connection` | Regional (`us-east4`), can't be moved later. The GitHub authorization is a browser step; the resulting **OAuth token is stored as a secret in this project** |
| Linked repository | `google_cloudbuildv2_repository` | Points the connection at this one repo |
| Triggers | `google_cloudbuild_trigger` | One per job (PR check, build on `main`, deploy, drift), each with its own `service_account` |
| CI service accounts + grants | `google_service_account`, `*_iam_member` | Additive grants only, as in foundation |
| Build configs | `cloudbuild*.yaml` in the repo | Not Terraform. One file per trigger, or one with substitutions |
| Scheduled drift check (optional) | `google_cloud_scheduler_job` + the `cloudscheduler` API | Calls the drift trigger's `:run` endpoint |
| Branch ruleset | GitHub, by hand or `gh api` | Not Google Cloud |

**Kept out of Terraform, as before:** the GitHub OAuth token's *value* (it would land in state; the connection only
references the secret version), and in-cluster objects (still `kubectl`, now run by Cloud Build).

**Where the CI resources live:** in `foundation` (they're long-lived and ~$0), or a new `ci` layer that reads
foundation's outputs. A separate layer keeps CI's blast radius away from the network and service accounts, the same
reasoning that gave `analytics` its own layer. **Decided: a `ci` layer** ([§5](#5-decisions)).

---

## 4. Decisions before building

### (a) Connecting GitHub: 2nd gen, 1st gen, or Developer Connect

A **connection** is how Cloud Build is allowed to see the repo and hear about pushes and PRs. There are three ways
to build one today:

| | **Cloud Build repositories, 2nd gen** | 1st gen (GitHub App trigger) | Developer Connect |
|---|---|---|---|
| Status | Current | *"Superseded by 2nd gen, but available as a legacy option"*; the console only offers 2nd gen for GitHub | Newer, separate product |
| Location | **Regional**, `us-east4` listed; *"Your connection cannot exist globally"*; region can't be changed later | Global | Regional |
| Push / tag / PR triggers | Yes | Yes | Yes |
| **Manual** trigger | Yes | Yes | **No** |
| Webhook / Pub/Sub trigger | Yes | Yes | **No** |
| Terraform | Yes (`google_cloudbuildv2_*`) | Yes | **No** (per the Cloud Build repositories comparison) |
| How auth works | You authorize your GitHub user once; the token goes into **Secret Manager in this project**; you install the Cloud Build GitHub App on **only this repo** | GitHub App per repo | Its own connection resource |
| Extra API | None (`cloudbuild` + `secretmanager`, both on) | None | `developerconnect` |

| | Pros | Cons |
|---|---|---|
| **2nd gen** | The documented path; same region as everything else; manual triggers (needed for (d)); in Terraform; the token is a secret you can see and revoke | An OAuth secret to look after; the connection's region is permanent |
| 1st gen | Simplest console flow in old tutorials | Legacy; global (no regional data story); not what anyone builds new |
| Developer Connect | Google's direction for source connections across products | No manual triggers and no Terraform today: both rule it out for this project |

**Recommendation: 2nd gen in `us-east4`**, GitHub App installed with "Only select repositories", the connection
and repository in Terraform, the token created through the browser flow (never in state).

ACE: Deploying and implementing (Cloud Build triggers and repository connections).

### (b) Identities: one CI service account or several

Every trigger runs as **exactly one** service account, set on the trigger. A `serviceAccount` written in a
`cloudbuild.yaml` is **ignored** for triggered builds. Whoever creates or runs a trigger needs
`iam.serviceAccounts.actAs` on that SA (`roles/iam.serviceAccountUser`); as Owner, you have it.

The jobs, and the least privilege each needs:

| Job | Does | Needs (beyond `roles/logging.logWriter` on the project, which every one needs for logs) |
|---|---|---|
| **PR check** | pytest (with a Postgres container), `docker build` without push, `terraform fmt -check` and `validate` (`init -backend=false`: no credentials) | **Nothing else.** It runs code from pull requests, so it gets no access to anything |
| **Build + push** | On `main`: build both images, push to Artifact Registry | `roles/artifactregistry.writer` **on the `exit-ticket` repository** (not the project) |
| **Deploy** | `get-credentials --dns-endpoint`, `kubectl apply`, wait for rollouts | `roles/container.developer` (includes `container.clusters.connect`, which the DNS endpoint checks); `roles/artifactregistry.reader` on the repository if (e) looks up digests; `roles/cloudsql.viewer` if (d) checks the database is running |
| **Drift (plan)** | `terraform plan -detailed-exitcode -lock=false` in each layer | `roles/storage.objectViewer` **on the state bucket** (with `-lock=false`, no write needed) + read access to everything Terraform refreshes: either `roles/viewer`, or a set of predefined viewer roles (`compute.networkViewer`, `container.clusterViewer`, `cloudsql.viewer`, `iam.securityReviewer`, `secretmanager.viewer`, `artifactregistry.reader`, `pubsub.viewer`, `bigquery.metadataViewer`, `serviceusage.serviceUsageViewer`, …), found by running plan until nothing is denied |

| Option | Pros | Cons |
|---|---|---|
| 1. One CI SA with every role above | One thing to set up | A PR from a stranger runs with push, deploy and state-read rights. Exactly what least privilege exists to prevent |
| 2. Two: "untrusted" (PR check) and "trusted" (everything on `main`) | Keeps fork PRs powerless; few accounts | Build, deploy and state read share one identity; a bug in the build step could deploy or read state |
| **3. Four: one per job** (recommended) | Each identity can do one thing; audit logs say *which job* did something; easy to explain in an interview | Four accounts and their grants to write (cheap in Terraform) |

**Recommendation: four SAs**, created in Terraform. For the drift SA, start from the predefined viewer roles, not
`roles/viewer`: basic roles are the thing this project removed in 5B. If the list grows unwieldy, `roles/viewer`
plus the bucket grant is the documented fallback. Remember that **state can be read in full** by the drift SA:
it holds no secret values by design ([5B §6](phase-5b-foundation.md#6-secret-values-stay-out-of-terraform)).

**Fork PRs:** turn on **comment control** on the PR trigger so builds for non-collaborators wait until you comment
`/gcbrun`. Even then the PR-check SA holds nothing, so an approved-by-mistake build can't do harm.

ACE: Configuring access and security (service accounts, least privilege, resource-level vs project-level grants,
`actAs`/Service Account User).

### (c) Default pool or private pool for the private cluster

Cloud Build runs builds on **workers**. The **default pool** is Google-managed machines on the public internet, *not
in our VPC*. A **private pool** is dedicated workers peered into our VPC (through `servicenetworking`, like Cloud
SQL's private IP).

Our cluster has **no external IP endpoint**; kubectl reaches it through the **DNS-based endpoint**. What the docs
say (2026-12-03):
- GKE: the DNS endpoint *"is accessible from any network reachable by Google Cloud APIs, including on-premises or
  other cloud networks"* and *"by default … through Google Cloud APIs that are available on the public internet"*.
  Access is decided by **IAM**, not by the caller's IP. It *"eliminates the need for a bastion host or proxy nodes"*.
- Cloud Build's private-GKE tutorial: *"to access a private GKE cluster without configuring Cloud VPN, you can use a
  DNS-based endpoint."* The same page still says private pools are needed, but its architecture is about the IP
  endpoint.
- Cloud Deploy calls the DNS endpoint *"the simplest way to connect to a private cluster."*
- **No page says in so many words "the default pool can use the DNS endpoint".** It follows from the above; it
  needs one test.

| | **Default pool + DNS endpoint** | Private pool (+ VPN for the IP endpoint) |
|---|---|---|
| How | A build step runs `gcloud container clusters get-credentials exit-ticket --region=us-east4 --dns-endpoint`, then `kubectl` as the deploy SA | A worker pool peered into `exit-ticket-vpc`. Because **peering isn't transitive**, reaching the control plane's private IP needs HA VPN between networks (Google's tutorial), or the DNS endpoint anyway |
| Cost | Inside the free tier ([§4h](#h-cost)) | Billed per build-minute with **no free tier**; HA VPN bills **per tunnel-hour, around the clock** (tens of dollars a month or more) |
| Security | IAM on every call; the endpoint is reachable from the internet but answers only authorized identities | Network path stays private; IP-based control |
| Setup | One step | Pool, peering range, VPN gateways, routes, firewall |
| ACE value | DNS endpoint, IAM for GKE | Private pools, VPN, peering: strong exam topics |

**Recommendation: default pool + DNS endpoint**, verified in 7A with a one-step build (`kubectl get namespaces`)
the first time the cluster is up. Fallback if it fails: a private pool *without* VPN, still using the DNS endpoint
through Private Google Access. Explain the VPN design in the doc for the exam, don't build it.

ACE: Planning and configuring (private clusters, control plane endpoints, Cloud Build private pools, VPC peering,
HA VPN).

### (d) Deploying when the cluster is destroyed between sessions

The strict teardown policy means **the cluster usually doesn't exist** when you merge. A deploy also needs **Cloud
SQL running**, because the `migrate` Job runs first.

| Option | How | Pros | Cons |
|---|---|---|---|
| 1. Auto-deploy on every push to `main`, skip gracefully | Step 1 checks `clusters describe` and the Cloud SQL state; if either is down, print "skipped: cluster down" and exit 0 | Literal "push → deploy" | Most merges happen with nothing running, so most "green" builds **didn't deploy**: a misleading check. Needs extra read roles |
| 2. Manual "deploy" trigger only | You run it at session start (`gcloud builds triggers run deploy --region=us-east4 --branch=main`), replacing the 10-line `kubectl` block in [runbook §4](phase-5-terraform.md#4-starting-a-session) | Matches how sessions really work; one command; what's running is always "`main` at the time I asked" | Not automatic |
| **3. Both, split by job** (recommended) | **Build + push runs on every push to `main`** (images always exist, ~free). **Deploy runs** (a) automatically after build on `main` *only if* cluster and Cloud SQL are up, else exits 0 with a clear "skipped" line, and (b) as a **manual trigger** at session start | Images are ready before you need them; mid-session merges deploy themselves; session start is one command | Two triggers share the deploy config; needs manual triggers (2nd gen, so (a) matters) |

**Recommendation: option 3.** The skip check must look at **both** the cluster and Cloud SQL (`RUNNABLE`), and the
build log must say plainly that it skipped, so a green build is never mistaken for a deploy.

ACE: Ensuring successful operation (deployments to GKE, rollouts, `kubectl rollout status`).

### (e) Where image digests live

Today: `push-images.sh` pushes with the short SHA as the tag and prints digests; you paste them into `k8s/api.yaml`,
`migrate-job.yaml` and `web.yaml`, and `sed` fills in `PROJECT_ID` at apply time. Deploying **by digest** stays non-negotiable
(a tag can't change under us, and the repository's tags are immutable anyway).

| Option | How | Pros | Cons |
|---|---|---|---|
| 1. Keep committing digests by hand | As today | Git shows exactly what runs; reviewable | Every change becomes two PRs (code, then digests); a human in the loop is the opposite of CD |
| 2. CI commits digests back | After push, CI edits the YAML and pushes a commit or opens a bot PR | Git still shows the digest | CI needs a **GitHub write token**: the most dangerous secret in the whole pipeline; fights branch protection; must avoid triggering itself in a loop |
| **3. Render at deploy time** (recommended) | Manifests keep a placeholder image; the deploy step looks up the digest of the image tagged `$SHORT_SHA` (`gcloud artifacts docker images describe …:$SHORT_SHA`) and sets it with **kustomize** (`kustomize edit set image`, or an `images:` entry), which kubectl already includes | Still by digest; no write access to GitHub; commit SHA → tag → digest is fixed because tags are immutable, and the image carries its `revision` label; kustomize can replace the `sed PROJECT_ID` trick too | Git no longer shows the digest literally (the build log and the Deployment do); needs an image for every deployed commit, so build on every push to `main` (ties in with (d)) |

Two things to settle with option 3: a commit that changed only docs still gets new images (simplest), or the build
is filtered to `app/**` and deploy uses the newest existing tag (cheaper, more logic). And the cleanup policy
(`keep 5`, delete tagged after 30 days) sets the **rollback window**: consider raising `keep_count`.

The Cloud SQL proxy image stays pinned by digest in git: it's third-party, and we choose when it changes.

ACE: Deploying and implementing (Artifact Registry, image tags vs digests, Kubernetes manifests).

### (f) Terraform in CI: plan only, or apply too

| | **Plan only** (recommended; your lean) | Apply in CI |
|---|---|---|
| What runs | `fmt -check` + `validate` on PRs (no credentials); `plan -detailed-exitcode -lock=false` as a drift check, on a schedule or by hand | Plan on PR, apply on merge |
| Identity | Read-only drift SA ([§4b](#b-identities-one-ci-service-account-or-several)) | An SA that can create SAs, IAM grants, VPCs, Cloud SQL: **effectively Owner**, the most powerful identity in the project, living in CI |
| Fit with sessions | Applies stay on the Mac, where the session runbook already lives | Cluster create/destroy and Cloud SQL start/stop are per-session operations, not merges |
| Risk | A drift report | A merged mistake applies by itself; state lock contention with the Mac |

**Recommendation: plan only.** The drift job has to know two things that are *not* drift:
- `cluster` exits **2** whenever the cluster is down. Expect 2 there (or skip that layer).
- `data` exits **2** (`NEVER → ALWAYS` reversed) **while a session is running**. Run the check when nothing is up,
  or pass `-var="activation_policy=ALWAYS"` when it is.

**Plan on PRs:** for a public repo, a PR's `.tf` can include an `external` data source, which runs any program
during `plan` with the SA's credentials. Keep plan-with-credentials off PR triggers, or only behind comment
control on your own PRs.

**Scheduled or manual?** Cloud Build has no cron. A schedule means a Cloud Scheduler job calling the trigger's
`:run` endpoint as an SA allowed to run builds and `actAs` the drift SA (plus the `cloudscheduler` API). Manual
means one command at session start. Both are cheap ([§4h](#h-cost)).

ACE: Planning and configuring (IaC, Terraform workflow), Ensuring successful operation (Cloud Scheduler).

### (g) Logs with a user-specified service account

By default, Cloud Build writes build logs to a **Google-owned** Cloud Storage bucket. That's only allowed for the
default build identity. With **your own SA**, the build must choose where logs go, or it's refused. The refusal
names the options: a logs bucket you own, the regional user-owned bucket behavior, or `CLOUD_LOGGING_ONLY` / `NONE`.

| Option | Set in `cloudbuild.yaml` | Needs | Pros | Cons |
|---|---|---|---|---|
| **`CLOUD_LOGGING_ONLY`** (recommended) | `options: logging: CLOUD_LOGGING_ONLY` | `roles/logging.logWriter` for the build SA | Logs in Logs Explorer and the Cloud Build console; `_Default` bucket, 30-day retention; within Logging's free allotment; usable for Phase 8 log-based alerts | Logs live 30 days unless routed elsewhere |
| `GCS_ONLY` + `logsBucket` | `logsBucket: gs://…`, `options: logging: GCS_ONLY` | A bucket you create (no retention policy, or writes fail); write access on it for the SA | Long retention, cheap storage | One more bucket and IAM; a retention policy blocks writes |
| `NONE` | `options: logging: NONE` | — | — | No logs: never for CI |

**Recommendation: `CLOUD_LOGGING_ONLY` in every build config.** Build logs are project-private; still, **never
`echo` a secret or the project ID into a step**, since logs are the first thing you'd screenshot for a portfolio.

ACE: Ensuring successful operation (Cloud Logging, Logs Explorer, retention, log buckets).

### (h) Cost

Checked 2026-12-03 against Google's pricing pages (the pages didn't render for an automated read; the figures come
from Google's own summaries of them. **Recheck both pages before 7A.**)

| Item | Pricing | Our estimate |
|---|---|---|
| Cloud Build, default pool | **2,500 free build-minutes per month per billing account** (e2-standard-2, default pool); then about **$0.006 per build-minute**. Queued time isn't billed; **waiting time inside a step is** (a deploy waiting on a rollout counts) | ~40 builds × ~6 min ≈ 250 min, plus a nightly drift ≈ 90 min: **well inside the free tier, $0** |
| Cloud Build, private pool | Per build-minute, **no free tier**; e2 prices vary by region since the Nov 2025 pricing update | Not planned |
| HA VPN (only with a private pool + IP endpoint) | Per tunnel-hour, around the clock | Not planned |
| Cloud Scheduler | **3 free jobs per billing account**; then $0.10 per job per 31 days (a paused job still counts) | 1 job: **$0** |
| Artifact Registry | Storage per GB-month after a small free amount | More images, bounded by the cleanup policy: cents |
| Secret Manager | A few free active versions and accesses per month | +1 secret (the GitHub token): still ~$0 |
| Cloud Logging | Free allotment per project per month | Build logs are KB: $0 |

**Phase 7 adds nothing that bills by the hour.** The hourly items are still the cluster and a running Cloud SQL,
torn down every session.

ACE: Planning and configuring (pricing calculator, free tiers, cost of always-on vs per-use services).

---

## 5. Decisions

**Decided 2026-12-03** (delegated to Claude, chosen for this application: one developer, a public repo, a cluster
that exists only during sessions, a strict cost limit). Nothing was broken in the pre-check, so Phase 7 can start.

The thread running through all eight: **CI is a new way into the project, so it gets the least power that still does
the job, and it must fit the session model** (nothing hourly left running, the Mac stays in charge of creating and
destroying infrastructure).

| | Decision |
|---|---|
| (a) | **2nd gen** connection in `us-east4`; Cloud Build GitHub App on this repo only; connection, repository link and triggers in Terraform |
| (b) | **Four service accounts**, one per job (PR check, build+push, deploy, drift), resource-level grants where possible; comment control on the PR trigger |
| (c) | **Default pool + DNS endpoint**; a one-step `kubectl get namespaces` test build proves it the first time the cluster is up |
| (d) | **Both:** build+push on every push to `main`; deploy runs automatically after it only if the cluster **and** Cloud SQL are up (otherwise a clear "skipped" and exit 0); a **manual deploy trigger** for session start |
| (e) | **Render at deploy time**: kustomize sets each image to the digest of the `$SHORT_SHA` tag looked up in Artifact Registry. Images are built on every push to `main`; `keep_count` raised from 5 to 10 |
| (f) | **Plan only.** fmt/validate on PRs without credentials; a **state-aware drift check** daily via Cloud Scheduler → Pub/Sub → trigger, also runnable by hand |
| (g) | **`CLOUD_LOGGING_ONLY`** in every build config |
| (h) | **Accepted at ~$0**: all inside free tiers; nothing hourly added; the $25 budget alerts stay the backstop |
| Also | A new **`ci` Terraform layer**; a GitHub **ruleset** on `main` after the first green PR build; the legacy SA's grant **left alone** |

### Why, decision by decision

**(a) 2nd gen.** 1st gen is legacy, so building on it would be learning the past. Developer Connect can't do
**manual triggers** (needed for (d)), Pub/Sub triggers (needed for (f)) or Terraform. That leaves 2nd gen, and `us-east4`
because everything else lives there and a connection's region can never change.
*Exam takeaway:* triggers are how Cloud Build reacts to source events; 2nd gen = a regional **connection** holding a
token in **Secret Manager**, plus linked **repositories**.

**(b) Four SAs.** The repo is public, so the PR trigger runs code written by anyone. The only safe identity for that
is one that can do *nothing*. Once PR checks need their own SA, splitting the trusted jobs costs a few lines of
Terraform and buys a lot: if the build step is compromised it still can't deploy; if deploy is compromised it
still can't read state; and the audit log names the job that acted. For drift, the predefined viewer roles, not
`roles/viewer`, because this project removed a basic role in 5B and shouldn't add one back.
*Exam takeaway:* one workload, one SA; predefined over basic roles; grant on the **resource** (the repository, the
bucket) rather than the project when the role allows it; attaching an SA needs `actAs` (Service Account User).

**(c) Default pool + DNS endpoint.** The DNS endpoint exists to let callers outside the VPC reach the control plane
with IAM instead of network plumbing, and Cloud Build's default pool is exactly such a caller. A private pool would
add per-minute cost outside the free tier, and reaching a private IP endpoint across non-transitive peering would
add HA VPN billed every hour: the opposite of this project's cost rules. If the test build fails, the fallback is
a private pool still using the DNS endpoint, not VPN.
*Exam takeaway:* private pools are for reaching **private network resources**; peering isn't transitive; the GKE DNS
endpoint moves control-plane access from "which network are you on" to "which identity are you".

**(d) Both.** Images should exist before you need them, so building on every merge is right (and free). Deploying on
every merge would be "green but nothing happened" most of the time, because the cluster is usually destroyed. So
deploy runs automatically only when there is something to deploy to, and the manual trigger replaces the 10-line
`kubectl` block at session start with one command. Checking Cloud SQL too matters because the `migrate` Job
would otherwise hang until its timeout.
*Exam takeaway:* separate **build** (produce an artifact) from **deploy** (put it somewhere); manual triggers exist
for exactly this; a pipeline should fail loudly or skip loudly, never silently.

**(e) Render at deploy time.** Option 2 would put a GitHub write token in CI: the single most dangerous secret a
pipeline can hold, and in a public repo's CI. Option 1 keeps a human in the middle of every deploy. Option 3 keeps
the property that matters (**deploy by digest**) while git keeps the property that matters there (the commit SHA,
which maps to exactly one tag, which is immutable, so it maps to exactly one digest). Building on every push keeps
"every deployed commit has an image" true without extra logic. Raising `keep_count` to 10 widens the rollback
window; the 30-day rule still bounds storage.
*Exam takeaway:* tags are mutable labels (unless the repository makes them immutable), digests are content
addresses; deploy by digest; Artifact Registry cleanup policies (KEEP overrides DELETE).

**(f) Plan only, state-aware drift.** Apply in CI would need an identity that can create IAM grants and service
accounts, effectively Owner, living in a pipeline: the biggest possible prize for an attacker, to save a few
commands you run anyway. Plan with credentials stays off PR triggers (an `external` data source runs programs
during plan). The drift check reads the real state first: if the cluster exists it expects `cluster = 0`,
otherwise `2`; if Cloud SQL is running it plans `data` with `activation_policy=ALWAYS`. So it only goes red for
real drift. **Scheduler → Pub/Sub → trigger** instead of Scheduler calling the trigger's HTTP `:run` endpoint:
Scheduler publishes as its own service agent, so no extra SA needs `cloudbuild.builds.editor` (rights to start
builds). Pub/Sub is already part of this project.
*Exam takeaway:* Cloud Scheduler is managed cron with Pub/Sub, HTTP and App Engine targets; `-detailed-exitcode`
(0/1/2) for automation; never give CI more than read for infrastructure without a strong reason.

**(g) `CLOUD_LOGGING_ONLY`.** A user-specified SA can't use Google's log bucket, so a choice is forced. Cloud Logging is
free at this volume, searchable in Logs Explorer, needs one role (`logging.logWriter`), and feeds Phase 8's
log-based alerts. A Cloud Storage logs bucket adds a bucket and IAM for nothing we need.
*Exam takeaway:* `_Default` log bucket, 30-day retention, Logs Explorer; the error you'd see without a logging
option on a user-specified SA.

**(h) Accepted.** ~40 builds and a daily drift run a month stay well inside 2,500 free build-minutes; 1 Scheduler
job is inside the 3 free; one more secret version is inside Secret Manager's free tier. The pricing pages could not
be read automatically during the pre-check, which is why the existing **$25 budget alert** is the safety net, and
the first month's Billing report is checked after 7B.
*Exam takeaway:* free tiers are usually **per billing account**; budgets alert, they don't cap.

**Also.** A **`ci` layer** (reads foundation's outputs) keeps CI's resources and grants out of foundation's blast
radius, the same reason `analytics` got its own layer. The **ruleset** waits for the first green PR build because a
required check must have reported once before GitHub can require it. The **legacy SA** keeps its grant because
Google says not to remove it, and it can't be selected as a build identity here anyway.

### Proposed parts

| Part | What |
|---|---|
| **7A** | `ci` layer: the four SAs and grants, `cloudscheduler` API (added to foundation), the 2nd gen connection (browser OAuth step by you) and repository link; PR-check trigger with comment control; first green PR; ruleset on `main` |
| **7B** | Build+push trigger on `main`: tests, both images by `$SHORT_SHA`, skip-if-exists push, `keep_count` 10 |
| **7C** | Deploy: DNS-endpoint test build, kustomize overlay with digest lookup, the up/down skip check, manual trigger; one full session deployed by Cloud Build |
| **7D** | State-aware drift check, Scheduler → Pub/Sub → trigger |
| **7E** | Runbook (`phase-7-cicd.md`), updated session runbook, README |

---

## ACE exam notes

**Cloud Build basics**
- A **build** is a list of **steps**; each step is a container image running a command, in a shared `/workspace`.
  Steps run in order unless `waitFor` says otherwise. Config is `cloudbuild.yaml` (or a Dockerfile alone).
- `gcloud builds submit` runs a build from local source (uploaded to a bucket); **triggers** run builds on events
  (push, tag, PR, manual, webhook, Pub/Sub). Built-in **substitutions**: `$PROJECT_ID`, `$COMMIT_SHA`,
  `$SHORT_SHA`, `$BRANCH_NAME`, `$_CUSTOM` (user-defined ones start with `_`).
- Images listed under `images:` are pushed at the end; a `docker push` step pushes during the build.

**Identities**
- Three different identities: the **service agent** (Google's, leave it), the **legacy Cloud Build SA**
  (`PROJECT_NUMBER@cloudbuild…`, old default with `cloudbuild.builds.builder`), and the **Compute Engine default
  SA** (the default since mid-2024). Best practice: a **user-specified SA per trigger**.
- To attach an SA to a trigger you need **`iam.serviceAccounts.actAs`** (`roles/iam.serviceAccountUser`) on it.
- With a user-specified SA you must pick logging: `CLOUD_LOGGING_ONLY`, `GCS_ONLY` + your bucket, or `NONE`.

**Connections and pools**
- 2nd gen repositories: a regional **connection** to GitHub/GitLab/Bitbucket + linked **repositories**; the
  token lives in Secret Manager. 1st gen is legacy.
- **Default pool** (Google-managed, public internet) vs **private pool** (dedicated workers peered into your VPC,
  for private resources, custom machine types, no public IPs). Peering isn't transitive.

**Deploying to GKE**
- `gcloud container clusters get-credentials … --dns-endpoint` + `kubectl apply`; or **Cloud Deploy** for managed
  release pipelines (targets, rollouts, approvals, promotion).
- Deploy by **digest**; tags can move (unless the repository makes them immutable).
- `kubectl rollout status` waits for a rollout; `kubectl rollout undo` rolls back.

**Operations**
- Cloud Build has no built-in schedule: **Cloud Scheduler** calls the trigger. Scheduler free tier is per billing
  account.
- Build logs → Cloud Logging (`CLOUD_LOGGING_ONLY`); find failures in the Cloud Build history or Logs Explorer.
- Vulnerability scanning (Artifact Analysis) is a separate, billed API.

---

## Sources

Read 2026-12-03:
- Cloud Build repositories (2nd gen vs 1st gen vs Developer Connect): https://cloud.google.com/build/docs/repositories
- Connect to a GitHub repository (2nd gen): https://cloud.google.com/build/docs/automating-builds/github/connect-repo-github
- Cloud Build locations: https://cloud.google.com/build/docs/locations · Developer Connect locations: https://cloud.google.com/developer-connect/docs/locations
- Default service account change: https://cloud.google.com/build/docs/cloud-build-service-account-updates
- User-specified service accounts: https://cloud.google.com/build/docs/securing-builds/configure-user-specified-service-accounts
- Private GKE clusters with private pools: https://cloud.google.com/build/docs/private-pools/accessing-private-gke-clusters-with-cloud-build-private-pools
- GKE network isolation (DNS-based endpoint): https://cloud.google.com/kubernetes-engine/docs/concepts/network-isolation
- Cloud Deploy GKE targets: https://cloud.google.com/deploy/docs/gke-targets
- Pricing: https://cloud.google.com/build/pricing · https://cloud.google.com/build/pricing-update · https://cloud.google.com/scheduler/pricing
