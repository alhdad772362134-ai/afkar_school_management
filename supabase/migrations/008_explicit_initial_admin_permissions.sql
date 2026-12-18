-- ============================================================================
-- Afkar School Management - Migration 008: freeze initial administrator grants
-- ============================================================================
BEGIN;

-- The initial administrator receives an explicit, reviewed snapshot of the
-- permission catalog. Future catalog additions must not silently become
-- administrator grants through a CROSS JOIN over every permission row.
CREATE OR REPLACE FUNCTION public.bootstrap_initial_organization(
    p_organization_name TEXT,
    p_organization_code TEXT,
    p_branch_name TEXT,
    p_branch_code TEXT,
    p_full_name TEXT,
    p_phone TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id UUID := auth.uid();
    v_email TEXT;
    v_email_confirmed_at TIMESTAMPTZ;
    v_authorization public.initial_admin_allowlist%ROWTYPE;
    v_organization_id UUID;
    v_branch_id UUID;
    v_role_id UUID;
    v_membership_id UUID;
    v_organization_code TEXT;
    v_branch_code TEXT;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to initialize the institution.';
    END IF;

    SELECT u.email, u.email_confirmed_at
      INTO v_email, v_email_confirmed_at
      FROM auth.users AS u
     WHERE u.id = v_user_id;

    IF v_email IS NULL OR v_email_confirmed_at IS NULL THEN
        RAISE EXCEPTION 'A confirmed email account is required for initial setup.';
    END IF;

    v_email := lower(btrim(v_email));

    SELECT a.* INTO v_authorization
      FROM public.initial_admin_allowlist AS a
     WHERE a.email = v_email
     FOR UPDATE;

    IF NOT FOUND
       OR v_allowlist_entry.consumed_at IS NOT NULL
       OR v_authorization.expires_at <= NOW() THEN
        RAISE EXCEPTION 'This account is not authorized to initialize the institution.';
    END IF;

    LOCK TABLE public.organizations IN EXCLUSIVE MODE;

    IF EXISTS (SELECT 1 FROM public.organizations LIMIT 1) THEN
        RAISE EXCEPTION 'The initial institution has already been created.';
    END IF;

    IF p_organization_name IS NULL OR length(btrim(p_organization_name)) NOT BETWEEN 2 AND 255
       OR p_branch_name IS NULL OR length(btrim(p_branch_name)) NOT BETWEEN 2 AND 255
       OR p_full_name IS NULL OR length(btrim(p_full_name)) NOT BETWEEN 2 AND 255 THEN
        RAISE EXCEPTION 'Institution, branch, and administrator names must contain 2 to 255 characters.';
    END IF;

    v_organization_code := upper(btrim(COALESCE(p_organization_code, '')));
    v_branch_code := upper(btrim(COALESCE(p_branch_code, '')));

    IF v_organization_code !~ '^[A-Z0-9_-]{2,50}$'
       OR v_branch_code !~ '^[A-Z0-9_-]{2,50}$' THEN
        RAISE EXCEPTION 'Institution and branch codes must be 2 to 50 letters, digits, underscores, or hyphens.';
    END IF;

    INSERT INTO public.organizations (name, code)
    VALUES (btrim(p_organization_name), v_organization_code)
    RETURNING id INTO v_organization_id;

    INSERT INTO public.branches (organization_id, name, code)
    VALUES (v_organization_id, btrim(p_branch_name), v_branch_code)
    RETURNING id INTO v_branch_id;

    INSERT INTO public.profiles (id, full_name, email, phone)
    VALUES (
        v_user_id,
        btrim(p_full_name),
        v_email,
        NULLIF(btrim(COALESCE(p_phone, '')), '')
    )
    ON CONFLICT (id) DO UPDATE
       SET full_name = EXCLUDED.full_name,
           email = EXCLUDED.email,
           phone = COALESCE(EXCLUDED.phone, public.profiles.phone),
           updated_at = NOW();

    INSERT INTO public.roles (organization_id, name, description, is_system)
    VALUES (
        v_organization_id,
        'مدير المؤسسة - التهيئة الأولية',
        'الدور الأولي لمنشئ المؤسسة مع مجموعة الصلاحيات الصريحة المعتمدة في migration 008.',
        TRUE
    )
    RETURNING id INTO v_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT v_role_id, p.id
      FROM public.permissions AS p
     WHERE p.code = ANY (ARRAY[
        'organization.view',
        'organization.manage',
        'branches.view',
        'branches.manage',
        'users.view',
        'users.manage',
        'memberships.view',
        'memberships.manage',
        'roles.view',
        'roles.manage',
        'students.view',
        'students.create',
        'students.update',
        'students.delete',
        'guardians.view',
        'guardians.manage',
        'admissions.view',
        'admissions.manage',
        'attendance.view',
        'attendance.record',
        'attendance.manage',
        'academic.view',
        'academic.manage',
        'exams.manage',
        'finance.view',
        'finance.transactions.create',
        'finance.transactions.update',
        'finance.transactions.approve',
        'finance.reports.view',
        'hr.view',
        'hr.manage',
        'activities.view',
        'activities.manage',
        'communications.view',
        'communications.manage',
        'reports.view',
        'settings.manage',
        'audit.view'
     ]::TEXT[])
    ON CONFLICT DO NOTHING;

    INSERT INTO public.memberships (user_id, organization_id, branch_id, role_id)
    VALUES (v_user_id, v_organization_id, NULL, v_role_id)
    RETURNING id INTO v_membership_id;

    UPDATE public.initial_admin_allowlist
       SET consumed_at = NOW(),
           consumed_by = v_user_id
     WHERE email = v_email;

    RETURN jsonb_build_object(
        'organization_id', v_organization_id,
        'branch_id', v_branch_id,
        'role_id', v_role_id,
        'membership_id', v_membership_id
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.bootstrap_initial_organization(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bootstrap_initial_organization(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT)
    TO authenticated;

-- Normalize organizations already bootstrapped with the old "all catalog"
-- behavior. Only the reserved bootstrap role is rewritten; other roles are
-- untouched. This is safe to re-run and keeps the first admin's reviewed
-- permission snapshot consistent with the replacement bootstrap RPC.
DELETE FROM public.role_permissions AS rp
USING public.roles AS r, public.permissions AS p
WHERE rp.role_id = r.id
  AND rp.permission_id = p.id
  AND r.organization_id IS NOT NULL
  AND r.name = 'مدير المؤسسة - التهيئة الأولية'
  AND EXISTS (
      SELECT 1
      FROM public.memberships AS bootstrap_membership
      JOIN public.initial_admin_allowlist AS allowlist_entry
        ON allowlist_entry.consumed_by = bootstrap_membership.user_id
       AND allowlist_entry.consumed_at IS NOT NULL
      WHERE bootstrap_membership.role_id = r.id
        AND bootstrap_membership.organization_id = r.organization_id
  )
  AND p.code <> ALL (ARRAY[
        'organization.view','organization.manage','branches.view','branches.manage',
        'users.view','users.manage','memberships.view','memberships.manage',
        'roles.view','roles.manage','students.view','students.create','students.update',
        'students.delete','guardians.view','guardians.manage','admissions.view',
        'admissions.manage','attendance.view','attendance.record','attendance.manage',
        'academic.view','academic.manage','exams.manage','finance.view',
        'finance.transactions.create','finance.transactions.update',
        'finance.transactions.approve','finance.reports.view','hr.view','hr.manage',
        'activities.view','activities.manage','communications.view',
        'communications.manage','reports.view','settings.manage','audit.view'
  ]::TEXT[]);

INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles AS r
  JOIN public.permissions AS p
    ON p.code = ANY (ARRAY[
        'organization.view','organization.manage','branches.view','branches.manage',
        'users.view','users.manage','memberships.view','memberships.manage',
        'roles.view','roles.manage','students.view','students.create','students.update',
        'students.delete','guardians.view','guardians.manage','admissions.view',
        'admissions.manage','attendance.view','attendance.record','attendance.manage',
        'academic.view','academic.manage','exams.manage','finance.view',
        'finance.transactions.create','finance.transactions.update',
        'finance.transactions.approve','finance.reports.view','hr.view','hr.manage',
        'activities.view','activities.manage','communications.view',
        'communications.manage','reports.view','settings.manage','audit.view'
    ]::TEXT[])
 WHERE r.organization_id IS NOT NULL
   AND r.name = 'مدير المؤسسة - التهيئة الأولية'
   AND EXISTS (
       SELECT 1
       FROM public.memberships AS bootstrap_membership
       JOIN public.initial_admin_allowlist AS allowlist_entry
         ON allowlist_entry.consumed_by = bootstrap_membership.user_id
        AND allowlist_entry.consumed_at IS NOT NULL
       WHERE bootstrap_membership.role_id = r.id
         AND bootstrap_membership.organization_id = r.organization_id
   )
ON CONFLICT DO NOTHING;

-- Existing bootstrap roles are protected system roles. The allowlist
-- consumption record is the provenance check; role names alone are not
-- trusted because organization users can create similarly named roles.
UPDATE public.roles AS r
   SET is_system = TRUE
 WHERE r.organization_id IS NOT NULL
   AND r.name = 'مدير المؤسسة - التهيئة الأولية'
   AND EXISTS (
       SELECT 1
       FROM public.memberships AS bootstrap_membership
       JOIN public.initial_admin_allowlist AS allowlist_entry
         ON allowlist_entry.consumed_by = bootstrap_membership.user_id
        AND allowlist_entry.consumed_at IS NOT NULL
       WHERE bootstrap_membership.role_id = r.id
         AND bootstrap_membership.organization_id = r.organization_id
   );

COMMENT ON FUNCTION public.bootstrap_initial_organization(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT)
IS 'One-time allowlisted bootstrap. Grants only the explicit permission snapshot in migration 008; future catalog additions are not inherited automatically.';

COMMIT;
