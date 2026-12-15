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

Important:

- The application sync queue is device-local in Drift/SQLite. It is not a
  Supabase table and must never receive permissive client RLS policies.
- Do not expose the database to client traffic between applying the two
  migrations. Apply both in the same controlled deployment window.
- Migration 002 uses PostgreSQL's `UNIQUE NULLS NOT DISTINCT` constraint
  syntax and therefore requires PostgreSQL 15 or newer.
- Review the target project's PostgreSQL version and take a backup before
  applying migrations. These files are not executed automatically by Flutter.
- Never put a Supabase `service_role` key in the Flutter application.
- No migration should be applied to a remote project without explicit
  authorization and a verified deployment plan.


## Client security and onboarding status

- Tenant-scoped read policies are explicitly granted only to the authenticated role.
- Direct profile updates are intentionally denied to mobile clients until a
  trusted server operation with an explicit editable-field allowlist exists.
- Initial organization, administrator, branch, and membership provisioning
  must use a separately reviewed trusted onboarding flow. Never embed a
  service-role key in Flutter or grant broad public INSERT/UPDATE policies.
- This schema is a security foundation, not yet a live self-service registration
  workflow.


## Database security integration tests

A disposable PostgreSQL 17 harness creates minimal auth.users and auth.uid()
stand-ins, applies migrations 001-003, loads two organizations with both
branch-scoped and organization-wide memberships, and checks isolation and
profile-update denial. GitHub Actions runs the same sequence automatically.

Local command sequence (against a disposable database only):

```sh
psql -v ON_ERROR_STOP=1 -f supabase/tests/bootstrap.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/001_initial_schema.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/002_security_and_constraints_fix.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/003_branch_scoped_rls.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_fixtures.sql
psql -v ON_ERROR_STOP=1 -f supabase/tests/rls_isolation.sql
```

The harness does not connect to or modify the hosted Supabase project.
