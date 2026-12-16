# Phase 7C — Build, push and deploy with Cloud Build

Phase 7C finishes the delivery half of the pipeline designed in [7A](phase-7a-design.md): every merge to `main` now
builds and pushes both images, tagged with the commit, with SLSA provenance (**`build-push`**); the same merge deploys
that commit to GKE if the cluster and Cloud SQL are up, and skips loudly if not (**`deploy-on-push`**); and one command
deploys `main` at session start (**`deploy-manual`**). The first real runs found two problems that no local test
could have: provenance needs an API nobody had enabled, and enabling it changed what a read-only gcloud command
needs. Both were fixed through a second PR, whose merge became the end-to-end test.

| Part | What | PR |
|---|---|---|
| Pre-check | Starting state; decisions (a)–(h) | #34, #35 |
| 7A | Design | #36 |
| 7B | `ci` layer, GitHub connection, `pr-check`, ruleset on `main` | #37 |
| **7C** | `build-push`, `deploy-on-push`, `deploy-manual`; kustomize rendering; skip logic | #39 (code), #40 (fixes), this PR (docs) |
| 7D | Drift check, runbook | |

> **About the commands in this doc.** Code blocks contain commands only, no `#` comments: in zsh, `#` is not a
> comment unless `setopt interactivecomments` is on. Run them from the repo root. No project ID, project number,
> email or project URL is committed.
>
> **Changed since 7B: no more `export CLOUDSDK_PYTHON=/opt/homebrew/bin/python3.13`.** Homebrew no longer has
> Python 3.13 on this Mac, and the export made every gcloud call fail (`python3.13: No such file or directory`).
> Without it, gcloud picks its own environment (`~/.config/gcloud/virtenv`, Python 3.14). If a tab still has the old
> value: `unset CLOUDSDK_PYTHON`. Check with `gcloud info --format="value(basic.python_location)"`.

> **Placeholders**
>
> | Placeholder | Meaning |
> |---|---|
> | `PROJECT_ID` | Your GCP project ID (`gcloud config get project`) |

**Contents**

1. [Concepts](#1-concepts)
2. [The code](#2-the-code)
3. [Tested before the cloud](#3-tested-before-the-cloud)
4. [The session](#4-the-session)
5. [Two problems the first real runs found](#5-two-problems-the-first-real-runs-found)
6. [Verified](#6-verified)
7. [Where 7C differs from the design](#7-where-7c-differs-from-the-design)
8. [Results](#8-results)
9. [Troubleshooting](#9-troubleshooting)
10. [Known gaps and open items](#10-known-gaps-and-open-items)
11. [Lessons learned](#11-lessons-learned)
12. [Interview talking points](#12-interview-talking-points)
13. [ACE exam notes](#ace-exam-notes)
14. [Sources](#sources)

---

## 1. Concepts

### Tag, digest, provenance

| | What it is | Can it change? |
|---|---|---|
| **Tag** (`api:35c88be`) | A name pointing at an image | In general yes; **not here**: the repository has immutable tags |
| **Digest** (`api@sha256:5f8c…`) | The hash of the image manifest | Never: different content, different digest |
| **Provenance** | A signed record of *how* the image was made: which repository, which commit, which build, which service account, which arguments | Written by Cloud Build, not by our YAML, so the build config can't fake it |

The chain is **commit SHA → tag (at build time) → digest (looked up at deploy time) → running pod**. Every link can
be checked afterwards ([§6](#6-verified)).

### Two triggers on one push, not a chain

`build-push` and `deploy-on-push` both listen for pushes to `main` and start at the same moment. Neither calls the
other: if `build-push` could start the deploy, `ci-build` would need to start builds as `ci-deploy`, and anything that
compromised a build step could deploy. Instead the deploy **waits for this commit's images** to appear (polling every
20 s, up to 15 minutes). The identities never touch each other ([7A §2](phase-7a-design.md#2-the-pipeline-at-a-glance)).

### kustomize, the short version

kustomize (built into `kubectl` as `kubectl kustomize`) renders a set of manifests plus changes, without templates.
A **base** lists files (`k8s/kustomization.yaml`); an **overlay** points at the base and adds changes. Ours adds one
thing: `images:` entries that set the digest of the api and web images. kustomize matches images **by name**, so it
replaces `…/api@sha256:<old>` everywhere it appears (the Deployment *and* the migrate Job) and leaves the Cloud SQL
proxy (a different name) alone. The overlay is written at deploy time inside the build's `/workspace`; nothing is
committed back to git, so no bot needs write access to the repository.

### Manual triggers

A trigger with no event (no push, no PR) is **manual**: it runs only when someone runs it. Because there's no event
to say *what* to build, it names its source (`source_to_build`: `refs/heads/main`) and where its config file lives
(`git_file_source`). `gcloud builds triggers run deploy-manual --branch=main` resolves `main` to a commit, and
Cloud Build fills in `$COMMIT_SHA` and `$SHORT_SHA` from it exactly as for a push (checked: `Deploying commit 35fb953`).

---

## 2. The code

| File | What |
|---|---|
| `cloudbuild/build-push.yaml` | Postgres + tests (as in `pr-check`); `build-api`, `build-web` with `--tag=…/{api,web}:$SHORT_SHA` and `--label=org.opencontainers.image.revision=$COMMIT_SHA`, BuildKit; pushed by `images:`; `requestedVerifyOption: VERIFIED`; 900 s |
| `cloudbuild/deploy.yaml` | One step: `cloudbuild/scripts/deploy.sh` in `google-cloud-cli:594.0.0` (pinned by digest); `_SKIP_MIGRATE` defaults to `false`; 2100 s |
| `cloudbuild/scripts/deploy.sh` | The 8 steps of [7A §7](phase-7a-design.md#steps), numbered in the log |
| `cloudbuild/dns-endpoint-test.yaml` | The one-step default pool → DNS endpoint test; kept for troubleshooting |
| `k8s/kustomization.yaml` | Every manifest **except `ingress.yaml`** |
| `infra/terraform/ci/triggers.tf` | + `build-push` (`ci-build`), `deploy-on-push` (`ci-deploy`), `deploy-manual` (`ci-deploy`); no file filters |
| `infra/terraform/foundation/artifact_registry.tf` | Cleanup policy `keep_count` 5 → 10 (id `keep-10-most-recent`); the old JSON copy too |
| `infra/terraform/foundation/apis.tf` | + `containeranalysis.googleapis.com` ([§5](#5-two-problems-the-first-real-runs-found)) |

### build-push

```
 waitFor: ['-']  ─┬─ postgres ──▶ tests
                  ├─ build-api  (…/api:$SHORT_SHA)
                  └─ build-web  (…/web:$SHORT_SHA)
 then images: push both, then provenance (VERIFIED: no provenance = build fails)
 timeout 900s · CLOUD_LOGGING_ONLY · runs as ci-build
```

The image builds run **alongside** the tests. The design says "tests first: what gets pushed is what passed"; that
still holds, because `images:` pushes only after **every** step has succeeded. A failing test fails the build and
nothing is pushed.

### deploy.sh, step by step

| # | Step | How | On failure |
|---|---|---|---|
| 1 | Anything to deploy to? | `clusters list --filter=name=exit-ticket` → `status`; `sql instances describe` → `state`, `activationPolicy` | Cluster not `RUNNING` → `SKIPPED: cluster down`; SQL not `RUNNABLE ALWAYS` → `SKIPPED: Cloud SQL stopped`; both **exit 0**. An *error* in either call fails red: a denied call must never look like a quiet skip |
| 2 | Wait for images, look up digests | `gcloud artifacts tags list --package=… --filter='name="…/tags/$SHORT_SHA"' --format="value(version.basename())"`, every 20 s, 15 min | Empty = not yet; any error = red at once; timeout = `FAILED: no images for <sha>, check build-push` |
| 3 | Credentials | `get-credentials --dns-endpoint` | Red |
| 4 | Render | Overlay with both digests → `kubectl kustomize` → `PROJECT_ID` filled in → guard: api digest exactly 2×, web 1× | Red if a rename in `k8s/` made kustomize match nothing |
| 5 | Setup objects | `kubectl apply -l '!app'` (Namespace, ConfigMap, ServiceAccount, SecretProviderClass) | Red |
| 6 | Migrate (unless `_SKIP_MIGRATE=true`) | Delete old Job; apply `-l app=migrate`; poll conditions for `Complete` or `Failed` (`kubectl wait` can only wait for one) | Job logs printed; red; old Deployments keep serving |
| 7 | App | `kubectl apply -l 'app in (api,web)'`; `rollout status` 300 s each | Pods listed; red, with the `rollout undo` command printed |
| 8 | Smoke test | `exec` into api: `/readyz` (checks Postgres); into web: `/api/readyz` through nginx | Red |
| | | Last line: `DEPLOYED: <sha> api@<digest> web@<digest>` | |

Why one script instead of eight build steps: the skip in step 1 has to end the *whole build* green, and Cloud Build
can't skip later steps conditionally. One script can simply `exit 0`.

### The deploy image

`gcr.io/google.com/cloudsdktool/google-cloud-cli:594.0.0` (built 2026-11-17), by its multi-arch index digest. The
design said "gcloud + kubectl + `gke-gcloud-auth-plugin`; exact image pinned in 7C". Checked locally before using it:

| Variant | gcloud | kubectl | auth plugin | Size |
|---|---|---|---|---|
| `594.0.0-stable` | ✅ | ❌ `command not found` | ❌ | ~0.75 GB |
| `594.0.0` (full) | ✅ | ✅ v1.36, kustomize v5.8.1 | ✅ | ~3.3 GB |

The `-stable` image would have failed every deploy at step 3. The cost of the full one is its pull: ~45 s per build,
including skipped ones ([§8](#8-results)).

---

## 3. Tested before the cloud

Everything that could be tested without infrastructure was, so the session was spent running, not debugging:

| Test | How | Result |
|---|---|---|
| Render | `kubectl kustomize` on an overlay with fake digests | api digest replaced in the Deployment and the Job, web in its Deployment, proxy untouched |
| Label selections | The rendered YAML parsed in a throwaway Python container | `!app` → Namespace, SA, ConfigMap, SecretProviderClass; `app=migrate` → Job; `app in (api,web)` → 2 Services, 2 Deployments |
| `deploy.sh` | Run in the pinned image with **stub** `gcloud`/`kubectl` that return set answers | Cluster absent / provisioning, SQL stopped → `SKIPPED`, exit 0; images late → waits, then full path to `DEPLOYED`; migrate `Failed` → stops before the app, exit 1; registry denied → fails at once |
| Shell | ShellCheck 0.10 | Clean |
| Terraform | `fmt -check`, `validate`, `plan` | foundation `1 to change`; ci `3 to add` |

What the stubs **can't** test is what the real cloud says. Both problems in [§5](#5-two-problems-the-first-real-runs-found) were of that kind.

---

## 4. The session

| # | Step | Result |
|---|---|---|
| 1 | Starting state | `STOPPED NEVER True`, no clusters, main includes #37 |
| 2 | Apply foundation (`keep_count`) and ci (3 triggers) | `1 changed`; `3 added` |
| 3 | Start Cloud SQL (Tab 1), create the cluster (Tab 2) in parallel | Cluster in 3m35s; Cloud SQL `RUNNABLE ALWAYS` |
| 4 | DNS endpoint test build | ✅ 56 s ([§6](#the-dns-endpoint-test)) |
| 5 | Merge #39 (`35fb953`) | `deploy-on-push` ✅ `DEPLOYED: 35fb953`; `build-push` ❌ after pushing ([§5.1](#51-build-push-pushed-then-failed)) |
| 6 | Enable Container Analysis | `1 added` |
| 7 | Rerun `build-push` for `35fb953` | ❌ as designed: tag immutable, digests unchanged |
| 8 | `deploy-manual` | ❌ at step 2 ([§5.2](#52-deploy-manual-denied-at-step-2)) |
| 9 | Fix, PR #40, merge (`35c88be`) | `build-push` ✅ 1m55s with provenance; `deploy-on-push` ✅ 4m25s, real rolling update |
| 10 | Pods, running digests, provenance, app, BigQuery | ✅ all ([§6](#6-verified)) |
| 11 | Namespace deleted, **Cloud SQL stopped first**, `deploy-manual` | ✅ `SKIPPED: Cloud SQL stopped` |
| 12 | Cluster destroyed, `deploy-manual` | ✅ `SKIPPED: cluster down` |
| 13 | End-of-session checklist | ✅ all healthy |

Step 11 reversed the runbook's teardown order once, on purpose: with the cluster still up and Cloud SQL stopped,
the "Cloud SQL stopped" skip could be proven for real. The normal order (cluster first) is unchanged.

---

## 5. Two problems the first real runs found

### 5.1 build-push: pushed, then failed

The first merge ran all four steps green and pushed both images (`api@sha256:f8d4b529…`, `web@sha256:26576dce…`),
and the deploy ran them. Yet the build was `FAILURE`. The reason isn't in the step logs; it's in the build record:

```bash
gcloud builds describe BUILD_ID --region=us-east4 --format="yaml(status,statusDetail,results.images)"
```
```
statusDetail: Failed to verify build. Please confirm the Container Analysis API is enabled, and that the
  Cloud Build Service Agent has the serviceusage.services.use permission.
```

`requestedVerifyOption: VERIFIED` makes Cloud Build write SLSA provenance after the push and **fail the build if it
can't**. Provenance is stored through the **Container Analysis API** (Artifact Analysis), which this project never
needed before. Google's provenance page lists it as a prerequisite (*"Enable the Cloud Build, Container Analysis,
and Artifact Registry APIs"*); the design missed it. Fix: `containeranalysis.googleapis.com` in `foundation/apis.tf`
(`1 to add`). The Artifact Analysis pricing page charges only for **scanning** (*"$0.26 per scan"*, once per image
digest), which is a different API (`containerscanning.googleapis.com`) and stays off.

Why a rerun couldn't test the fix: the tags `35fb953` already existed and are immutable, so a rerun fails at the push
before provenance is ever attempted. Proving the fix needed a **new commit on `main`**, which became PR #40.

### 5.2 deploy-manual: denied at step 2

Enabling Container Analysis broke the next deploy:

```
ERROR: (gcloud.artifacts.docker.images.describe) … Permission 'containeranalysis.occurrences.list' denied …
FAILED: ci-deploy can't read api in the registry
```

`gcloud artifacts docker images describe` (the command the design named for the digest lookup) **also lists the
image's metadata occurrences once the Container Analysis API is on**, and that needs a Container Analysis
permission. It has `--show-…` flags to add metadata, but none to turn the lookup off. The first deploy had worked
only because the API was still off.

| Option | Verdict |
|---|---|
| Grant `ci-deploy` a Container Analysis viewer role | More permission, only so a command can fetch data we throw away |
| **Look up the digest with a command that reads only Artifact Registry** | ✅ No grant changes |

`gcloud artifacts tags list` with an exact-name filter returns the tag's `version`, whose last path segment is the
digest. It needs only `artifactregistry.tags.list`, which `ci-deploy`'s repository-level `artifactregistry.reader`
already has. Checked by hand against the real registry before shipping:

| Query | Output |
|---|---|
| `api` tag `35fb953` | `sha256:f8d4b5295a68…` |
| `web` tag `35fb953` | `sha256:26576dce9c3d…` |
| `api` tag `0000000` (doesn't exist) | *(nothing)*, exit 0 |

That last row made step 2 simpler too: "not there yet" is now an empty answer, so **any** error fails at once
instead of being retried for 15 minutes. The digests are looked up once (step 2) and reused in step 4.

The guard did its job: the denied call failed the build in seconds with a clear message, before anything in the
cluster was touched.

---

## 6. Verified

### The DNS endpoint test

The pre-check's open question (decision c): can a build on Cloud Build's **default pool** reach a cluster with **no
public IP endpoint** through its DNS-based endpoint? Submitted by hand as `ci-deploy`, with no source:

```bash
P=$(gcloud config get project)
gcloud builds submit --no-source --config=cloudbuild/dns-endpoint-test.yaml --region=us-east4 --service-account=projects/$P/serviceAccounts/ci-deploy@$P.iam.gserviceaccount.com
gcloud beta builds log BUILD_ID --region=us-east4
```

`SUCCESS` in 56 s; `kubeconfig entry generated for exit-ticket.`; `kubectl get namespaces` listed `default`,
`kube-system` and the `gke-managed-*` namespaces, 2–5 minutes old (this session's cluster). So: no private pool,
no VPN; the DNS endpoint plus IAM (`container.clusters.connect`) is enough. `gcloud builds submit` doesn't stream
Cloud-Logging-only logs (*"only displays logs from Cloud Storage"*), and the first `beta builds log` right after the
build stopped short; Cloud Logging lags the build by a few seconds. Reading it again showed everything.

### The deploy of 35c88be

```
=== 5. Setup objects        namespace/… serviceaccount/… configmap/… secretproviderclass/… unchanged
=== 6. Migrate              job.batch/migrate created … migrate: complete
=== 7. App                  deployment.apps/api configured, deployment.apps/web configured
                            Waiting for deployment "api" rollout to finish: 1 old replicas are pending termination...
=== 8. Smoke test           api /readyz 200 · web /api/readyz 200
DEPLOYED: 35c88be api@sha256:5f8c1a0122a1… web@sha256:8ed06e909f1c…
```

`unchanged` on the setup objects is `kubectl apply` being **idempotent**: same input, no change. `configured` on the
Deployments is a real rolling update: the new pod became ready before the old one was terminated.

### What actually runs

```bash
kubectl -n exit-ticket get pods
kubectl -n exit-ticket get pods -l 'app in (api,web)' -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{range .status.containerStatuses[*]}{.imageID}{end}{"\n"}{end}'
```

`api 2/2`, `web 1/1`, `migrate 0/2 Completed`, no restarts. `imageID` (the digest the node actually pulled) was
`api@sha256:5f8c1a01…` and `web@sha256:8ed06e90…`: the `DEPLOYED` line, exactly.

### Provenance

```bash
gcloud artifacts docker images describe us-east4-docker.pkg.dev/PROJECT_ID/exit-ticket/api:35c88be --show-provenance --format=yaml
```

Shows `COMMIT_SHA` and `REVISION_ID` `35c88bee…`, `REPO_FULL_NAME` (this repository), `SERVICE_ACCOUNT` **`ci-build`**,
and the exact build arguments (`--tag=…:35c88be`, `--label=org.opencontainers.image.revision=35c88bee…`). Reading
provenance needs Container Analysis permissions, which you have as Owner and `ci-deploy` deliberately doesn't.

### The app, end to end

Through `kubectl port-forward svc/web 8080:80`, a synthetic student (code looked up with a read-only query from
inside the api pod) answered **Decimal Place Value & Rounding** (NY-5.NBT). Five `answer_event_published` lines in the
api log, five rows in BigQuery `answer_events` (one `is_correct = false`: a wrong answer, not an error), **619 ms**
from answer to Pub/Sub publish time. So the CI-deployed pods have everything: Workload Identity, the Secret Manager
mount, the private Cloud SQL path, Pub/Sub.

### The expected red rerun

`gcloud builds triggers run build-push --region=us-east4 --branch=main` with `main` at `35fb953`, whose tags existed:

```
manifest invalid: cannot update tag 35fb953. The repository has enabled tag immutability
ERROR: failed to push because we ran out of retries.
ERROR: error pushing image "…/api:35fb953": retry budget exhausted (10 attempts)
```

Digests before and after: identical. This is the behaviour [7A §6](phase-7a-design.md#6-images) chose over a "skip if
exists" (which `images:` can't do without losing provenance). Cloud Build retries a refused push **10 times** before
giving up, so this red takes a little longer than it needs to.

### Both skips

| Run | State | Last line | Duration |
|---|---|---|---|
| `deploy-manual` | cluster `RUNNING`, SQL `STOPPED NEVER` | `SKIPPED: Cloud SQL stopped` | 46 s |
| `deploy-manual` | cluster absent, SQL `STOPPED NEVER` | `SKIPPED: cluster down` | 47 s |

Both green. The skipped build prints `WARNING: The following filter keys were not present in any resource : name`
when there are no clusters at all: gcloud saying the filter had nothing to look at. Harmless.

---

## 7. Where 7C differs from the design

| Design (7A) | Built | Why |
|---|---|---|
| A skipped deploy takes "a few seconds" | ~46 s | The full SDK image (~3.3 GB) is pulled before the script starts; `-stable` lacks kubectl. ~15 free build-minutes a month at ~20 merges |
| Digest via `gcloud artifacts docker images describe` | `gcloud artifacts tags list` | [§5.2](#52-deploy-manual-denied-at-step-2); keeps `ci-deploy`'s grants exactly as designed |
| (not mentioned) | Container Analysis API enabled | Required by `VERIFIED` provenance ([§5.1](#51-build-push-pushed-then-failed)) |
| Deploy steps as a table | One script, steps numbered in the log | A skip must end the whole build green |
| Tests before builds | Builds alongside tests | `images:` pushes only if all steps passed, so the rule holds; ~1 min faster |
| (not mentioned) | `cloudbuild/dns-endpoint-test.yaml` kept | First thing to run if a deploy ever fails at step 3 |

No grant was added or changed: the four identities are exactly as in [7B §4](phase-7b-ci.md#4-the-four-identities-and-their-grants).

---

## 8. Results

✅ healthy · ⚠️ works, note · ❌ broken

| # | Check | Status | Found |
|---|---|---|---|
| 1 | Default pool → DNS endpoint as `ci-deploy` | ✅ | 56 s; decision (c) holds, no private pool |
| 2 | `build-push` on merge | ✅ | `35c88be` in 1m55s; both images, revision label, provenance naming `ci-build` and the commit |
| 3 | Provenance | ⚠️→✅ | Needed the Container Analysis API; enabled through Terraform |
| 4 | Rerun of a pushed commit | ✅ | Red at the push (tag immutable), digests unchanged; 10 push retries |
| 5 | `deploy-on-push` on merge | ✅ | Waited for images, migrated, rolled out, smoke-tested; 4m25s |
| 6 | `deploy-manual` | ⚠️→✅ | `$SHORT_SHA` filled in; failed on the describe permission, fixed by the registry-only lookup; then green twice (skips) |
| 7 | Running digests = deployed digests | ✅ | `imageID` matches the `DEPLOYED` line |
| 8 | App + pipeline on CI-deployed pods | ✅ | 5 answers → BigQuery, 619 ms |
| 9 | Skip: Cloud SQL stopped | ✅ | Green, 46 s |
| 10 | Skip: cluster down | ✅ | Green, 47 s |
| 11 | IAM | ✅ | No grants added; `ci-deploy` still can't read provenance or vulnerabilities |
| 12 | Teardown | ✅ | Checklist healthy: no clusters, NEGs, disks; `STOPPED NEVER True`; DLQ empty |
| 13 | Cost | ✅ | ~2 build-minutes per merge (build) + ~1 (skipped deploy); free tier. Artifact Analysis bills only scanning, which is off |

Timings: cluster create 3m35s, destroy 4m54s; Cloud SQL stop 52 s; `pr-check` 1m11s (#39) and 1m46s (#40).

---

## 9. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `python3.13: No such file or directory` from gcloud | `CLOUDSDK_PYTHON` points at a Python Homebrew removed | `unset CLOUDSDK_PYTHON` |
| `build-push` red, all steps `SUCCESS`, images pushed | Provenance failed; the reason is in `statusDetail`, not the logs | `gcloud builds describe … --format="yaml(status,statusDetail)"`; here: enable Container Analysis |
| `Permission 'containeranalysis.occurrences.list' denied` from `artifacts docker images describe` | That command reads metadata when Container Analysis is on | `gcloud artifacts tags list … --format="value(version.basename())"` |
| `cannot update tag … tag immutability` | Rerun of a commit whose images exist | Expected. To rebuild, merge a new commit |
| `gcloud builds submit` prints no step output | It streams only Cloud Storage logs | `gcloud beta builds log BUILD_ID --region=us-east4` after it ends |
| `beta builds log` stops early, right after a build | Cloud Logging lags a few seconds | Read it again |
| `gcloud beta builds log fcadc7f5` fails | Needs the full build ID | `gcloud builds list … --format="value(id)"` |
| `WARNING: The following filter keys were not present in any resource : name` | No clusters exist | Harmless; it means "cluster down" |
| A deploy is `SUCCESS` but nothing changed | It skipped | Its last log line says `SKIPPED: …` |
| `kubectl kustomize … -o json` wrote a file named `json` | `kustomize -o` is an output *path*, not a format | Delete it; kustomize always prints YAML |

---

## 10. Known gaps and open items

| Item | Why it's acceptable now | When |
|---|---|---|
| A skipped deploy pulls 3 GB (~46 s) | Free build-minutes; nothing bills by the hour | If it matters: a slim first step can't skip later steps, so the option is a smaller image with kubectl (or our own, in the repository) |
| Cloud Build retries a refused push 10× | Only on a deliberate rerun | Accepted |
| The drift check and the `ci` layer in it | Not built yet | 7D |
| `ci-drift` and Container Analysis | The drift plan of `foundation` reads the API list, not its data | 7D impersonation run |
| No alert when `build-push` or `deploy-on-push` fails | Red in the build history; merges are watched during sessions | Phase 8 |
| A merge during a manual deploy | Both would recreate `migrate` | Don't merge while `deploy-manual` runs (7A §7) |
| Rollback with `--sha` and `_SKIP_MIGRATE=true` | Designed, not exercised | When a rollback is first needed, or 7D |

---

## 11. Lessons learned

| Lesson | From |
|---|---|
| **Check the image actually has the tool.** `-stable` lost kubectl; a two-second `docker run` caught what would have been every deploy failing | §2 |
| **A build can fail after its last step.** Provenance runs after the push; its reason is in `statusDetail`, not the logs | §5.1 |
| **Turning on an API can change what *other* commands need.** Enabling Container Analysis made a read-only describe require a new permission | §5.2 |
| **Prefer the command that needs less permission** over the grant that makes the bigger command work | §5.2 |
| **"Not found" and "error" should look different.** An empty answer for a missing tag lets every error fail fast | §5.2 |
| **Test the real command by hand before shipping it through a PR**: seconds, instead of a merge-and-deploy round trip | §5.2 |
| **Immutable tags make reruns of old commits useless for testing new config**: a fix needs a new commit | §5.1 |
| **Order the teardown to test the rare path.** Stopping Cloud SQL before the cluster created the only state where the database skip can happen | §4 |

---

## 12. Interview talking points

1. **"Every merge is built once, deployed by digest, and provable."** Commit SHA → immutable tag → digest looked up
   at deploy time → the exact `imageID` on the node; SLSA provenance names the repository, commit and build identity.
   No bot writes to git.
2. **"CD for an environment that's usually off."** The deploy checks whether the cluster and database are up and
   ends green with `SKIPPED: …` when they aren't; during a session the same trigger deploys every merge, and one
   command deploys at session start.
3. **"A private control plane, reached by identity."** A one-step build proved Cloud Build's shared pool can reach a
   cluster with no public IP through the DNS endpoint and IAM: no VPN, no private pool, no hourly cost.
4. **"Least privilege survived contact with reality."** When a newly enabled API made a lookup demand a new
   permission, I switched to a command that needs only what the identity already had, instead of widening the grant.
5. **"Tests that a mock can't do."** Everything that could be stubbed was, before any cloud run; the two real
   problems were exactly the ones only the real cloud can show, and both failed loudly and early.

---

## ACE exam notes

**Cloud Build**
- `images:` pushes after all steps succeed, and only those images get **provenance**;
  `options.requestedVerifyOption: VERIFIED` fails the build without it. Provenance is stored via the **Container
  Analysis API**; view with `gcloud artifacts docker images describe … --show-provenance`.
- Build result fields: `status`, `statusDetail`, `failureInfo`, `results.images` (name, digest, push timing).
- **Manual triggers**: `source_to_build` + `git_file_source`; `gcloud builds triggers run NAME --branch=…` or `--sha=…`,
  `--substitutions=_KEY=value`. A push trigger can also be run by hand.
- `gcloud builds submit --no-source --config=… --service-account=…` for one-off builds; with a user-specified SA,
  `options.logging` must be set (e.g. `CLOUD_LOGGING_ONLY`), and logs are read with `gcloud beta builds log`.
- Built-ins `$COMMIT_SHA`, `$SHORT_SHA` (7 characters), `$PROJECT_ID`; user substitutions with a default in
  `substitutions:`.

**Artifact Registry / Artifact Analysis**
- **Immutable tags**: a push to an existing tag with a different digest is refused (`manifest invalid: cannot update tag`).
- Packages, versions (digests), tags: `gcloud artifacts tags list --package=…` → `version`.
- Container Analysis API (metadata: provenance, attestations, occurrences) vs **Container Scanning API** (automatic
  vulnerability scanning, $0.26 per image scan, once per digest). `containeranalysis.occurrences.list` reads occurrences.
- Cleanup policies: `KEEP` most recent N beats `DELETE` older than.

**GKE**
- DNS-based control-plane endpoint: reachable from Google's network, authorized by IAM `container.clusters.connect`;
  `get-credentials --dns-endpoint`.
- `kubectl apply` is declarative and idempotent (`unchanged` / `configured` / `created`); `-l` selects by label.
- `rollout status`, rolling updates (new pod ready before old terminated), `rollout undo`.
- Jobs: pod template immutable (delete and recreate), conditions `Complete` / `Failed`, `ttlSecondsAfterFinished`.
- `kubectl kustomize` (built in): bases, overlays, `images:` to set a digest by image name.
- `port-forward svc/NAME` reaches a ClusterIP Service without exposing it.

**Operations**
- Enabling an API can change the permissions other tools need; prefer the least-privileged call.
- Deploy pipelines should distinguish *skip* (green, explicit) from *failure* (red).

---

## Sources

Read 2026-12-15:
- Build provenance (prerequisites, `VERIFIED`): https://cloud.google.com/build/docs/securing-builds/generate-validate-build-provenance
- Artifact Analysis pricing (scanning $0.26 per scan, once per digest): https://cloud.google.com/artifact-analysis/pricing
- gcloud flags for `artifacts tags list` and `artifacts docker images describe`: `gcloud … --help` inside the pinned
  image (594.0.0), offline
- The error messages quoted in §5, from this session's builds

Background, from earlier phases (not re-read for 7C):
- Build config schema: https://cloud.google.com/build/docs/build-config-file-schema
- Create and manage build triggers: https://cloud.google.com/build/docs/automating-builds/create-manage-triggers
- GKE network isolation, DNS-based endpoint: https://cloud.google.com/kubernetes-engine/docs/concepts/network-isolation
- kustomize `images`: https://kubectl.docs.kubernetes.io/references/kustomize/kustomization/images/
