# Phase 3 — Containers, Artifact Registry and GKE on one page

Phase 3 took the app from the laptop to Google Cloud: two `linux/amd64` container images (3A), a private Artifact
Registry repository with immutable tags and a cleanup policy (3B), and the app running on **GKE Autopilot**, first
through `kubectl port-forward`, then over public HTTP through a GKE Ingress (3C). Everything was built **by hand with
gcloud and kubectl**, on purpose: learn the commands first, then automate them. Later phases replaced most of the
"how" (Terraform in Phase 5, Cloud Build in Phase 7) but kept the "what": the images, the repository, Autopilot and
the manifests are all still in use.

| Part | What | Doc | PR |
|---|---|---|---|
| **3A** | Dockerfiles for api and web (non-root, no secrets baked in), compose profiles, migrations as one-off containers | [phase-3a-containers.md](phase-3a-containers.md) | #9 |
| **3B** | Artifact Registry repository `exit-ticket` (us-east4, immutable tags, cleanup policy), keyless Docker auth, first push by git SHA | [phase-3b-artifact-registry.md](phase-3b-artifact-registry.md) | #10 |
| **3C** | GKE Autopilot cluster, `k8s/` manifests, migration Job, probes, readiness drill, Cloud Logging; then the Ingress over HTTP | [phase-3c-gke.md](phase-3c-gke.md) | #11, #12 |
| **Phase page** | This page, written at the Phase 7 docs cleanup (Phase 3 originally had none) | (this doc) | |

```
 laptop (3A)                       Artifact Registry (3B)              GKE Autopilot, us-east4 (3C)
 ───────────                       ──────────────────────              ────────────────────────────
 docker build --platform           exit-ticket (DOCKER)                namespace exit-ticket
   linux/amd64  api, web  ──push──▶  api:<git sha>, web:<git sha>  ──▶   migrate Job ─▶ Postgres (3C: a pod)
 compose: dev / full-container       immutable tags, cleanup policy      api ─┐
                                     pulled by digest                    web ─┴─ Service ─ Ingress (HTTP, optional)
```

## What is still current, and what replaced the rest

| Built in Phase 3 | Today | Replaced or changed in |
|---|---|---|
| Two images, `linux/amd64`, non-root | **Current** (same Dockerfiles) | — |
| Compose dev and full-container profiles | **Current**, for local work | — |
| Repository `exit-ticket`, immutable tags, cleanup policy | **Current**, now in Terraform; `keep_count` 5 → 10 | [5B](phase-5b-foundation.md) (imported), [7A](phase-7a-design.md) |
| Images pushed from the Mac (`scripts/push-images.sh`) | Built and pushed by Cloud Build on every merge, `:SHORT_SHA`, with provenance | [7C](phase-7c-deploy.md) |
| Cluster created with `gcloud container clusters create-auto` | `cluster` Terraform layer: private nodes, DNS endpoint only | [5E](phase-5e-cluster.md) |
| Nodes as the Compute Engine default SA (Editor) | Dedicated least-privilege node SA; Editor removed from the default SA | [4B](phase-4b-secrets-identity.md), [5B](phase-5b-foundation.md) |
| Temporary Postgres in a pod (`k8s/db.yaml`) | Cloud SQL, private IP, through the Auth Proxy sidecar | [4A](phase-4a-cloud-sql.md), [5D](phase-5d-cloud-sql.md) |
| Kubernetes Secrets (`create-k8s-secrets.sh`) | Secret Manager via the GKE add-on, Workload Identity | [4B](phase-4b-secrets-identity.md) |
| Deploy by `kubectl apply` file by file | `deploy-manual` / `deploy-on-push` in Cloud Build, by digest through kustomize; the `kubectl` steps remain as a fallback in [k8s/README.md](../k8s/README.md) | [7C](phase-7c-deploy.md) |
| Ingress, HTTP, ephemeral IP | **Current**, applied only when wanted (bills hourly) | — |
| Teardown order: Ingress → namespace → cluster | **Current** | [Phase 5 runbook §5](phase-5-terraform.md#5-ending-a-session) |

## How to run it today

Phase 3 has no runbook of its own any more: the session runbook is
[phase-5-terraform.md §4–6](phase-5-terraform.md#4-starting-a-session) (cluster and Cloud SQL through Terraform), and
deploying is [Phase 7](phase-7-cicd.md) (`deploy-manual`). The Phase 3 docs stay as the record of how each piece
works underneath and as the hand-run fallback.

## Costs

| Item | Model | This project |
|---|---|---|
| Artifact Registry | Storage per GB-month, with a monthly free allowance; shared layers stored once | ≤10 versions × 2 images: cents |
| GKE Autopilot | **Hourly**: pod requests per second + a per-cluster management fee (GKE's monthly free-tier credit covers it for one cluster) | Created and destroyed every session |
| Ingress (external Application Load Balancer) | **Hourly** forwarding rule + data | Applied only for a test, deleted before the cluster |

## Open items → Phase 8

From [3C §13](phase-3c-gke.md#13-known-gaps), still open:

| Item | Why it's acceptable now |
|---|---|
| One replica each, no PodDisruptionBudget | Smallest bill, no real traffic |
| nginx stops on SIGTERM (fast) instead of SIGQUIT (graceful) | One replica, no real traffic; fix with a `preStop` hook |
| Ingress on plain HTTP with an ephemeral IP | Synthetic data, short tests; static IP, managed certificate, HTTPS, IAP if it ever stays up |
| Load balancer health check inferred from the readiness probe | Matches today; an explicit `BackendConfig` would stop silent divergence |
