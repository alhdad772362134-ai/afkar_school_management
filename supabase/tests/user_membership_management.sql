\set ON_ERROR_STOP on
BEGIN;

-- The tenant fixtures provide a branch manager, an organization-wide manager,
-- and a separate-organization member. Grant only the permissions required by
-- these lifecycle scenarios.
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT '40000000-0000-0000-0000-000000000001', p.id
FROM public.permissions p
WHERE p.code IN (
    'memberships.manage','memberships.view','users.manage','users.view',
    'hr.manage','hr.view','audit.view'
)
ON CONFLICT DO NOTHING;

INSERT INTO public.roles (id,organization_id,name,is_system)
VALUES
('42000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Limited Branch Role',FALSE),
('42000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Second Admin Role',FALSE),
('42000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','Elevated Role',FALSE);

INSERT INTO public.role_permissions (role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000001',id
FROM public.permissions WHERE code IN ('students.view');
INSERT INTO public.role_permissions (role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000003',id
FROM public.permissions WHERE code IN ('finance.transactions.approve');
INSERT INTO public.role_permissions (role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000002',id
FROM public.permissions WHERE code IN ('memberships.manage','memberships.view','users.manage','users.view','hr.manage','hr.view','audit.view','roles.manage','students.view');

UPDATE public.memberships SET role_id='40000000-0000-0000-0000-000000000001'
WHERE id='50000000-0000-0000-0000-000000000001';
UPDATE public.memberships SET role_id='42000000-0000-0000-0000-000000000002'
WHERE id='50000000-0000-0000-0000-000000000003';

-- The branch manager cannot create an invitation to a different branch.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000001',true);
DO $test$
DECLARE rejected BOOLEAN := FALSE;
BEGIN
    BEGIN
        PERFORM public.create_membership_invitation(
            '10000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            'new-teacher@example.test','New Teacher',NULL,
            '42000000-0000-0000-0000-000000000001',7
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Insufficient permission to invite members at this scope.' THEN
            rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'Branch manager invited a member into another branch.'; END IF;
END
$test$;
RESET ROLE;

-- Organization-wide manager can create and cancel an invitation.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$
DECLARE v_invitation UUID; v_rejected BOOLEAN := FALSE;
BEGIN
    v_invitation := public.create_membership_invitation(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        'new-teacher@example.test','New Teacher','777123456',
        '42000000-0000-0000-0000-000000000001',7
    );
    IF NOT EXISTS (
        SELECT 1 FROM public.membership_invitations
        WHERE id=v_invitation AND invited_by='30000000-0000-0000-0000-000000000003'
    ) THEN RAISE EXCEPTION 'Invitation was not recorded with the expected inviter.'; END IF;

    PERFORM public.cancel_membership_invitation(v_invitation);
    IF NOT EXISTS (
        SELECT 1 FROM public.membership_invitations
        WHERE id=v_invitation AND revoked_at IS NOT NULL
    ) THEN RAISE EXCEPTION 'Invitation cancellation was not recorded.'; END IF;

    BEGIN
        PERFORM public.create_membership_invitation(
            '10000000-0000-0000-0000-000000000001',NULL,
            'too-powerful@example.test','Too Powerful',NULL,
            '42000000-0000-0000-0000-000000000003',7
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'You cannot invite a member with permissions you do not hold at this scope.' THEN
            v_rejected := TRUE;
        ELSE RAISE; END IF;
    END;
    IF NOT v_rejected THEN RAISE EXCEPTION 'Manager assigned permissions they do not hold.'; END IF;
END
$test$;
RESET ROLE;

-- A confirmed invited user can accept only an invitation for their own email.
INSERT INTO auth.users (id,email,email_confirmed_at) VALUES
('30000000-0000-0000-0000-000000000005','new-teacher@example.test',NOW()),
('30000000-0000-0000-0000-000000000006','wrong-person@example.test',NOW());

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$
DECLARE v_invitation UUID;
BEGIN
    v_invitation := public.create_membership_invitation(
        '10000000-0000-0000-0000-000000000001',
        '20000000-0000-0000-0000-000000000002',
        'new-teacher@example.test','New Teacher','777123456',
        '42000000-0000-0000-0000-000000000001',7
    );
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000006',true);
    BEGIN
        PERFORM public.accept_membership_invitation(v_invitation);
        RAISE EXCEPTION 'Wrong user accepted another email address invitation.';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM NOT LIKE 'Invitation not found for the authenticated email address.%' THEN
            RAISE;
        END IF;
    END;
    PERFORM set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000005',true);
    PERFORM public.accept_membership_invitation(v_invitation);
    IF NOT EXISTS (
        SELECT 1 FROM public.memberships
        WHERE user_id='30000000-0000-0000-0000-000000000005'
          AND organization_id='10000000-0000-0000-0000-000000000001'
          AND branch_id='20000000-0000-0000-0000-000000000002'
    ) THEN RAISE EXCEPTION 'Accepted invitation did not create the membership.'; END IF;
END
$test$;
RESET ROLE;

-- HR metadata is writable only by HR managers and audit entries are appended.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$
DECLARE v_record UUID;
BEGIN
    v_record := public.upsert_employee_record(
        (SELECT id FROM public.memberships
         WHERE user_id='30000000-0000-0000-0000-000000000005'
           AND organization_id='10000000-0000-0000-0000-000000000001'),
        'EMP-005','Teacher',CURRENT_DATE,'active'
    );
    IF NOT EXISTS (SELECT 1 FROM public.employee_records WHERE id=v_record) THEN
        RAISE EXCEPTION 'Employee record was not saved.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.audit_logs
        WHERE entity_type='employee_record' AND entity_id=v_record::TEXT
    ) THEN RAISE EXCEPTION 'Employee record mutation was not audited.'; END IF;
END
$test$;
RESET ROLE;

ROLLBACK;
