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
5. `005_organization_rbac.sql` seeds the initial permission catalog and adds
   scoped permission checks and guarded role/membership management RPCs.

6. \`006_user_membership_management.sql\` adds scoped invitations, membership
   lifecycle operations, HR employee records, and append-only audit events.

## User, membership and employee administration

Migration 006 adds three organization-scoped resources:

- \`membership_invitations\`: pending invitations tied to an organization,
  optional branch, normalized email, and an organization role.
- \`employee_records\`: employment metadata separated from the general user
  profile and visible only to users with \`hr.view\`.
- \`audit_logs\`: append-only records for invitations, profile changes,
  membership state changes, and employee-record changes.

All writes go through permission-checked RPCs. The Flutter client never writes
directly to memberships, invitations, employee records, or audit logs.

### Invitation delivery

The \`invite-member\` Supabase Edge Function:
1. Verifies the caller's bearer token.
2. Creates the invitation using the caller-scoped RPC, which checks
   \`memberships.manage\`, branch scope, role ownership, and permission limits.
3. Uses the server-only \`SUPABASE_SERVICE_ROLE_KEY\` to send the Auth invite.
4. Cancels the pending invitation if email delivery fails.

Configure the Edge Function secrets in the Supabase project:
\`SUPABASE_URL\`, \`SUPABASE_ANON_KEY\`, and \`SUPABASE_SERVICE_ROLE_KEY\`.
Never place the service-role key in Flutter, build arguments, or Git secrets
visible to application clients.

After the invited person confirms their email and signs in, the authenticated
client calls \`accept_membership_invitation(p_invitation_id)\`. The database
matches the confirmed Auth email to the invitation, rechecks the inviter's
current membership-management authority, creates/updates the profile, creates
the membership, and consumes the invitation atomically.

### Membership and employee controls

- \`set_membership_active\` activates or suspends another user's membership,
  prevents self-suspension, and prevents deactivation of the final
  organization-wide administrator.
- \`update_member_profile\` changes only the display name and phone through a
  scoped \`users.manage\` check. Email changes remain an Auth-managed flow.
- \`upsert_employee_record\` creates or updates employment metadata through
  organization-wide \`hr.manage\`.
- \`cancel_membership_invitation\` revokes a pending invitation through
  \`memberships.manage\`.
- Audit records are written by database procedures. Client insert/update/delete
  access is not granted.

### Migration 006 tests

The PostgreSQL 17 integration suite checks branch-scope invitation denial,
role permission boundaries, cancellation, confirmed-email acceptance,
wrong-email rejection, HR record writes, and audit creation. The test harness
uses disposable local PostgreSQL only.


Important:

- The application sync queue is device-local in Drift/SQLite. It is not a
  Supabase table and must never receive permissive client RLS policies.
- Apply migrations 001-005 in one controlled deployment window when preparing
  a new database; do not expose client traffic while the schema is partially installed.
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
- The bootstrap role receives the initial permission catalog when created by
  the updated bootstrap RPC in migration 005.
- Other roles receive only the permissions explicitly granted through the
  guarded RBAC functions.

## Provisioning the first administrator

Migration 004 creates `public.initial_admin_allowlist` without client read or
write access. A trusted project operator must add a short-lived authorization
for the exact email address of an invited, confirmed Supabase Auth user.

After reviewing and applying migrations 001-005 in the approved deployment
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

A disposable PostgreSQL 17 harness applies migrations 001-005 and tests
one-time onboarding, tenant/branch isolation, permission scope, guarded role
creation, membership role assignment, and prevention of privilege escalation.
GitHub Actions runs these tests on relevant pull requests and pushes.

Local commands (run only against a disposable local database):

```sh
psql -v ON_ERROR_STOP=1 -f supabase/tests/bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/001_initial_schema.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/002_security_and_constraints_fix.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/003_branch_scoped_rls.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/004_initial_organization_bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/005_organization_rbac.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/initial_organization_bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_fixtures.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_isolation.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rbac_permissions.sql
```

The test harness does not connect to or modify the hosted Supabase project.
