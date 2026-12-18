-- ============================================================================
-- Afkar School Management - Migration 007: preserve the last organization admin
-- ============================================================================
BEGIN;

-- All RPCs that can remove effective organization-wide roles must serialize on
-- this transaction-scoped organization lock before locking membership/role rows.
-- The assertion is intentionally evaluated after the proposed mutation; an
-- exception rolls the entire RPC transaction back, including audit triggers.
CREATE OR REPLACE FUNCTION public.assert_organization_has_active_admin(
    p_organization_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.memberships AS m
        WHERE m.organization_id = p_organization_id
          AND m.branch_id IS NULL
          AND m.is_active IS TRUE
          AND EXISTS (
              SELECT 1
              FROM public.role_permissions AS rp
              JOIN public.permissions AS p ON p.id = rp.permission_id
              WHERE rp.role_id = m.role_id
                AND p.code = 'roles.manage'
          )
    ) THEN
        RAISE EXCEPTION 'The last active organization administrator must be retained.';
    END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.assert_organization_has_active_admin(UUID)
    FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.set_membership_role(
    p_membership_id UUID,
    p_role_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id UUID;
    v_branch_id UUID;
    v_member_user_id UUID;
    v_role_organization_id UUID;
    v_role_is_system BOOLEAN;
    v_removes_active_admin BOOLEAN := FALSE;
BEGIN
    IF pg_catalog.current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION 'Last-admin protection requires READ COMMITTED transaction isolation.';
    END IF;
    -- Read the tenant key without taking a row lock. Every protected RPC takes
    -- the organization lock before any FOR UPDATE/FOR SHARE row lock.
    SELECT m.organization_id
      INTO v_organization_id
      FROM public.memberships AS m
     WHERE m.id = p_membership_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Membership was not found.';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_organization_id::TEXT, 0)
    );

    -- Re-read after obtaining the shared organization lock; never trust the
    -- pre-lock snapshot for authorization or the target's current state.
    SELECT m.organization_id, m.branch_id, m.user_id
      INTO v_organization_id, v_branch_id, v_member_user_id
      FROM public.memberships AS m
     WHERE m.id = p_membership_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Membership was not found.';
    END IF;
    IF v_member_user_id = auth.uid() THEN
        RAISE EXCEPTION 'You cannot change your own membership role.';
    END IF;
    IF NOT public.user_has_permission('memberships.manage', v_organization_id, v_branch_id) THEN
        RAISE EXCEPTION 'Insufficient permission to manage this membership.';
    END IF;

    SELECT r.organization_id, r.is_system
      INTO v_role_organization_id, v_role_is_system
      FROM public.roles AS r
     WHERE r.id = p_role_id
     FOR SHARE;

    IF NOT FOUND
       OR v_role_organization_id IS DISTINCT FROM v_organization_id
       OR v_role_is_system IS TRUE THEN
        RAISE EXCEPTION 'The selected role is not an assignable role in this organization.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.role_permissions AS rp
        JOIN public.permissions AS p ON p.id = rp.permission_id
        WHERE rp.role_id = p_role_id
          AND NOT public.user_has_permission(p.code, v_organization_id, v_branch_id)
    ) THEN
        RAISE EXCEPTION 'You cannot assign a role containing permissions you do not hold at this scope.';
    END IF;

    -- Only run the invariant assertion when this exact change removes an
    -- effective organization-wide administrator. Unrelated member/branch
    -- changes must remain possible even if legacy data is already unhealthy.
    SELECT
        v_branch_id IS NULL
        AND EXISTS (
            SELECT 1 FROM public.memberships AS m
            JOIN public.role_permissions AS rp ON rp.role_id = m.role_id
            JOIN public.permissions AS p ON p.id = rp.permission_id
            WHERE m.id = p_membership_id
              AND m.is_active IS TRUE
              AND p.code = 'roles.manage'
        )
        AND NOT EXISTS (
            SELECT 1 FROM public.role_permissions AS rp
            JOIN public.permissions AS p ON p.id = rp.permission_id
            WHERE rp.role_id = p_role_id
              AND p.code = 'roles.manage'
        )
      INTO v_removes_active_admin;

    UPDATE public.memberships
       SET role_id = p_role_id,
           updated_at = NOW()
     WHERE id = p_membership_id;

    IF v_removes_active_admin THEN
        PERFORM public.assert_organization_has_active_admin(v_organization_id);
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.replace_organization_role_permissions(
    p_role_id UUID,
    p_permission_codes TEXT[]
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id UUID;
    v_codes TEXT[] := COALESCE(p_permission_codes, ARRAY[]::TEXT[]);
    v_removes_active_admin BOOLEAN := FALSE;
BEGIN
    IF pg_catalog.current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION 'Last-admin protection requires READ COMMITTED transaction isolation.';
    END IF;
    -- Resolve the organization first, then serialize every permission change
    -- with membership role/status changes in that same organization.
    SELECT r.organization_id
      INTO v_organization_id
      FROM public.roles AS r
     WHERE r.id = p_role_id
       AND r.organization_id IS NOT NULL
       AND r.is_system IS FALSE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Organization role was not found or is protected.';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_organization_id::TEXT, 0)
    );

    SELECT r.organization_id
      INTO v_organization_id
      FROM public.roles AS r
     WHERE r.id = p_role_id
       AND r.organization_id IS NOT NULL
       AND r.is_system IS FALSE
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Organization role was not found or is protected.';
    END IF;
    IF NOT public.user_has_permission('roles.manage', v_organization_id, NULL) THEN
        RAISE EXCEPTION 'Insufficient permission to manage organization roles.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM unnest(v_codes) AS requested(code)
        LEFT JOIN public.permissions AS p ON p.code = requested.code
        WHERE requested.code IS NULL OR p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'One or more requested permission codes do not exist.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM unnest(v_codes) AS requested(code)
        WHERE NOT public.user_has_permission(requested.code, v_organization_id, NULL)
    ) THEN
        RAISE EXCEPTION 'You cannot grant permissions that you do not hold organization-wide.';
    END IF;

    -- A permission replacement is relevant to the invariant only when this
    -- role currently backs at least one active organization-wide admin and the
    -- replacement removes roles.manage. This also handles shared roles.
    SELECT
        NOT ('roles.manage' = ANY(v_codes))
        AND EXISTS (
            SELECT 1
            FROM public.memberships AS m
            JOIN public.role_permissions AS rp ON rp.role_id = m.role_id
            JOIN public.permissions AS p ON p.id = rp.permission_id
            WHERE m.organization_id = v_organization_id
              AND m.branch_id IS NULL
              AND m.is_active IS TRUE
              AND m.role_id = p_role_id
              AND p.code = 'roles.manage'
        )
      INTO v_removes_active_admin;

    DELETE FROM public.role_permissions
     WHERE role_id = p_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT p_role_id, p.id
    FROM public.permissions AS p
    JOIN (
        SELECT DISTINCT code
        FROM unnest(v_codes) AS requested(code)
    ) AS requested ON requested.code = p.code;

    IF v_removes_active_admin THEN
        -- This catches removal of roles.manage from a role shared by every
        -- organization administrator, including the caller's own effective role.
        PERFORM public.assert_organization_has_active_admin(v_organization_id);
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_membership_status(
    p_membership_id UUID,
    p_is_active BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id UUID;
    v_branch_id UUID;
    v_target_user_id UUID;
    v_role_id UUID;
    v_deactivates_active_admin BOOLEAN := FALSE;
BEGIN
    IF pg_catalog.current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION 'Last-admin protection requires READ COMMITTED transaction isolation.';
    END IF;
    IF p_is_active IS NULL THEN
        RAISE EXCEPTION 'A membership status is required.';
    END IF;

    SELECT m.organization_id
      INTO v_organization_id
      FROM public.memberships AS m
     WHERE m.id = p_membership_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Membership was not found.';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_organization_id::TEXT, 0)
    );

    SELECT m.organization_id, m.branch_id, m.user_id, m.role_id
      INTO v_organization_id, v_branch_id, v_target_user_id, v_role_id
      FROM public.memberships AS m
     WHERE m.id = p_membership_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Membership was not found.';
    END IF;
    IF v_target_user_id = auth.uid() THEN
        RAISE EXCEPTION 'You cannot change your own membership status.';
    END IF;
    IF NOT public.user_has_permission('memberships.manage', v_organization_id, v_branch_id) THEN
        RAISE EXCEPTION 'Insufficient permission to manage this membership.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.role_permissions AS rp
        JOIN public.permissions AS p ON p.id = rp.permission_id
        WHERE rp.role_id = v_role_id
          AND NOT public.user_has_permission(p.code, v_organization_id, v_branch_id)
    ) THEN
        RAISE EXCEPTION 'You cannot change the status of a member with permissions you do not hold at this scope.';
    END IF;

    SELECT
        p_is_active IS FALSE
        AND v_branch_id IS NULL
        AND EXISTS (
            SELECT 1
            FROM public.role_permissions AS rp
            JOIN public.permissions AS p ON p.id = rp.permission_id
            WHERE rp.role_id = v_role_id
              AND p.code = 'roles.manage'
        )
        AND EXISTS (
            SELECT 1 FROM public.memberships AS m
            WHERE m.id = p_membership_id AND m.is_active IS TRUE
        )
      INTO v_deactivates_active_admin;

    UPDATE public.memberships
       SET is_active = p_is_active,
           updated_at = NOW()
     WHERE id = p_membership_id;

    IF v_deactivates_active_admin THEN
        PERFORM public.assert_organization_has_active_admin(v_organization_id);
    END IF;
END;
$function$;

COMMENT ON FUNCTION public.assert_organization_has_active_admin(UUID)
IS 'Raises unless the organization retains at least one active organization-wide membership whose effective role grants roles.manage.';
COMMENT ON FUNCTION public.set_membership_role(UUID, UUID)
IS 'Changes another member role within the caller managed scope; serializes on the organization guard and preserves an active organization administrator.';
COMMENT ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[])
IS 'Atomically replaces role permissions; serializes on the organization guard and preserves an active organization administrator.';
COMMENT ON FUNCTION public.set_membership_status(UUID, BOOLEAN)
IS 'Changes another membership status; serializes on the organization guard and preserves an active organization administrator.';

COMMIT;
