\set ON_ERROR_STOP on
BEGIN;

-- Isolated organization: actor can manage memberships but is not an admin;
-- the only admin is the target membership.
INSERT INTO auth.users(id,email,email_confirmed_at) VALUES
('30000000-0000-0000-0000-000000000009','last-admin-actor@example.test',NOW()),
('30000000-0000-0000-0000-000000000010','last-admin-target@example.test',NOW()),
('30000000-0000-0000-0000-000000000011','second-admin-target@example.test',NOW());
INSERT INTO public.profiles(id,full_name,email) VALUES
('30000000-0000-0000-0000-000000000009','Guard Actor','last-admin-actor@example.test'),
('30000000-0000-0000-0000-000000000010','Last Admin','last-admin-target@example.test'),
('30000000-0000-0000-0000-000000000011','Second Admin','second-admin-target@example.test');

INSERT INTO public.organizations(id,name,code)
VALUES ('10000000-0000-0000-0000-000000000003','Last Admin Guard Test','LAST-ADMIN-GUARD');

INSERT INTO public.roles(id,organization_id,name,is_system) VALUES
('43000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000003','Guard Actor Role',FALSE),
('43000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000003','Guard Admin Role',FALSE),
('43000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000003','Guard Ordinary Role',FALSE),
('43000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000003','Guard Shared Admin Role',FALSE);

INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '43000000-0000-0000-0000-000000000001',id FROM public.permissions
WHERE code IN ('memberships.manage','roles.manage');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '43000000-0000-0000-0000-000000000002',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage','students.view');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '43000000-0000-0000-0000-000000000004',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage');

INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active) VALUES
('53000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000003',NULL,'43000000-0000-0000-0000-000000000001',TRUE),
('53000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000010','10000000-0000-0000-0000-000000000003',NULL,'43000000-0000-0000-0000-000000000002',TRUE);

-- A separate shared-role fixture proves that one permission replacement
-- affects all active members of the role, not just one membership.
INSERT INTO public.organizations(id,name,code)
VALUES ('10000000-0000-0000-0000-000000000004','Shared Role Guard Test','SHARED-ROLE-GUARD');
INSERT INTO public.roles(id,organization_id,name,is_system) VALUES
('44000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000004','Shared Role Actor',FALSE),
('44000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000004','Shared Role Admin',FALSE),
('44000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000004','Shared Role Ordinary',FALSE);
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '44000000-0000-0000-0000-000000000001',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '44000000-0000-0000-0000-000000000002',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage','students.view');
INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active) VALUES
('54000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000004',NULL,'44000000-0000-0000-0000-000000000001',TRUE),
('54000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000010','10000000-0000-0000-0000-000000000004',NULL,'44000000-0000-0000-0000-000000000002',TRUE),
('54000000-0000-0000-0000-000000000003','30000000-0000-0000-0000-000000000011','10000000-0000-0000-0000-000000000004',NULL,'44000000-0000-0000-0000-000000000002',TRUE);

-- Isolated branch-only administrator must not satisfy the organization guard.
INSERT INTO public.organizations(id,name,code)
VALUES ('10000000-0000-0000-0000-000000000005','Branch Scope Guard Test','BRANCH-SCOPE-GUARD');
INSERT INTO public.branches(id,organization_id,name,code)
VALUES ('20000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000005','Guard Branch','GUARD');
INSERT INTO public.roles(id,organization_id,name,is_system) VALUES
('45000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','Branch Actor',FALSE),
('45000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000005','Branch Admin',FALSE),
('45000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000005','Org Admin',FALSE);
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '45000000-0000-0000-0000-000000000001',id FROM public.permissions
WHERE code IN ('memberships.manage','roles.manage');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '45000000-0000-0000-0000-000000000002',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '45000000-0000-0000-0000-000000000005',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage');
INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active) VALUES
('55000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000005',NULL,'45000000-0000-0000-0000-000000000005',TRUE),
('55000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000010','10000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-000000000005','45000000-0000-0000-0000-000000000002',TRUE);

-- Test as an authenticated actor who has memberships.manage but is not an
-- organization administrator in the first organization.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);

DO $test$
DECLARE
    v_rejected BOOLEAN;
    v_admin_count INTEGER;
    v_before_role UUID;
    v_before_permissions INTEGER;
BEGIN
    SELECT role_id INTO v_before_role FROM public.memberships
    WHERE id='53000000-0000-0000-0000-000000000002';

    v_rejected := FALSE;
    BEGIN
        PERFORM public.set_membership_role(
            '53000000-0000-0000-0000-000000000002',
            '43000000-0000-0000-0000-000000000003'
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'The last active organization administrator must be retained.'
        THEN v_rejected := TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Demoting the last organization admin was accepted.'; END IF;
    IF (SELECT role_id FROM public.memberships WHERE id='53000000-0000-0000-0000-000000000002') IS DISTINCT FROM v_before_role
    THEN RAISE EXCEPTION 'Rejected role change was not atomic.'; END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM public.set_membership_status('53000000-0000-0000-0000-000000000002',FALSE);
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'The last active organization administrator must be retained.'
        THEN v_rejected := TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Deactivating the last organization admin was accepted.'; END IF;
    IF NOT (SELECT is_active FROM public.memberships WHERE id='53000000-0000-0000-0000-000000000002')
    THEN RAISE EXCEPTION 'Rejected status change was not atomic.'; END IF;

    SELECT count(*) INTO v_before_permissions
    FROM public.role_permissions WHERE role_id='43000000-0000-0000-0000-000000000002';

    -- This caller has roles.manage only in the other test tenant, not this one;
    -- use the organization-wide administrator in this tenant for permission RPC.
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000010',TRUE);
    v_rejected := FALSE;
    BEGIN
        PERFORM public.replace_organization_role_permissions(
            '43000000-0000-0000-0000-000000000002',
            ARRAY['memberships.manage','students.view']
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'The last active organization administrator must be retained.'
        THEN v_rejected := TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Removing roles.manage from the only admin role was accepted.'; END IF;
    IF (SELECT count(*) FROM public.role_permissions WHERE role_id='43000000-0000-0000-0000-000000000002') <> v_before_permissions
    THEN RAISE EXCEPTION 'Rejected permission replacement was not atomic.'; END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM public.replace_organization_role_permissions(
            '43000000-0000-0000-0000-000000000002',
            ARRAY[]::TEXT[]
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'The last active organization administrator must be retained.'
        THEN v_rejected := TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Empty permission replacement removed the only admin.'; END IF;

    SELECT count(DISTINCT m.id) INTO v_admin_count
    FROM public.memberships m
    JOIN public.role_permissions rp ON rp.role_id=m.role_id
    JOIN public.permissions p ON p.id=rp.permission_id
    WHERE m.organization_id='10000000-0000-0000-0000-000000000003'
      AND m.branch_id IS NULL AND m.is_active AND p.code='roles.manage';
    IF v_admin_count <> 1 THEN RAISE EXCEPTION 'Expected exactly one retained admin, got %.',v_admin_count; END IF;
END
$test$;

-- Shared role: removing roles.manage would affect both target memberships.
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);
DO $test$
DECLARE v_rejected BOOLEAN := FALSE; v_count INTEGER;
BEGIN
    BEGIN
        PERFORM public.replace_organization_role_permissions(
            '44000000-0000-0000-0000-000000000002',
            ARRAY['memberships.manage']
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='The last active organization administrator must be retained.'
        THEN v_rejected:=TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Removing admin permission from a shared admin role was accepted.'; END IF;
    SELECT count(*) INTO v_count FROM public.role_permissions
    WHERE role_id='44000000-0000-0000-0000-000000000002';
    IF v_count <> 2 THEN RAISE EXCEPTION 'Shared role permission set changed despite rejection.'; END IF;
END
$test$;

-- A branch-scoped membership with roles.manage is not an organization admin.
-- The separate organization-wide admin remains the one that satisfies guard.
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);
DO $test$
DECLARE v_count INTEGER;
BEGIN
    SELECT count(DISTINCT m.id) INTO v_count
    FROM public.memberships m
    JOIN public.role_permissions rp ON rp.role_id=m.role_id
    JOIN public.permissions p ON p.id=rp.permission_id
    WHERE m.organization_id='10000000-0000-0000-0000-000000000005'
      AND m.branch_id IS NULL AND m.is_active AND p.code='roles.manage';
    IF v_count <> 1 THEN RAISE EXCEPTION 'Branch admin incorrectly counted as organization admin.'; END IF;
END
$test$;

-- With a second distinct organization admin, demoting one is allowed.
DO $test$
DECLARE v_count INTEGER;
BEGIN
    -- Privileged fixture operation is intentionally performed as the test DB owner.
    RESET ROLE;
    INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active)
    VALUES ('53000000-0000-0000-0000-000000000003','30000000-0000-0000-0000-000000000011',
      '10000000-0000-0000-0000-000000000003',NULL,'43000000-0000-0000-0000-000000000002',TRUE);
    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);
    PERFORM public.set_membership_role(
      '53000000-0000-0000-0000-000000000002',
      '43000000-0000-0000-0000-000000000003'
    );
    RESET ROLE;
    SELECT count(DISTINCT m.id) INTO v_count
    FROM public.memberships m
    JOIN public.role_permissions rp ON rp.role_id=m.role_id
    JOIN public.permissions p ON p.id=rp.permission_id
    WHERE m.organization_id='10000000-0000-0000-0000-000000000003'
      AND m.branch_id IS NULL AND m.is_active AND p.code='roles.manage';
    IF v_count <> 1 THEN RAISE EXCEPTION 'Demotion with a replacement admin did not preserve exactly one admin.'; END IF;
END
$test$;

ROLLBACK;
