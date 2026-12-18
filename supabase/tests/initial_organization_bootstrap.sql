\set ON_ERROR_STOP on
BEGIN;

INSERT INTO auth.users (id,email,email_confirmed_at) VALUES
('31000000-0000-0000-0000-000000000001','first-admin@example.test',NOW()),
('31000000-0000-0000-0000-000000000002','second-admin@example.test',NOW()),
('31000000-0000-0000-0000-000000000003','unverified-admin@example.test',NULL),
('31000000-0000-0000-0000-000000000004','not-authorized@example.test',NOW()),
('31000000-0000-0000-0000-000000000005','expired-admin@example.test',NOW());

-- Simulate a permission introduced by a later application release. It must
-- remain ungranted to the first administrator until explicitly reviewed.
INSERT INTO public.permissions(code,name,module)
VALUES ('future.experimental','Future permission','future');

INSERT INTO public.initial_admin_allowlist (email,authorized_by,expires_at) VALUES
('first-admin@example.test','deployment-operator',NOW()+INTERVAL '1 day'),
('second-admin@example.test','deployment-operator',NOW()+INTERVAL '1 day'),
('unverified-admin@example.test','deployment-operator',NOW()+INTERVAL '1 day'),
('expired-admin@example.test','deployment-operator',NOW()-INTERVAL '1 minute');

DO $test$
BEGIN
    IF has_function_privilege('anon',
       'public.bootstrap_initial_organization(text,text,text,text,text,text)','EXECUTE') THEN
        RAISE EXCEPTION 'anon unexpectedly has EXECUTE on the bootstrap function.';
    END IF;
END
$test$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','31000000-0000-0000-0000-000000000001',true);
DO $test$
DECLARE result JSONB;
BEGIN
    result := public.bootstrap_initial_organization(
        'مدارس الأفق','afkar-001','الفرع الرئيسي','main-01','مدير النظام','777000000'
    );
    IF result->>'organization_id' IS NULL OR result->>'branch_id' IS NULL
       OR result->>'membership_id' IS NULL OR result->>'role_id' IS NULL THEN
        RAISE EXCEPTION 'Bootstrap did not return all created identifiers.';
    END IF;
END
$test$;
RESET ROLE;

DO $test$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id=m.role_id
        JOIN public.permissions p ON p.id=rp.permission_id
        WHERE m.user_id='31000000-0000-0000-0000-000000000001'
          AND p.code='roles.manage'
    ) THEN
        RAISE EXCEPTION 'Initial administrator role is missing roles.manage.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id=m.role_id
        JOIN public.permissions p ON p.id=rp.permission_id
        WHERE m.user_id='31000000-0000-0000-0000-000000000001'
          AND p.code='future.experimental'
    ) THEN
        RAISE EXCEPTION 'A future permission was automatically granted to the bootstrap role.';
    END IF;
    IF (
        SELECT count(*)
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id=m.role_id
        WHERE m.user_id='31000000-0000-0000-0000-000000000001'
    ) <> 38 THEN
        RAISE EXCEPTION 'Bootstrap role did not receive the expected explicit permission set.';
    END IF;
END
$test$;

DO $test$
BEGIN
    IF (SELECT count(*) FROM public.organizations) <> 1
       OR (SELECT count(*) FROM public.branches) <> 1
       OR (SELECT count(*) FROM public.memberships) <> 1 THEN
        RAISE EXCEPTION 'Bootstrap did not create exactly one organization, branch, and membership.';
    END IF;
END
$test$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','31000000-0000-0000-0000-000000000002',true);
DO $test$
DECLARE rejected BOOLEAN := FALSE;
BEGIN
    BEGIN
        PERFORM public.bootstrap_initial_organization(
            'Second School','school-002','Main Branch','main-02','Second Admin',NULL
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'The initial institution has already been created.' THEN
            rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'A second institution bootstrap was not rejected.'; END IF;
END
$test$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','31000000-0000-0000-0000-000000000003',true);
DO $test$
DECLARE rejected BOOLEAN := FALSE;
BEGIN
    BEGIN
        PERFORM public.bootstrap_initial_organization(
            'Unverified School','school-003','Main Branch','main-03','Unverified Admin',NULL
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'A confirmed email account is required for initial setup.' THEN
            rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'An unverified account was not rejected.'; END IF;
END
$test$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','31000000-0000-0000-0000-000000000004',true);
DO $test$
DECLARE rejected BOOLEAN := FALSE;
BEGIN
    BEGIN
        PERFORM public.bootstrap_initial_organization(
            'Unauthorized School','school-004','Main Branch','main-04','Unauthorized Admin',NULL
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'This account is not authorized to initialize the institution.' THEN
            rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'A non-allowlisted account was not rejected.'; END IF;
END
$test$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','31000000-0000-0000-0000-000000000005',true);
DO $test$
DECLARE rejected BOOLEAN := FALSE;
BEGIN
    BEGIN
        PERFORM public.bootstrap_initial_organization(
            'Expired School','school-005','Main Branch','main-05','Expired Admin',NULL
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'This account is not authorized to initialize the institution.' THEN
            rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'An expired authorization was not rejected.'; END IF;
END
$test$;
RESET ROLE;

DO $test$
BEGIN
    IF (SELECT count(*) FROM public.organizations) <> 1
       OR (SELECT count(*) FROM public.branches) <> 1
       OR (SELECT count(*) FROM public.profiles) <> 1
       OR (SELECT count(*) FROM public.memberships) <> 1 THEN
        RAISE EXCEPTION 'Unexpected row counts after bootstrap tests.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.initial_admin_allowlist
        WHERE email='first-admin@example.test'
          AND consumed_at IS NOT NULL
          AND consumed_by='31000000-0000-0000-0000-000000000001'
    ) THEN
        RAISE EXCEPTION 'Initial authorization was not consumed by the expected user.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.initial_admin_allowlist
        WHERE email IN ('second-admin@example.test','unverified-admin@example.test',
                        'expired-admin@example.test')
          AND consumed_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'A rejected authorization was incorrectly consumed.';
    END IF;
END
$test$;

ROLLBACK;
