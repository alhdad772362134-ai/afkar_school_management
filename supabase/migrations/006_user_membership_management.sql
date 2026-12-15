-- ============================================================================
-- Afkar School Management - Migration 006: user, membership and staff lifecycle
-- All writes are performed through scoped SECURITY DEFINER RPCs.
-- ============================================================================
BEGIN;

CREATE TABLE public.membership_invitations (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id UUID,
    email TEXT NOT NULL CHECK (email = lower(btrim(email))),
    full_name VARCHAR(255) NOT NULL,
    phone VARCHAR(50),
    role_id UUID NOT NULL REFERENCES public.roles(id) ON DELETE RESTRICT,
    invited_by UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    expires_at TIMESTAMPTZ NOT NULL,
    accepted_at TIMESTAMPTZ,
    accepted_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    revoked_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT membership_invitations_branch_org_fkey
        FOREIGN KEY (branch_id, organization_id)
        REFERENCES public.branches(id, organization_id) ON DELETE CASCADE,
    CONSTRAINT membership_invitations_acceptance_pair
        CHECK ((accepted_at IS NULL AND accepted_by IS NULL)
            OR (accepted_at IS NOT NULL AND accepted_by IS NOT NULL)),
    CONSTRAINT membership_invitations_terminal_state
        CHECK (accepted_at IS NULL OR revoked_at IS NULL)
);

CREATE INDEX membership_invitations_org_created_idx
    ON public.membership_invitations (organization_id, created_at DESC);
CREATE INDEX membership_invitations_email_idx
    ON public.membership_invitations (email);

CREATE UNIQUE INDEX membership_invitations_one_pending_org_scope
    ON public.membership_invitations (organization_id, email)
    WHERE branch_id IS NULL AND accepted_at IS NULL AND revoked_at IS NULL;
CREATE UNIQUE INDEX membership_invitations_one_pending_branch_scope
    ON public.membership_invitations (organization_id, email, branch_id)
    WHERE branch_id IS NOT NULL AND accepted_at IS NULL AND revoked_at IS NULL;

CREATE TABLE public.employee_records (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    employee_number VARCHAR(50),
    job_title VARCHAR(120),
    hire_date DATE,
    employment_status VARCHAR(20) NOT NULL DEFAULT 'active'
        CHECK (employment_status IN ('active','on_leave','suspended','terminated')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (organization_id, user_id)
);

CREATE UNIQUE INDEX employee_records_org_number_unique
    ON public.employee_records (organization_id, lower(btrim(employee_number)))
    WHERE employee_number IS NOT NULL AND btrim(employee_number) <> '';

CREATE INDEX employee_records_org_status_idx
    ON public.employee_records (organization_id, employment_status);

CREATE TABLE public.audit_logs (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id UUID,
    actor_user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    target_user_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    action TEXT NOT NULL,
    entity_type TEXT NOT NULL,
    entity_id TEXT,
    details JSONB NOT NULL DEFAULT '{}'::JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT audit_logs_branch_org_fkey
        FOREIGN KEY (branch_id, organization_id)
        REFERENCES public.branches(id, organization_id) ON DELETE CASCADE
);

CREATE INDEX audit_logs_org_created_idx
    ON public.audit_logs (organization_id, created_at DESC);
CREATE INDEX audit_logs_target_user_idx
    ON public.audit_logs (organization_id, target_user_id, created_at DESC);

ALTER TABLE public.membership_invitations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.employee_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.membership_invitations FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.employee_records FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.audit_logs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.membership_invitations TO authenticated;
GRANT SELECT ON TABLE public.employee_records TO authenticated;
GRANT SELECT ON TABLE public.audit_logs TO authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.audit_logs_id_seq TO authenticated;

CREATE POLICY "Scoped users can view membership invitations"
ON public.membership_invitations FOR SELECT TO authenticated
USING (
    invited_by = (SELECT auth.uid())
    OR public.user_has_permission('memberships.view', organization_id, branch_id)
);

CREATE POLICY "HR users can view employee records"
ON public.employee_records FOR SELECT TO authenticated
USING (public.user_has_permission('hr.view', organization_id, NULL));

CREATE POLICY "Authorized users can view scoped audit logs"
ON public.audit_logs FOR SELECT TO authenticated
USING (public.user_has_permission('audit.view', organization_id, branch_id));

CREATE OR REPLACE FUNCTION public.write_audit_log(
    p_organization_id UUID,
    p_branch_id UUID,
    p_target_user_id UUID,
    p_action TEXT,
    p_entity_type TEXT,
    p_entity_id TEXT,
    p_details JSONB DEFAULT '{}'::JSONB
)
RETURNS VOID
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
    INSERT INTO public.audit_logs (
        organization_id, branch_id, actor_user_id, target_user_id,
        action, entity_type, entity_id, details
    )
    VALUES (
        p_organization_id, p_branch_id, auth.uid(), p_target_user_id,
        p_action, p_entity_type, p_entity_id,
        COALESCE(p_details, '{}'::JSONB)
    );
$function$;

REVOKE ALL ON FUNCTION public.write_audit_log(UUID, UUID, UUID, TEXT, TEXT, TEXT, JSONB)
    FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_membership_invitation(
    p_organization_id UUID,
    p_branch_id UUID,
    p_email TEXT,
    p_full_name TEXT,
    p_phone TEXT,
    p_role_id UUID,
    p_expires_in_days INTEGER DEFAULT 7
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_email TEXT := lower(btrim(COALESCE(p_email, '')));
    v_invitation_id UUID;
    v_role_org UUID;
    v_role_system BOOLEAN;
    v_permission_code TEXT;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication is required.'; END IF;
    IF p_organization_id IS NULL OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       OR p_full_name IS NULL OR length(btrim(p_full_name)) NOT BETWEEN 2 AND 255 THEN
        RAISE EXCEPTION 'A valid email and full name are required.';
    END IF;
    IF p_expires_in_days NOT BETWEEN 1 AND 14 THEN
        RAISE EXCEPTION 'Invitation expiry must be between 1 and 14 days.';
    END IF;
    -- Serialize invitations for the same organization/email/scope and retire
    -- expired pending rows before inserting a replacement.
    PERFORM pg_advisory_xact_lock(hashtextextended(
        p_organization_id::TEXT || ':' || v_email || ':' || COALESCE(p_branch_id::TEXT, 'organization'),
        0
    ));
    UPDATE public.membership_invitations
       SET revoked_at = NOW()
     WHERE organization_id = p_organization_id
       AND email = v_email
       AND branch_id IS NOT DISTINCT FROM p_branch_id
       AND accepted_at IS NULL
       AND revoked_at IS NULL
       AND expires_at <= NOW();

    IF NOT public.user_has_permission('memberships.manage', p_organization_id, p_branch_id) THEN
        RAISE EXCEPTION 'Insufficient permission to invite members at this scope.';
    END IF;

    IF p_branch_id IS NULL
       AND NOT public.user_has_permission('memberships.manage', p_organization_id, NULL) THEN
        RAISE EXCEPTION 'Only organization-wide managers can invite organization-wide members.';
    END IF;

    SELECT r.organization_id, r.is_system
      INTO v_role_org, v_role_system
      FROM public.roles r
     WHERE r.id = p_role_id
     FOR SHARE;

    IF NOT FOUND OR v_role_org IS DISTINCT FROM p_organization_id OR v_role_system IS TRUE THEN
        RAISE EXCEPTION 'The selected role does not belong to this organization or is protected.';
    END IF;

    FOR v_permission_code IN
        SELECT p.code
        FROM public.role_permissions rp
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE rp.role_id = p_role_id
    LOOP
        IF NOT public.user_has_permission(v_permission_code, p_organization_id, p_branch_id) THEN
            RAISE EXCEPTION 'You cannot invite a member with permissions you do not hold at this scope.';
        END IF;
    END LOOP;

    IF EXISTS (
        SELECT 1 FROM public.profiles p
        JOIN public.memberships m ON m.user_id = p.id
        WHERE lower(p.email) = v_email
          AND m.organization_id = p_organization_id
          AND (m.branch_id IS NULL OR p_branch_id IS NULL OR m.branch_id = p_branch_id)
          AND m.is_active IS TRUE
    ) THEN
        RAISE EXCEPTION 'This user already has an active membership at the selected scope.';
    END IF;

    INSERT INTO public.membership_invitations (
        organization_id, branch_id, email, full_name, phone,
        role_id, invited_by, expires_at
    )
    VALUES (
        p_organization_id, p_branch_id, v_email, btrim(p_full_name),
        NULLIF(btrim(COALESCE(p_phone, '')), ''), p_role_id, auth.uid(),
        NOW() + make_interval(days => p_expires_in_days)
    )
    RETURNING id INTO v_invitation_id;

    PERFORM public.write_audit_log(
        p_organization_id, p_branch_id, NULL, 'membership.invitation_created',
        'membership_invitation', v_invitation_id::TEXT,
        jsonb_build_object('email', v_email, 'role_id', p_role_id)
    );

    RETURN v_invitation_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_membership_invitation(p_invitation_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE v_invitation public.membership_invitations%ROWTYPE;
BEGIN
    SELECT * INTO v_invitation
    FROM public.membership_invitations
    WHERE id = p_invitation_id
    FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Invitation was not found.'; END IF;
    IF NOT public.user_has_permission(
        'memberships.manage', v_invitation.organization_id, v_invitation.branch_id
    ) THEN RAISE EXCEPTION 'Insufficient permission to cancel this invitation.'; END IF;
    IF v_invitation.accepted_at IS NOT NULL THEN
        RAISE EXCEPTION 'An accepted invitation cannot be cancelled.';
    END IF;

    UPDATE public.membership_invitations SET revoked_at = NOW()
    WHERE id = p_invitation_id AND revoked_at IS NULL;

    PERFORM public.write_audit_log(
        v_invitation.organization_id, v_invitation.branch_id, NULL,
        'membership.invitation_cancelled', 'membership_invitation',
        p_invitation_id::TEXT, '{}'::JSONB
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_membership_invitation(p_invitation_id UUID)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id UUID := auth.uid();
    v_email TEXT;
    v_confirmed_at TIMESTAMPTZ;
    v_invitation public.membership_invitations%ROWTYPE;
    v_membership_id UUID;
    v_inviter_authorized BOOLEAN;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'Authentication is required.'; END IF;

    SELECT lower(btrim(u.email)), u.email_confirmed_at
      INTO v_email, v_confirmed_at
      FROM auth.users u WHERE u.id = v_user_id;

    IF v_email IS NULL OR v_confirmed_at IS NULL THEN
        RAISE EXCEPTION 'A confirmed email account is required to accept this invitation.';
    END IF;

    SELECT * INTO v_invitation
      FROM public.membership_invitations
     WHERE id = p_invitation_id
     FOR UPDATE;

    IF NOT FOUND OR v_invitation.email <> v_email THEN
        RAISE EXCEPTION 'Invitation not found for the authenticated email address.';
    END IF;
    IF v_invitation.accepted_at IS NOT NULL OR v_invitation.revoked_at IS NOT NULL
       OR v_invitation.expires_at <= NOW() THEN
        RAISE EXCEPTION 'This invitation is no longer active.';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id = m.role_id
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE m.user_id = v_invitation.invited_by
          AND m.organization_id = v_invitation.organization_id
          AND m.is_active IS TRUE
          AND (m.branch_id IS NULL OR m.branch_id = v_invitation.branch_id)
          AND p.code = 'memberships.manage'
          AND (
              m.branch_id IS NULL
              OR v_invitation.branch_id IS NOT NULL
          )
    ) INTO v_inviter_authorized;

    IF NOT v_inviter_authorized THEN
        RAISE EXCEPTION 'The inviter no longer has permission to manage this membership scope.';
    END IF;

    -- Re-check the complete role permission set at acceptance time. Role
    -- permissions or inviter memberships may have changed since the invite
    -- was created; an old invitation must never become a privilege-escalation
    -- path.
    IF EXISTS (
        SELECT 1
        FROM public.role_permissions invited_rp
        JOIN public.permissions invited_p ON invited_p.id = invited_rp.permission_id
        WHERE invited_rp.role_id = v_invitation.role_id
          AND NOT EXISTS (
              SELECT 1
              FROM public.memberships inviter_m
              JOIN public.role_permissions inviter_rp ON inviter_rp.role_id = inviter_m.role_id
              JOIN public.permissions inviter_p ON inviter_p.id = inviter_rp.permission_id
              WHERE inviter_m.user_id = v_invitation.invited_by
                AND inviter_m.organization_id = v_invitation.organization_id
                AND inviter_m.is_active IS TRUE
                AND (inviter_m.branch_id IS NULL
                     OR inviter_m.branch_id = v_invitation.branch_id)
                AND inviter_p.code = invited_p.code
          )
    ) THEN
        RAISE EXCEPTION 'The inviter no longer holds every permission in the invited role.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.memberships
        WHERE user_id = v_user_id
          AND organization_id = v_invitation.organization_id
          AND branch_id IS NOT DISTINCT FROM v_invitation.branch_id
    ) THEN
        RAISE EXCEPTION 'A membership already exists for this user at the selected scope.';
    END IF;

    INSERT INTO public.profiles (id, full_name, email, phone)
    VALUES (v_user_id, v_invitation.full_name, v_email, v_invitation.phone)
    ON CONFLICT (id) DO UPDATE
       SET email = EXCLUDED.email,
           full_name = CASE
               WHEN public.profiles.full_name IS NULL OR btrim(public.profiles.full_name) = ''
               THEN EXCLUDED.full_name ELSE public.profiles.full_name END,
           phone = COALESCE(public.profiles.phone, EXCLUDED.phone),
           updated_at = NOW();

    INSERT INTO public.memberships (
        user_id, organization_id, branch_id, role_id
    )
    VALUES (
        v_user_id, v_invitation.organization_id, v_invitation.branch_id, v_invitation.role_id
    )
    RETURNING id INTO v_membership_id;

    UPDATE public.membership_invitations
       SET accepted_at = NOW(), accepted_by = v_user_id
     WHERE id = p_invitation_id;

    PERFORM public.write_audit_log(
        v_invitation.organization_id, v_invitation.branch_id, v_user_id,
        'membership.invitation_accepted', 'membership', v_membership_id::TEXT,
        jsonb_build_object('invitation_id', p_invitation_id)
    );

    RETURN v_membership_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_membership_active(
    p_membership_id UUID,
    p_is_active BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_membership public.memberships%ROWTYPE;
    v_remaining_admins INTEGER;
BEGIN
    IF p_is_active IS NULL THEN RAISE EXCEPTION 'Membership state is required.'; END IF;

    SELECT * INTO v_membership
    FROM public.memberships
    WHERE id = p_membership_id
    FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Membership was not found.'; END IF;
    IF v_membership.user_id = auth.uid() THEN
        RAISE EXCEPTION 'You cannot change your own membership state.';
    END IF;
    IF NOT public.user_has_permission(
        'memberships.manage', v_membership.organization_id, v_membership.branch_id
    ) THEN
        RAISE EXCEPTION 'Insufficient permission to manage this membership.';
    END IF;

    IF v_membership.is_active IS TRUE AND p_is_active IS FALSE
       AND v_membership.branch_id IS NULL
       AND EXISTS (SELECT 1 FROM public.memberships
                   WHERE organization_id = v_membership.organization_id
                   AND branch_id IS NULL
                   AND id <> p_membership_id
                   AND is_active IS TRUE
                   AND role_id IN (
                       SELECT rp.role_id FROM public.role_permissions rp
                       JOIN public.permissions p ON p.id=rp.permission_id
                       WHERE p.code='roles.manage'
                   )) THEN
        -- Lock the tenant row so two concurrent administrators cannot each
        -- deactivate the other and leave the organization without an admin.
        PERFORM 1 FROM public.organizations
         WHERE id = v_membership.organization_id
         FOR UPDATE;
    END IF;

    IF v_membership.is_active IS TRUE AND p_is_active IS FALSE
       AND v_membership.branch_id IS NULL
       AND EXISTS (
           SELECT 1 FROM public.role_permissions rp
           JOIN public.permissions p ON p.id=rp.permission_id
           WHERE rp.role_id=v_membership.role_id AND p.code='roles.manage'
       ) THEN
        SELECT count(*) INTO v_remaining_admins
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id=m.role_id
        JOIN public.permissions p ON p.id=rp.permission_id AND p.code='roles.manage'
        WHERE m.organization_id=v_membership.organization_id
          AND m.branch_id IS NULL AND m.is_active IS TRUE
          AND m.id <> p_membership_id;
        IF v_remaining_admins = 0 THEN
            RAISE EXCEPTION 'Cannot deactivate the last organization-wide administrator.';
        END IF;
    END IF;

    UPDATE public.memberships SET is_active=p_is_active, updated_at=NOW()
    WHERE id=p_membership_id;

    PERFORM public.write_audit_log(
        v_membership.organization_id, v_membership.branch_id, v_membership.user_id,
        CASE WHEN p_is_active THEN 'membership.activated' ELSE 'membership.deactivated' END,
        'membership', p_membership_id::TEXT, '{}'::JSONB
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_member_profile(
    p_membership_id UUID,
    p_full_name TEXT,
    p_phone TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE v_membership public.memberships%ROWTYPE;
BEGIN
    SELECT * INTO v_membership
    FROM public.memberships
    WHERE id=p_membership_id
    FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Membership was not found.'; END IF;
    IF NOT public.user_has_permission(
        'users.manage', v_membership.organization_id, v_membership.branch_id
    ) THEN RAISE EXCEPTION 'Insufficient permission to update this profile.'; END IF;
    IF p_full_name IS NULL OR length(btrim(p_full_name)) NOT BETWEEN 2 AND 255 THEN
        RAISE EXCEPTION 'Full name must contain 2 to 255 characters.';
    END IF;

    UPDATE public.profiles
       SET full_name=btrim(p_full_name),
           phone=NULLIF(btrim(COALESCE(p_phone,'')), ''),
           updated_at=NOW()
     WHERE id=v_membership.user_id;

    PERFORM public.write_audit_log(
        v_membership.organization_id, v_membership.branch_id, v_membership.user_id,
        'profile.updated', 'profile', v_membership.user_id::TEXT,
        jsonb_build_object('full_name', btrim(p_full_name), 'phone_changed', p_phone IS NOT NULL)
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.upsert_employee_record(
    p_membership_id UUID,
    p_employee_number TEXT,
    p_job_title TEXT,
    p_hire_date DATE,
    p_employment_status TEXT DEFAULT 'active'
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_membership public.memberships%ROWTYPE;
    v_record_id UUID;
BEGIN
    SELECT * INTO v_membership
    FROM public.memberships
    WHERE id=p_membership_id
    FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Membership was not found.'; END IF;
    IF NOT public.user_has_permission('hr.manage', v_membership.organization_id, NULL) THEN
        RAISE EXCEPTION 'Insufficient permission to manage employee records.';
    END IF;
    IF p_employment_status NOT IN ('active','on_leave','suspended','terminated') THEN
        RAISE EXCEPTION 'Invalid employment status.';
    END IF;
    IF p_employee_number IS NOT NULL AND length(btrim(p_employee_number)) > 50 THEN
        RAISE EXCEPTION 'Employee number is too long.';
    END IF;

    INSERT INTO public.employee_records (
        organization_id, user_id, employee_number, job_title, hire_date, employment_status
    )
    VALUES (
        v_membership.organization_id, v_membership.user_id,
        NULLIF(btrim(COALESCE(p_employee_number,'')), ''),
        NULLIF(btrim(COALESCE(p_job_title,'')), ''),
        p_hire_date, p_employment_status
    )
    ON CONFLICT (organization_id,user_id) DO UPDATE
       SET employee_number=EXCLUDED.employee_number,
           job_title=EXCLUDED.job_title,
           hire_date=EXCLUDED.hire_date,
           employment_status=EXCLUDED.employment_status,
           updated_at=NOW()
    RETURNING id INTO v_record_id;

    PERFORM public.write_audit_log(
        v_membership.organization_id, v_membership.branch_id, v_membership.user_id,
        'employee_record.upserted', 'employee_record', v_record_id::TEXT,
        jsonb_build_object('employee_number', p_employee_number,
                           'job_title', p_job_title,
                           'employment_status', p_employment_status)
    );

    RETURN v_record_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_membership_invitation(UUID, UUID, TEXT, TEXT, TEXT, UUID, INTEGER)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.cancel_membership_invitation(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.accept_membership_invitation(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_membership_active(UUID, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.update_member_profile(UUID, TEXT, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.upsert_employee_record(UUID, TEXT, TEXT, DATE, TEXT) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.create_membership_invitation(UUID, UUID, TEXT, TEXT, TEXT, UUID, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_membership_invitation(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_membership_invitation(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_membership_active(UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_member_profile(UUID, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.upsert_employee_record(UUID, TEXT, TEXT, DATE, TEXT) TO authenticated;

COMMENT ON TABLE public.membership_invitations IS
'Pending, scoped invitations. Auth user creation and email delivery are handled only by a trusted Edge Function.';
COMMENT ON TABLE public.employee_records IS
'Organization-scoped employment metadata; access is restricted to HR permissions.';
COMMENT ON TABLE public.audit_logs IS
'Append-only audit events written by trusted SECURITY DEFINER procedures.';

COMMIT;
