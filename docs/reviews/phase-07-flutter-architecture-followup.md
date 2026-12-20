# Phase 7 Flutter Client Architecture Follow-up

**Status:** Architecture proposal — documentation only  
**Baseline:** `main` at `90249c79ed6cd689da52e30ed3f9d0cb73609ba2`  
**Related work:** PR #8 (`phase-7/offline-data-foundation`)  
**Scope:** Establish the client foundation before implementing feature modules. This document does not authorize Flutter code changes, Drift migrations, Supabase migrations, or hosted deployments.

## 1. Executive decision

Build a single authenticated client session pipeline and make every feature depend on its resolved context:

1. Supabase Auth establishes the authenticated user identity.
2. A session bootstrap repository loads the user's profile and all active memberships visible under RLS.
3. The user selects an active organization and branch from those memberships (or the client restores a previously selected valid context).
4. A context resolver derives the effective permission set for that exact organization/branch scope.
5. GoRouter admits a route only after authentication, context resolution, and the route's required permission have been checked.
6. Feature repositories read and write local Drift data. Mutations and their outbox records commit atomically.
7. A future sync worker claims outbox records and sends them through explicit idempotent remote adapters. The worker is not part of the current queue foundation.

**Security invariant:** local context, cached permissions, hidden navigation items, and route guards are user-experience controls, not authorization boundaries. Supabase RLS and guarded RPCs remain authoritative for every remote read/write.

## 2. Current baseline and constraints

Verified in the repository at the baseline commit:

- Flutter currently has Login and Dashboard only. GoRouter has `/` and `/login`; it redirects based on whether a Supabase session exists, not on membership, context, or permissions.
- Riverpod is installed. Existing providers cover the router, database, auth repository/auth stream/current user, and a dashboard-local theme provider. There is no session bootstrap, active-context, or permission provider yet.
- Drift `AppDatabase` is schema version 1 and currently declares `LocalOrganizations`, `LocalBranches`, and `SyncQueueTable`. The first two are local lookup/context snapshots; there are not yet feature entity tables or feature repositories.
- `performOperationWithSync()` already provides the intended transaction boundary: local mutation plus queue insertion in one Drift transaction.
- Supabase schema migrations define `profiles`, `organizations`, `branches`, `roles`, `permissions`, `role_permissions`, and `memberships`. A membership with `branch_id IS NULL` has organization-wide scope; a non-null branch is branch-scoped.
- Migration 005 defines the permission catalog, scoped `user_has_permission(code, organization_id, branch_id)`, and guarded RBAC RPCs. Migration 006 adds invitation/membership lifecycle RPCs and audit events; migration 007 protects the last active organization-wide administrator across role/status changes; migration 008 freezes the initial administrator's grants to an explicit reviewed permission snapshot so future catalog additions are not silently granted. Migrations and Edge Function source are repository code only; hosted deployment is not confirmed and must not be assumed.
- PR #8 is merged into `main` (merge commit `90249c79ed6cd689da52e30ed3f9d0cb73609ba2`) and supplies `SyncQueueRepository` with atomic claiming, completion, retry, and failure transitions. It still does not implement crash recovery, a worker, remote adapters, or server-side idempotency.

### Existing gaps this plan addresses

- No canonical active organization/branch context.
- No complete profile + memberships + role permissions bootstrap.
- No permission-aware route metadata or centralized redirect policy.
- No feature repository convention connecting Drift to screens.
- A queue row left in `SYNCING` can remain stranded after process death.
- A retry after an ambiguous network failure can duplicate a remote effect unless the remote operation is idempotent.

## 3. Target client structure

Keep the existing feature-first layout and introduce shared session/context/data boundaries. Names below are proposed targets, not files that currently exist.

```text
lib/
  core/
    auth/
      session_bootstrap_repository.dart
      session_state.dart
    context/
      active_context.dart
      context_repository.dart
      context_controller.dart
    permissions/
      permission_set.dart
      permission_policy.dart
    router/
      app_router.dart
      route_access.dart
    database/
      app_database.dart
      repositories/
        local_organization_repository.dart
        local_branch_repository.dart
    sync/
      sync_queue_repository.dart       # already integrated by PR #8
      sync_recovery_service.dart       # recovery policy; coordinate ownership
      sync_contracts.dart              # stable queue/adapter contract
  features/
    auth/
      data/auth_repository.dart
      presentation/
    session/
      presentation/context_gate_screen.dart
      presentation/organization_branch_picker.dart
    dashboard/
    <feature>/
      data/<feature>_repository.dart
      domain/
      presentation/
```

Avoid a parallel global state framework. Riverpod remains the composition and state layer. Repositories own I/O; controllers/notifiers own user-driven state transitions; widgets render state and dispatch intents.

## 4. Authenticated session bootstrap

### 4.1 State model

Use an explicit, sealed/typed state model rather than nullable fields whose combinations are ambiguous:

- `unauthenticated`: no valid Supabase session.
- `loading`: identity exists; profile/memberships/context are being resolved.
- `profileIncomplete`: authenticated user has no readable/valid profile; show a recoverable setup/error state, not Dashboard.
- `noActiveMembership`: profile exists but no active membership is available; show a clear access/request-invitation state.
- `selectingContext`: multiple valid organization/branch choices exist and no valid saved choice exists.
- `ready`: profile, membership, active context, and scoped permissions are resolved.
- `recoverableError`: bootstrap failed due to network/server failure; preserve safe local data but do not invent authorization or grant access.
- `sessionExpired`: clear session-scoped in-memory state and return to login.

### 4.2 Bootstrap sequence

On app start and every Auth state change:

1. Read Supabase `currentSession/currentUser`; do not trust an old in-memory user object after sign-out or account change.
2. Fetch `profiles` for `auth.uid()` and validate that it is active and belongs to the expected authenticated identity.
3. Fetch all active `memberships` for that user, joining the related organization, optional branch, role, `role_permissions`, and `permissions` where permitted by current RLS. Deduplicate permission codes.
4. Discard inactive organizations, inactive branches, and inactive memberships. Treat malformed references as an error, not as broad access.
5. Resolve the saved context only if its membership is still active and it matches the current user. Otherwise choose the sole available context automatically or require explicit selection.
6. Build a permission snapshot for the selected scope and publish the single `ready` session state.
7. On refresh/token change, membership invalidation, or context change, re-run the relevant resolution and invalidate protected route decisions.

Keep profile and membership loading in a `SessionBootstrapRepository`; keep active-context selection in a separate `ContextRepository`. Do not place Supabase query code in screens or route redirect callbacks.

### 4.3 Multiple memberships and branch scope

A user may have more than one membership. The context picker should list only active memberships the user can actually use.

Canonical scope rules:

- For a membership with `branch_id = null`, the default active context is **organization scope**: `organization_id` is set and `branch_id` is null. The client must not silently choose a branch on the user's behalf.
- A branch-only module must declare that it requires branch scope. If the active context is organization scope, route to the branch picker and do not load or mutate branch data until the user explicitly selects an active branch belonging to that organization. The organization-wide membership may authorize that explicit branch selection, but it does not make the module's missing branch context implicit.
- When the user explicitly selects a branch under an organization-wide membership, retain the same membership ID and derive permissions for the selected branch scope. A branch-specific membership remains fixed to its assigned branch and can never be promoted to organization scope.
- If the user has both organization-wide and branch-specific memberships, the selected membership is authoritative for that context. Do not silently union permissions across memberships. The context picker must make the membership/scope choice explicit where the choices differ.
- Persist only the selected `organization_id`, nullable `branch_id`, and `membership_id` as a preference. Revalidate all three against freshly loaded active memberships at each bootstrap. A locally stored selection is not proof of authorization.
- Context switching is an explicit state transition: pause context-bound work, validate the target membership and scope, update the active context atomically, rebuild permissions, invalidate context-scoped providers/caches, then resume only eligible work.

## 5. Profile, memberships, and permissions

### 5.1 Data ownership

Supabase remains the authority for identity, profile, membership, roles, and permissions. The client may cache a read-only snapshot for offline presentation, but must not edit authorization records directly.

Suggested client models:

- `UserProfile`: `id`, `fullName`, `email`, `phone`, `avatarUrl`, `isActive`.
- `MembershipContext`: `membershipId`, `userId`, `organizationId`, optional `branchId`, `roleId`, `roleName`, `isActive`.
- `ActiveContext`: `userId`, `membershipId`, `organizationId`, optional `branchId`, `scope` (organization or branch).
- `PermissionSet`: immutable set of permission codes, bound to `userId + membershipId + organizationId + branchId` and a refresh/version timestamp.

Do not treat role display names as authorization keys. Use stable permission codes such as `students.view`, `attendance.record`, or `finance.transactions.approve`.

### 5.2 Permission evaluation

Create one `PermissionPolicy` API used by routes, navigation, and feature actions:

- `has(code, activeContext)`
- `hasAny(codes, activeContext)`
- `hasAll(codes, activeContext)`

The policy must fail closed when the session/context is loading, absent, stale, or mismatched. Avoid wildcard rules inferred from role names (for example, “admin”); only explicit permission codes grant access.

The database function `user_has_permission(code, organization_id, branch_id)` is the server-side authority. Client-side permission snapshots are for fast UI decisions and offline UX only. Every remote query/mutation must still be protected by RLS or a reviewed RPC. A denied server response must invalidate/refresh the local snapshot and must not be bypassed by cached permission state.

### 5.3 Offline authorization policy

The default policy is **offline read-only, never offline authorization**:

- While the last verified Supabase session is still locally valid, the client may show previously cached profile/context data and cached screens in read-only mode. No permission-sensitive remote request is considered authorized merely because a permission snapshot is cached.
- If the access session expires and cannot be refreshed because the device is offline, lock protected screens/actions and require successful reauthentication/refresh before further access to protected data. Do not introduce an implicit offline grace period. Any future grace period must be an explicit security/product decision with a bounded duration and local-device threat assessment.
- Do not create new protected/syncable writes after the session has expired or while membership/permission freshness cannot be established. Non-sensitive local preferences may still be changed.
- A write already committed locally to the outbox before a later membership/permission revocation is **not silently deleted and is not automatically retried**. When the server definitively rejects it for authorization, retain the queue row and payload for inspection, mark it as authorization-blocked/terminal (represented by `FAILED` plus a stable authorization error code until a dedicated review state is approved), and surface it for user/admin review. Do not increment transient-network retry loops for a definitive authorization denial.
- A blocked operation may be retried only after a fresh authenticated bootstrap proves the required membership/permission is restored and the user explicitly confirms retry. Reuse the original operation ID. If permission is not restored, keep it blocked; never bypass server authorization or silently discard it.
- If the remote outcome is ambiguous (timeout/disconnect after sending), do not classify it as authorization denied. Retry the same operation ID after connectivity returns; the server idempotency contract resolves duplicate delivery.
- On reconnect, refresh auth, profile, memberships, and scoped permissions before resuming protected mutations or sending queued operations. The server must independently revalidate current membership and authorization at delivery time.

## 6. Permission-aware routing

Replace the current two-condition auth redirect with a single redirect policy based on the session state and route metadata.

Each protected route declares one or more required permission codes (and whether it needs an organization or branch context). The router should evaluate in this order:

1. Authenticated? If not, redirect to `/login`, preserving a safe internal return location.
2. Bootstrap complete? If not, route to a neutral loading/bootstrap page.
3. Profile valid and active? If not, route to the profile/access recovery page.
4. Active membership/context available? If not, route to context selection or no-membership page.
5. Required permission present for the active scope? If not, route to `/forbidden`.
6. Otherwise allow the route.

Public routes (`/login`, invitation acceptance if/when implemented, recovery pages) must be explicitly allowlisted. Avoid redirect loops by ensuring gate/forbidden routes are not protected by the same permission rule that sent the user there.

Suggested route metadata:

- `requiresAuth`
- `requiresContext`
- `requiredPermissions` (all-of by default; allow explicit any-of only where justified)
- `scope` (organization, branch, or either)

Navigation visibility should use the same policy but is not a security boundary. Deep links, restored routes, and direct URL entry must pass through the router guard. Re-evaluate after sign-out, account switch, context switch, membership change, and permission refresh.

## 7. Drift repository boundary

### 7.1 Repository contract

Screens and feature controllers must never query Drift tables directly. Each feature receives a repository interface/provider and uses it for local reads and writes.

For each feature, the repository should expose intent-level methods, e.g. `watchStudents(context)`, `getStudent(id, context)`, `saveStudent(draft, context)`, rather than leaking Drift generated row types into the UI.

Recommended flow:

```text
Widget
  -> Riverpod controller/notifier
    -> FeatureRepository
      -> Drift DAO/local queries
      -> Outbox/SyncQueueRepository
      -> (future) RemoteAdapter via SyncWorker only
```

### 7.2 Local data isolation

Every organization-owned local entity must carry `organizationId`; every branch-owned entity must carry `organizationId + branchId` (nullable only where the domain explicitly supports organization-wide records). Add indexes and composite uniqueness constraints for common scoped lookups.

Every repository query must require an explicit `ActiveContext` or a typed scope argument. Never rely on the UI to filter records after loading all tenants' data. A branch-scoped context must not read organization-wide or sibling-branch records unless the domain and permissions explicitly allow it.

When changing context, invalidate watched queries/providers or include context IDs in provider keys. Prevent one organization's cached rows from appearing after switching to another organization.

### 7.3 Transactional writes and outbox

Use the existing `performOperationWithSync()` transaction boundary (or a more explicit repository transaction API) for every syncable mutation:

- Apply the local insert/update/delete.
- Insert the corresponding outbox event in the same SQLite transaction.
- Roll back both if either operation fails.
- Keep non-syncable local preferences outside the domain outbox.

Do not write to a local table and enqueue later in a second transaction. Do not enqueue a mutation that did not commit locally.

The queue payload should be a versioned, validated contract containing at least: stable queue operation ID, entity/table type, entity ID, operation kind, organization/branch scope, schema/payload version, and the minimal change data required by the adapter. Avoid serializing UI models or sensitive unrelated profile fields.

### 7.4 Schema evolution

The current Drift schema is version 1. Any future table/column/index changes require an explicit Drift migration, generated-code regeneration, migration tests from the previous schema, and rollback/compatibility notes. Do not edit generated `app_database.g.dart` by hand. Do not add feature tables as part of this architecture-plan task.

## 8. Recovering stranded SYNCING operations

### 8.1 Problem

The integrated queue repository claims `PENDING` items by changing their status to `SYNCING`. If the process is killed after claiming, the item can remain `SYNCING` forever because the current queue row has no lease owner/expiry and the repository has no recovery operation.

### 8.2 Required recovery policy

Recovery belongs to the queue lifecycle service and must run before a worker claims new work:

1. Open Drift and run database migrations first.
2. Identify queue rows left in `SYNCING` by a prior process/expired worker lease.
3. Return only stale claims to `PENDING`, preserving the same queue item ID, payload, operation, creation time, and retry count unless the failure policy explicitly records an attempt.
4. Record a recoverable diagnostic (for example, `previous worker interrupted`) without converting a process death into a permanent failure.
5. Then let the worker claim the row normally.

**Current product invariant: one application process and one sync worker per Drift database.** No background sync worker, second isolate, second worker instance, or concurrent app process may claim from this database in this phase.

Under that invariant, startup recovery runs once after the database is opened/migrated and before the sole worker is created: all rows still in `SYNCING` are treated as abandoned by the previous process and returned to `PENDING`. Recovery must be an atomic database transaction, must not touch `COMPLETED` or terminal `FAILED` rows, and must preserve each row's ID, payload, operation, creation timestamp, retry count, and max-retry policy. This reset is not safe if another worker can still be alive.

Before enabling background workers, multiple isolates, multiple app processes, or concurrent worker instances, this single-worker recovery rule must be removed and replaced with an atomic lease design (for example `lease_owner`, `lease_expires_at`, and `attempt_started_at`). Only expired leases may be reclaimed; a live worker's `SYNCING` item must never be reset by another worker.

### 8.3 Critical duplicate-delivery caveat

A crash can happen after the server commits a write but before the client records `COMPLETED`. Replaying that queue item is therefore unavoidable in an at-least-once delivery design. **Never promise exactly-once network delivery.** Achieve exactly-once business effect through idempotency:

- The UUID stored in `SyncQueueTableData.id` when the outbox row is first created is the canonical operation identity and the idempotency key for that logical queued operation.
- Retries, startup recovery, lease recovery, and transient-failure handling must preserve and reuse that **exact same row ID**. Never generate a replacement UUID when moving `SYNCING` back to `PENDING`, retrying a failed transient request, or replaying after an ambiguous network outcome.
- A genuinely new user mutation is a new logical operation and receives its own ID in the same local transaction that commits that mutation and its outbox row. Do not create a new ID merely because delivery is being retried.
- Require remote adapters to send the unchanged queue row ID as an idempotency key.
- The server must persist/uniquely constrain processed operation IDs (scoped by tenant/device as appropriate) in the same transaction as the domain mutation, or use an equivalent naturally idempotent upsert with stable entity IDs and revision checks.
- A repeated operation ID must return the original outcome without applying the business mutation twice.
- Do not mark an item `COMPLETED` until the adapter receives a definitive success or a server response proving that the same operation was already applied.
- Network timeout/connection loss after send is an ambiguous result: retry the same operation ID; do not mint a new one.

This requires a future backend contract and likely a reviewed server-side idempotency ledger/RPC. It is not supplied by the integrated local queue foundation and must not be simulated solely in Flutter.

## 9. Future sync-engine contract

Keep the queue repository independent from Supabase. The queue layer owns local state transitions; a future worker orchestrates delivery; adapters translate domain events to remote API/RPC calls.

Proposed responsibilities:

- `SyncQueueRepository`: claim, list, complete, fail/retry, recover stale claims, inspect counts.
- `SyncWorker`: scheduling, bounded batches, per-entity ordering, cancellation, backoff, connectivity/app lifecycle triggers.
- `RemoteAdapter`: one explicit adapter per entity/domain operation; no arbitrary table-name-to-Supabase writes.
- `SyncResult`: applied, alreadyApplied, retryableFailure, permanentFailure, conflict.
- `ConflictResolver`: domain-specific merge or user-review policy; never silently overwrite newer server data.

Rules:

1. Preserve FIFO order for operations on the same entity. Do not let a later update overtake an earlier insert or delete.
2. Use bounded exponential backoff with jitter for transient network/server errors; honor `maxRetries` and distinguish retryable from permanent errors.
3. Keep failed/permanent/conflict items inspectable; never silently delete them.
4. Deletes require tombstones or durable delete events so offline clients cannot resurrect removed records.
5. Carry server revision/updated-at or another concurrency token. A stale update must produce an explicit conflict, not blind last-write-wins unless the domain has approved that policy.
6. Revalidate user membership, active context, and authorization on the server at delivery time. A queued action does not preserve a permission that was later revoked.
7. Separate per-device local queue ownership from server-side idempotency records. Do not create a shared permissive cloud queue.
8. Keep queue state and local domain data on the same Drift database so local mutation/outbox insertion remains atomic.

## 10. Provider and lifecycle composition

Proposed provider dependency direction:

```text
supabaseClientProvider
  -> authRepositoryProvider
    -> authStateChangesProvider
      -> sessionBootstrapRepositoryProvider
        -> sessionControllerProvider
          -> activeContextProvider
            -> permissionPolicyProvider
              -> routerProvider
                -> feature controllers
                  -> feature repositories
                    -> appDatabaseProvider
                    -> syncQueueRepositoryProvider
```

Avoid circular dependencies: the router observes session state; the session controller must not depend on the router. Database providers must have one application-scoped instance and deterministic disposal. Feature providers should be keyed by active context where their data is scoped.

On sign-out/account change: cancel session-scoped subscriptions, clear in-memory profile/membership/permission state, clear active context, invalidate feature providers, and never display the previous user's cached private data. Local data retention/deletion policy per user/device must be decided explicitly before implementing multi-account support.

## 11. Delivery sequence before feature modules

Implement and validate this foundation in small PRs, with ownership assigned by the engineering lead to avoid overlap across client and backend work:

| Order | Work package | Deliverable | Acceptance gate |
|---|---|---|---|
| 0 | Integrate PR #8 queue foundation | **Complete:** queue repository is present on `main` after PR #8 merge | No duplicate queue implementation; CI green on the merged PR head |
| 1 | Session bootstrap | Typed session states; profile and active-membership loading | Auth state tests; no-profile/no-membership/error cases |
| 2 | Context selection | Active org/branch resolver and persistence | Org-wide vs branch-only tests; invalid saved context rejected |
| 3 | Permission policy + router | Route metadata, context gate, forbidden route | Deep-link, sign-out, context-switch, permission-denied tests |
| 4 | Drift repository pattern | One vertical-slice local repository and DAO, not all feature modules | Scoped queries; atomic write/outbox test; migration test |
| 5 | Queue recovery | Startup recovery for stale claims, then lease-safe recovery if multi-worker | Simulated process-death test; retry count and operation ID preserved |
| 6 | Sync adapter contract | Worker interface and fake adapter tests; no production remote writes yet | Replay/idempotency contract tests and failure classification |

Do not start Students/Attendance/Finance/etc. modules until work packages 1–5 are merged and their acceptance gates pass. Work package 6 may be implemented alongside the first module only after the backend idempotency contract is agreed.

## 12. Minimum test matrix

- Auth: no session, valid session, expired session, sign-out, account switch, auth stream refresh.
- Bootstrap: missing profile, inactive profile, no memberships, inactive membership, multiple memberships, backend unavailable.
- Context: organization-wide membership, branch-only membership, saved context valid/invalid, inactive branch, switch across organizations.
- Permissions: allowed/denied code, all-of/any-of semantics, stale permission snapshot, branch scope cannot access sibling branch, server RLS denial despite local cache.
- Router: direct deep link while signed out, while bootstrapping, without context, without permission, and after context/permission changes; no redirect loops.
- Drift: scoped reads, cross-tenant isolation, atomic local-write/outbox rollback, stable queue operation ID, migration from prior schema.
- Recovery: process killed before send, after send but before completion, during retry; same operation ID is reused; completed/failed records are not accidentally reset.
- Sync contract: duplicate remote delivery, transient vs permanent failure, per-entity ordering, conflict, delete tombstone, revoked membership before delivery.

## 13. Risks, dependencies, and decisions required

### Dependencies

- PR #8 is integrated. Its queue row UUID (`SyncQueueTableData.id`) is the canonical stable idempotency key; client recovery and every retry must preserve it exactly.
- The reviewed Supabase migrations (001–008), RLS policies, permission helper functions, and required RPCs must be deliberately deployed to the intended hosted project and verified before enabling profile/membership bootstrap or invitation/membership lifecycle flows against that hosted project. Their presence in Git is not deployment evidence. Until that verification is recorded, keep those hosted bootstrap/invitation flows feature-disabled; do not point production client flows at placeholder or partially migrated projects.
- Backend must define an idempotency mechanism and conflict/revision contract before any production SyncWorker writes remote data.
- Organization-wide membership has organization scope as its canonical default; branch-only modules require explicit branch selection.

### Risks to block

- Treating a cached permission set as server authorization or permitting protected offline actions after the authenticated session expires.
- Unioning permissions across multiple memberships without a defined scope rule.
- Replaying an ambiguous remote write with a new operation ID.
- Resetting live `SYNCING` work while a second worker is active or enabling multi-worker execution before lease-based recovery exists.
- Cross-tenant local queries or cached UI state surviving context switches.
- Enabling hosted profile/membership/invitation bootstrap before migrations 001–008 and RLS/RPC deployment have been verified.
- Starting feature modules before the shared session/context/repository contracts are stable.

### Explicit non-goals of this document

- No source-code changes under `lib/` or `test/`.
- No Drift schema migration or generated-code changes.
- No Supabase migration, RLS policy, RPC, Edge Function, or hosted deployment.
- No implementation of a SyncWorker or remote adapter.
- No feature-module implementation.

## 14. References

- [Team coordination rules](../../PROJECT_COORDINATION.md) (coordination branch until PR #9 is merged).
- [PR #8 — local offline sync queue foundation (merged)](https://github.com/alhdad772362134-ai/afkar_school_management/pull/8).
- [Current AppDatabase](../../lib/core/database/app_database.dart).
- [Current router](../../lib/core/router/app_router.dart).
- [Current auth repository](../../lib/features/auth/data/auth_repository.dart).
- [Migration 001 — initial schema and local queue boundary](../../supabase/migrations/001_initial_schema.sql).
- [Migration 003 — branch-scoped RLS helpers](../../supabase/migrations/003_branch_scoped_rls.sql).
- [Migration 005 — RBAC and permission checks](../../supabase/migrations/005_organization_rbac.sql).
- [Migration 006 — membership lifecycle](../../supabase/migrations/006_user_membership_lifecycle.sql).
- [Migration 007 — last organization administrator protection](../../supabase/migrations/007_last_organization_admin_guard.sql).
- [Migration 008 — explicit initial administrator permissions](../../supabase/migrations/008_explicit_initial_admin_permissions.sql).
