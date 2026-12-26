# Phase 7B — The CI foundation: identities, the GitHub connection, pull request checks

Phase 7B builds the first slice of the pipeline designed in [7A](phase-7a-design.md): a new Terraform layer,
**`infra/terraform/ci/`**, with the four CI identities and their least-privilege grants; the 2nd gen GitHub
connection, created in the browser and then adopted into Terraform; and the **`pr-check`** trigger with
`cloudbuild/pr-check.yaml`, which now runs on every pull request to `main`. Its own PR was its first test: the first
run failed on a real difference between the Mac and Cloud Build, the second went green. The ruleset on `main` then
made the check required.

| Part | What | PR |
|---|---|---|
| Pre-check | Starting state; decisions (a)–(h) | #34, #35 |
| 7A | Design | #36 |
| **7B** | `ci` layer, GitHub connection, `pr-check`, ruleset on `main` | #37 |
| 7C | Build+push and deploy | |
| 7D | Drift check, runbook | |

> **About the commands in this doc.** Code blocks contain commands only, no `#` comments: in zsh, `#` is not a
> comment unless `setopt interactivecomments` is on. Run them from the repo root unless a block starts with `cd`.
> Blocks that call gcloud start with `export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13`. No project ID, project
> number, email, GitHub installation ID or repository URL is committed.

> **Placeholders**
>
> | Placeholder | Meaning |
> |---|---|
> | `PROJECT_ID` | Your GCP project ID (`gcloud config get project`) |
> | `PROJECT_NUMBER` | Your project number (part of the Cloud Build service agent's email) |

**Contents**

1. [Concepts](#1-concepts)
2. [The code](#2-the-code)
3. [Foundation: one more API](#3-foundation-one-more-api)
4. [The four identities and their grants](#4-the-four-identities-and-their-grants)
5. [The GitHub connection](#5-the-github-connection)
6. [pr-check](#6-pr-check)
7. [The ruleset on main](#7-the-ruleset-on-main)
8. [Results](#8-results)
9. [Troubleshooting](#9-troubleshooting)
10. [Known gaps and open items](#10-known-gaps-and-open-items)
11. [Lessons learned](#11-lessons-learned)
12. [Interview talking points](#12-interview-talking-points)
13. [ACE exam notes](#ace-exam-notes)
14. [Sources](#sources)

---

## 1. Concepts

### A trigger's identity is the whole story

Every step of a triggered build runs as the **trigger's service account**; a `serviceAccount` in the build config is
ignored. So "what can this pipeline stage do?" has a one-line answer: whatever its SA can do. That's why 7B is mostly
IAM: four SAs, each able to do one job ([7A §4](phase-7a-design.md#4-identities-and-iam)).

### Predefined roles vs custom roles

**Predefined** roles (`roles/secretmanager.admin`) are maintained by Google and grow as products grow. A **custom**
role holds exactly the permissions you list, defined at project or organization level (never folder). It's the tool
when no predefined role is narrow enough, and the cost is upkeep: when a flow needs one more permission, you add it.
7B needed this three times in ten minutes ([§5](#5-the-github-connection)).

### Global vs regional secrets

| | Global secret | Regional secret |
|---|---|---|
| Resource name | `projects/P/secrets/NAME` | `projects/P/locations/REGION/secrets/NAME` |
| Data location | A replication policy (automatic, or user-managed regions) | One region only |
| Endpoint | `secretmanager.googleapis.com` | `secretmanager.REGION.rep.googleapis.com` |
| gcloud | `gcloud secrets …` | `gcloud secrets … --location=REGION` **plus** the regional endpoint |
| Here | The three app secrets (user-managed replication to us-east4) | The GitHub token (Cloud Build made it regional because the connection is) |

### Adopting by-hand resources: import blocks

Some things need a human: GitHub only grants access after its owner clicks Authorize. The pattern from Phase 5
still applies: create it by hand, then write Terraform that describes it exactly, add an `import { to, id }` block,
and `plan`. **"Imported, no changes"** proves the code matches reality; from then on, drift shows up in plans.

### Parallel build steps

Cloud Build runs steps **in order** by default. `waitFor: ['-']` means "start immediately"; `waitFor: ['postgres']`
means "start when `postgres` finishes". `pr-check` starts four steps at once and only the tests wait for the
database. When any step fails, Cloud Build **cancels** the running ones and never starts the waiting ones, and the
whole build fails.

---

## 2. The code

| File | What |
|---|---|
| `infra/terraform/foundation/apis.tf` | + `cloudscheduler.googleapis.com` |
| `infra/terraform/ci/versions.tf`, `backend.tf`, `.terraform.lock.hcl` | Same as every layer; state prefix `ci`; lock file **byte-identical** to the others (8.11.0, darwin_arm64 + linux_amd64) |
| `ci/providers.tf` | Reads foundation's outputs; `default_labels` with `layer = "ci"`; the service agent's email from the project number |
| `ci/variables.tf`, `terraform.tfvars.example` | `project_id`, `admin_member`, `connection_setup` (default `false`), `github_app_installation_id`, `github_repo_uri`. The real values are only in the gitignored `terraform.tfvars` |
| `ci/service_accounts.tf` | The four SAs, `deletion_policy = "PREVENT"` |
| `ci/iam.tf` | 21 `_iam_member` grants ([§4](#4-the-four-identities-and-their-grants)) |
| `ci/connection_setup.tf` | Custom role `cloudBuildConnectionSetup` (5 Secret Manager permissions), granted to the service agent only while `connection_setup = true` |
| `ci/connection.tf` | Imported: connection `exit-ticket-github`, the token's regional secret container (`deletion_protection`), the agent's accessor grant. Created: the repository link |
| `ci/triggers.tf` | `pr-check` |
| `ci/outputs.tf` | SA emails, trigger name |
| `cloudbuild/pr-check.yaml` | The PR build: Postgres, tests, two image builds, Terraform check |
| `cloudbuild/scripts/pr-tests.sh` | Installs test dependencies, waits for Postgres, runs pytest |
| `cloudbuild/scripts/terraform-check.sh` | `fmt -check -recursive`, then `init -backend=false -lockfile=readonly` + `validate` in every layer |

---

## 3. Foundation: one more API

`cloudscheduler.googleapis.com` joins the list (it starts the 7D drift check). Plan: `1 to add`. The plan showed a
field nobody wrote, `deletion_policy = "DELETE"`: it's the provider's general delete lock (`DELETE` / `PREVENT` /
`ABANDON`), `DELETE` is the default, and every existing API carries it. It doesn't switch the API off on destroy;
`disable_on_destroy = false` still governs that. Applied from the saved plan, re-plan `No changes`.

---

## 4. The four identities and their grants

`Plan: 25 to add` (4 SAs + 21 grants), applied first time, re-plan `No changes`.

| SA | Grants | Level |
|---|---|---|
| `ci-pr-check` | `logging.logWriter` | Project. **Nothing else** |
| `ci-build` | `logging.logWriter`; `artifactregistry.writer` | Project; **repository** `exit-ticket` |
| `ci-deploy` | `logging.logWriter`, `container.developer`, `cloudsql.viewer`; `artifactregistry.reader` | Project; **repository** |
| `ci-drift` (as of 7B; `iam.securityReviewer` was replaced in [8B](phase-8b-monitoring-access.md#82-the-fix-ci-drift-could-read-every-log)) | `logging.logWriter` + `compute.networkViewer`, `container.clusterViewer`, `cloudsql.viewer`, `iam.securityReviewer`, `secretmanager.viewer`, `pubsub.viewer`, `serviceusage.serviceUsageViewer`, `browser`; `artifactregistry.reader`; `storage.objectViewer` + `storage.legacyBucketReader`; `bigquery.metadataViewer` | Project; **repository**; **state bucket**; **dataset** |
| you | `iam.serviceAccountTokenCreator` | **SA** `ci-drift` (impersonation for 7D) |

**The design's `ci-pr` became `ci-pr-check`:** `validate` rejected it, because service account IDs need **6–30
characters**. The trigger and config names (`pr-check`) were already that, so all three now match.

**Verified from Google's side:**
```bash
export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13
P=$(gcloud config get project)
gcloud projects get-iam-policy $P --flatten="bindings[].members" --filter="bindings.members~serviceAccount:ci-" --format="table(bindings.members.split('@').slice(0),bindings.role)"
gcloud artifacts repositories get-iam-policy exit-ticket --location=us-east4 --flatten="bindings[].members" --format="table(bindings.role,bindings.members)"
gcloud storage buckets get-iam-policy gs://$P-tfstate --flatten="bindings[].members" --format="table(bindings.role,bindings.members)"
bq show --format=prettyjson "${P}:exit_ticket_analytics" | grep -B2 -A2 "ci-drift"
gcloud iam service-accounts get-iam-policy ci-drift@$P.iam.gserviceaccount.com
for S in ci-pr-check ci-build ci-deploy ci-drift; do gcloud iam service-accounts keys list --iam-account=$S@$P.iam.gserviceaccount.com --managed-by=user; done
```
Exactly 14 project-level grants; writer on the repository only for `ci-build`; read-only on the bucket; the dataset
grant in the dataset's **access list** (`bq get-iam-policy` on datasets is allowlisted; the access list is where
BigQuery shows dataset-level IAM); `Listed 0 items.` for keys, four times.

**A hint about legacy roles under uniform access:** the bucket's policy also shows `projectOwner:` / `projectEditor:` /
`projectViewer:` members on `legacyBucketOwner`/`legacyBucketReader`. Google adds these **convenience values** to every
bucket, so legacy roles do sit on a uniform-access bucket. Whether `ci-drift`'s is effective is proven in 7D.

---

## 5. The GitHub connection

### What was created, by whom

| Thing | Created by | Where |
|---|---|---|
| Connection `exit-ticket-github` | You: `gcloud builds connections create github exit-ticket-github --region=us-east4` | Cloud Build, us-east4 |
| OAuth token (secret + version + accessor grant) | **Cloud Build's service agent**, after you authorize in the browser | Secret Manager, **regional** (us-east4) |
| GitHub App installation | You, in GitHub: your personal account (not an organization), **only this repository** ("Only select repositories") | GitHub |
| Repository link | Terraform | Cloud Build, under the connection |

### Three permission errors, one custom role

The service agent has no Secret Manager permissions by default, and the docs don't list what the browser flow needs.
They came one at a time:

| Attempt | Error | Permission added |
|---|---|---|
| `connections create` | `could not assert Secret Manager permissions … secretmanager.secrets.create and secretmanager.secrets.setIamPolicy` | Both (custom role created and granted) |
| Browser callback | `Permission 'secretmanager.versions.add' denied` | `versions.add`: the token is stored as a version |
| Browser callback | `Permission 'secretmanager.secrets.getIamPolicy' denied` | `getIamPolicy` (IAM edits are read-modify-write), plus `secrets.get` (metadata only) |
| Browser callback | — | Success; GitHub then asked where to install the app |

**Why a custom role, not `roles/secretmanager.admin`:** admin includes `secretmanager.versions.access`, which would
let the agent read every app secret's value. None of the five permissions in `cloudBuildConnectionSetup` can read a
value. The grant is behind `count = var.connection_setup ? 1 : 0`: it existed only during setup and was removed by a
reviewed plan (`- google_project_iam_member.connection_setup[0]`). The role definition stays (a deleted custom role
lingers, and its ID can't be reused for weeks).

**End state, as the design wanted:** the agent holds `roles/secretmanager.secretAccessor` on **one** secret and nothing
at project level for Secret Manager.

### The leftovers

Each failed callback left a secret behind. Regional secrets don't appear in a plain `gcloud secrets list`:

```bash
export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13
EP=https://secretmanager.us-east4.rep.googleapis.com/
CLOUDSDK_API_ENDPOINT_OVERRIDES_SECRETMANAGER=$EP gcloud secrets list --location=us-east4
```

| Secret | Version | IAM | Fate |
|---|---|---|---|
| `…-oauthtoken-8d5bc3` | none | none | Deleted (attempt 1, empty) |
| `…-oauthtoken-36d804` | 1, **enabled** | none | Deleted (attempt 2: a real, unused token) |
| `…-oauthtoken-27e599` | 1, enabled | accessor → service agent | **Live**; the connection reads `…/versions/latest` |

`CLOUDSDK_API_ENDPOINT_OVERRIDES_SECRETMANAGER` is the environment-variable form of the
`api_endpoint_overrides/secretmanager` property, set **per command** so the global endpoint keeps working for the app
secrets. Deleting a secret deletes all its versions at once and can't be undone.

### Adopted into Terraform

`Plan: 3 to import, 1 to add, 1 to change, 1 to destroy`:
- connection and accessor grant **imported with no changes**;
- secret container imported with `deletion_protection false → true` (Terraform-only) and the layer's labels added;
- repository link created;
- setup grant destroyed.

There's no secret-version resource anywhere, so the token never enters state.

---

## 6. pr-check

### The build

```
 waitFor: ['-']  ─┬─ postgres  (docker run -d --network=cloudbuild --name=pg postgres:16@sha256:…)
                  │      └─▶ tests      (python:3.12.15-slim-trixie@sha256:…; pip install; wait for pg; pytest)
                  ├─ build-api (docker build app/api, no push)
                  ├─ build-web (docker build app/web, no push)
                  └─ terraform (hashicorp/terraform:1.17.2@sha256:…; fmt -check; init -backend=false; validate ×6)
 timeout 900s · logging CLOUD_LOGGING_ONLY · runs as ci-pr-check · default machine (e2-standard-2)
```

- **Postgres** runs as a detached container on `cloudbuild`, the Docker network every step joins, so the tests reach it
  as `pg:5432`. Same image and local-only credentials as `compose.yaml`.
- **Tests** run on the api image's exact base (`python:3.12.15-slim-trixie`), so CI and production share a Python.
- **Images** are built, never pushed: an unmerged PR never reaches the registry, and `ci-pr-check` can't push anyway.
- **Terraform** runs with **no credentials at all**: `-backend=false` never touches state, and `-lockfile=readonly`
  fails rather than editing a lock file. Plans with credentials stay off PR triggers ([7A §5](phase-7a-design.md#5-terraform-in-ci)).
- Every image is **pinned by digest**.

**Tested locally first**, as close to Cloud Build as a Mac gets: a Docker network named `cloudbuild`, the pinned
images forced to `linux/amd64`, a clean copy of the repo mounted at `/workspace`. 114 tests passed; all six layers
validated with `-lockfile=readonly` on linux_amd64; a deliberately misformatted `iam.tf` made the Terraform step
fail (exit 3) with the fix as a diff. The two `docker build` steps weren't run locally (Docker on a Mac builds on the
arm64 daemon), and that gap is exactly where the first CI run failed.

### The trigger

| Field | Value |
|---|---|
| `name`, `location` | `pr-check`, `us-east4` |
| `service_account` | `ci-pr-check` |
| `filename` | `cloudbuild/pr-check.yaml` (read from the PR's commit) |
| `pull_request.branch` | `^main$` (a regex on the PR's **base** branch) |
| `comment_control` | `COMMENTS_ENABLED_FOR_EXTERNAL_CONTRIBUTORS_ONLY` |
| `include_build_logs` | unset: logs stay in Cloud Logging |
| File filters | none (7A §1) |

### First runs (this PR)

| Run | Commit | Result | What happened |
|---|---|---|---|
| 1 | Trigger + config | ❌ 48 s | `build-web`: `the --chmod option requires BuildKit`. `terraform` had already succeeded; `postgres` and `build-api` were **cancelled**; `tests` never left **queued** |
| 2 | `DOCKER_BUILDKIT=1` on both build steps | ✅ 1 m 48 s | All five steps `SUCCESS` |
| 3+ | This doc | ✅ | Every later push to the PR re-runs the check |

**Why run 1 failed.** The web Dockerfile uses `COPY --chmod=755`, a BuildKit feature. On the Mac, `docker buildx build`
always uses BuildKit; in Cloud Build, plain `docker build` uses the **legacy builder** unless `DOCKER_BUILDKIT=1` is
set. The pre-build search for BuildKit-only syntax looked for `--mount` and `# syntax` and missed `--chmod`.

**Run 2, step by step** (from `gcloud builds describe … --flatten=steps`):

| Step | Start | End | |
|---|---|---|---|
| `postgres` | 03:09:57 | 03:10:57 | Mostly pulling the image |
| `build-web` | 03:09:57 | 03:10:43 | `naming to docker.io/pr-check/web` (BuildKit) |
| `terraform` | 03:09:57 | 03:10:47 | Six `Success! The configuration is valid.` |
| `build-api` | 03:09:57 | 03:11:16 | |
| `tests` | **03:10:57** | 03:11:40 | Started the second `postgres` ended; `postgres ready after 0 retries`; **`114 passed`** |

Four steps started in the same second; the build took ~1:45 instead of the ~4:20 the steps add up to. With
`waitFor`, the duration is the **critical path** (`postgres` → `tests`), and that's what build-minutes bill.

**Watching a build** (logs go to Cloud Logging only, so the GA `log --stream` shows nothing):
```bash
export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13
B=$(gcloud builds list --region=us-east4 --limit=1 --format="value(id)")
gcloud builds describe $B --region=us-east4 --flatten=steps --format="table(steps.id,steps.status,steps.timing.startTime.date('%H:%M:%S'),steps.timing.endTime.date('%H:%M:%S'))"
gcloud beta builds log $B --region=us-east4
```
On GitHub the result shows as the check **`pr-check (PROJECT_ID)`** on the PR (`gh pr checks <PR>`), with a link to
the build in the Console.

---

## 7. The ruleset on main

A GitHub **ruleset** `protect-main` on the default branch, created with `gh api` once the check had reported (a
required check has to exist before GitHub can require it):

| Rule | Setting | Why |
|---|---|---|
| `pull_request` | 0 approvals | No direct pushes to `main`. Zero because GitHub doesn't let you approve your own PR |
| `required_status_checks` | `pr-check (PROJECT_ID)`, **integration ID of the Google Cloud Build app**; not strict | Merge is locked until Cloud Build reports green. Pinning the app means no other app or token can post a look-alike green status. "Up to date before merging" left off: one developer, it only forces rebases |
| `non_fast_forward`, `deletion` | — | `main`'s history can't be rewritten, the branch can't be deleted |
| Bypass actors | **none** | Not even the owner skips it |

```bash
export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13
CHECK="pr-check ($(gcloud config get project))"
APP_ID=$(gh api /apps/google-cloud-build --jq .id)
gh api --method POST "repos/{owner}/{repo}/rulesets" --input ruleset.json
```
(the JSON body as in the rules above, with `$CHECK` and `$APP_ID` filled in at run time, so the project ID is never in
a file).

**Verified:** `gh api "repos/{owner}/{repo}/rules/branches/main"` lists `deletion`, `non_fast_forward`, `pull_request
approvals=0`, `required_status_checks pr-check (PROJECT_ID) app=…` (the app ID resolves to `google-cloud-build`); 0
bypass actors; PR #37 went from `UNKNOWN` (recomputing) to `CLEAN / MERGEABLE`.

**Fork PRs and comment control:** `COMMENTS_ENABLED_FOR_EXTERNAL_CONTRIBUTORS_ONLY` on the trigger. Your PRs build at
once; a fork's PR shows the check waiting until you comment `/gcbrun`, and the ruleset keeps it unmergeable
meanwhile.

---

## 8. Results

✅ healthy · ⚠️ works, note · ❌ broken

| # | Check | Status | Found |
|---|---|---|---|
| 1 | `cloudscheduler` API in foundation | ✅ | `1 to add`, re-plan `No changes` |
| 2 | `ci` layer: 4 SAs + 21 grants | ✅ | `25 to add`, first apply, re-plan `No changes`; policies match the design at every level; 0 keys |
| 3 | `ci-pr` name | ⚠️ | Too short for an SA ID; `ci-pr-check` |
| 4 | GitHub connection | ✅ | `COMPLETE`, GitHub App on this repo only, after 3 permission errors fixed with a custom role |
| 5 | Token secret | ✅ | Regional, one enabled version, `secretAccessor` for the Cloud Build service agent only; 2 leftovers deleted |
| 6 | Adopted into Terraform | ✅ | Connection, secret container, accessor grant imported; repository link created; setup grant removed; re-plan `No changes` |
| 7 | `pr-check` locally | ✅ | 114 tests on linux/amd64; 6 layers validated with `-lockfile=readonly`; a misformatted file fails the step |
| 8 | `pr-check` in Cloud Build | ✅ | Run 1 red (BuildKit), run 2 green in 1 m 48 s, runs as `ci-pr-check`, `CLOUD_LOGGING_ONLY` |
| 9 | Ruleset on `main` | ✅ | PR + required check pinned to the Cloud Build app, no force push/delete, no bypass |
| 10 | Check name on GitHub | ⚠️ | Shows the project ID publicly ([§10](#10-known-gaps-and-open-items)) |
| 11 | Cost | ✅ | ~2 build-minutes per PR run, inside the free tier; nothing hourly |

---

## 9. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `"account_id" ("ci-pr") must be between 6 and 30 characters long` | SA IDs are 6–30 characters | `ci-pr-check` |
| A new layer's `init` installed provider 8.12.0 | No lock file yet: `init` picks the newest allowed version | Copy a sibling layer's `.terraform.lock.hcl` before `init` |
| `could not assert Secret Manager permissions … secrets.create and secrets.setIamPolicy` on `connections create` | The service agent has no Secret Manager permissions | Custom role, granted while `connection_setup = true` ([§5](#5-the-github-connection)) |
| `Error processing oauth callback: Permission 'secretmanager.versions.add' denied` / `…getIamPolicy' denied` | The browser callback needs more than the create error listed | Add to the custom role, apply, wait ~2 minutes, reopen the authorization link |
| Leftover `…-oauthtoken-…` secrets after failed callbacks | Each attempt created a secret | List with `--location` + the regional endpoint; delete the unused ones |
| `gcloud secrets list` doesn't show the token | It's a **regional** secret | `--location=us-east4` **and** `CLOUDSDK_API_ENDPOINT_OVERRIDES_SECRETMANAGER=https://secretmanager.us-east4.rep.googleapis.com/` |
| `INVALID_ARGUMENT: The provided Project ID [projects/…/locations/us-east4] does not match the expected format` | `--location` sent to the global endpoint | The regional endpoint override |
| `Not found: Dataset …:xit_ticket_analytics` | zsh: `$P:e` is a modifier (extension), eating the `e` | `"${P}:exit_ticket_analytics"` |
| `bq get-iam-policy` on a dataset: `This feature requires allowlisting` | Dataset IAM policies via `bq` are allowlisted | Read the access list: `bq show --format=prettyjson` |
| `gcloud builds log --stream` waits forever, prints nothing | It reads logs from Cloud Storage; we log to Cloud Logging only | `gcloud beta builds log BUILD_ID --region=us-east4` |
| `build-web`: `the --chmod option requires BuildKit` | Plain `docker build` in Cloud Build uses the legacy builder | `env: ['DOCKER_BUILDKIT=1']` on the build steps |

---

## 10. Known gaps and open items

| Item | Why it's acceptable now | When |
|---|---|---|
| The GitHub check is named `pr-check (PROJECT_ID)` and links to a Console URL with the project number, visible on a public repo | Cloud Build sets the name; a project ID isn't a credential (nothing works without IAM on the project). Nothing is committed | Accepted |
| The `ci` layer isn't in the drift design's "five layers", and `ci-drift` can't read triggers or connections yet | 7A predates the layer | 7D: add `ci` to the drift check and its read roles |
| `storage.legacyBucketReader` under uniform access unproven | Evidence it works (Google's own convenience bindings) | 7D impersonation run |
| `serviceAccountTokenCreator` for you on `ci-drift` | Needed for the 7D impersonation run | Remove after 7D |
| Custom role `cloudBuildConnectionSetup` kept, ungranted | Needed again only to recreate the connection | — |
| The `import` blocks stay in `connection.tf` | Harmless after import; they document where the resources came from | — |
| Docker builds not testable on the Mac exactly as in Cloud Build | arm64 daemon | The PR build is the test |

---

## 11. Lessons learned

| Lesson | From |
|---|---|
| **Names have rules the design can't see.** `validate` caught a 5-character SA ID before anything was created | §4 |
| **Copy the lock file before the first `init` of a new layer**, or it quietly picks a newer provider | §2 |
| **A custom role is the honest answer when the docs don't say what's needed**, and the errors are the spec. Three in a row; each one added, nothing broader | §5 |
| **A permission error in the middle of a flow can leave half-made things behind.** Look for them (two token secrets, one with a real token) and clean up | §5 |
| **Regional resources need regional endpoints**, and a per-command environment variable beats changing gcloud config | §5 |
| **"Nearly the same" locally is where CI breaks.** buildx on the Mac means BuildKit; plain `docker build` in Cloud Build doesn't | §6 |
| **A failing build is information:** the step table (`SUCCESS`, `FAILURE`, `CANCELLED`, `QUEUED`) shows what failed and what never ran | §6 |
| **In zsh, write `${VAR}` before a colon.** `:l` and `:e` are modifiers; this bit twice in one phase | §9 |

---

## 12. Interview talking points

1. **"The identity that runs strangers' code can only write logs."** A public repo's PR builds run as an SA with exactly
   one role; fork PRs also wait for an owner's `/gcbrun`; build logs never go to GitHub.
2. **"I adopted a human-in-the-loop resource into Terraform."** The GitHub authorization needs a person; the connection,
   its token's secret container and the access grant were imported with no diffs, so changes to who can read the
   token now show up as drift, and the token itself never enters state.
3. **"Least privilege when no predefined role fits."** The setup needed five Secret Manager permissions; the
   predefined admin role would also read every secret. A custom role, granted only during setup through a Terraform
   toggle, then removed by a reviewed plan.
4. **"CI that tests itself."** The PR that created the check was the check's first test, and it caught a real
   Mac-vs-CI difference (BuildKit) on the first run.

---

## ACE exam notes

**Cloud Build**
- Triggers: event (push / pull request / manual / Pub/Sub / webhook), region (must match a 2nd gen connection's),
  config file, **service account** (overrides the config's); PR comment control (`/gcbrun`).
- Steps: `name` (image), `args`, `entrypoint`, `env`, `dir`, `id`, **`waitFor`** (`'-'` = start now). A failed step
  cancels running steps. Steps share `/workspace` and the `cloudbuild` Docker network.
- `options.logging: CLOUD_LOGGING_ONLY` with a user-specified SA; `gcloud beta builds log` reads those logs.
- `timeout` (default 60 min). Default machine type `e2-standard-2`.
- 2nd gen connections: regional; token in Secret Manager; GitHub App per account/organization, limited to selected
  repositories.

**IAM**
- Predefined vs **custom** roles (project or organization level; you maintain the permission list; `stage` is a
  label).
- Resource-level grants: Artifact Registry repository, Cloud Storage bucket, BigQuery dataset (access list), service
  account, secret.
- **Service agents** (`service-PROJECT_NUMBER@gcp-sa-…`) are Google-managed and need grants for some features.
- IAM policy edits are **read-modify-write** with an `etag`: `setIamPolicy` comes with `getIamPolicy`.

**Secret Manager**
- Global (replication policy) vs **regional** secrets (one location, regional endpoint, `--location`).
- Versions; deleting a secret deletes all versions immediately; disable or destroy a version instead to stop one value.
- `secretmanager.versions.access` is what reads a value; `secretmanager.viewer` reads metadata only.

**gcloud**
- Every property can be set by environment variable: `CLOUDSDK_<SECTION>_<PROPERTY>`
  (`CLOUDSDK_API_ENDPOINT_OVERRIDES_SECRETMANAGER`, `CLOUDSDK_PYTHON`).

---

## Sources

Read 2026-12-03:
- Connect to a GitHub repository (2nd gen): https://cloud.google.com/build/docs/automating-builds/github/connect-repo-github
- Regional secrets, list and view: https://cloud.google.com/secret-manager/regional-secrets/view-regional-secret-details
- Build config schema: https://cloud.google.com/build/docs/build-config-file-schema
- Substitutions: https://cloud.google.com/build/docs/configuring-builds/substitute-variable-values
- User-specified service accounts: https://cloud.google.com/build/docs/securing-builds/configure-user-specified-service-accounts
- Cloud Storage IAM roles (legacy roles): https://cloud.google.com/storage/docs/access-control/iam-roles
- Terraform resource fields: checked with `terraform providers schema -json` against `hashicorp/google` 8.11.0
