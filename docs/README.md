# Docs: how they're organized

Every phase has **one phase page**: start there. Bigger phases also have **part docs** (the full story of each
session) and sometimes **planning docs** (written before any code). The phase page always lists its parts in the same
table, so you never have to guess what belongs to what.

## The three kinds of doc

| Kind | File name | What it holds | Which phases |
|---|---|---|---|
| **Phase page** | `phase-N-<topic>.md` | What the phase built, a table of its parts, how to operate it now, costs, teardown, open items | **Every phase** |
| **Part doc** | `phase-N<letter>-<topic>.md` | One session or step: concepts, what was run, what was verified, lessons, ACE notes | Phases big enough to split (2–7; Phase 2's two parts live inside its page) |
| **Planning doc** | `phase-N-precheck.md`, or the first lettered part as a design (`phase-6a-design.md`, `phase-7a-design.md`) | A verified starting state, options and decisions, or a design | Phases that changed live infrastructure in a new way (4, 5, 6, 7) |

**Why the planning docs don't all look the same.** The habit grew as the project did. Phase 4 put its design inside
its phase page. Phase 5 added a separate **pre-check** (a read-only check of everything that existed, before importing
it into Terraform). Phase 6 wrote its design as part **6A**. Phase 7 did both: a pre-check, then a design as **7A**.
The files keep their names so that links in PRs and commits still work; each phase page's parts table shows where its
planning lives.

## Every phase at a glance

| Phase | Phase page (start here) | Planning | Parts |
|---|---|---|---|
| 0 | [README](../README.md) (repo setup, CLAUDE.md) | — | — |
| 1 | [GCP foundations](phase-1-foundations.md) | — | — (single doc) |
| 2 | [The application](phase-2-local-app.md) | — | 2A, 2B (inside the page) |
| 3 | [Containers, Artifact Registry, GKE](phase-3-containers-gke.md) | — | [3A](phase-3a-containers.md) · [3B](phase-3b-artifact-registry.md) · [3C](phase-3c-gke.md) |
| 4 | [Cloud SQL, Secret Manager, Workload Identity](phase-4-cloud-sql.md) | Design, inside the page | [4A](phase-4a-cloud-sql.md) · [4B](phase-4b-secrets-identity.md) · [4C](phase-4c-gke-cloud-sql.md) |
| 5 | [Terraform runbook](phase-5-terraform.md) | [Pre-check](phase-5-precheck.md) | [5A](phase-5a-bootstrap.md) · [5B](phase-5b-foundation.md) · [5C](phase-5c-network.md) · [5D](phase-5d-cloud-sql.md) · [5E](phase-5e-cluster.md) |
| 6 | [Analytics pipeline](phase-6-pipeline.md) | [6A design](phase-6a-design.md) | [6B](phase-6b-analytics.md) · [6C](phase-6c-publisher.md) · [6D](phase-6d-gke-pipeline.md) · [6E](phase-6e-dashboard.md) |
| 7 | [CI/CD with Cloud Build](phase-7-cicd.md) | [Pre-check](phase-7-precheck.md) · [7A design](phase-7a-design.md) | [7B](phase-7b-ci.md) · [7C](phase-7c-deploy.md) · [7D](phase-7d-drift.md) |
| 8 | (in progress) | [8A plan, with the pre-check](phase-8a-plan.md) | [8B](phase-8b-monitoring-access.md) |

**Where to look for what:**
- *Running a session* (start, end, verify): [phase-5-terraform.md §4–6](phase-5-terraform.md#4-starting-a-session),
  plus the "Session additions" in the [Phase 6](phase-6-pipeline.md#session-additions) and
  [Phase 7](phase-7-cicd.md#session-additions) pages.
- *End-of-project teardown*: [phase-5-terraform.md §9](phase-5-terraform.md#9-end-of-project-teardown).
- *Open items for Phase 8*: the last section of the Phase 3, 6 and 7 pages, "Known gaps" in the Phase 4 and 5 pages,
  and "Known limitations" in the Phase 2 page.
- *ACE exam notes*: the end of every part doc and of the Phase 1, 2, 4 and 5 pages.

## From Phase 8 on

New phases follow one pattern: a **pre-check** (`phase-N-precheck.md`) if the phase touches live infrastructure, a
design as part **A** if there are real choices to make, lettered parts for the sessions, and the **phase page**
written last, with the standard parts table.
