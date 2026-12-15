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

Important:

- The application sync queue is device-local in Drift/SQLite. It is not a
  Supabase table and must never receive permissive client RLS policies.
- Apply migrations 001-004 in one controlled deployment window; do not expose
  client traffic while the schema is only partially installed.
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
- The bootstrap creates an organization-scoped initial role, but does not
  seed fine-grained permissions. Role/permission catalog setup remains a
  separate step before opening normal administration workflows.

## Provisioning the first administrator

Migration 004 creates `public.initial_admin_allowlist` without client read or
write access. A trusted project operator must add a short-lived authorization
for the exact email address of an invited, confirmed Supabase Auth user.

After reviewing and applying migrations 001-004 in the approved deployment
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
credential. The initial role is not yet a fully permissioned application
administrator until the RBAC catalog and role assignments are completed.

## Database integration tests

A disposable PostgreSQL 17 harness applies migrations 001-004 and tests the
one-time bootstrap path, expired/unconfirmed/non-allowlisted rejection,
second-institution rejection, authorization consumption, and the existing
tenant/branch RLS isolation. GitHub Actions runs these tests on relevant
pull requests and pushes.

Local commands (run only against a disposable local database):

```sh
psql -v ON_ERROR_STOP=1 -f supabase/tests/bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/001_initial_schema.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/002_security_and_constraints_fix.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/003_branch_scoped_rls.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/004_initial_organization_bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/initial_organization_bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_fixtures.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_isolation.sql
```

The test harness does not connect to or modify the hosted Supabase project.
