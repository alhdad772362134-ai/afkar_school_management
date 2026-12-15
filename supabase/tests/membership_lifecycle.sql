\set ON_ERROR_STOP on
BEGIN;
INSERT INTO auth.users(id,email,email_confirmed_at) VALUES
('30000000-0000-0000-0000-000000000005','new.member@example.test',NOW()),
('30000000-0000-0000-0000-000000000006','impostor@example.test',NOW()),
('30000000-0000-0000-0000-000000000007','revoked.person@example.test',NOW()),
('30000000-0000-0000-0000-000000000008','escalation.person@example.test',NOW());
INSERT INTO public.roles(id,organization_id,name,description,is_system) VALUES
('42000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Membership Admin Test','Test administrator',FALSE),
('42000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','New Member Test','Test member',FALSE),
('42000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','Branch Admin Test','Branch administrator',FALSE);
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000001',id FROM public.permissions
WHERE code IN ('users.manage','memberships.manage','audit.view','roles.manage','students.view');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000002',id FROM public.permissions WHERE code='students.view';
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000003',id FROM public.permissions WHERE code IN ('users.manage','memberships.manage');
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000003',id FROM public.permissions WHERE code='students.view'
ON CONFLICT DO NOTHING;
UPDATE public.memberships SET role_id='42000000-0000-0000-0000-000000000001' WHERE id='50000000-0000-0000-0000-000000000003';
UPDATE public.memberships SET role_id='42000000-0000-0000-0000-000000000003' WHERE id='50000000-0000-0000-0000-000000000001';

DO $test$ BEGIN
 IF has_table_privilege('authenticated','public.membership_invitations','INSERT')
 OR has_table_privilege('authenticated','public.membership_invitations','SELECT')
 OR has_table_privilege('authenticated','public.audit_events','INSERT')
 OR has_table_privilege('authenticated','public.audit_events','UPDATE')
 OR has_table_privilege('authenticated','public.audit_events','DELETE')
 THEN RAISE EXCEPTION 'Unexpected direct invitation/audit table privileges.'; END IF;
 IF NOT has_table_privilege('authenticated','public.audit_events','SELECT')
 THEN RAISE EXCEPTION 'Authenticated role lacks RLS-gated audit SELECT.'; END IF;
END $test$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$ DECLARE v_inv UUID; BEGIN
 v_inv:=public.create_membership_invitation('New.Member@example.test',
 '10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',
 '42000000-0000-0000-0000-000000000002',24);
 PERFORM set_config('test.invitation_id',v_inv::TEXT,true);
END $test$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000005',true);
DO $test$ DECLARE v_membership UUID; BEGIN
 v_membership:=public.accept_membership_invitation(current_setting('test.invitation_id')::UUID,'New Member','555-0100');
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE id=v_membership AND user_id='30000000-0000-0000-0000-000000000005'
 AND branch_id='20000000-0000-0000-0000-000000000001' AND role_id='42000000-0000-0000-0000-000000000002' AND is_active)
 THEN RAISE EXCEPTION 'Invitation acceptance created an unexpected membership.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.profiles WHERE id='30000000-0000-0000-0000-000000000005'
 AND email='new.member@example.test') THEN RAISE EXCEPTION 'Invitation acceptance did not create a profile.'; END IF;
END $test$;
RESET ROLE;

DO $test$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.membership_invitations WHERE id=current_setting('test.invitation_id')::UUID
 AND accepted_by='30000000-0000-0000-0000-000000000005' AND accepted_at IS NOT NULL)
 THEN RAISE EXCEPTION 'Invitation was not marked accepted.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.audit_events WHERE entity='membership' AND action='INSERT'
 AND new_data->>'user_id'='30000000-0000-0000-0000-000000000005')
 THEN RAISE EXCEPTION 'Membership creation was not audited.'; END IF;
END $test$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000001',true);
DO $test$ DECLARE rejected BOOLEAN:=FALSE; BEGIN
 BEGIN
  PERFORM public.create_membership_invitation('another@example.test',
   '10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000002',
   '42000000-0000-0000-0000-000000000002',24);
 EXCEPTION WHEN OTHERS THEN
  IF SQLERRM='Insufficient permission to invite users at this scope.' THEN rejected:=TRUE; ELSE RAISE; END IF;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Branch manager invited outside assigned branch.'; END IF;
END $test$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$ DECLARE rejected BOOLEAN:=FALSE; BEGIN
 BEGIN
  PERFORM public.set_membership_status('50000000-0000-0000-0000-000000000003',FALSE);
 EXCEPTION WHEN OTHERS THEN
  IF SQLERRM='You cannot change your own membership status.' THEN rejected:=TRUE; ELSE RAISE; END IF;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'A user changed own membership status.'; END IF;
END $test$;
RESET ROLE;
-- A pending invitation cannot be duplicated for the same organization/email.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$ DECLARE v_inv UUID; rejected BOOLEAN:=FALSE; BEGIN
 v_inv:=public.create_membership_invitation('wrong.person@example.test',
  '10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',
  '42000000-0000-0000-0000-000000000002',24);
 PERFORM set_config('test.wrong_email_invitation',v_inv::TEXT,true);
 BEGIN
  PERFORM public.create_membership_invitation('WRONG.PERSON@example.test',
   '10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',
   '42000000-0000-0000-0000-000000000002',24);
 EXCEPTION WHEN OTHERS THEN
  IF SQLERRM='A pending invitation already exists for this email in the organization.' THEN rejected:=TRUE; ELSE RAISE; END IF;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Duplicate pending invitation was accepted.'; END IF;
END $test$;
RESET ROLE;

-- Verify fixture data with the privileged test connection before switching roles.
DO $test$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id='30000000-0000-0000-0000-000000000006'
   AND lower(btrim(email))='impostor@example.test' AND email_confirmed_at IS NOT NULL) THEN
   RAISE EXCEPTION 'Wrong-email test fixture is not configured as expected.';
 END IF;
END $test$;

-- A different authenticated email cannot accept the invitation.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000006',true);
DO $test$ DECLARE rejected BOOLEAN:=FALSE; BEGIN
 IF auth.uid() IS DISTINCT FROM '30000000-0000-0000-0000-000000000006'::UUID THEN RAISE EXCEPTION 'Wrong-email test is not running as the expected user.'; END IF;
 BEGIN
  PERFORM public.accept_membership_invitation(current_setting('test.wrong_email_invitation')::UUID,'Wrong Person',NULL);
 EXCEPTION WHEN OTHERS THEN
  IF SQLERRM='This invitation is invalid, expired, revoked, or already used.' THEN rejected:=TRUE; ELSE RAISE; END IF;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Invitation was accepted by a different email.'; END IF;
END $test$;
RESET ROLE;

-- Revocation is effective and cannot subsequently be accepted.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $test$ DECLARE v_inv UUID; BEGIN
 v_inv:=public.create_membership_invitation('revoked.person@example.test',
  '10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',
  '42000000-0000-0000-0000-000000000002',24);
 PERFORM set_config('test.revoked_invitation',v_inv::TEXT,true);
 PERFORM public.revoke_membership_invitation(v_inv);
END $test$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000007',true);
DO $test$ DECLARE rejected BOOLEAN:=FALSE; BEGIN
 BEGIN
  PERFORM public.accept_membership_invitation(current_setting('test.revoked_invitation')::UUID,'Revoked Person',NULL);
 EXCEPTION WHEN OTHERS THEN
  IF SQLERRM='This invitation is invalid, expired, revoked, or already used.' THEN rejected:=TRUE; ELSE RAISE; END IF;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Revoked invitation was accepted.'; END IF;
END $test$;
RESET ROLE;

-- A role changed after invitation creation must not silently escalate on acceptance.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000001',true);
DO $test$ DECLARE v_inv UUID; BEGIN
 v_inv:=public.create_membership_invitation('escalation.person@example.test',
  '10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',
  '42000000-0000-0000-0000-000000000002',24);
 PERFORM set_config('test.escalation_invitation',v_inv::TEXT,true);
END $test$;
RESET ROLE;
INSERT INTO public.role_permissions(role_id,permission_id)
SELECT '42000000-0000-0000-0000-000000000002',id FROM public.permissions WHERE code='roles.manage'
ON CONFLICT DO NOTHING;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000008',true);
DO $test$ DECLARE rejected BOOLEAN:=FALSE; BEGIN
 BEGIN
  PERFORM public.accept_membership_invitation(current_setting('test.escalation_invitation')::UUID,'Escalation Person',NULL);
 EXCEPTION WHEN OTHERS THEN
  IF SQLERRM='The invited role now contains permissions that cannot be granted at this scope.' THEN rejected:=TRUE; ELSE RAISE; END IF;
 END;
 IF NOT rejected THEN RAISE EXCEPTION 'Invitation acceptance allowed post-invite role escalation.'; END IF;
END $test$;
RESET ROLE;

ROLLBACK;
