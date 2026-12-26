# Phase 7 — CI/CD with Cloud Build on one page

Every pull request is tested by Cloud Build before it can merge; every merge builds both images, tagged with the commit
and with provenance, and deploys that commit by digest if a session is running; and every morning a read-only
`terraform plan` of all seven layers checks that the cloud still matches the code. Five triggers, four service
accounts, one per job, each with only what that job needs. Terraform `apply` stays with you.

| Part | What | Doc | PR |
|---|---|---|---|
| **Pre-check** | Known-good start; options and decisions (a)–(h) | [phase-7-precheck.md](phase-7-precheck.md) | #34, #35 |
| **7A** (design) | Triggers, identities, grants, build steps, failure modes, cost | [phase-7a-design.md](phase-7a-design.md) | #36 |
| **7B** | `ci` layer, four SAs, GitHub connection, `pr-check`, ruleset on `main` | [phase-7b-ci.md](phase-7b-ci.md) | #37 |
| **7C** | `build-push`, `deploy-on-push`, `deploy-manual`; kustomize by digest | [phase-7c-deploy.md](phase-7c-deploy.md) | #39, #40, #41 |
| **7D** | Daily drift check; impersonation grant removed | [phase-7d-drift.md](phase-7d-drift.md) | #42, #43, #44 |
| **Phase page** | This page | (this doc) | #45 |

```
 GitHub (public repo, ruleset on main)                 Cloud Build, us-east4, default pool
 ─────────────────────────────────────                 ───────────────────────────────────

 pull request ──(owner: at once; fork: /gcbrun)──▶ pr-check        as ci-pr-check   tests vs throwaway Postgres,
        ▲                                                                            image builds (no push),
        └── required status check ◀──────────────────┘                               terraform fmt + validate

 merge to main ──┬──────────────────────────────▶ build-push      as ci-build      tests, api + web :SHORT_SHA
                 │                                                                   ─▶ Artifact Registry, provenance
                 └──────────────────────────────▶ deploy-on-push  as ci-deploy     cluster + Cloud SQL up?
                                                                                    no: green "SKIPPED: …"
 you, at session start ─────────────────────────▶ deploy-manual   as ci-deploy     yes: wait for images, kustomize
   (or --sha=OLD for a rollback)                                                    by digest, migrate, roll out,
                                                                                    smoke test
 Cloud Scheduler 10:00 UTC     ─▶ Pub/Sub ci-drift ─▶ drift       as ci-drift      look, then plan all 7 layers
                                                                                    (read-only, state-aware)

 Every build: logs in Cloud Logging only (CLOUD_LOGGING_ONLY), never copied to GitHub.
```

## What runs where

| Trigger | Fires on | Identity | Config (read from) | Can | Typical time |
|---|---|---|---|---|---|
| `pr-check` | PR to `main` | `ci-pr-check` | `cloudbuild/pr-check.yaml` (the PR's commit) | Write logs. Nothing else | ~1m45s |
| `build-push` | Push to `main` | `ci-build` | `cloudbuild/build-push.yaml` (`main`) | Push to `exit-ticket` only | ~1m55s |
| `deploy-on-push` | Push to `main` | `ci-deploy` | `cloudbuild/deploy.yaml` (`main`) | Namespaced objects in the cluster; read Cloud SQL state and image tags | ~46 s skipped, ~4–5 min deployed |
| `deploy-manual` | By hand | `ci-deploy` | same | same | ~4–5 min |
| `drift` | Pub/Sub `ci-drift` (Scheduler, daily), or by hand | `ci-drift` | `cloudbuild/drift.yaml` (`main`) | Read metadata, IAM and Terraform state. No writes, no locks | ~1m40s |

| Piece | Lifetime | Managed by |
|---|---|---|
| Triggers, the 4 SAs and their grants, the GitHub connection and its token secret's container, topic `ci-drift`, Scheduler job `ci-drift` | **Long-lived**, ~$0 | `ci` layer |
| The token's value | Long-lived | Cloud Build (never in Terraform or git) |
| Ruleset `protect-main` (PR + required `pr-check`, no force push, no bypass) | Long-lived | GitHub, once with `gh api` ([7B §7](phase-7b-ci.md#7-the-ruleset-on-main)) |
| Build logs | Cloud Logging retention | — |

**The rules:**
- **CI never applies Terraform.** Every `apply`/`destroy` is yours (decision f).
- **Trusted triggers read config from `main` only**, and `main` changes only through a PR that passed `pr-check`. That's
  what keeps `ci-build`, `ci-deploy` and `ci-drift` running reviewed code.
- **Images are deployed by digest**, looked up from the commit's tag at deploy time; no bot writes to git.
- **No identity can start builds or act as another.** Triggers fire on events; Scheduler only publishes a message.
- **Nothing reaches GitHub but a pass/fail status.**

## Session additions

| When | Add to the runbook ([phase-5-terraform.md §4–6](phase-5-terraform.md#4-starting-a-session)) | Healthy |
|---|---|---|
| Start, before anything else | No open alerts in your inbox ([what each means](phase-8b-monitoring-access.md#5-what-each-email-means)). Last drift results: `gcloud builds list --region=us-east4 --filter="buildTriggerId=$(gcloud builds triggers describe drift --region=us-east4 --format='value(id)')" --limit=3 --format="table(id,createTime,status)"` | `SUCCESS`, newest under a day old. Red: read its summary, revert or adopt **before** changing anything ([7D §8](phase-7d-drift.md#8-running-and-reading-it)) |
| Start, after Cloud SQL is up | `deploy-manual` (already in §4) | `SUCCESS`, last line `DEPLOYED: <sha> api@sha256:… web@sha256:…` |
| First session after 7D, once everything is up | `gcloud builds triggers run drift --region=us-east4 --branch=main` | `SUCCESS`, every layer expected **and got 0** (the "session" case, not yet seen in the cloud) |
| During | Merges deploy themselves (`deploy-on-push`) | Don't merge while a `deploy-manual` runs |
| End | Nothing new: the next drift run (10:00 UTC, 05:00 or 06:00 in New York) checks the teardown for you, and emails you if it's red ([8B](phase-8b-monitoring-access.md)) | Next morning: `SUCCESS` with `cluster 2 2 ok` and Cloud SQL `NEVER` |

**Nothing in `ci` is started or stopped.** Builds bill per minute only while they run.

## Costs

| Item | Model | This project |
|---|---|---|
| Cloud Build | Per build-minute, e2-standard-2 default pool; 2,500 free minutes per billing account per month | ~20 PRs × 2 + ~20 merges × 3 + sessions × 5 + 30 drift × 2 ≈ **200 minutes**: $0 |
| Cloud Scheduler | Per job; 3 free per billing account | 1 job: $0 |
| Pub/Sub `ci-drift` | Per data volume | 30 tiny messages: $0 |
| Artifact Registry | Storage | ≤10 versions × 2 images, shared layers: cents |
| Secret Manager | Per version | The GitHub token, free tier: $0 |
| **Hourly** | **None in Phase 7.** The hourly items are still the cluster and a running Cloud SQL | Torn down every session |

## Teardown order (end of project)

The full table is in [phase-5-terraform.md §9](phase-5-terraform.md#9-end-of-project-teardown):
**Kubernetes → monitoring → ci → cluster → data → analytics → foundation → bootstrap.**

**Why `ci` goes early:** it grants roles on foundation's repository, analytics' dataset and bootstrap's state bucket,
and reads foundation's state, so it must go before all three. Going first also stops `deploy-on-push` and the daily
drift check from running against layers that are being taken apart.

**Lift first:**
1. **The ruleset on `main`**: it requires `pr-check`, which stops reporting once its trigger is gone, so no PR could
   merge. Delete `protect-main` (`gh api --method DELETE repos/{owner}/{repo}/rulesets/ID`).
2. On the token secret: `deletion_protection = false`; apply.
3. `terraform destroy` in `ci`. The custom role `cloudBuildConnectionSetup` is soft-deleted (its ID can't be reused
   for a while).
4. In GitHub: Settings → Applications → uninstall **Google Cloud Build** from this repository.

## Open items → Phase 8

| Item | From | Phase 8 work |
|---|---|---|
| **No alert when a build fails** (`build-push`, `deploy-on-push`, `deploy-manual`, `drift`) or the Scheduler job fails | 7C, 7D | Alerting: Cloud Build publishes status to the `cloud-builds` Pub/Sub topic once it exists, and logs every build; a log-based or Pub/Sub-based policy emailing on `FAILURE`, and on no drift build in 26 h |
| `ci-deploy` can run code as the app's identity (pods with the KSA `api` → Workload Identity → `exit-ticket-api`) | 7A §4 | ✅ Accepted in [8B](phase-8b-monitoring-access.md#83-what-was-accepted): inherent to "CI deploys the app"; the protection is `main`'s ruleset |
| `ci-drift`'s `cloudbuild.builds.viewer` reads every build's metadata, substitutions included | 7D | ✅ Accepted in 8B: triggers have no permission of their own, so no narrower role exists |
| `container.developer` and `cloudsql.viewer` for `ci-deploy` at project level | 7A §4 | ✅ Accepted in 8B: GKE IAM can't name one cluster; RBAC would vanish with the cluster |
| Drift can't see resources that aren't in Terraform at all | 7D | ✅ Listed by hand in [8B](phase-8b-monitoring-access.md#12-what-exists-outside-terraform); the drift check still can't see new ones |
| The "session in progress" drift case, and a rollback with `--sha` + `_SKIP_MIGRATE=true` | 7C, 7D | Exercise both in a session, ideally with the alerting in place |
| A skipped deploy pulls a ~3 GB image (~46 s) | 7C | Accepted (free minutes); a slimmer image only if it matters |
| The GitHub check is named `pr-check (PROJECT_ID)` on a public repo | 7B | Accepted: an ID isn't a credential |
| Docker builds can't be reproduced exactly on the Mac (arm64) | 7B | Accepted: the PR build is the test |
| Final teardown, including the `ci` layer | — | Phase 8, in the order above |
