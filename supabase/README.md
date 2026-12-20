# Supabase database migrations

Apply SQL migrations in numeric order, using the Supabase SQL editor or the
project's approved deployment workflow:

1. `001_initial_schema.sql` creates the foundational tables and enables RLS.
   It intentionally installs no client policies, so access is denied by
   default until the next migration is applied.
2. `002_security_and_constraints_fix.sql` installs helper functions,
   constraints, triggers, and organization-level read policies.
3. `003_branch_scoped_rls.sql` restricts branch, membership, and colleague
   visibility to overlapping branch scopes.
4. `004_initial_organization_bootstrap.sql` adds a one-time, operator-allowlisted
   function to create the first organization, branch, profile, role, and
   organization-wide membership.
5. `005_organization_rbac.sql` seeds the permission catalog and adds scoped
   permission checks and guarded role/membership management RPCs.
6. `006_user_membership_lifecycle.sql` adds controlled invitations, membership
   lifecycle RPCs, and audit events.
7. `007_last_organization_admin_guard.sql` serializes relevant role and status
   changes and prevents removal or deactivation of the last active
   organization-wide administrator.
8. `008_explicit_initial_admin_permissions.sql` limits the initial
   administrator role to an explicit reviewed permission snapshot; later
   permission-catalog additions are not granted automatically.

Important:

- The application sync queue is device-local in Drift/SQLite. It is not a
  Supabase table and must never receive permissive client RLS policies.
- Apply migrations 001-008 in numeric order in one controlled deployment window
  when preparing a new database; do not expose client traffic while the schema is partially installed.
- Migration 002 uses PostgreSQL's `UNIQUE NULLS NOT DISTINCT` syntax and
  requires PostgreSQL 15 or newer.
- Review the target project's PostgreSQL version and take a backup before
  applying migrations. These files are not executed automatically by Flutter.
- Never put a Supabase `service_role` key in the Flutter application.
- No migration should be applied to a remote project without explicit
  authorization and a verified deployment plan.

## Client security and onboarding

- Tenant-scoped read policies are granted only to authenticated users.
- Direct profile updates are intentionally denied to mobile clients until a
  trusted server operation with an explicit editable-field allowlist exists.
- The initial administrator is provisioned only through the controlled,
  one-time allowlist workflow below. This is not public self-service signup.
- The bootstrap role receives only the explicit permission snapshot defined by
  migration 008; future catalog additions require a deliberate reviewed grant.
- Other roles receive only the permissions explicitly granted through the
  guarded RBAC functions.

## Provisioning the first administrator

Migration 004 creates `public.initial_admin_allowlist` without client read or
write access. A trusted project operator must add a short-lived authorization
for the exact email address of an invited, confirmed Supabase Auth user.

After reviewing and applying migrations 001-008 in the approved deployment
window:

1. Invite/create the intended initial administrator in Supabase Auth and
   require email confirmation. Do not use unrestricted public sign-up for
   this bootstrap process.
2. As a trusted project operator in the Supabase SQL Editor, insert a
   short-lived authorization (replace the example email and operator label):

   ```sql
   INSERT INTO public.initial_admin_allowlist (email, authorized_by, expires_at)
   VALUES (lower('admin@example.com'), 'project-owner', NOW() + INTERVAL '24 hours');
   ```

3. The invited administrator signs in normally. The authenticated client calls
   `bootstrap_initial_organization` with the organization name/code, first
   branch name/code, administrator display name, and optional phone.
   The client does not send a user ID; the function derives identity from
   `auth.uid()`.
4. Verify the returned organization, branch, role, and membership identifiers.
   The allowlist authorization is consumed in the same transaction.

The RPC checks that the caller is authenticated, the Auth email is confirmed,
the normalized email is allowlisted and not expired or previously consumed,
and no organization exists yet. A table lock serializes competing first-run
attempts. If any insert fails, the whole transaction rolls back and the
authorization remains unused.

Never create allowlist entries from Flutter, never expose the service-role key
to the client, and never treat an unconfirmed invite as an administrator
credential.

## Role-based access control (RBAC)

Migration 005 introduces a permission catalog with stable machine-readable
codes grouped by module. Display names are Arabic; application logic must use
the stable `code`, never compare translated labels.

The authorization rule is evaluated against both organization and branch:

- A membership with `branch_id IS NULL` has organization-wide scope.
- A branch membership can exercise its role permissions only in that branch.
- A branch-scoped membership cannot receive organization-wide role-management
  privileges merely because a permission is present in its role.
- The initial administrator role is populated with the initial catalog.
- New organization roles can be created only by a caller with
  `roles.manage` organization-wide.
- Role permission assignment is limited to permissions the caller already
  holds organization-wide; this prevents privilege escalation.
- Membership role changes use `set_membership_role`, require
  `memberships.manage` at the target scope, and cannot assign a role containing
  permissions the caller does not hold at that scope.
- Direct client writes to `roles`, `role_permissions`, `permissions`, and
  `memberships` are revoked. Use the guarded RPCs instead.

RPCs:

- `user_has_permission(code, organization_id, branch_id)` checks effective
  permission within the requested scope. A NULL target branch means the
  caller must have organization-wide membership.
- `create_organization_role(organization_id, name, description, permission_codes)`
  creates a role with a bounded permission set.
- `replace_organization_role_permissions(role_id, permission_codes)`
  atomically replaces a role's permission set.
- `set_membership_role(membership_id, role_id)` changes another member's role
  within the caller's managed scope.

The permission catalog is an initial foundation; module-specific resource
policies and application UI gating must call the same permission contract.
A visible/hidden button is not a security boundary. PostgreSQL RLS and trusted
RPC checks remain authoritative.

## Database integration tests

A disposable PostgreSQL 17 harness applies migrations 001-008 and tests
one-time onboarding (including rejection of future unreviewed permission
grants), tenant/branch isolation, permission scope, guarded role creation,
membership lifecycle, last-organization-admin protection, and the concurrent
last-admin race.
GitHub Actions runs these tests on relevant pull requests and pushes.

Local commands (run only against a disposable local database):

```sh
psql -v ON_ERROR_STOP=1 -f supabase/tests/bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/001_initial_schema.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/002_security_and_constraints_fix.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/003_branch_scoped_rls.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/004_initial_organization_bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/005_organization_rbac.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/006_user_membership_lifecycle.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/007_last_organization_admin_guard.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/008_explicit_initial_admin_permissions.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/initial_organization_bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_fixtures.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_isolation.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rbac_permissions.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/membership_lifecycle.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/last_organization_admin.sql
bash supabase/tests/last_organization_admin_concurrency.sh
```

The test harness does not connect to or modify the hosted Supabase project.

## User, invitation, and membership lifecycle

Migration 006 adds controlled invitation and membership RPCs. Invitation creation
requires both `users.manage` and `memberships.manage` at the target scope and
checks that the selected role grants no permission the inviter lacks. A confirmed
Supabase Auth account accepts an invitation only when its normalized email
matches the invitation; profile creation, membership creation, and invitation
consumption occur in one transaction.

Deploy `supabase/functions/invite-member/index.ts` as the `invite-member`
Edge Function with JWT verification enabled. Configure server-side secrets:
`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, and
`APP_INVITE_REDIRECT_URL`. The service-role secret is used only by the Edge
Function and must never be placed in Flutter or Git. Configure the Auth email
template and redirect allow-list in Supabase. The application deep-link and
invitation acceptance screen are a later Flutter presentation task.

Existing Auth users who already have a profile can be linked through
`create_organization_membership`. Membership status changes use
`set_membership_status`; users cannot change their own status and the last
active organization-wide administrator cannot be suspended. Membership
insert/update/delete operations are recorded in `audit_events`; audit reads
require `audit.view` at the event scope. Invitation and audit tables have no
direct client write access.

The Edge Function source is not deployed by GitHub Actions. No hosted Supabase
migration or Edge Function deployment is performed by these commits.
