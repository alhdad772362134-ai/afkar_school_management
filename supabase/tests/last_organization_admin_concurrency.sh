#!/usr/bin/env bash
set -euo pipefail

# Runs against the disposable PostgreSQL service provisioned by
# database-security.yml. This script commits only isolated test fixtures to
# that ephemeral database, then races two independent authenticated sessions.
: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=afkar_test}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

ORG='16000000-0000-0000-0000-000000000007'
ACTOR='36000000-0000-0000-0000-000000000007'
ADMIN_A='36000000-0000-0000-0000-000000000008'
ADMIN_B='36000000-0000-0000-0000-000000000009'
ROLE_ACTOR='46000000-0000-0000-0000-000000000007'
ROLE_ADMIN='46000000-0000-0000-0000-000000000008'
ROLE_MEMBER='46000000-0000-0000-0000-000000000009'
MEMBER_A='56000000-0000-0000-0000-000000000008'
MEMBER_B='56000000-0000-0000-0000-000000000009'

cleanup() {
  psql -v ON_ERROR_STOP=1 <<SQL
-- Delete memberships while their organization still exists: the
-- membership audit trigger writes an audit_events row with an organization FK.
DELETE FROM public.memberships WHERE organization_id = '$ORG';
DELETE FROM public.organizations WHERE id = '$ORG';
DELETE FROM public.profiles WHERE id IN ('$ACTOR','$ADMIN_A','$ADMIN_B');
DELETE FROM auth.users WHERE id IN ('$ACTOR','$ADMIN_A','$ADMIN_B');
SQL
}
trap cleanup EXIT

psql -v ON_ERROR_STOP=1 <<SQL
INSERT INTO auth.users(id,email,email_confirmed_at) VALUES
('$ACTOR','last-admin-race-actor@example.test',NOW()),
('$ADMIN_A','last-admin-race-a@example.test',NOW()),
('$ADMIN_B','last-admin-race-b@example.test',NOW());
INSERT INTO public.profiles(id,full_name,email) VALUES
('$ACTOR','Race Actor','last-admin-race-actor@example.test'),
('$ADMIN_A','Race Admin A','last-admin-race-a@example.test'),
('$ADMIN_B','Race Admin B','last-admin-race-b@example.test');
INSERT INTO public.organizations(id,name,code)
VALUES ('$ORG','Last Admin Concurrency Test','LAST-ADMIN-RACE');
INSERT INTO public.roles(id,organization_id,name,is_system) VALUES
('$ROLE_ACTOR','$ORG','Race Actor Role',FALSE),
('$ROLE_ADMIN','$ORG','Race Admin Role',FALSE),
('$ROLE_MEMBER','$ORG','Race Ordinary Role',FALSE);
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '$ROLE_ACTOR',id FROM public.permissions WHERE code='memberships.manage';
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '$ROLE_ADMIN',id FROM public.permissions WHERE code='roles.manage';
INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active) VALUES
('56000000-0000-0000-0000-000000000007','$ACTOR','$ORG',NULL,'$ROLE_ACTOR',TRUE),
('$MEMBER_A','$ADMIN_A','$ORG',NULL,'$ROLE_ADMIN',TRUE),
('$MEMBER_B','$ADMIN_B','$ORG',NULL,'$ROLE_ADMIN',TRUE);
SQL

run_demotion() {
  local membership_id="$1"
  psql -v ON_ERROR_STOP=1 -X -qAt -c "
    BEGIN;
    SET LOCAL ROLE authenticated;
    SELECT set_config('request.jwt.claim.sub', '$ACTOR', true);
    SELECT public.set_membership_role('$membership_id', '$ROLE_MEMBER');
    COMMIT;
  "
}

set +e
run_demotion "$MEMBER_A" > /tmp/last-admin-race-a.log 2>&1 &
pid_a=$!
run_demotion "$MEMBER_B" > /tmp/last-admin-race-b.log 2>&1 &
pid_b=$!
wait "$pid_a"; status_a=$?
wait "$pid_b"; status_b=$?
set -e

successes=0
failures=0
for status in "$status_a" "$status_b"; do
  if [[ "$status" -eq 0 ]]; then successes=$((successes + 1)); else failures=$((failures + 1)); fi
done

if [[ "$successes" -ne 1 || "$failures" -ne 1 ]]; then
  cat /tmp/last-admin-race-a.log /tmp/last-admin-race-b.log
  echo "Expected exactly one successful demotion and one rejected demotion; got success=$successes failure=$failures." >&2
  exit 1
fi

remaining=$(psql -v ON_ERROR_STOP=1 -X -qAt -c "
  SELECT count(DISTINCT m.id)
  FROM public.memberships m
  JOIN public.role_permissions rp ON rp.role_id=m.role_id
  JOIN public.permissions p ON p.id=rp.permission_id
  WHERE m.organization_id='$ORG' AND m.branch_id IS NULL
    AND m.is_active AND p.code='roles.manage';
")
if [[ "$remaining" != "1" ]]; then
  cat /tmp/last-admin-race-a.log /tmp/last-admin-race-b.log
  echo "Concurrency invariant failed: expected one active organization admin, got $remaining." >&2
  exit 1
fi

echo "PASS: exactly one concurrent demotion succeeded; one was rejected; one active organization admin remains."
