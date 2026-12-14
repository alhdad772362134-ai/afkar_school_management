# Supabase database migrations

Apply SQL migrations in numeric order, using the Supabase SQL editor or the
project's approved deployment workflow:

1. `001_initial_schema.sql` creates the foundational tables and enables RLS.
   It intentionally installs no client policies, so access is denied by
   default until the next migration is applied.
2. `002_security_and_constraints_fix.sql` installs the reviewed helper
   functions, constraints, triggers, and scoped read policies.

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
