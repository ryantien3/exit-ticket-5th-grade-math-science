# Phase 7A — CI/CD design: Cloud Build from pull request to GKE

The design for Phase 7, written before any code. It turns the decisions from the pre-check into concrete triggers,
identities, grants, build steps and failure handling, so 7B–7D are mostly typing. Nothing here is built yet.

| Part | What | Status |
|---|---|---|
| Pre-check | Starting state; options and **decisions (a)–(h)** | Done ([phase-7-precheck.md](phase-7-precheck.md), #34, #35) |
| **7A** | This design | (this PR) |
| 7B | `ci` layer: four SAs and grants, the GitHub connection, PR-check trigger, first green PR, ruleset on `main` | Next |
| 7C | Build+push and deploy: images by `$SHORT_SHA`, kustomize rendering, skip logic, manual deploy; one session deployed by Cloud Build | |
| 7D | Drift check (Cloud Scheduler → Pub/Sub → trigger), runbook, README | |

(The pre-check's "Proposed parts" table had five parts; this four-part split replaces it. The decisions are
unchanged.)

> **About the commands in this doc.** Every block is 📖 **REFERENCE**: a sketch of what 7B–7D will run or what a
> build step will contain. Nothing here is to be run now. No `#` comments in blocks (zsh). No project ID, project
> number, email or project URL: `PROJECT_ID` and `PROJECT_NUMBER` are placeholders, and inside build configs
> Cloud Build fills in `$PROJECT_ID` itself.

**Contents**

1. [The decisions this design builds on](#1-the-decisions-this-design-builds-on)
2. [The pipeline at a glance](#2-the-pipeline-at-a-glance)
3. [Triggers](#3-triggers)
4. [Identities and IAM](#4-identities-and-iam)
5. [Terraform in CI](#5-terraform-in-ci)
6. [Images](#6-images)
7. [Deploy](#7-deploy)
8. [Drift check](#8-drift-check)
9. [Failure modes](#9-failure-modes)
10. [Cost](#10-cost)
11. [What stays manual, on purpose](#11-what-stays-manual-on-purpose)
12. [Interview talking points](#12-interview-talking-points)
13. [ACE exam notes](#ace-exam-notes)
14. [Sources](#sources)

---

## 1. The decisions this design builds on

From [the pre-check, §5](phase-7-precheck.md#5-decisions), final:

| | Decision |
|---|---|
| (a) | 2nd gen GitHub connection in `us-east4`, Cloud Build GitHub App on this repo only, in Terraform |
| (b) | Four service accounts, one per job; resource-level grants where possible; comment control on PRs |
| (c) | Default pool, reaching the cluster through its DNS-based endpoint |
| (d) | Build+push on every push to `main`; deploy only if cluster **and** Cloud SQL are up, else a loud skip; a manual deploy trigger for session start |
| (e) | Digests rendered at deploy time with kustomize from the `$SHORT_SHA` tag; images built on **every** push to `main`; `keep_count` 5 → 10 |
| (f) | Terraform plan only; a state-aware daily drift check via Cloud Scheduler → Pub/Sub → trigger |
| (g) | `CLOUD_LOGGING_ONLY` in every build config |
| (h) | ~$0, inside free tiers; the $25 budget alert is the backstop |
| Also | A new `ci` Terraform layer; a GitHub ruleset on `main` after the first green PR build; the legacy Cloud Build SA left alone |

**One consequence, confirmed while designing (2026-12-03): no included/ignored-file filters on any trigger.**
Deploy looks up the image tagged with the deployed commit's SHA, so every commit on `main` needs its own images
(decision e). And a required status check on a PR that a filter skipped never reports, so GitHub would block
docs-only PRs forever. Docs-only changes cost a few free build-minutes; that's the price of always being correct.

---

## 2. The pipeline at a glance

```
 GitHub (public repo)                         Cloud Build, us-east4, default pool          Google Cloud
 ─────────────────────                        ──────────────────────────────────           ────────────

 pull request ──(owner: runs at once;        ┌──────────────────────────────────┐
   to main       fork: waits for /gcbrun)──▶ │ pr-check          as ci-pr       │  tests, image builds (no push),
        ▲                                    │ cloudbuild/pr-check.yaml         │  terraform fmt + validate
        └──────── status check ◀─────────────└──────────────────────────────────┘  (no credentials needed)
                  (logs stay in Google Cloud)

 merge to main ────────────────┬───────────▶ ┌──────────────────────────────────┐
                               │             │ build-push        as ci-build    │──▶ Artifact Registry exit-ticket
                               │             │ cloudbuild/build-push.yaml       │    api:SHORT_SHA, web:SHORT_SHA
                               │             └──────────────────────────────────┘    (+ provenance)
                               │                                                              │ digest lookup
                               └───────────▶ ┌──────────────────────────────────┐            ▼
                                             │ deploy-on-push    as ci-deploy   │──▶ GKE exit-ticket (DNS endpoint)
 you, at session start:                      │ cloudbuild/deploy.yaml           │    setup → migrate Job → api, web
 gcloud builds triggers run ───────────────▶ │ deploy-manual     as ci-deploy   │    (skips loudly if the cluster
   deploy-manual                             └──────────────────────────────────┘     or Cloud SQL is down)

 Cloud Scheduler, daily 05:00 ET ──▶ Pub/Sub ci-drift ──▶ ┌──────────────────────────┐
   (its service agent publishes)                          │ drift      as ci-drift   │──▶ reads state bucket +
                                                          │ cloudbuild/drift.yaml    │    every resource (read-only)
                                                          └──────────────────────────┘

 Every build: logs → Cloud Logging (CLOUD_LOGGING_ONLY), never sent to GitHub.
```

**Who runs what:** each trigger names exactly one service account, and that's the identity of every step in the
build. A `serviceAccount` in a `cloudbuild.yaml` is ignored for triggered builds; the trigger's wins.

**Why deploy-on-push doesn't wait to be "called" by build-push.** Chaining (build-push starting the deploy) would
mean `ci-build` can start builds as `ci-deploy`, so a compromised build step could deploy. Instead, both triggers fire
on the same push. Deploy checks whether there's anything to deploy to, then **waits for the images of this commit**
to appear in Artifact Registry (polling, with a time limit). The identities never touch each other.

---

## 3. Triggers

All triggers live in `us-east4` (a trigger's region must match its connection's) and use the repository linked
through the 2nd gen connection.

| Trigger | Event | Included / ignored files | Config | SA | Comment control |
|---|---|---|---|---|---|
| `pr-check` | Pull request, base branch `^main$` | None ([§1](#1-the-decisions-this-design-builds-on)) | `cloudbuild/pr-check.yaml` | `ci-pr` | `COMMENTS_ENABLED_FOR_EXTERNAL_CONTRIBUTORS_ONLY` |
| `build-push` | Push, branch `^main$` | None | `cloudbuild/build-push.yaml` | `ci-build` | n/a (pushes to `main` come from merged PRs) |
| `deploy-on-push` | Push, branch `^main$` | None | `cloudbuild/deploy.yaml` | `ci-deploy` | n/a |
| `deploy-manual` | Manual (`source_to_build` = `refs/heads/main`; a commit can be given with `--sha` for rollback) | — | `cloudbuild/deploy.yaml` | `ci-deploy` | n/a |
| `drift` | Pub/Sub topic `ci-drift` (from Cloud Scheduler); also runnable by hand | — | `cloudbuild/drift.yaml` | `ci-drift` | n/a |

Settings on every trigger: `include_build_logs` left **unset** (the alternative, `INCLUDE_BUILD_LOGS_WITH_STATUS`,
copies build logs into the GitHub check, which on a public repo makes them public); a `timeout` in each config
(15 min for PR checks; Cloud Build's default is 60).

**Config files:** one per trigger in `cloudbuild/`, with any logic longer than a few lines in `cloudbuild/scripts/*.sh`.
Scripts also avoid a Cloud Build quirk: Cloud Build substitutes `$NAME` in the YAML itself, so a shell variable
inside YAML must be written `$$NAME`. Inside a separate `.sh` file, normal shell rules apply.

### The fork-PR risk, and how comment control closes it

1. The repo is public. **Anyone** can fork it, change anything, including `cloudbuild/pr-check.yaml` itself, and
   open a pull request. The PR trigger reads the config **from the PR's own commit**.
2. Without protection, that build would run the stranger's commands **as `ci-pr`**, on Google's machines. It could
   ask the metadata server for `ci-pr`'s token and use whatever `ci-pr` is allowed to do, or just burn build-minutes.
3. **Comment control** (`COMMENTS_ENABLED_FOR_EXTERNAL_CONTRIBUTORS_ONLY`): PRs from the owner and collaborators
   build at once; a PR from anyone else builds **only after an owner or collaborator comments `/gcbrun`**. Your
   review of the diff, including any change under `cloudbuild/`, comes before any of their code runs.
4. **Defence in depth:** even if you `/gcbrun` something you shouldn't have, `ci-pr` can only write logs. The 15-minute
   timeout caps the minutes. And nothing secret is ever made available to PR builds.

**Why not build approvals instead** (`approval_config`, `--require-approval`)? Approvals gate *every* build of the
trigger, including your own PRs, and need someone with the Cloud Build Approver role to approve each one. Comment
control gates exactly the risky case.

**Trusted triggers read config from `main`**, so whoever can change `main` controls what `ci-build`, `ci-deploy` and
`ci-drift` run. That's why the ruleset (require a PR and the `pr-check` status, no direct pushes) is part of 7B, not a
nicety.

---

## 4. Identities and IAM

### The four service accounts

| SA | Display name | Job | Blast radius if fully compromised |
|---|---|---|---|
| `ci-pr` | CI: pull request checks | Tests, image builds, fmt/validate | Write log entries |
| `ci-build` | CI: build and push images | Build both images, push to `exit-ticket` | Push new images (which nothing deploys by tag) |
| `ci-deploy` | CI: deploy to GKE | Render manifests, `kubectl apply`, wait, smoke test | Change workloads in the cluster while it exists; **see the caveat below** |
| `ci-drift` | CI: Terraform drift check | `terraform plan` in all five layers | Read infrastructure metadata and Terraform state |

### Every grant, at the narrowest level

| SA | Role | On | Why this level |
|---|---|---|---|
| all four | `roles/logging.logWriter` | Project | Needed for `CLOUD_LOGGING_ONLY`; log writing isn't granted per log, so the project is the narrowest practical level |
| `ci-build` | `roles/artifactregistry.writer` | **Repository** `exit-ticket` | Push only there; not to any other repository in the project |
| `ci-deploy` | `roles/container.developer` | Project | Includes `container.clusters.connect` (what the DNS endpoint checks), namespaces, Jobs, Deployments, `pods/exec`, and third-party objects (our `SecretProviderClass`). GKE IAM can't be scoped to one cluster; the narrower tool is Kubernetes **RBAC**, but RBAC objects live *inside* the cluster and would vanish with it every session. With one cluster in the project, project-level = this cluster |
| `ci-deploy` | `roles/artifactregistry.reader` | **Repository** `exit-ticket` | Look up the digest for `$SHORT_SHA` |
| `ci-deploy` | `roles/cloudsql.viewer` | Project | Read the instance state for the skip check. Cloud SQL has no per-instance IAM; this role reads metadata only, no data, no connections |
| `ci-drift` | `roles/storage.objectViewer` + `roles/storage.legacyBucketReader` | **Bucket** `PROJECT_ID-tfstate` | Read every layer's state (`terraform_remote_state` included) and the bucket's own settings (bootstrap refreshes the bucket). **No write**: no state changes, no lock files |
| `ci-drift` | Predefined viewer roles, expected: `compute.networkViewer`, `container.clusterViewer`, `cloudsql.viewer`, `iam.securityReviewer`, `secretmanager.viewer`, `pubsub.viewer`, `serviceusage.serviceUsageViewer`, `browser`; `artifactregistry.reader` on the **repository**; `bigquery.metadataViewer` on the **dataset** | Project unless stated | `plan` refreshes every resource, so it must read each one's settings and IAM. Metadata only: `secretmanager.viewer` can't read secret values, `bigquery.metadataViewer` can't read rows. **The exact list is proven in 7D** by running the plans as `ci-drift` from the Mac (impersonation, below) and adding only what is denied. Fallback if the list sprawls: `roles/viewer` (a basic role; avoided because we removed one in 5B) |
| **you** | `roles/iam.serviceAccountTokenCreator` | **SA** `ci-drift` only | Lets you run `terraform plan` *as* `ci-drift` on the Mac (`GOOGLE_IMPERSONATE_SERVICE_ACCOUNT`) to find missing roles without waiting for builds. Removable after 7D |

### Who acts as whom (`actAs` and tokens)

| Who | Acts as | How | Grant needed |
|---|---|---|---|
| You (Terraform on the Mac) | The four CI SAs, when creating triggers that name them | `iam.serviceAccounts.actAs` | None new: Owner includes it |
| Cloud Build service agent | Each trigger's SA, to run its builds | `iam.serviceAccounts.getAccessToken` | None: its `roles/cloudbuild.serviceAgent` covers SAs in the same project |
| CI SAs | Anyone | — | **None.** No CI SA can act as another SA |
| Cloud Scheduler | Publishes to `ci-drift` | Its own service agent | None expected for a topic in the same project; if 7D sees a publish denied, `roles/pubsub.publisher` **on the topic** for the Scheduler service agent |

**The caveat everyone misses:** `ci-deploy` has no `actAs` on `exit-ticket-api`, yet it can create pods using the
Kubernetes SA `api`, and Workload Identity maps that to `exit-ticket-api`. **Whoever can deploy into `exit-ticket` can run
code as the app's identity** (Cloud SQL login, the app's secrets, publishing to Pub/Sub). That's inherent to "CI
deploys the app". It's why `ci-deploy`'s config comes only from `main`, and `main` is protected.

### The Cloud Build service agent and the GitHub connection

- The connection is created **interactively**: `gcloud builds connections create github … --region=us-east4` prints a
  link; you authorize the Cloud Build GitHub App in the browser and install it on **only this repository**.
  *"Cloud Build stores an authentication token as a secret in Secret Manager in your Google Cloud project."*
- The **service agent** (`service-PROJECT_NUMBER@gcp-sa-cloudbuild…`) reads that secret whenever it talks to GitHub.
  Google's PAT-based flow grants it **`roles/secretmanager.secretAccessor` on that one secret**; that's the end
  state we want. The docs don't say which role the agent needs while the interactive flow *creates* the secret: 7B
  records what the secret's IAM policy looks like afterwards, and removes anything broader than accessor-on-the-secret.
- In Terraform: the connection is **imported** after creation (the Phase 5 pattern) and the repository link and
  triggers are created. The token's **value never enters state**: the connection only references the secret version
  by name. The secret container may be imported too (`deletion_protection` on, no versions in code), like the
  app secrets in 5B.
- Secret Manager: this is one more active secret version, still inside the free tier.

### What we deliberately do NOT grant

| Not granted | Why |
|---|---|
| Owner, Editor, Viewer (basic roles) to any CI SA | Far too broad; removed from the default SA in 5B |
| `roles/cloudbuild.builds.editor` to anyone new | Nobody but you starts builds or edits triggers; no build can start another build |
| `roles/iam.serviceAccountUser` to any CI SA | No CI SA can act as another SA |
| `secretmanager.secretAccessor` on app secrets | CI never needs the session secret, the passcode or the `postgres` password |
| `cloudsql.client` / `cloudsql.instanceUser` | Migrations run **inside the cluster** as the app (the `migrate` Job), not from CI |
| Write on the state bucket | No applies; `-lock=false` means no lock objects either |
| `container.admin` / `container.clusterAdmin` | `ci-deploy` can't change the cluster itself or Kubernetes RBAC |
| `artifactregistry.writer` to deploy or drift | Only `ci-build` pushes |
| Anything to `ci-pr` beyond log writing | It runs untrusted code |
| Any change to the legacy Cloud Build SA | Google says don't remove its roles; it can't be selected here anyway |
| A GitHub write token anywhere | CI never pushes to the repo (decision e) |
| Build logs on GitHub (`include_build_logs`) | Public repo |

---

## 5. Terraform in CI

Used by `pr-check` (no credentials) and `drift` (as `ci-drift`).

| Topic | Design | Why |
|---|---|---|
| Image | `hashicorp/terraform:1.17.2@sha256:6e9c1e647c31a960dc9b59e13272f9111d90010c10b717f77ffb324767660475` (the multi-arch index digest, read 2026-12-03; Cloud Build pulls the `linux/amd64` image from it) | Same version as the Mac; a tag can be re-pointed, a digest can't. Upgrade Mac and CI together, in one PR |
| Docker Hub limits | Cloud Build automatically checks Google's cache `mirror.gcr.io` before Docker Hub | Fewer anonymous Docker Hub pulls from shared IPs. If pulls still fail: copy the image into our repository |
| `init` | `terraform init -input=false -lockfile=readonly -backend-config="bucket=${PROJECT_ID}-tfstate"`; PR checks use `-backend=false` | `-lockfile=readonly` makes CI **fail** instead of quietly editing the lock file; the lock already has `linux_amd64` hashes (pre-check §8) |
| Provider downloads | `TF_PLUGIN_CACHE_DIR` under `/workspace`, shared by all five layers | One download instead of five |
| `project_id` | `TF_VAR_project_id=$PROJECT_ID` (Cloud Build's built-in substitution) | No tfvars file, no custom substitution, nothing in git |
| `admin_member` (foundation only) | A **trigger substitution** `_ADMIN_MEMBER`, set by the `ci` layer from its gitignored `terraform.tfvars`, passed as `TF_VAR_admin_member` | It's an identity, not a credential. Trigger substitutions are visible to anyone who can view triggers or builds, which here means principals of this project, who can already read it in the project's IAM policy. Not visible to the public, not in git, not sent to GitHub. Never `echo` it |
| Locking | `plan -lock=false` | See below |
| Output | `-detailed-exitcode -no-color`, no `-out` | Exit code drives the result; a saved plan file can contain sensitive values and has no use here |
| Automation mode | `TF_IN_AUTOMATION=1`, `-input=false` | Never wait for a prompt; shorter output |

**Why `-lock=false` is safe for these plans.** The lock exists so that two *writers* can't change state at the same
time. A `plan` never writes state (its refresh happens in memory). Without the lock, the worst case is reading the
state while your Mac is in the middle of an `apply`: GCS replaces an object atomically, so the plan sees the old or
the new state, never a half-written one, and at worst reports a difference that a rerun clears. In exchange,
`ci-drift` needs **no write access** to the bucket (the lock is an object it would have to create and delete).

**Avoiding false alarms in `data/`** (and `cluster/`): the drift build first *looks* (step 1, a gcloud image):
```bash
gcloud sql instances describe exit-ticket-db --format="value(settings.activationPolicy)"
gcloud container clusters list --region=us-east4 --filter="name=exit-ticket" --format="value(name)"
```
and writes the answers to `/workspace`. Step 2 (the Terraform image) plans `data/` with
`-var="activation_policy=ALWAYS"` if the instance is running, and expects `cluster/` to exit **0** if the cluster
exists, **2** if it doesn't. So a session in progress never looks like drift.

---

## 6. Images

| Topic | Design | Why |
|---|---|---|
| Builder | Cloud Build's `docker` builder, native `linux/amd64` (Cloud Build workers are amd64: no `--platform`, no emulation) | CLAUDE.md rule 6 holds without effort |
| Tags | `us-east4-docker.pkg.dev/$PROJECT_ID/exit-ticket/{api,web}:$SHORT_SHA` | Same 7-character scheme as `push-images.sh` (`180a139`), so old and new images look alike |
| Revision label | `--label org.opencontainers.image.revision=$COMMIT_SHA` | As `push-images.sh`: the image records its full commit |
| Push | The `images:` field, not a `docker push` step | Cloud Build generates **provenance** only for images pushed through `images:` |
| Provenance | `options.requestedVerifyOption: VERIFIED` | Cloud Build writes SLSA build provenance (which source, which build, which builder) as an attachment in Artifact Registry; the build only succeeds if provenance was generated. Viewable with `gcloud artifacts docker images describe … --show-provenance`. Attachments aren't subject to cleanup policies. (Different from buildx's `--provenance`, which `push-images.sh` turns off because it adds untagged manifests) |
| Tests first | `build-push` runs the same pytest step as `pr-check` before building | What gets pushed is what passed |
| Immutable tags and reruns | A rerun of a **successful** build for the same commit fails at the push: the tag exists and can't be overwritten. That failure means "already built", and is expected | `images:` has no "skip if exists"; keeping provenance is worth one documented red rerun. A rerun of a build that failed *before* pushing works normally |
| Cleanup policy | `keep_count` 5 → 10 (in foundation, 7C) | Every merge now makes images; 10 merges of rollback window, still bounded by the 30-day rule |
| Local path | `scripts/push-images.sh` stays for emergencies (CI down) | Same tags, same label; push from the Mac only with a clean tree |

---

## 7. Deploy

`cloudbuild/deploy.yaml`, used by both `deploy-on-push` and `deploy-manual`, as `ci-deploy`, in the Cloud SDK image
(gcloud + kubectl + `gke-gcloud-auth-plugin`; exact image and digest pinned in 7C).

### Steps

| # | Step | Detail |
|---|---|---|
| 1 | **Is there anything to deploy to?** | Cluster `exit-ticket` exists **and** Cloud SQL is `RUNNABLE` with `ALWAYS`. If not: print `SKIPPED: cluster down` or `SKIPPED: Cloud SQL stopped` as the last log line and **exit 0** |
| 2 | Wait for images | Both `api:$SHORT_SHA` and `web:$SHORT_SHA` exist in Artifact Registry; poll every 20 s, give up after 15 min with `FAILED: no images for <sha>, check build-push` |
| 3 | Credentials | `gcloud container clusters get-credentials exit-ticket --region=us-east4 --dns-endpoint` |
| 4 | Render | Look up each digest (`gcloud artifacts docker images describe …:$SHORT_SHA --format="value(image_summary.digest)"`); write a small kustomize overlay in `/workspace` whose `images:` entries set those digests on top of `k8s/kustomization.yaml`; `kubectl kustomize` it, then replace `PROJECT_ID` as today |
| 5 | Setup objects | `kubectl apply -f rendered.yaml -l '!app'` → Namespace, ConfigMap, ServiceAccount, SecretProviderClass (they're the only objects without an `app` label) |
| 6 | Migrate | Delete the previous `migrate` Job if present (a Job's pod template can't change), `kubectl apply … -l app=migrate`, `kubectl wait --for=condition=complete job/migrate --timeout=300s`. On failure: print the Job's logs and **stop**; the old Deployments keep serving |
| 7 | App | `kubectl apply … -l 'app in (api,web)'`, then `kubectl rollout status` for both (300 s each) |
| 8 | Smoke test | Inside the cluster: the api's `/readyz` directly, then through nginx (`/api/readyz` via the web pod). Both must answer 200 |

**Manifests in git:** a new `k8s/kustomization.yaml` lists everything **except `ingress.yaml`** (it bills hourly and
stays a manual choice). The image lines in `api.yaml`, `web.yaml` and `migrate-job.yaml` keep a digest, which the
overlay replaces; kustomize matches images by name. The Cloud SQL proxy image is untouched: still pinned in git.
The manual runbook keeps working (`sed … | kubectl apply -f k8s/x.yaml`).

### Cluster-absent behaviour

`deploy-on-push` fires on every merge, and most of the time nothing is running. Step 1 makes that a **green build
whose last line says `SKIPPED`**, after a few seconds and no waiting. During a session, the same trigger deploys each
merge by itself. At session start, `deploy-manual` replaces the 10-line `kubectl` block in
[runbook §4](phase-5-terraform.md#4-starting-a-session):
```bash
gcloud builds triggers run deploy-manual --region=us-east4 --branch=main
```
Creating the cluster and starting Cloud SQL stay manual Terraform applies.

### Rollback

| Situation | Fast path | Durable path |
|---|---|---|
| New version unhealthy, cluster still up | `kubectl -n exit-ticket rollout undo deployment/api` (and `web`): back to the previous ReplicaSet in seconds | Revert the commit through a PR; the merge deploys the reverted code |
| Want an older commit back | — | `gcloud builds triggers run deploy-manual --region=us-east4 --sha=<older SHA>`, with **`_SKIP_MIGRATE=true`** |

**Why skip migrations on rollback:** migrations only go forward. If the older commit's Alembic doesn't know the
database's newer revision, `alembic upgrade head` fails ("can't locate revision"), and the deploy stops at step 6. So
migrations must be **backward compatible** (add columns and tables first, remove them only in a later release:
"expand, then contract"), and a rollback deploy skips the migrate step. The rollback window is the cleanup policy:
the last 10 builds, and nothing older than 30 days.

### Concurrent deploys

A manual deploy and a merge's deploy at the same moment would both delete and recreate `migrate`. Cloud Build has no
per-trigger lock. Accepted for one developer: don't merge while a manual deploy runs. Both sides are idempotent,
and rerunning fixes it.

---

## 8. Drift check

| Topic | Design |
|---|---|
| Schedule | Cloud Scheduler, `0 5 * * *`, time zone `America/New_York`: 05:00 Eastern every day (Scheduler follows daylight saving), outside sessions |
| Path | Scheduler publishes a small message to Pub/Sub topic **`ci-drift`** (in the `ci` layer) → Pub/Sub trigger `drift` builds `main` (`source_to_build`) as `ci-drift`. No identity needs the right to start builds |
| By hand | `gcloud builds triggers run drift --region=us-east4 --branch=main` (confirm in 7D that a Pub/Sub trigger can be run manually; if not, a twin manual trigger) |
| API | `cloudscheduler.googleapis.com`, added to `foundation/apis.tf` (not enabled by hand) |
| Steps | Look (§5) → `init` once per layer → `plan -detailed-exitcode -lock=false` per layer, all five, without stopping at the first difference → a summary table as the last log lines → exit 1 if any layer was unexpected |

Expected exit codes:

| Layer | Expected, nothing running | Expected, session in progress |
|---|---|---|
| bootstrap | 0 | 0 |
| foundation | 0 | 0 |
| data | 0 (planned with the default `NEVER`) | 0 (planned with `ALWAYS`) |
| cluster | **2** (`1 to add`) | 0 |
| analytics | 0 | 0 |

Anything other than the expected value is reported: a **2** where 0 was expected is drift, and a **1** is an error
(denied, network, lock file). For `cluster` while nothing runs, the plan should be exactly `1 to add`; any other
change in that plan is drift in the cluster code itself.

**How a failure reaches you:**
- **Now (Phase 7):** nothing pings you. The drift build is red in the Cloud Build history. The session-start runbook
  gets a check of the last result (exact filter confirmed in 7D):
  ```bash
  gcloud builds list --region=us-east4 --filter="buildTriggerId=$(gcloud builds triggers describe drift --region=us-east4 --format='value(id)')" --limit=1 --format="table(createTime,status)"
  ```
- **Phase 8:** an alert. Cloud Build publishes build status to the `cloud-builds` Pub/Sub topic once it exists, and
  logs every build in Cloud Logging, so a log-based or Pub/Sub-based alerting policy can email on `FAILURE`.

---

## 9. Failure modes

| Failure | What you see | Handling |
|---|---|---|
| GitHub App uninstalled or token revoked | PRs get no check; merges build nothing | Connection `installationState` ≠ `COMPLETE`; reauthorize. The token secret gets a new version |
| Fork PR waiting | Check pending until `/gcbrun` | By design (§3) |
| Required check never reports | PR can't merge | Prevented: no file filters (§1) |
| Tests fail | Red `pr-check` / `build-push` | Nothing pushed; nothing deployed |
| Docker Hub rate limit | Pull error in the first step | `mirror.gcr.io` is checked first; otherwise copy the image into our repository |
| Rerun of a successful build-push | Push fails: tag immutable | Expected (§6); the images already exist |
| Push denied | `artifactregistry.repositories.uploadArtifacts` denied | `ci-build`'s grant on the repository |
| Cluster or Cloud SQL down | Green deploy, `SKIPPED: …` | By design (§7) |
| Images not there after 15 min | Red deploy, `FAILED: no images …` | Look at that commit's `build-push` |
| Default pool can't reach the DNS endpoint | Red at step 3 | Fallback from decision (c): private pool, still via the DNS endpoint |
| Migrate Job fails | Red at step 6, Job logs printed | Old version keeps serving; fix forward |
| Rollout doesn't become ready | Red at step 7 | Old pods keep serving (rolling update); `rollout undo` or revert |
| Rollback to older code with newer schema | Migrate fails | `_SKIP_MIGRATE=true` (§7) |
| Image for rollback deleted by cleanup | Red at step 2 | Rebuild that commit (rerun `build-push` at that SHA) |
| Drift: real | Red drift build, summary names the layer | Read the plan in the log; revert or adopt ([runbook §7](phase-5-terraform.md#7-drift)) |
| Drift: plan during your `apply` | Odd diff | Rerun later (§5) |
| Missing read role for `ci-drift` | Exit 1, `403` in the log | Add that viewer role (the 7D impersonation run should catch these first) |
| Terraform or lock file mismatch | `init` fails | `-lockfile=readonly` makes it loud; fix in a PR, Mac and CI together |
| `$VAR` in YAML | Build refused: invalid substitution | `$$VAR`, or move the logic into `cloudbuild/scripts/` |
| Scheduler job failing or paused | No drift build that day | Check at session start (§8); Phase 8 alert |
| Runaway build | Minutes burn | `timeout` in every config |

---

## 10. Cost

Monthly estimate at today's pace (pricing from the pre-check, [§4h](phase-7-precheck.md#h-cost); recheck the pages
before 7B):

| Item | Volume | Cost |
|---|---|---|
| `pr-check` | ~20 PRs × ~6 min | |
| `build-push` | ~20 merges × ~6 min | |
| `deploy-on-push` | ~20 × a few seconds when skipped; ~5 × ~5 min during sessions | |
| `deploy-manual` | ~8 sessions × ~5 min | |
| `drift` | 30 × ~4 min | |
| **Cloud Build total** | **~450 of 2,500 free build-minutes** (per billing account, e2-standard-2, default pool) | **$0** |
| Cloud Scheduler | 1 job (3 free per billing account) | $0 |
| Pub/Sub `ci-drift` | 30 tiny messages | $0 |
| Artifact Registry | ≤10 versions × 2 images, shared base layers | cents |
| Secret Manager | +1 secret version (GitHub token) | $0 (free tier) |
| Cloud Logging | Build logs, KB | $0 |
| **Total** | | **~$0–0.10 / month** |

Nothing here bills by the hour. Polling (deploy step 2) bills while it waits, which is why it has a 15-minute cap.

---

## 11. What stays manual, on purpose

| Stays manual | Why |
|---|---|
| Every `terraform apply`/`destroy`, in every layer | Decision (f): CI never holds write access to infrastructure |
| Cluster create/destroy, Cloud SQL start/stop | Session operations, not code changes; the cost rules depend on them |
| Ingress | Bills hourly; applied only when wanted |
| Secret values, the `postgres` password, in-database GRANTs | Never in state, never in CI |
| The GitHub authorization and app installation | A human consent step in GitHub, by design |
| `/gcbrun` on fork PRs; merging PRs | The human review is the security control |
| Deciding to roll back | `rollout undo` or `deploy-manual --sha` are one command each, but the call is yours |
| Seeding and republishing (`seed-history.py`, `republish-answers.py`) | One-off data operations through the Auth Proxy as the app |
| Data Studio report | No API |
| The ruleset on `main` | A one-time GitHub setting (`gh api`) |

---

## 12. Interview talking points

1. **"Least privilege per pipeline stage."** Four identities: the one that runs strangers' PRs can only write logs; only
   the build identity can push, only to one repository; only the deploy identity can reach the cluster; the drift
   identity can read but never write. No identity can start builds or act as another.
2. **"Safe CI on a public repo."** Fork PRs wait for an owner's `/gcbrun`; build logs never go to GitHub; trusted
   triggers read config only from a protected `main`.
3. **"Deploy by digest, without a bot committing to git."** Commit SHA → immutable tag → digest at deploy time; SLSA
   provenance on every image. No GitHub write token exists anywhere.
4. **"CD that respects an ephemeral environment."** The cluster exists only during sessions: deploys skip loudly
   when it's down, and one command deploys `main` at session start.
5. **"Private control plane, reached by identity."** The cluster has no external IP endpoint; Cloud Build's default pool
   reaches its DNS endpoint with IAM, no VPN or private pool.
6. **"Drift detection that knows the difference between drift and a running session."** A daily read-only plan of all
   five layers, aware of what's up, at ~$0.

---

## ACE exam notes

**Cloud Build**
- Config: `steps` (each a container image, shared `/workspace`), `images:` (pushed at the end, enables
  provenance), `options` (`logging`, `machineType`, `requestedVerifyOption`), `timeout` (default 60 min, max 24 h),
  `substitutions`. Built-ins: `$PROJECT_ID`, `$BUILD_ID`, `$COMMIT_SHA`, `$SHORT_SHA`, `$BRANCH_NAME`,
  `$TRIGGER_NAME`; PR builds add `$_PR_NUMBER`, `$_HEAD_BRANCH`, `$_BASE_BRANCH`. User-defined substitutions start
  with `_`. Write `$$` for a literal `$`.
- Triggers: push (branch/tag regex), pull request (with comment control), manual, Pub/Sub, webhook; included and
  ignored file globs. The trigger's service account overrides the config's.
- Default machine type `e2-standard-2`; default pool vs private pool.
- **Build approvals** (`--require-approval`, Cloud Build Approver role) gate builds on a human.

**IAM for CI/CD**
- `roles/artifactregistry.writer` / `reader` on a **repository**; `roles/container.developer` vs `container.admin`;
  `roles/logging.logWriter`; `roles/iam.serviceAccountUser` (actAs) to attach an SA; service agents vs
  user-managed SAs.
- GKE: IAM decides who reaches the cluster (project-level); Kubernetes RBAC decides what they can do inside
  (namespace-level). The DNS endpoint checks `container.clusters.connect`.
- Workload Identity: whoever can deploy pods with a KSA can use its Google SA.

**Artifact Registry**
- Tags vs digests; immutable tags; cleanup policies (KEEP wins over DELETE); provenance and attachments;
  `mirror.gcr.io` caches popular Docker Hub images.

**Operations**
- Cloud Scheduler: cron + time zone, targets HTTP / Pub/Sub / App Engine; free jobs per billing account.
- Pub/Sub as glue between services (Scheduler → topic → Cloud Build).
- Deployments: rolling updates, `rollout status`, `rollout undo`; Jobs for one-off tasks (migrations).
- Terraform in automation: `plan -detailed-exitcode`, state locking, read-only plans.

---

## Sources

Read 2026-12-03, unless noted. Terraform field names and allowed values were checked against the pinned provider
(`hashicorp/google` 8.11.0) with `terraform providers schema -json`.

- Cloud Build repositories (2nd gen): https://cloud.google.com/build/docs/repositories
- Connect to a GitHub repository: https://cloud.google.com/build/docs/automating-builds/github/connect-repo-github
- Create and manage build triggers: https://cloud.google.com/build/docs/automating-builds/create-manage-triggers
- Pub/Sub triggers (also shows the comment-control options): https://cloud.google.com/build/docs/automate-builds-pubsub-events
- Gate builds on approval: https://cloud.google.com/build/docs/securing-builds/gate-builds-on-approval
- User-specified service accounts: https://cloud.google.com/build/docs/securing-builds/configure-user-specified-service-accounts
- Substitutions: https://cloud.google.com/build/docs/configuring-builds/substitute-variable-values
- Build config schema (machine type, timeout): https://cloud.google.com/build/docs/build-config-file-schema
- Build provenance: https://cloud.google.com/build/docs/securing-builds/generate-validate-build-provenance
- Cached Docker Hub images (`mirror.gcr.io`): https://cloud.google.com/artifact-registry/docs/pull-cached-dockerhub-images
- GKE IAM roles: https://cloud.google.com/kubernetes-engine/docs/how-to/iam
- GKE network isolation, DNS-based endpoint: https://cloud.google.com/kubernetes-engine/docs/concepts/network-isolation
- Cloud Scheduler jobs: https://cloud.google.com/scheduler/docs/creating
- Pricing (pre-check): https://cloud.google.com/build/pricing · https://cloud.google.com/scheduler/pricing
