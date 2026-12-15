\set ON_ERROR_STOP on
BEGIN;

-- Create two organization-scoped roles and attach controlled permission sets.
INSERT INTO public.roles (id, organization_id, name, description, is_system) VALUES
('41000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Branch Manager Test','Branch-scoped test role',FALSE),
('41000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Organization Admin Test','Organization-wide test role',FALSE);

INSERT INTO public.role_permissions (role_id, permission_id)
SELECT '41000000-0000-0000-0000-000000000001', id
FROM public.permissions WHERE code IN ('students.view','attendance.view');

INSERT INTO public.role_permissions (role_id, permission_id)
SELECT '41000000-0000-0000-0000-000000000002', id
FROM public.permissions
WHERE code IN (
    'roles.manage','memberships.manage','students.view','students.create',
    'attendance.view','attendance.record','branches.manage','users.manage'
);

UPDATE public.memberships
SET role_id='41000000-0000-0000-0000-000000000001'
WHERE id='50000000-0000-0000-0000-000000000001';

UPDATE public.memberships
SET role_id='41000000-0000-0000-0000-000000000002'
WHERE id='50000000-0000-0000-0000-000000000003';

DO $test$
BEGIN
    IF has_table_privilege('authenticated','public.roles','INSERT')
       OR has_table_privilege('authenticated','public.role_permissions','INSERT')
       OR has_table_privilege('authenticated','public.memberships','UPDATE')
       OR has_table_privilege('authenticated','public.permissions','UPDATE') THEN
        RAISE EXCEPTION 'Authenticated clients unexpectedly have direct RBAC table mutation privileges.';
    END IF;
    IF has_function_privilege('anon','public.create_organization_role(uuid,text,text,text[])','EXECUTE')
       OR has_function_privilege('anon','public.replace_organization_role_permissions(uuid,text[])','EXECUTE')
       OR has_function_privilege('anon','public.set_membership_role(uuid,uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'anon unexpectedly has execute privileges on RBAC RPCs.';
    END IF;
END
$test$;

-- A branch-scoped member can use permissions only in their assigned branch.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000001',true);
DO $test$
DECLARE rejected BOOLEAN := FALSE;
BEGIN
    IF NOT public.user_has_permission(
        'students.view','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001'
    ) THEN RAISE EXCEPTION 'Branch permission should be granted in Branch A.'; END IF;

    IF public.user_has_permission(
        'students.view','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000002'
    ) THEN RAISE EXCEPTION 'Branch A permission leaked into Branch B.'; END IF;

    IF public.user_has_permission('roles.manage','10000000-0000-0000-0000-000000000001',NULL) THEN
        RAISE EXCEPTION 'Branch-scoped user unexpectedly has organization-wide role management.';
    END IF;

    BEGIN
        PERFORM public.create_organization_role(
            '10000000-0000-0000-0000-000000000001','Unauthorized Role','Should fail',
            ARRAY['students.view']
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Insufficient permission to manage organization roles.' THEN
            rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'Branch-scoped user created an organization role.'; END IF;
END
$test$;
RESET ROLE;

-- An organization-wide administrator can create constrained roles and assign
-- them to another member, but cannot grant permissions they do not hold.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$
DECLARE
    v_role_id UUID;
    v_rejected BOOLEAN := FALSE;
    v_count INTEGER;
BEGIN
    IF NOT public.user_has_permission('roles.manage','10000000-0000-0000-0000-000000000001',NULL)
       OR NOT public.user_has_permission('memberships.manage','10000000-0000-0000-0000-000000000001',NULL) THEN
        RAISE EXCEPTION 'Organization-wide administrator permissions are missing.';
    END IF;

    v_role_id := public.create_organization_role(
        '10000000-0000-0000-0000-000000000001',
        'Teacher Test',
        'A limited teaching role',
        ARRAY['students.view','attendance.view']
    );

    SELECT count(*) INTO v_count
    FROM public.role_permissions rp
    JOIN public.permissions p ON p.id=rp.permission_id
    WHERE rp.role_id=v_role_id AND p.code IN ('students.view','attendance.view');
    IF v_count <> 2 THEN RAISE EXCEPTION 'Created role permission set is incorrect.'; END IF;

    PERFORM public.set_membership_role(
        '50000000-0000-0000-0000-000000000002',
        v_role_id
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.memberships
        WHERE id='50000000-0000-0000-0000-000000000002' AND role_id=v_role_id
    ) THEN RAISE EXCEPTION 'Membership role assignment did not persist.'; END IF;

    BEGIN
        PERFORM public.create_organization_role(
            '10000000-0000-0000-0000-000000000001',
            'Escalation Attempt',
            'Must be rejected',
            ARRAY['students.view','finance.transactions.approve']
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'You cannot grant permissions that you do not hold organization-wide.' THEN
            v_rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Role creation allowed permission escalation.'; END IF;

    v_rejected := FALSE;
    BEGIN
        PERFORM public.set_membership_role(
            '50000000-0000-0000-0000-000000000004',
            v_role_id
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Insufficient permission to manage this membership.' THEN
            v_rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Cross-organization membership assignment was not rejected.'; END IF;
END
$test$;
RESET ROLE;

ROLLBACK;
