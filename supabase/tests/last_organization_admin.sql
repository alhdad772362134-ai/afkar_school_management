\set ON_ERROR_STOP on
BEGIN;

INSERT INTO auth.users(id,email,email_confirmed_at) VALUES
('30000000-0000-0000-0000-000000000009','last-admin-actor@example.test',NOW()),
('30000000-0000-0000-0000-000000000010','last-admin-target@example.test',NOW()),
('30000000-0000-0000-0000-000000000011','second-admin-target@example.test',NOW()),
('30000000-0000-0000-0000-000000000012','third-admin-target@example.test',NOW());
INSERT INTO public.profiles(id,full_name,email) VALUES
('30000000-0000-0000-0000-000000000009','Guard Actor','last-admin-actor@example.test'),
('30000000-0000-0000-0000-000000000010','Last Admin','last-admin-target@example.test'),
('30000000-0000-0000-0000-000000000011','Second Admin','second-admin-target@example.test'),
('30000000-0000-0000-0000-000000000012','Third Admin','third-admin-target@example.test');

-- Organization A: actor has memberships.manage only; target is the only admin.
INSERT INTO public.organizations(id,name,code)
VALUES ('10000000-0000-0000-0000-000000000003','Last Admin Guard Test','LAST-ADMIN-GUARD');
INSERT INTO public.roles(id,organization_id,name,is_system) VALUES
('43000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000003','Guard Actor Role',FALSE),
('43000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000003','Guard Admin Role',FALSE),
('43000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000003','Guard Ordinary Role',FALSE);
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '43000000-0000-0000-0000-000000000001',id FROM public.permissions WHERE code IN ('memberships.manage','audit.view');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '43000000-0000-0000-0000-000000000002',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage','students.view');
INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active) VALUES
('53000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000003',NULL,'43000000-0000-0000-0000-000000000001',TRUE),
('53000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000010','10000000-0000-0000-0000-000000000003',NULL,'43000000-0000-0000-0000-000000000002',TRUE);

-- Organization B: actor and two other administrators share one role. Replacing
-- that role's permission set must account for every membership using the role.
INSERT INTO public.organizations(id,name,code)
VALUES ('10000000-0000-0000-0000-000000000004','Shared Role Guard Test','SHARED-ROLE-GUARD');
INSERT INTO public.roles(id,organization_id,name,is_system) VALUES
('44000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000004','Shared Admin Role',FALSE);
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '44000000-0000-0000-0000-000000000002',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage','students.view');
INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active) VALUES
('54000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000004',NULL,'44000000-0000-0000-0000-000000000002',TRUE),
('54000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000010','10000000-0000-0000-0000-000000000004',NULL,'44000000-0000-0000-0000-000000000002',TRUE),
('54000000-0000-0000-0000-000000000003','30000000-0000-0000-0000-000000000011','10000000-0000-0000-0000-000000000004',NULL,'44000000-0000-0000-0000-000000000002',TRUE),
('54000000-0000-0000-0000-000000000004','30000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000004',NULL,'44000000-0000-0000-0000-000000000002',TRUE);

-- Organization C: the only branch-scoped admin must not be counted as an
-- organization-wide admin. The actor is an organization-wide manager.
INSERT INTO public.organizations(id,name,code)
VALUES ('10000000-0000-0000-0000-000000000005','Branch Scope Guard Test','BRANCH-SCOPE-GUARD');
INSERT INTO public.branches(id,organization_id,name,code)
VALUES ('20000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000005','Guard Branch','GUARD');
INSERT INTO public.roles(id,organization_id,name,is_system) VALUES
('45000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','Org Manager',FALSE),
('45000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000005','Branch Admin',FALSE);
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '45000000-0000-0000-0000-000000000001',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '45000000-0000-0000-0000-000000000002',id FROM public.permissions
WHERE code IN ('roles.manage','memberships.manage');
INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active) VALUES
('55000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000005',NULL,'45000000-0000-0000-0000-000000000001',TRUE),
('55000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000010','10000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-000000000005','45000000-0000-0000-0000-000000000002',TRUE);

-- The caller can manage memberships but is not an administrator in Org A.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);

DO $test$
DECLARE
    v_rejected BOOLEAN;
    v_before_role UUID;
    v_before_audit BIGINT;
BEGIN
    SELECT role_id INTO v_before_role FROM public.memberships
    WHERE id='53000000-0000-0000-0000-000000000002';
    SELECT count(*) INTO v_before_audit FROM public.audit_events
    WHERE organization_id='10000000-0000-0000-0000-000000000003';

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

    -- The status RPC also requires the caller to hold every target permission.
    -- A non-admin memberships.manage operator therefore cannot suspend an
    -- administrator; the target remains active and the authorization is intact.
    v_rejected := FALSE;
    BEGIN
        PERFORM public.set_membership_status('53000000-0000-0000-0000-000000000002',FALSE);
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'You cannot change the status of a member with permissions you do not hold at this scope.'
        THEN v_rejected := TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Non-admin operator suspended a more privileged administrator.'; END IF;
    IF NOT (SELECT is_active FROM public.memberships WHERE id='53000000-0000-0000-0000-000000000002')
    THEN RAISE EXCEPTION 'Rejected status change was not atomic.'; END IF;
    IF (SELECT count(*) FROM public.audit_events
        WHERE organization_id='10000000-0000-0000-0000-000000000003') <> v_before_audit
    THEN RAISE EXCEPTION 'Rejected membership changes left committed audit events.'; END IF;
END
$test$;

-- Only an organization administrator can call the permission replacement RPC.
-- The target admin calls it on their own role; the post-change invariant must
-- reject removal of roles.manage and roll the permission deletion back.
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000010',TRUE);
DO $test$
DECLARE v_rejected BOOLEAN := FALSE; v_before INTEGER;
BEGIN
    SELECT count(*) INTO v_before FROM public.role_permissions
    WHERE role_id='43000000-0000-0000-0000-000000000002';
    BEGIN
        PERFORM public.replace_organization_role_permissions(
            '43000000-0000-0000-0000-000000000002',
            ARRAY['memberships.manage','students.view']
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='The last active organization administrator must be retained.'
        THEN v_rejected:=TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Removing roles.manage from the only admin role was accepted.'; END IF;
    IF (SELECT count(*) FROM public.role_permissions
        WHERE role_id='43000000-0000-0000-0000-000000000002') <> v_before
    THEN RAISE EXCEPTION 'Rejected permission replacement was not atomic.'; END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM public.replace_organization_role_permissions(
            '43000000-0000-0000-0000-000000000002',
            ARRAY[]::TEXT[]
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='The last active organization administrator must be retained.'
        THEN v_rejected:=TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Empty permission replacement removed the only admin.'; END IF;
END
$test$;

-- The actor is a member of the shared admin role in Org B. Removing the
-- permission from this role would demote all three admins, including caller.
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);
DO $test$
DECLARE v_rejected BOOLEAN := FALSE; v_count INTEGER;
BEGIN
    BEGIN
        PERFORM public.replace_organization_role_permissions(
            '44000000-0000-0000-0000-000000000002',
            ARRAY['memberships.manage','students.view']
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM='The last active organization administrator must be retained.'
        THEN v_rejected:=TRUE; ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Removing admin permission from shared role was accepted.'; END IF;
    SELECT count(*) INTO v_count FROM public.role_permissions
    WHERE role_id='44000000-0000-0000-0000-000000000002';
    IF v_count <> 3 THEN RAISE EXCEPTION 'Shared role permission set changed despite rejection.'; END IF;
END
$test$;

-- A branch administrator is not protected as the last organization admin;
-- an organization-wide operator with the target's permissions can suspend it.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);
SELECT public.set_membership_status(
  '55000000-0000-0000-0000-000000000002',
  FALSE
);
RESET ROLE;
DO $test$
BEGIN
    IF (SELECT is_active FROM public.memberships
        WHERE id='55000000-0000-0000-0000-000000000002') IS TRUE
    THEN RAISE EXCEPTION 'Branch-scoped membership could not be suspended.'; END IF;
END
$test$;

-- The branch-only membership does not count as an organization admin.
DO $test$
DECLARE v_count INTEGER;
BEGIN
    SELECT count(DISTINCT m.id) INTO v_count
    FROM public.memberships m
    JOIN public.role_permissions rp ON rp.role_id=m.role_id
    JOIN public.permissions p ON p.id=rp.permission_id
    WHERE m.organization_id='10000000-0000-0000-0000-000000000005'
      AND m.branch_id IS NULL AND m.is_active AND p.code='roles.manage';
    IF v_count <> 1 THEN RAISE EXCEPTION 'Branch-scoped membership affected organization-wide admin count.'; END IF;
END
$test$;

-- With a second independent organization admin, demoting one is permitted.
RESET ROLE;
INSERT INTO public.memberships(id,user_id,organization_id,branch_id,role_id,is_active)
VALUES ('53000000-0000-0000-0000-000000000003','30000000-0000-0000-0000-000000000011',
  '10000000-0000-0000-0000-000000000003',NULL,'43000000-0000-0000-0000-000000000002',TRUE),
       ('53000000-0000-0000-0000-000000000004','30000000-0000-0000-0000-000000000012',
  '10000000-0000-0000-0000-000000000003',NULL,'43000000-0000-0000-0000-000000000002',TRUE);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);
SELECT public.set_membership_role(
  '53000000-0000-0000-0000-000000000002',
  '43000000-0000-0000-0000-000000000003'
);
RESET ROLE;

DO $test$
DECLARE v_count INTEGER;
BEGIN
    SELECT count(DISTINCT m.id) INTO v_count
    FROM public.memberships m
    JOIN public.role_permissions rp ON rp.role_id=m.role_id
    JOIN public.permissions p ON p.id=rp.permission_id
    WHERE m.organization_id='10000000-0000-0000-0000-000000000003'
      AND m.branch_id IS NULL AND m.is_active AND p.code='roles.manage';
    IF v_count <> 2 THEN RAISE EXCEPTION 'Demotion with replacement admins should leave two active admins, got %.',v_count; END IF;
END
$test$;

-- A caller that holds all target permissions may suspend one admin while
-- another independent organization-wide admin remains active.
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '43000000-0000-0000-0000-000000000001',id FROM public.permissions
WHERE code IN ('roles.manage','students.view')
ON CONFLICT DO NOTHING;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000009',TRUE);
SELECT public.set_membership_status('53000000-0000-0000-0000-000000000003',FALSE);
RESET ROLE;

DO $test$
DECLARE v_count INTEGER;
BEGIN
    IF (SELECT is_active FROM public.memberships
        WHERE id='53000000-0000-0000-0000-000000000003') IS TRUE
    THEN RAISE EXCEPTION 'Authorized admin status change did not persist.'; END IF;
    SELECT count(DISTINCT m.id) INTO v_count
    FROM public.memberships m
    JOIN public.role_permissions rp ON rp.role_id=m.role_id
    JOIN public.permissions p ON p.id=rp.permission_id
    WHERE m.organization_id='10000000-0000-0000-0000-000000000003'
      AND m.branch_id IS NULL AND m.is_active AND p.code='roles.manage';
    IF v_count <> 1 THEN RAISE EXCEPTION 'Suspending one of two admins removed the final admin.'; END IF;
END
$test$;

ROLLBACK;
