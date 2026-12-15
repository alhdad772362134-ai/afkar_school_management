-- ============================================================================
-- Afkar School Management - Migration 006: user and membership lifecycle
-- ============================================================================
BEGIN;

CREATE TABLE public.membership_invitations (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id UUID,
    email TEXT NOT NULL CHECK (email = lower(btrim(email))),
    role_id UUID NOT NULL REFERENCES public.roles(id) ON DELETE RESTRICT,
    invited_by UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    expires_at TIMESTAMPTZ NOT NULL,
    accepted_at TIMESTAMPTZ,
    accepted_by UUID REFERENCES public.profiles(id) ON DELETE RESTRICT,
    revoked_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT membership_invitations_branch_org_fkey FOREIGN KEY (branch_id, organization_id)
      REFERENCES public.branches(id, organization_id) ON DELETE CASCADE,
    CONSTRAINT membership_invitations_acceptance_pair CHECK (
      (accepted_at IS NULL AND accepted_by IS NULL) OR (accepted_at IS NOT NULL AND accepted_by IS NOT NULL)),
    CONSTRAINT membership_invitations_terminal_state CHECK (accepted_at IS NULL OR revoked_at IS NULL),
    CONSTRAINT membership_invitations_expiry CHECK (expires_at > created_at)
);
CREATE INDEX membership_invitations_pending_email_idx
ON public.membership_invitations (organization_id, email, expires_at)
WHERE accepted_at IS NULL AND revoked_at IS NULL;
CREATE UNIQUE INDEX membership_invitations_one_pending_per_email
ON public.membership_invitations (organization_id, email)
WHERE accepted_at IS NULL AND revoked_at IS NULL;
ALTER TABLE public.membership_invitations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.membership_invitations FROM PUBLIC, anon, authenticated;

CREATE TABLE public.audit_events (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id UUID,
    actor_user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    action TEXT NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE')),
    entity TEXT NOT NULL,
    entity_id UUID NOT NULL,
    old_data JSONB,
    new_data JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT audit_events_branch_org_fkey FOREIGN KEY (branch_id, organization_id)
      REFERENCES public.branches(id, organization_id) ON DELETE CASCADE
);
CREATE INDEX audit_events_org_created_idx ON public.audit_events (organization_id, created_at DESC);
CREATE INDEX audit_events_branch_created_idx ON public.audit_events (organization_id, branch_id, created_at DESC);
ALTER TABLE public.audit_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.audit_events FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.audit_events TO authenticated;
CREATE POLICY "Authorized users can view scoped audit events" ON public.audit_events
FOR SELECT TO authenticated USING (public.user_has_permission('audit.view', organization_id, branch_id));

CREATE OR REPLACE FUNCTION public.audit_membership_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
    v_old JSONB;
    v_new JSONB;
    v_org UUID;
    v_branch UUID;
    v_id UUID;
BEGIN
    IF TG_OP <> 'INSERT' THEN
      v_old := jsonb_build_object('user_id', OLD.user_id, 'role_id', OLD.role_id,
        'branch_id', OLD.branch_id, 'is_active', OLD.is_active);
    END IF;
    IF TG_OP <> 'DELETE' THEN
      v_new := jsonb_build_object('user_id', NEW.user_id, 'role_id', NEW.role_id,
        'branch_id', NEW.branch_id, 'is_active', NEW.is_active);
    END IF;
    IF TG_OP = 'DELETE' THEN
      v_org := OLD.organization_id; v_branch := OLD.branch_id; v_id := OLD.id;
    ELSE
      v_org := NEW.organization_id; v_branch := NEW.branch_id; v_id := NEW.id;
    END IF;
    INSERT INTO public.audit_events (organization_id, branch_id, actor_user_id, action, entity, entity_id, old_data, new_data)
    VALUES (v_org, v_branch, auth.uid(), TG_OP, 'membership', v_id, v_old, v_new);
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$function$;
CREATE TRIGGER tr_audit_membership_change AFTER INSERT OR UPDATE OR DELETE ON public.memberships
FOR EACH ROW EXECUTE FUNCTION public.audit_membership_change();
REVOKE ALL ON FUNCTION public.audit_membership_change() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_membership_invitation(
 p_email TEXT, p_organization_id UUID, p_branch_id UUID, p_role_id UUID, p_expires_in_hours INTEGER DEFAULT 72)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
 v_email TEXT := lower(btrim(COALESCE(p_email,'')));
 v_invitation_id UUID;
 v_role_org UUID;
 v_role_system BOOLEAN;
 v_code TEXT;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication is required.'; END IF;
 IF v_email !~ '^[a-z0-9._%+-]+@[a-z0-9.-]+\\.[a-z]{2,}$' THEN RAISE EXCEPTION 'A valid email address is required.'; END IF;
 IF p_expires_in_hours IS NULL OR p_expires_in_hours NOT BETWEEN 1 AND 168 THEN RAISE EXCEPTION 'Invitation expiry must be between 1 and 168 hours.'; END IF;
 IF NOT public.user_has_permission('users.manage',p_organization_id,p_branch_id)
 OR NOT public.user_has_permission('memberships.manage',p_organization_id,p_branch_id)
 THEN RAISE EXCEPTION 'Insufficient permission to invite users at this scope.'; END IF;
 IF p_branch_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.branches b WHERE b.id=p_branch_id AND b.organization_id=p_organization_id AND b.is_active)
 THEN RAISE EXCEPTION 'The selected branch is invalid or inactive.'; END IF;
 SELECT organization_id,is_system INTO v_role_org,v_role_system FROM public.roles WHERE id=p_role_id FOR SHARE;
 IF NOT FOUND OR v_role_org IS DISTINCT FROM p_organization_id OR v_role_system IS TRUE
 THEN RAISE EXCEPTION 'The selected role is not assignable in this organization.'; END IF;
 FOR v_code IN SELECT p.code FROM public.role_permissions rp JOIN public.permissions p ON p.id=rp.permission_id WHERE rp.role_id=p_role_id LOOP
   IF NOT public.user_has_permission(v_code,p_organization_id,p_branch_id)
   THEN RAISE EXCEPTION 'The selected role contains permissions you do not hold at this scope.'; END IF;
 END LOOP;
 UPDATE public.membership_invitations SET revoked_at=NOW()
 WHERE organization_id=p_organization_id AND email=v_email
   AND accepted_at IS NULL AND revoked_at IS NULL AND expires_at<=NOW();
 IF EXISTS(SELECT 1 FROM public.membership_invitations i WHERE i.organization_id=p_organization_id AND i.email=v_email
 AND i.accepted_at IS NULL AND i.revoked_at IS NULL)
 THEN RAISE EXCEPTION 'A pending invitation already exists for this email in the organization.'; END IF;
 INSERT INTO public.membership_invitations(organization_id,branch_id,email,role_id,invited_by,expires_at)
 VALUES(p_organization_id,p_branch_id,v_email,p_role_id,auth.uid(),NOW()+make_interval(hours=>p_expires_in_hours))
 RETURNING id INTO v_invitation_id;
 RETURN v_invitation_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_membership_invitation(p_invitation_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE v_org UUID; v_branch UUID;
BEGIN
 SELECT organization_id,branch_id INTO v_org,v_branch FROM public.membership_invitations
 WHERE id=p_invitation_id AND accepted_at IS NULL AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Pending invitation was not found.'; END IF;
 IF NOT public.user_has_permission('users.manage',v_org,v_branch)
 OR NOT public.user_has_permission('memberships.manage',v_org,v_branch)
 THEN RAISE EXCEPTION 'Insufficient permission to revoke this invitation.'; END IF;
 UPDATE public.membership_invitations SET revoked_at=NOW() WHERE id=p_invitation_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_membership_invitation(p_invitation_id UUID,p_full_name TEXT,p_phone TEXT DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
 v_user_id UUID:=auth.uid(); v_email TEXT; v_confirmed_at TIMESTAMPTZ;
 v_invitation public.membership_invitations%ROWTYPE; v_membership_id UUID;
BEGIN
 IF v_user_id IS NULL THEN RAISE EXCEPTION 'Authentication is required to accept an invitation.'; END IF;
 IF p_full_name IS NULL OR length(btrim(p_full_name)) NOT BETWEEN 2 AND 255 THEN RAISE EXCEPTION 'A valid full name is required.'; END IF;
 SELECT lower(btrim(u.email)),u.email_confirmed_at INTO v_email,v_confirmed_at FROM auth.users u WHERE u.id=v_user_id;
 IF v_email IS NULL OR v_confirmed_at IS NULL THEN RAISE EXCEPTION 'A confirmed email account is required.'; END IF;
 SELECT * INTO v_invitation FROM public.membership_invitations WHERE id=p_invitation_id FOR UPDATE;
 IF NOT FOUND OR v_invitation.email<>v_email OR v_invitation.accepted_at IS NOT NULL
 OR v_invitation.revoked_at IS NOT NULL OR v_invitation.expires_at<=NOW()
 THEN RAISE EXCEPTION 'This invitation is invalid, expired, revoked, or already used.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.organizations o WHERE o.id=v_invitation.organization_id AND o.is_active)
 OR (v_invitation.branch_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.branches b
 WHERE b.id=v_invitation.branch_id AND b.organization_id=v_invitation.organization_id AND b.is_active))
 THEN RAISE EXCEPTION 'The invited organization or branch is inactive.'; END IF;
 INSERT INTO public.profiles(id,full_name,email,phone)
 VALUES(v_user_id,btrim(p_full_name),v_email,NULLIF(btrim(COALESCE(p_phone,'')),''))
 ON CONFLICT(id) DO UPDATE SET full_name=EXCLUDED.full_name,email=EXCLUDED.email,
 phone=COALESCE(EXCLUDED.phone,public.profiles.phone),updated_at=NOW();
 INSERT INTO public.memberships(user_id,organization_id,branch_id,role_id)
 VALUES(v_user_id,v_invitation.organization_id,v_invitation.branch_id,v_invitation.role_id)
 RETURNING id INTO v_membership_id;
 UPDATE public.membership_invitations SET accepted_at=NOW(),accepted_by=v_user_id WHERE id=p_invitation_id;
 RETURN v_membership_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_organization_membership(p_user_id UUID,p_organization_id UUID,p_branch_id UUID,p_role_id UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE v_role_org UUID; v_role_system BOOLEAN; v_code TEXT; v_membership_id UUID;
BEGIN
 IF auth.uid() IS NULL OR p_user_id IS NULL OR p_user_id=auth.uid() THEN RAISE EXCEPTION 'A different existing user account is required.'; END IF;
 IF NOT public.user_has_permission('users.manage',p_organization_id,p_branch_id)
 OR NOT public.user_has_permission('memberships.manage',p_organization_id,p_branch_id)
 THEN RAISE EXCEPTION 'Insufficient permission to create a membership at this scope.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=p_user_id) THEN RAISE EXCEPTION 'The target user must have an existing profile.'; END IF;
 IF p_branch_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.branches b WHERE b.id=p_branch_id AND b.organization_id=p_organization_id AND b.is_active)
 THEN RAISE EXCEPTION 'The selected branch is invalid or inactive.'; END IF;
 SELECT organization_id,is_system INTO v_role_org,v_role_system FROM public.roles WHERE id=p_role_id FOR SHARE;
 IF NOT FOUND OR v_role_org IS DISTINCT FROM p_organization_id OR v_role_system IS TRUE
 THEN RAISE EXCEPTION 'The selected role is not assignable in this organization.'; END IF;
 FOR v_code IN SELECT p.code FROM public.role_permissions rp JOIN public.permissions p ON p.id=rp.permission_id WHERE rp.role_id=p_role_id LOOP
 IF NOT public.user_has_permission(v_code,p_organization_id,p_branch_id)
 THEN RAISE EXCEPTION 'The selected role contains permissions you do not hold at this scope.'; END IF; END LOOP;
 INSERT INTO public.memberships(user_id,organization_id,branch_id,role_id)
 VALUES(p_user_id,p_organization_id,p_branch_id,p_role_id) RETURNING id INTO v_membership_id;
 RETURN v_membership_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_membership_status(p_membership_id UUID,p_is_active BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE v_org UUID; v_branch UUID; v_target UUID; v_role UUID; v_active BOOLEAN; v_is_admin BOOLEAN; v_others INTEGER;
BEGIN
 IF p_is_active IS NULL THEN RAISE EXCEPTION 'A membership status is required.'; END IF;
 SELECT organization_id,branch_id,user_id,role_id,is_active INTO v_org,v_branch,v_target,v_role,v_active
 FROM public.memberships WHERE id=p_membership_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Membership was not found.'; END IF;
 IF v_target=auth.uid() THEN RAISE EXCEPTION 'You cannot change your own membership status.'; END IF;
 IF NOT public.user_has_permission('memberships.manage',v_org,v_branch)
 THEN RAISE EXCEPTION 'Insufficient permission to manage this membership.'; END IF;
 IF v_active AND NOT p_is_active THEN
   PERFORM pg_advisory_xact_lock(hashtextextended(v_org::TEXT,0));
   SELECT (EXISTS(SELECT 1 FROM public.role_permissions rp JOIN public.permissions p ON p.id=rp.permission_id
   WHERE rp.role_id=v_role AND p.code='roles.manage') AND v_branch IS NULL) INTO v_is_admin;
   IF v_is_admin THEN
     SELECT count(*) INTO v_others FROM public.memberships m JOIN public.role_permissions rp ON rp.role_id=m.role_id
     JOIN public.permissions p ON p.id=rp.permission_id WHERE m.organization_id=v_org AND m.branch_id IS NULL
     AND m.is_active AND m.id<>p_membership_id AND p.code='roles.manage';
     IF v_others=0 THEN RAISE EXCEPTION 'The last active organization administrator cannot be deactivated.'; END IF;
   END IF;
 END IF;
 UPDATE public.memberships SET is_active=p_is_active,updated_at=NOW() WHERE id=p_membership_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_membership_invitation(TEXT,UUID,UUID,UUID,INTEGER) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.revoke_membership_invitation(UUID) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.accept_membership_invitation(UUID,TEXT,TEXT) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.create_organization_membership(UUID,UUID,UUID,UUID) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.set_membership_status(UUID,BOOLEAN) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_membership_invitation(TEXT,UUID,UUID,UUID,INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_membership_invitation(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_membership_invitation(UUID,TEXT,TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_organization_membership(UUID,UUID,UUID,UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_membership_status(UUID,BOOLEAN) TO authenticated;

COMMENT ON TABLE public.membership_invitations IS 'Private invitations. Email delivery is performed by a server-side Edge Function.';
COMMENT ON TABLE public.audit_events IS 'Append-only membership audit log with scope-filtered reads.';
COMMIT;
 THEN RAISE EXCEPTION 'A valid email address is required.'; END IF;
 IF p_expires_in_hours IS NULL OR p_expires_in_hours NOT BETWEEN 1 AND 168 THEN RAISE EXCEPTION 'Invitation expiry must be between 1 and 168 hours.'; END IF;
 IF NOT public.user_has_permission('users.manage',p_organization_id,p_branch_id)
 OR NOT public.user_has_permission('memberships.manage',p_organization_id,p_branch_id)
 THEN RAISE EXCEPTION 'Insufficient permission to invite users at this scope.'; END IF;
 IF p_branch_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.branches b WHERE b.id=p_branch_id AND b.organization_id=p_organization_id AND b.is_active)
 THEN RAISE EXCEPTION 'The selected branch is invalid or inactive.'; END IF;
 SELECT organization_id,is_system INTO v_role_org,v_role_system FROM public.roles WHERE id=p_role_id FOR SHARE;
 IF NOT FOUND OR v_role_org IS DISTINCT FROM p_organization_id OR v_role_system IS TRUE
 THEN RAISE EXCEPTION 'The selected role is not assignable in this organization.'; END IF;
 FOR v_code IN SELECT p.code FROM public.role_permissions rp JOIN public.permissions p ON p.id=rp.permission_id WHERE rp.role_id=p_role_id LOOP
   IF NOT public.user_has_permission(v_code,p_organization_id,p_branch_id)
   THEN RAISE EXCEPTION 'The selected role contains permissions you do not hold at this scope.'; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM public.membership_invitations i WHERE i.organization_id=p_organization_id AND i.email=v_email
 AND i.accepted_at IS NULL AND i.revoked_at IS NULL AND i.expires_at>NOW())
 THEN RAISE EXCEPTION 'A pending invitation already exists for this email in the organization.'; END IF;
 INSERT INTO public.membership_invitations(organization_id,branch_id,email,role_id,invited_by,expires_at)
 VALUES(p_organization_id,p_branch_id,v_email,p_role_id,auth.uid(),NOW()+make_interval(hours=>p_expires_in_hours))
 RETURNING id INTO v_invitation_id;
 RETURN v_invitation_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_membership_invitation(p_invitation_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE v_org UUID; v_branch UUID;
BEGIN
 SELECT organization_id,branch_id INTO v_org,v_branch FROM public.membership_invitations
 WHERE id=p_invitation_id AND accepted_at IS NULL AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Pending invitation was not found.'; END IF;
 IF NOT public.user_has_permission('users.manage',v_org,v_branch)
 OR NOT public.user_has_permission('memberships.manage',v_org,v_branch)
 THEN RAISE EXCEPTION 'Insufficient permission to revoke this invitation.'; END IF;
 UPDATE public.membership_invitations SET revoked_at=NOW() WHERE id=p_invitation_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_membership_invitation(p_invitation_id UUID,p_full_name TEXT,p_phone TEXT DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
 v_user_id UUID:=auth.uid(); v_email TEXT; v_confirmed_at TIMESTAMPTZ;
 v_invitation public.membership_invitations%ROWTYPE; v_membership_id UUID;
BEGIN
 IF v_user_id IS NULL THEN RAISE EXCEPTION 'Authentication is required to accept an invitation.'; END IF;
 IF p_full_name IS NULL OR length(btrim(p_full_name)) NOT BETWEEN 2 AND 255 THEN RAISE EXCEPTION 'A valid full name is required.'; END IF;
 SELECT lower(btrim(u.email)),u.email_confirmed_at INTO v_email,v_confirmed_at FROM auth.users u WHERE u.id=v_user_id;
 IF v_email IS NULL OR v_confirmed_at IS NULL THEN RAISE EXCEPTION 'A confirmed email account is required.'; END IF;
 SELECT * INTO v_invitation FROM public.membership_invitations WHERE id=p_invitation_id FOR UPDATE;
 IF NOT FOUND OR v_invitation.email<>v_email OR v_invitation.accepted_at IS NOT NULL
 OR v_invitation.revoked_at IS NOT NULL OR v_invitation.expires_at<=NOW()
 THEN RAISE EXCEPTION 'This invitation is invalid, expired, revoked, or already used.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.organizations o WHERE o.id=v_invitation.organization_id AND o.is_active)
 OR (v_invitation.branch_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.branches b
 WHERE b.id=v_invitation.branch_id AND b.organization_id=v_invitation.organization_id AND b.is_active))
 THEN RAISE EXCEPTION 'The invited organization or branch is inactive.'; END IF;
 INSERT INTO public.profiles(id,full_name,email,phone)
 VALUES(v_user_id,btrim(p_full_name),v_email,NULLIF(btrim(COALESCE(p_phone,'')),''))
 ON CONFLICT(id) DO UPDATE SET full_name=EXCLUDED.full_name,email=EXCLUDED.email,
 phone=COALESCE(EXCLUDED.phone,public.profiles.phone),updated_at=NOW();
 INSERT INTO public.memberships(user_id,organization_id,branch_id,role_id)
 VALUES(v_user_id,v_invitation.organization_id,v_invitation.branch_id,v_invitation.role_id)
 RETURNING id INTO v_membership_id;
 UPDATE public.membership_invitations SET accepted_at=NOW(),accepted_by=v_user_id WHERE id=p_invitation_id;
 RETURN v_membership_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_organization_membership(p_user_id UUID,p_organization_id UUID,p_branch_id UUID,p_role_id UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE v_role_org UUID; v_role_system BOOLEAN; v_code TEXT; v_membership_id UUID;
BEGIN
 IF auth.uid() IS NULL OR p_user_id IS NULL OR p_user_id=auth.uid() THEN RAISE EXCEPTION 'A different existing user account is required.'; END IF;
 IF NOT public.user_has_permission('users.manage',p_organization_id,p_branch_id)
 OR NOT public.user_has_permission('memberships.manage',p_organization_id,p_branch_id)
 THEN RAISE EXCEPTION 'Insufficient permission to create a membership at this scope.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=p_user_id) THEN RAISE EXCEPTION 'The target user must have an existing profile.'; END IF;
 IF p_branch_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.branches b WHERE b.id=p_branch_id AND b.organization_id=p_organization_id AND b.is_active)
 THEN RAISE EXCEPTION 'The selected branch is invalid or inactive.'; END IF;
 SELECT organization_id,is_system INTO v_role_org,v_role_system FROM public.roles WHERE id=p_role_id FOR SHARE;
 IF NOT FOUND OR v_role_org IS DISTINCT FROM p_organization_id OR v_role_system IS TRUE
 THEN RAISE EXCEPTION 'The selected role is not assignable in this organization.'; END IF;
 FOR v_code IN SELECT p.code FROM public.role_permissions rp JOIN public.permissions p ON p.id=rp.permission_id WHERE rp.role_id=p_role_id LOOP
 IF NOT public.user_has_permission(v_code,p_organization_id,p_branch_id)
 THEN RAISE EXCEPTION 'The selected role contains permissions you do not hold at this scope.'; END IF; END LOOP;
 INSERT INTO public.memberships(user_id,organization_id,branch_id,role_id)
 VALUES(p_user_id,p_organization_id,p_branch_id,p_role_id) RETURNING id INTO v_membership_id;
 RETURN v_membership_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_membership_status(p_membership_id UUID,p_is_active BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE v_org UUID; v_branch UUID; v_target UUID; v_role UUID; v_active BOOLEAN; v_is_admin BOOLEAN; v_others INTEGER;
BEGIN
 IF p_is_active IS NULL THEN RAISE EXCEPTION 'A membership status is required.'; END IF;
 SELECT organization_id,branch_id,user_id,role_id,is_active INTO v_org,v_branch,v_target,v_role,v_active
 FROM public.memberships WHERE id=p_membership_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Membership was not found.'; END IF;
 IF v_target=auth.uid() THEN RAISE EXCEPTION 'You cannot change your own membership status.'; END IF;
 IF NOT public.user_has_permission('memberships.manage',v_org,v_branch)
 THEN RAISE EXCEPTION 'Insufficient permission to manage this membership.'; END IF;
 IF v_active AND NOT p_is_active THEN
   PERFORM pg_advisory_xact_lock(hashtextextended(v_org::TEXT,0));
   SELECT (EXISTS(SELECT 1 FROM public.role_permissions rp JOIN public.permissions p ON p.id=rp.permission_id
   WHERE rp.role_id=v_role AND p.code='roles.manage') AND v_branch IS NULL) INTO v_is_admin;
   IF v_is_admin THEN
     SELECT count(*) INTO v_others FROM public.memberships m JOIN public.role_permissions rp ON rp.role_id=m.role_id
     JOIN public.permissions p ON p.id=rp.permission_id WHERE m.organization_id=v_org AND m.branch_id IS NULL
     AND m.is_active AND m.id<>p_membership_id AND p.code='roles.manage';
     IF v_others=0 THEN RAISE EXCEPTION 'The last active organization administrator cannot be deactivated.'; END IF;
   END IF;
 END IF;
 UPDATE public.memberships SET is_active=p_is_active,updated_at=NOW() WHERE id=p_membership_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_membership_invitation(TEXT,UUID,UUID,UUID,INTEGER) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.revoke_membership_invitation(UUID) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.accept_membership_invitation(UUID,TEXT,TEXT) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.create_organization_membership(UUID,UUID,UUID,UUID) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.set_membership_status(UUID,BOOLEAN) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_membership_invitation(TEXT,UUID,UUID,UUID,INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_membership_invitation(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_membership_invitation(UUID,TEXT,TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_organization_membership(UUID,UUID,UUID,UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_membership_status(UUID,BOOLEAN) TO authenticated;

COMMENT ON TABLE public.membership_invitations IS 'Private invitations. Email delivery is performed by a server-side Edge Function.';
COMMENT ON TABLE public.audit_events IS 'Append-only membership audit log with scope-filtered reads.';
COMMIT;
