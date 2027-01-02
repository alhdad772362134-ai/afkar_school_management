# Afkar School Management — Team Coordination

> Operational source of truth for engineering ownership, task status, integration, and deployment boundaries. Update this file whenever work is assigned, started, blocked, reviewed, or merged.

## 1. Leadership and roles

- **Engineering lead / integrator:** owns architecture, roadmap, task breakdown, cross-PR review, and integration recommendations.
- **Contributor A — backend/data:** database design, Supabase SQL migrations, RLS/RPC security, sync infrastructure, CI, and integration tests.
- **Contributor B — Flutter/client:** Flutter architecture, UI/UX, routing, state management, local persistence, and client tests.
- **Repository owner:** retains repository administration and final merge/deployment decisions unless explicitly delegated.

Contributor labels are role slots, not GitHub usernames. Record actual GitHub usernames only when confirmed by the repository owner.

## 2. Non-negotiable workflow

1. `main` is the only integration branch. Never commit directly to `main`.
2. Every task has a written scope, acceptance criteria, owner, branch, and explicit file/path ownership.
3. Use one branch per task: `work/<area>-<short-task>` or `fix/<area>-<short-task>`.
4. Every change enters through a PR targeting `main`. No direct pushes to another contributor's branch.
5. Keep PRs cohesive and document purpose, changed areas, tests, risks, and deployment implications.
6. Do not overlap files or database objects owned by another active task.
7. Before starting, inspect latest `main`, open PRs, open issues, and this file.
8. Do not merge your own PR. The engineering lead reviews; the repository owner makes the final merge decision unless explicitly delegated.
9. Never rewrite shared branches or force-push.
10. Record blockers and discoveries in the relevant PR/issue.

## 3. Database and security controls

- Hosted Supabase migrations and Edge Function deployments are prohibited unless the repository owner explicitly authorizes the specific deployment.
- Never commit credentials, access tokens, `service_role` keys, or production secrets. Never put privileged secrets in Flutter.
- Every schema change requires migration review, least-privilege grants, RLS review, integration tests, and deployment/rollback notes.
- Only one active task may own migrations at a time.
- Preserve offline-first boundaries: Drift/SQLite is the local store and queue; remote sync adapters must be explicit, retry-safe, and idempotent.
- Designing or testing an adapter against fakes/local emulators does not authorize connecting to the hosted Supabase project.

## 4. Pull Request quality gate

A PR is not ready to merge until its diff is reviewed, formatting/static analysis/tests pass, generated files and lockfiles are consistent, conflicts and overlapping work are resolved, and deployment/manual actions are documented.

A green workflow is necessary but not sufficient; it does not prove end-to-end behavior on a physical Android device or against a hosted Supabase project.

## 5. Current project status (verified 2027-01-02)

### Integrated into main

The following milestones are recorded as integrated in repository history:

- Phases 1–5: foundational project/backend work recorded in earlier project history.
- **PR #7** — membership/invitation backend, migration 006 and Edge Function source.
- **PR #8** — local offline sync queue foundation.
- **PR #12** — Flutter login and organization/branch context flow.
- **PR #17** — post-login context/session hardening.
- **PR #18** — Supabase migration documentation for migrations 001–008 and bootstrap permission-snapshot regression test.
- **PR #19–#23** — Flutter login, authentication redirect, context selection, validation, and testability improvements.
- **PR #24–#27** — follow-up work completing the Issue #14 authentication, organization/branch context, authorization, routing, and lifecycle acceptance scope.
- **PR #28** — recovery of abandoned `SYNCING` queue claims to `PENDING`, preserving operation identity and retry metadata.
- **PR #29** — initial `SyncWorker` implementation and worker tests.
- **PR #30** — lifecycle/connectivity coordinator integration and tests.
- **PR #31** — refreshed coordination document (the current status below supersedes its historical snapshot).
- **PR #32** — tenant-scoped remote adapter contract and contract tests.
- **PR #33** — fake atomic idempotency/deduplication protocol and ambiguous-response replay tests.
- **PR #34** — successive outbox batch draining, coalesced triggers, and worker reliability tests.
- **PR #35** — additional worker reliability coverage for concurrent local claims and connectivity recovery.
- **PR #36** — lifecycle disposal-during-initialization race fix and regression test.
- **PR #37** — local durable capped exponential retry backoff and due-time filtering.

**Current main head:** PR #38 was merged with commit `fca60da44a4e7e7c36cb34badd9d29a216249f09`. PR #35–#38 passed Flutter quality CI before merge. PR #36 prevents lifecycle startup from attaching connectivity observers after disposal during worker initialization. PR #37 adds the local Drift schema v2 retry schedule and capped exponential backoff. PR #38 adds an in-process one-shot timer to wake due retries; it does not promise background execution after OS process termination. CI is not physical-device acceptance or proof of hosted Supabase connectivity/deployment.

**Issue #14:** closed. Its login/context acceptance work was completed through the merged PR sequence #19–#27. Do not reopen or treat it as outstanding without new evidence.

### Current implementation boundaries

- Flutter currently provides authentication, organization/branch context selection, and a context-gated dashboard. It is not yet the full school administration product.
- Drift database schema version 2 on current `main` contains local organization/branch snapshots, the sync queue, and a local `sync_queue_retry_schedule` side table for durable retry deadlines. Feature-specific academic/student tables and repositories are not yet implemented.
- The sync queue supports atomic local operation/outbox transactions, claiming, status transitions, retry accounting, and recovery of abandoned `SYNCING` claims.
- `SyncWorker` processes local queue batches through the `RemoteSyncAdapter` interface, records remote-apply failures, and prevents overlapping batch execution within one worker instance.
- `SyncLifecycleCoordinator` starts the worker after initialization and requests processing when the app is resumed and connectivity is available. It disposes its connectivity subscription and lifecycle observer.
- The production remote adapter provider remains unset/null by default; therefore a concrete Supabase remote sync adapter and end-to-end remote sync path are **not implemented**.
- The current worker/coordinator tests do not establish cross-device or multi-worker serialization, server-side deduplication, or end-to-end idempotency.
- Supabase migrations 001–008, SQL tests, and Edge Function source are repository artifacts. Their presence does not prove they are deployed to the hosted Supabase project.
- The application entry point attempts Supabase client initialization through the existing configuration, but this must not be confused with an implemented/activated remote sync adapter.
- No hosted Supabase deployment, SQL execution, migration application, or remote sync activation is authorized by this status document.
- Authentication requires a real Supabase Auth user. Never invent or distribute a default email/password.

### Remote Sync Worker — outstanding acceptance criteria

Do **not** declare the Remote Sync Worker complete until all of the following are implemented and tested:

1. A concrete remote adapter with explicit mapping/validation for supported queue operations and safe handling of unsupported operations.
2. A stable idempotency key per queued operation, retained unchanged across retries and redelivery.
3. A server-side deduplication contract that atomically records/recognizes processed operation keys and prevents duplicate side effects. Client-side checks alone are insufficient.
4. Tests for duplicate delivery, response loss after remote commit, retry after transient/permanent failures, and local completion-persistence failure.
5. Tests for network loss/recovery, concurrent worker attempts, abandoned claims, and reliable draining of multiple batches without losing wake-up requests.
6. Defined authorization and tenant/organization/branch scoping; no privileged service-role credential in the client.
7. A reviewed deployment/migration plan and rollback notes for any server-side component. Hosted changes remain prohibited until separately authorized by the repository owner.

### Step 4 reliability work (in progress)

- PR #34 is integrated: successive batch draining, coalesced triggers, and failed-batch stop behavior.
- PR #35 added regression coverage for network interruption followed by connectivity-triggered recovery, and concurrent atomic queue claims by separate claim callers. PR #36 fixed disposal during worker initialization.
- Existing tests already cover local completion-persistence failure and startup recovery of abandoned claims.
- PR #37 is integrated: local Drift schema v2 stores `sync_queue_retry_schedule` deadlines keyed by stable queue ID; claims filter out not-yet-due operations and use capped exponential delays. The change is local SQLite only; hosted Supabase schema is untouched.
- PR #38 is integrated: the coordinator queries the earliest persisted retry deadline after each sync run and schedules an in-process one-shot wake-up. The timer is cancelled while offline, backgrounded, or disposed; persisted deadlines remain authoritative across process restarts. This is a process-local wake-up, not a background execution guarantee after the OS terminates the app.
- Follow-up test coverage is being added for timer cancellation and rescheduling across offline/online, paused/resumed, and disposal transitions.
- The queue-claim test proves serialized local claim transactions in the current Drift test database, not multi-process coordination across independent database connections.

## 6. Approved roadmap and sequencing

Execute these steps in order. Each implementation step must use its own focused branch and PR targeting `main`; the repository owner must explicitly approve every merge.

1. **Refresh this coordination document.** Keep the verified repository status, boundaries, outstanding sync acceptance criteria, and roadmap accurate.
2. **Specify the Remote Adapter contract.** Define operation envelope, stable operation identity, supported actions, validation, tenant scope, error taxonomy, retry semantics, and adapter interface. Use fakes/contract tests; no hosted connection.
3. **Specify and prove idempotency/deduplication.** Define the server-side atomic deduplication protocol and test duplicate requests and ambiguous/lost responses using a local test implementation or controlled fake. Do not run hosted SQL or migrations.
4. **Complete sync reliability tests and worker behavior.** Cover network interruptions, retry/backoff policy, duplicate delivery, local persistence failure, concurrent workers, crash recovery, and draining successive batches.
5. **Implement the concrete Supabase remote adapter in an inactive-by-default state.** Keep credentials out of source control and do not activate hosted calls. Validate through fakes/local test infrastructure.
6. **Review and close the Remote Sync Worker milestone.** Verify every acceptance criterion above, CI, security boundaries, and deployment plan. Request separate explicit authorization before any hosted Supabase connection, SQL, or migration.
7. **Build the academic hierarchy.** Only after Remote Sync Worker acceptance: academic years, stages/levels, grades/classes, and sections, with tenant scoping, local persistence, and tests.
8. **Build student records and enrollment.** Start only after the academic hierarchy is stable; include enrollment lifecycle and its authorization/data-integrity tests.

Backend schema work and Flutter UI work must be assigned as separate, non-overlapping tasks with explicit file/migration ownership. Do not start academic/student implementation ahead of step 6, and do not start student enrollment before the academic hierarchy exists.

## 7. Contributor handoff template

- ChatGPT account label and GitHub username:
- Task assigned:
- Branch:
- Files/directories owned:
- Explicitly out of scope:
- Existing work/PRs inspected:
- Acceptance criteria:
- Tests:
- Blockers/architecture questions:

## 8. Communication rule

GitHub issues, PRs, and this document are the shared engineering record. ChatGPT conversation memory is not shared across accounts. Contributors must read the exact assigned task and current repository state before acting.
