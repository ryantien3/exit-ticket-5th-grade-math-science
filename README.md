# exit-ticket-5th-grade-math-science

**Exit Ticket** is a learning platform for NYC 5th graders. Students answer short math and science quizzes ("exit
tickets"). Every question is tagged with a New York State learning standard, so teachers can see mastery by
standard:

- **Math:** NY-5.NF (fractions), NY-5.NBT (place value and decimals)
- **Science:** 5-PS1 (matter and its interactions)

The platform runs on Google Cloud: GKE Autopilot, Cloud SQL Postgres, Pub/Sub, BigQuery and Data Studio (formerly Looker Studio),
provisioned with Terraform and deployed through Cloud Build. It is a cloud engineering portfolio project and
hands-on practice for the GCP Associate Cloud Engineer exam. All student data is synthetic.

## Progress

Each phase has a phase page to start from; [docs/README.md](docs/README.md) explains how the docs are organized and maps every phase to its pages.

- [x] **Phase 0:** Repo setup: project folder structure, secure `.gitignore`, CLAUDE.md
- [x] **Phase 1:** GCP foundations: gcloud configuration, APIs, IAM, service accounts, audit logs ([notes](docs/phase-1-foundations.md))
- [x] **Phase 2:** The application, running locally: FastAPI + Postgres API, student and teacher web apps, sign-in, nginx reverse proxy ([notes](docs/phase-2-local-app.md))
- [x] **Phase 3:** from laptop to Google Cloud, by hand first: two `linux/amd64` images, a private Artifact Registry repository with immutable tags, and the app on GKE Autopilot behind an Ingress; most of the "how" later moved to Terraform (Phase 5) and Cloud Build (Phase 7), the "what" is still in use ([phase page](docs/phase-3-containers-gke.md))
- [x] **Phase 3A:** Containers, locally: API and web images for linux/amd64 (non-root, no secrets baked in), full-stack compose with dev and full-container profiles, migrations as one-off containers ([notes](docs/phase-3a-containers.md))
- [x] **Phase 3B:** Artifact Registry: Docker repository in us-east4 with immutable tags and a cleanup policy, keyless Docker auth, images tagged by git SHA and recorded by digest ([notes](docs/phase-3b-artifact-registry.md))
- [x] **Phase 3C:** GKE Autopilot: api and web deployed by digest with a temporary Postgres, migration Job, probes, ConfigMap and Secrets, hardened non-root pods, tested via port-forward and over public HTTP through a GKE Ingress (container-native load balancing with NEGs), torn down after each session ([notes](docs/phase-3c-gke.md))
- [x] **Phase 4:** Cloud SQL for PostgreSQL (IAM database auth through the Auth Proxy), Secret Manager via the GKE add-on, Workload Identity, dedicated node service account, all keyless; torn down to a stopped database between sessions ([design and runbook](docs/phase-4-cloud-sql.md))
- [x] **Phase 4A:** Cloud SQL Postgres 16 (Enterprise, db-f1-micro, connector enforcement, no authorized networks), IAM database user for the app's service account, migrations and seed through the Auth Proxy as the app, stopped between sessions ([notes](docs/phase-4a-cloud-sql.md))
- [x] **Phase 4B:** Secret Manager secrets mounted as files by the GKE add-on (app reads them via pydantic-settings), Workload Identity (the KSA acts as the app's Google SA), least-privilege node service account, Cloud SQL Auth Proxy as a native sidecar; in-cluster Postgres and Kubernetes Secrets retired ([notes](docs/phase-4b-secrets-identity.md))
- [x] **Phase 4C:** the app on GKE Autopilot against Cloud SQL: nodes on a least-privilege service account, Workload Identity verified from inside the pod, data survives pod replacement, a database outage takes the api out of rotation with zero restarts and it recovers on its own ([notes](docs/phase-4c-gke-cloud-sql.md))
- [x] **Phase 5:** everything from Phases 1–4 in Terraform without recreating anything: four layers (bootstrap, foundation, data, cluster) in a versioned GCS state bucket, 34 imports with zero diffs, a custom VPC with private services access, Cloud SQL on a private IP, a private Autopilot cluster created and destroyed per session, secret values kept out of state, drift-checked and audited ([runbook](docs/phase-5-terraform.md))
- [x] **Phase 5A:** Terraform bootstrap: layered layout (bootstrap, foundation, data, cluster), versioned and locked GCS state bucket with uniform access, public access prevention and three delete locks, its own state migrated into it; Terraform and the Google provider pinned, lock file for Mac and CI ([notes](docs/phase-5a-bootstrap.md), [pre-check](docs/phase-5-precheck.md))
- [x] **Phase 5B:** Terraform foundation, part 1: 30 hand-built resources (APIs, service accounts, additive IAM, secret containers, Artifact Registry with its cleanup policy) imported with zero recreation; delete protections; Editor removed from the Compute Engine default SA after a dependency check; secret values kept out of state ([notes](docs/phase-5b-foundation.md))
- [x] **Phase 5C:** Terraform foundation, part 2: custom-mode VPC, a us-east4 subnet with Pod and Service secondary ranges (VPC-native, sized for Autopilot) and Private Google Access, private services access (reserved range + peering to Google's service producer network) for Cloud SQL private IP, no allow rules of our own; protected against wrong-order destroys ([notes](docs/phase-5c-network.md))
- [x] **Phase 5D:** Terraform `data` layer: Cloud SQL `exit-ticket-db`, its database and IAM user imported with zero diffs after an on-demand backup; three delete locks; start/stop through an `activation_policy` variable that defaults to stopped; a private IP on the custom VPC via private services access alongside the proxy-only public IP; Mac path re-verified as the app ([notes](docs/phase-5d-cloud-sql.md))
- [x] **Phase 5E:** Terraform `cluster` layer: GKE Autopilot on the custom VPC with private nodes, no external control plane endpoint (kubectl through the IAM-authorized DNS endpoint), node SA, Workload Identity and the Secret Manager add-on; the Auth Proxy sidecars reach Cloud SQL over its private IP; pod-replacement and database-outage drills (stop/start through Terraform, zero restarts); created and destroyed in one session ([notes](docs/phase-5e-cluster.md))
- [x] **Phase 6:** analytics pipeline: every graded answer published after commit to Pub/Sub (Avro schema), written to BigQuery by a BigQuery subscription with a dead-letter topic, deduplicated by a deterministic `event_id`, reconciled against Cloud SQL (508 = 508), reporting views in Terraform and a private Data Studio report of mastery by standard; nothing billed by the hour ([runbook](docs/phase-6-pipeline.md))
- [x] **Phase 6A:** design: event contract, Avro schema validated against Pub/Sub, failure paths, privacy review, cost ([notes](docs/phase-6a-design.md))
- [x] **Phase 6B:** Terraform `analytics` layer: topic + schema, BigQuery subscription with DLQ, partitioned and clustered table with three delete locks, deduplicating view, least-privilege service agent grants ([notes](docs/phase-6b-analytics.md))
- [x] **Phase 6C:** publisher in the API: one client per process, publish after commit, failures logged not raised, no names in any event (pydantic `extra="forbid"` + contract test) ([notes](docs/phase-6c-publisher.md))
- [x] **Phase 6D:** the publisher on GKE via Workload Identity, end to end; four drills (missing topic, broken subscription, dead letter, duplicate); the random `event_id` flaw found and fixed ([notes](docs/phase-6d-gke-pipeline.md))
- [x] **Phase 6E:** test data cleaned out, unknown-key behaviour settled, synthetic history written to Cloud SQL and republished idempotently (a real 12-day gap repaired), the fix verified on GKE, reporting views with seed-generated labels and no names, Data Studio report and a scanned portfolio PDF ([notes](docs/phase-6e-dashboard.md))
- [x] **Phase 7:** CI/CD with Cloud Build: five triggers and four least-privilege identities, one per job; every PR tested before it can merge (required check, comment control for forks), every merge built once as `:SHORT_SHA` with provenance and deployed by digest when a session is running (green `SKIPPED` when not), and a daily read-only, state-aware drift check of all six Terraform layers; `terraform apply` never leaves your hands ([runbook](docs/phase-7-cicd.md), [design](docs/phase-7a-design.md))
- [x] **Phase 7B:** CI foundation: a `ci` Terraform layer with four least-privilege Cloud Build identities (the PR one can only write logs), the 2nd gen GitHub connection adopted into Terraform (token in a regional secret, setup through a temporary custom role), `pr-check` on every PR (tests against a throwaway Postgres, image builds without push, Terraform fmt/validate without credentials, comment control for forks), and a ruleset making it required on `main` ([notes](docs/phase-7b-ci.md), [design](docs/phase-7a-design.md))
- [x] **Phase 7C:** build and deploy: every merge builds both images as `:SHORT_SHA` with SLSA provenance and deploys that commit by digest through a kustomize overlay, if the cluster and Cloud SQL are up (else a green `SKIPPED`); `deploy-manual` replaces the session-start `kubectl` block; Cloud Build's default pool proven to reach the private cluster's DNS endpoint; two real-cloud problems (provenance API, a lookup that needed a new permission) fixed without widening any grant ([notes](docs/phase-7c-deploy.md))
- [x] **Phase 7D:** daily drift check: Cloud Scheduler → Pub/Sub → a Pub/Sub trigger plans all six layers as a read-only identity, expecting a destroyed cluster and a stopped database between sessions; its roles proven by impersonation before any build (three missing ones found, one scoped to a single connection), then the impersonation grant removed; green from Cloud Build, red on exactly one layer in a drift drill, green again after the revert ([notes](docs/phase-7d-drift.md))

## Roadmap

The original plan, and how the build actually went. Phases 3 and 4 built the GKE and Cloud SQL pieces by hand with gcloud first; the Terraform phase then turns them into code.

| Phase | What | ACE exam domain | Status |
|---|---|---|---|
| 0 | Tools, GitHub repo, folder structure | (foundation) | Done |
| 1 | GCP project, billing budget, IAM, gcloud, APIs | Setting up a cloud environment | Done |
| 2 | The app on the laptop (FastAPI + Postgres in Docker) | (app skills) | Done |
| 3 | Containers, Artifact Registry, GKE Autopilot, Kubernetes manifests, Ingress | Deploying and implementing | Done |
| 4 | Cloud SQL, Secret Manager, Workload Identity, least-privilege node SA (by hand) | Deploying and implementing | Done |
| 5 | Terraform: GCS state bucket, VPC, GKE Autopilot, Cloud SQL (private IP), service accounts, IAM | Planning and configuring | Done ([runbook](docs/phase-5-terraform.md)) |
| 6 | Pub/Sub → BigQuery pipeline, Looker Studio (now Data Studio) dashboard (optional: live teacher dashboard via Server-Sent Events) | Deploying data solutions | Done ([runbook](docs/phase-6-pipeline.md)); the SSE option was not built |
| 7 | Cloud Build trigger: push to GitHub → auto-deploy | Ensuring successful operation | Done ([runbook](docs/phase-7-cicd.md)); plus PR checks and a daily drift check |
| 8 | Monitoring, alerts, logging, least-privilege IAM review, final teardown | Access, security, operations | |
