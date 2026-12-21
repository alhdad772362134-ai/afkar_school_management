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

## 4. Pull Request quality gate

A PR is not ready to merge until its diff is reviewed, formatting/static analysis/tests pass, generated files and lockfiles are consistent, conflicts and overlapping work are resolved, and deployment/manual actions are documented.

A green workflow is necessary but not sufficient; it does not prove end-to-end behavior on a physical Android device or against a hosted Supabase project.

## 5. Current project status (verified 2026-12-21)

### Integrated into main

- Phases 1–5 are recorded as merged in project history.
- **PR #7** — Phase 6 membership/invitation backend, migration 006 and Edge Function source.
- **PR #8** — Phase 7 local offline sync queue foundation.
- **PR #12** — Flutter login and organization/branch context flow.
- **PR #17** — post-login context/session hardening.
- **PR #18** — Supabase migration documentation for migrations 001–008 and bootstrap permission-snapshot regression test.
- **PR #10** — Flutter client architecture follow-up documentation.
- **PR #19** — initial setup copy and no-membership/branch-selection widget coverage.
- **PR #20** — authentication redirect policy and unit tests.
- **PR #21** — clear stale active school context when re-entering context selection.
- **PR #22** — login form required-field validation test.
- **PR #23** — injectable authentication repository and login/logout widget-flow tests.

Current `main` head: `fe7706a2d01cfff4ac0a7bed1f9168c4336be8b7` (PR #23). The post-merge Flutter quality workflow completed successfully on this exact commit: format, analyze, and test. This is CI evidence only; it is not physical-device acceptance or proof of hosted Supabase deployment.

### Open / requires attention

- **PR #9 — this coordination document:** documentation-only. This branch is refreshed from the current main baseline and records the current status. It is intentionally not merged pending repository-owner review.
- **Issue #14 — Flutter login/context completion:** remains open. Merged PRs #19–#23 materially improve coverage, but the final acceptance audit found remaining gaps:
  - The login/logout widget tests use a separate test GoRouter, not the production `routerProvider`; production redirect behavior is covered only by unit tests for `resolveAuthRedirect`.
  - Membership/branch selection tests cover a single membership and one branch; add multi-membership switching and branch-scoped membership cases.
  - The repository maps active membership rows to organization/branch data, but the screen's selection action still reads `SupabaseConfig.client.auth.currentUser!` directly. A fully injectable context/auth boundary is needed for isolated widget testing and to avoid an unguarded null assertion.
  - The dashboard route validates that the selected context belongs to the current user, but does not re-fetch/revalidate membership status or branch validity after server-side membership/branch changes while the app remains open. Define and test the required invalidation/revalidation behavior.
  - Verify the no-membership/bootstrap path and stale-context clearing in an integrated production-router test. Current no-membership copy and isolated widget tests exist.
- **PR #6 — old Phase 6 implementation:** superseded by PR #7 and intentionally not to be merged. Its older migration 006 and related implementation must not be reintroduced.

### Current implementation boundaries

- Flutter currently has login, organization/branch context selection, and a context-gated dashboard. It is not yet the full school administration product.
- Drift database schema version 1 contains local organization/branch snapshots and the sync queue; feature-specific academic/student tables and repositories are not yet implemented.
- The local sync queue supports atomic local operation/outbox transactions and queue state transitions. A complete background worker, remote adapters, idempotent server protocol, and robust crash recovery remain future work.
- The active organization/branch selection is held in app state; durable restoration and live permission/membership revalidation remain follow-ups.
- Supabase migrations 001–008, SQL tests, and Edge Function source are repository artifacts. No hosted Supabase deployment is confirmed or authorized by this document.
- Authentication requires a real Supabase Auth user. Never invent or distribute a default email/password.

## 6. Work allocation and sequencing

1. Finish the Issue #14 Flutter acceptance audit and remaining integrated tests/context invalidation without changing hosted services.
2. Complete and review the client session/context/permission foundation and define the offline sync worker boundary.
3. Implement the academic structure (academic years, stages/levels, grades/classes, and sections) only after the client foundation is accepted.
4. Implement student records and enrollment after the academic structure is stable.

Backend schema work and Flutter UI work must be assigned as separate, non-overlapping tasks with explicit file/migration ownership. Do not start student enrollment before the academic hierarchy exists.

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
