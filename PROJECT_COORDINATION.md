# Afkar School Management — Team Coordination

> This file is the operational source of truth for parallel engineering work. Update it whenever a task is assigned, started, blocked, reviewed, or merged.

## 1. Leadership and roles

- **Engineering lead / integrator:** the primary project ChatGPT conversation. Owns architecture, roadmap, task breakdown, cross-PR review, integration decisions, and final merge recommendations.
- **Contributor A — backend/data:** database design, Supabase SQL migrations, RLS/RPC security, sync infrastructure, CI and integration tests.
- **Contributor B — Flutter/client:** Flutter architecture, UI/UX, routing, state management, local persistence integration, and client tests.
- **Repository owner:** the user. Retains repository administration and makes final merge/deployment decisions.

Contributor labels are role slots, not GitHub usernames. Record the actual GitHub username and ChatGPT account label here once the user supplies them.

## 2. Non-negotiable workflow

1. `main` is the only integration branch. Never commit directly to `main`.
2. Every task must have a written scope, acceptance criteria, owner, branch name, and explicit file/path ownership before implementation.
3. Use one branch per task: `work/<area>-<short-task>` or `fix/<area>-<short-task>`.
4. Every change enters through a Pull Request targeting `main`. No direct pushes to another contributor's branch.
5. Keep PRs small and cohesive. A PR must explain purpose, changed areas, tests run, risks, and deployment implications.
6. Do not begin a task that overlaps files or database objects currently owned by another active task. Ask the engineering lead to resolve overlap first.
7. Before starting, fetch the latest `main`, inspect open PRs and this file, and confirm that the task is not already completed or in progress.
8. Do not merge your own PR. The engineering lead reviews code, tests, security, migrations, and cross-PR interactions; the repository owner performs the final merge unless they explicitly delegate it.
9. Never rewrite shared branches or force-push. If a branch is stale, coordinate a safe update with the engineering lead.
10. Report blockers and discoveries in the PR conversation and update this file through a separate coordination PR when necessary.

## 3. Database and security controls

- Supabase hosted migrations and Edge Function deployments are prohibited unless the repository owner explicitly authorizes the specific deployment.
- Never commit credentials, access tokens, `service_role` keys, or production secrets. Never put privileged secrets in Flutter.
- Every schema change requires a migration review, least-privilege grants, RLS review, relevant integration tests, and rollback/deployment notes.
- Only one active task may own migrations at a time. Contributors must not create competing migration numbers or edit the same migration.
- Preserve offline-first boundaries: local SQLite/Drift is the client data store and queue; remote sync adapters must be explicit, retry-safe, and idempotent.

## 4. Pull Request quality gate

A PR is not ready to merge until:
- its diff is reviewed for scope and unintended changes;
- formatting, static analysis, unit/widget tests, and applicable database security tests pass;
- generated files and lockfiles are consistent;
- no unresolved merge conflict or overlapping active work remains;
- deployment steps and any manual actions are clearly documented.

A green workflow is necessary but not sufficient; the engineering lead must review the diff.

## 5. Current project status (verified 2026-12-16)

### Integrated
- Phases 1–5 are recorded as merged in the project history.
- Phase 6 is integrated through **PR #7**, merge commit `15ac89d28f4aec48f7466bf829675ece724c40b4`.
- Migration 006 and invitation Edge Function source are repository code only; they have **not** been deployed to hosted Supabase.

### Open / requires attention
- **PR #8 — Phase 7 local offline sync queue foundation** (`phase-7/offline-data-foundation`): open, not merged. The observed GitHub Actions run `49646756016` failed at `dart format --output=none --set-exit-if-changed lib test`; the formatter reported 14 existing/new files would change. Analysis and tests were skipped. Reformat and rerun the full workflow before merge.
- **PR #6 — old Phase 6 implementation**: open but superseded by merged PR #7. Do not continue its implementation or merge it. Engineering lead should close it as superseded after confirming the repository owner agrees.

### Current architectural boundaries
- Flutter client with Supabase Auth/PostgreSQL and Drift/SQLite local storage.
- Offline-first is a requirement; local queue infrastructure is not yet a complete remote sync engine.
- Do not invent or distribute a default email/password. Authentication requires a real Supabase Auth user; hosted bootstrap has not been deployed.
- No hosted Supabase migrations or Edge Functions have been deployed.

## 6. Initial work allocation

Until the user supplies the two contributors' GitHub usernames and confirms they have accepted repository access, use these role slots:

- **Contributor A (backend/data):** no new implementation task yet. First review the current migrations 001–006 and produce a read-only security/deployment checklist. Do not edit migrations or deploy anything.
- **Contributor B (Flutter/client):** no new implementation task yet. First inventory Flutter screens, routes, providers, and local database usage; produce a read-only UI/client integration map. Do not edit files.
- **Engineering lead:** resolve PR #8 formatting failure, reconcile the superseded PR #6, review both inventories, and then assign non-overlapping implementation tasks.

These initial inventories are deliberately read-only so both contributors can start without conflicts.

## 7. Contributor handoff template

Every contributor must include this in their first report:

- ChatGPT account label and GitHub username:
- Task assigned:
- Branch:
- Files/directories owned:
- Files/directories explicitly out of scope:
- Existing work/PRs inspected:
- Acceptance criteria:
- Tests to run:
- Blockers or architecture questions:

## 8. Communication rule

The repository and its PRs are the shared engineering record. ChatGPT conversation memory is not shared across accounts. Contributors must read this file and the exact assigned PR/task before acting. They must not assume that another account's conversation, conclusions, or unmerged work is visible to them.
