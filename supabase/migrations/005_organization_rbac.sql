-- ============================================================================
-- Afkar School Management - Migration 005: organization RBAC foundation
-- Permission catalog, scoped permission checks, and trusted management RPCs.
-- ============================================================================
BEGIN;

INSERT INTO public.permissions (code, name, module) VALUES
('organization.view', 'عرض بيانات المؤسسة', 'organization'),
('organization.manage', 'إدارة إعدادات المؤسسة', 'organization'),
('branches.view', 'عرض الفروع', 'branches'),
('branches.manage', 'إدارة الفروع', 'branches'),
('users.view', 'عرض المستخدمين', 'users'),
('users.manage', 'إدارة ملفات المستخدمين', 'users'),
('memberships.view', 'عرض العضويات', 'memberships'),
('memberships.manage', 'إدارة عضويات المستخدمين', 'memberships'),
('roles.view', 'عرض الأدوار', 'roles'),
('roles.manage', 'إنشاء الأدوار وإدارتها وتحديد صلاحياتها', 'roles'),
('students.view', 'عرض الطلاب', 'students'),
('students.create', 'إضافة الطلاب', 'students'),
('students.update', 'تعديل بيانات الطلاب', 'students'),
('students.delete', 'حذف الطلاب', 'students'),
('guardians.view', 'عرض أولياء الأمور', 'guardians'),
('guardians.manage', 'إدارة أولياء الأمور', 'guardians'),
('admissions.view', 'عرض طلبات القبول والتسجيل', 'admissions'),
('admissions.manage', 'إدارة القبول والتسجيل', 'admissions'),
('attendance.view', 'عرض الحضور والغياب', 'attendance'),
('attendance.record', 'تسجيل الحضور والغياب', 'attendance'),
('attendance.manage', 'إدارة سجلات الحضور والغياب', 'attendance'),
('academic.view', 'عرض البيانات الأكاديمية', 'academic'),
('academic.manage', 'إدارة الشؤون الأكاديمية', 'academic'),
('exams.manage', 'إدارة الاختبارات والنتائج', 'exams'),
('finance.view', 'عرض البيانات المالية', 'finance'),
('finance.transactions.create', 'إنشاء القيود والمعاملات المالية', 'finance'),
('finance.transactions.update', 'تعديل المعاملات المالية', 'finance'),
('finance.transactions.approve', 'اعتماد المعاملات المالية', 'finance'),
('finance.reports.view', 'عرض التقارير المالية', 'finance'),
('hr.view', 'عرض شؤون الموظفين', 'hr'),
('hr.manage', 'إدارة شؤون الموظفين', 'hr'),
('activities.view', 'عرض الأنشطة والفعاليات', 'activities'),
('activities.manage', 'إدارة الأنشطة والفعاليات', 'activities'),
('communications.view', 'عرض المراسلات والإشعارات', 'communications'),
('communications.manage', 'إدارة المراسلات والإشعارات', 'communications'),
('reports.view', 'عرض التقارير العامة', 'reports'),
('settings.manage', 'إدارة إعدادات النظام', 'settings'),
('audit.view', 'عرض سجل العمليات', 'audit')
ON CONFLICT (code) DO UPDATE
SET name = EXCLUDED.name,
    module = EXCLUDED.module;

-- Organization role names are unique case-insensitively within an organization.
DO $role_name_guard$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.roles
        WHERE organization_id IS NOT NULL
        GROUP BY organization_id, lower(btrim(name))
        HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION 'MIGRATION ABORTED: duplicate organization role names exist; resolve them before applying RBAC.';
    END IF;
END
$role_name_guard$;

CREATE UNIQUE INDEX IF NOT EXISTS roles_org_name_ci_unique
ON public.roles (organization_id, lower(btrim(name)))
WHERE organization_id IS NOT NULL;

-- Initial bootstrap role is the only role automatically granted the full
-- initial catalog. Other roles receive only permissions explicitly assigned
-- through the guarded RPCs below.
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
FROM public.roles r
CROSS JOIN public.permissions p
WHERE r.organization_id IS NOT NULL
  AND r.name = 'مدير المؤسسة - التهيئة الأولية'
ON CONFLICT DO NOTHING;

-- Override the phase-004 bootstrap RPC so an organization created after
-- this migration still receives the current permission catalog on its first
-- administrator role.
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
       OR v_authorization.consumed_at IS NOT NULL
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

    IF v_organization_code !~ '^[A-Z0-9_-]{2,50}
    p_permission_code TEXT,
    p_organization_id UUID,
    p_branch_id UUID DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id = m.role_id
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE m.user_id = (SELECT auth.uid())
          AND m.organization_id = p_organization_id
          AND m.is_active IS TRUE
          AND p.code = p_permission_code
          AND (
              m.branch_id IS NULL
              OR (p_branch_id IS NOT NULL AND m.branch_id = p_branch_id)
          )
    );
$function$;

REVOKE ALL ON FUNCTION public.user_has_permission(TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.user_has_permission(TEXT, UUID, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_organization_role(
    p_organization_id UUID,
    p_name TEXT,
    p_description TEXT,
    p_permission_codes TEXT[] DEFAULT ARRAY[]::TEXT[]
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_role_id UUID;
    v_codes TEXT[] := COALESCE(p_permission_codes, ARRAY[]::TEXT[]);
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.';
    END IF;
    IF p_organization_id IS NULL
       OR p_name IS NULL
       OR length(btrim(p_name)) NOT BETWEEN 2 AND 100 THEN
        RAISE EXCEPTION 'A valid organization and role name are required.';
    END IF;
    IF NOT public.user_has_permission('roles.manage', p_organization_id, NULL) THEN
        RAISE EXCEPTION 'Insufficient permission to manage organization roles.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM unnest(v_codes) AS requested(code)
        LEFT JOIN public.permissions p ON p.code = requested.code
        WHERE requested.code IS NULL OR p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'One or more requested permission codes do not exist.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM unnest(v_codes) AS requested(code)
        WHERE NOT public.user_has_permission(requested.code, p_organization_id, NULL)
    ) THEN
        RAISE EXCEPTION 'You cannot grant permissions that you do not hold organization-wide.';
    END IF;

    INSERT INTO public.roles (organization_id, name, description, is_system)
    VALUES (p_organization_id, btrim(p_name), NULLIF(btrim(COALESCE(p_description, '')), ''), FALSE)
    RETURNING id INTO v_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT v_role_id, p.id
    FROM public.permissions p
    JOIN (SELECT DISTINCT code FROM unnest(v_codes) AS requested(code)) requested
      ON requested.code = p.code;

    RETURN v_role_id;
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
BEGIN
    SELECT r.organization_id INTO v_organization_id
    FROM public.roles r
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
        LEFT JOIN public.permissions p ON p.code = requested.code
        WHERE requested.code IS NULL OR p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'One or more requested permission codes do not exist.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM unnest(v_codes) AS requested(code)
        WHERE NOT public.user_has_permission(requested.code, v_organization_id, NULL)
    ) THEN
        RAISE EXCEPTION 'You cannot grant permissions that you do not hold organization-wide.';
    END IF;

    DELETE FROM public.role_permissions WHERE role_id = p_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT p_role_id, p.id
    FROM public.permissions p
    JOIN (SELECT DISTINCT code FROM unnest(v_codes) AS requested(code)) requested
      ON requested.code = p.code;
END;
$function$;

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
BEGIN
    SELECT m.organization_id, m.branch_id, m.user_id
      INTO v_organization_id, v_branch_id, v_member_user_id
      FROM public.memberships m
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
      FROM public.roles r
     WHERE r.id = p_role_id
     FOR SHARE;

    IF NOT FOUND
       OR v_role_organization_id IS DISTINCT FROM v_organization_id
       OR v_role_is_system IS TRUE THEN
        RAISE EXCEPTION 'The selected role is not an assignable role in this organization.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.role_permissions rp
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE rp.role_id = p_role_id
          AND NOT public.user_has_permission(p.code, v_organization_id, v_branch_id)
    ) THEN
        RAISE EXCEPTION 'You cannot assign a role containing permissions you do not hold at this scope.';
    END IF;

    UPDATE public.memberships
       SET role_id = p_role_id,
           updated_at = NOW()
     WHERE id = p_membership_id;
END;
$function$;

-- All role, permission and membership mutations must pass through the
-- permission-checking RPCs; direct client-side table writes are denied.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.roles FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.role_permissions FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.permissions FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.memberships FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_membership_role(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_membership_role(UUID, UUID) TO authenticated;

COMMENT ON FUNCTION public.user_has_permission(TEXT, UUID, UUID)
IS 'Checks a permission within an organization and optional branch scope. A NULL target branch requires an organization-wide membership.';
COMMENT ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[])
IS 'Creates an organization role and assigns only permissions held organization-wide by the caller.';
COMMENT ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[])
IS 'Atomically replaces role permissions, preventing permission escalation.';
COMMENT ON FUNCTION public.set_membership_role(UUID, UUID)
IS 'Changes another member role only within the caller managed scope and never grants permissions the caller does not hold.';

COMMIT;

       OR v_branch_code !~ '^[A-Z0-9_-]{2,50}
    p_permission_code TEXT,
    p_organization_id UUID,
    p_branch_id UUID DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id = m.role_id
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE m.user_id = (SELECT auth.uid())
          AND m.organization_id = p_organization_id
          AND m.is_active IS TRUE
          AND p.code = p_permission_code
          AND (
              m.branch_id IS NULL
              OR (p_branch_id IS NOT NULL AND m.branch_id = p_branch_id)
          )
    );
$function$;

REVOKE ALL ON FUNCTION public.user_has_permission(TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.user_has_permission(TEXT, UUID, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_organization_role(
    p_organization_id UUID,
    p_name TEXT,
    p_description TEXT,
    p_permission_codes TEXT[] DEFAULT ARRAY[]::TEXT[]
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_role_id UUID;
    v_codes TEXT[] := COALESCE(p_permission_codes, ARRAY[]::TEXT[]);
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.';
    END IF;
    IF p_organization_id IS NULL
       OR p_name IS NULL
       OR length(btrim(p_name)) NOT BETWEEN 2 AND 100 THEN
        RAISE EXCEPTION 'A valid organization and role name are required.';
    END IF;
    IF NOT public.user_has_permission('roles.manage', p_organization_id, NULL) THEN
        RAISE EXCEPTION 'Insufficient permission to manage organization roles.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM unnest(v_codes) AS requested(code)
        LEFT JOIN public.permissions p ON p.code = requested.code
        WHERE requested.code IS NULL OR p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'One or more requested permission codes do not exist.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM unnest(v_codes) AS requested(code)
        WHERE NOT public.user_has_permission(requested.code, p_organization_id, NULL)
    ) THEN
        RAISE EXCEPTION 'You cannot grant permissions that you do not hold organization-wide.';
    END IF;

    INSERT INTO public.roles (organization_id, name, description, is_system)
    VALUES (p_organization_id, btrim(p_name), NULLIF(btrim(COALESCE(p_description, '')), ''), FALSE)
    RETURNING id INTO v_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT v_role_id, p.id
    FROM public.permissions p
    JOIN (SELECT DISTINCT code FROM unnest(v_codes) AS requested(code)) requested
      ON requested.code = p.code;

    RETURN v_role_id;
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
BEGIN
    SELECT r.organization_id INTO v_organization_id
    FROM public.roles r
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
        LEFT JOIN public.permissions p ON p.code = requested.code
        WHERE requested.code IS NULL OR p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'One or more requested permission codes do not exist.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM unnest(v_codes) AS requested(code)
        WHERE NOT public.user_has_permission(requested.code, v_organization_id, NULL)
    ) THEN
        RAISE EXCEPTION 'You cannot grant permissions that you do not hold organization-wide.';
    END IF;

    DELETE FROM public.role_permissions WHERE role_id = p_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT p_role_id, p.id
    FROM public.permissions p
    JOIN (SELECT DISTINCT code FROM unnest(v_codes) AS requested(code)) requested
      ON requested.code = p.code;
END;
$function$;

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
BEGIN
    SELECT m.organization_id, m.branch_id, m.user_id
      INTO v_organization_id, v_branch_id, v_member_user_id
      FROM public.memberships m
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
      FROM public.roles r
     WHERE r.id = p_role_id
     FOR SHARE;

    IF NOT FOUND
       OR v_role_organization_id IS DISTINCT FROM v_organization_id
       OR v_role_is_system IS TRUE THEN
        RAISE EXCEPTION 'The selected role is not an assignable role in this organization.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.role_permissions rp
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE rp.role_id = p_role_id
          AND NOT public.user_has_permission(p.code, v_organization_id, v_branch_id)
    ) THEN
        RAISE EXCEPTION 'You cannot assign a role containing permissions you do not hold at this scope.';
    END IF;

    UPDATE public.memberships
       SET role_id = p_role_id,
           updated_at = NOW()
     WHERE id = p_membership_id;
END;
$function$;

-- All role, permission and membership mutations must pass through the
-- permission-checking RPCs; direct client-side table writes are denied.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.roles FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.role_permissions FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.permissions FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.memberships FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_membership_role(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_membership_role(UUID, UUID) TO authenticated;

COMMENT ON FUNCTION public.user_has_permission(TEXT, UUID, UUID)
IS 'Checks a permission within an organization and optional branch scope. A NULL target branch requires an organization-wide membership.';
COMMENT ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[])
IS 'Creates an organization role and assigns only permissions held organization-wide by the caller.';
COMMENT ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[])
IS 'Atomically replaces role permissions, preventing permission escalation.';
COMMENT ON FUNCTION public.set_membership_role(UUID, UUID)
IS 'Changes another member role only within the caller managed scope and never grants permissions the caller does not hold.';

COMMIT;
 THEN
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
        'الدور الأولي لمنشئ المؤسسة، مع صلاحيات كتالوج RBAC الحالي.',
        FALSE
    )
    RETURNING id INTO v_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT v_role_id, p.id
    FROM public.permissions p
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
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bootstrap_initial_organization(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.user_has_permission(
    p_permission_code TEXT,
    p_organization_id UUID,
    p_branch_id UUID DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.memberships m
        JOIN public.role_permissions rp ON rp.role_id = m.role_id
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE m.user_id = (SELECT auth.uid())
          AND m.organization_id = p_organization_id
          AND m.is_active IS TRUE
          AND p.code = p_permission_code
          AND (
              m.branch_id IS NULL
              OR (p_branch_id IS NOT NULL AND m.branch_id = p_branch_id)
          )
    );
$function$;

REVOKE ALL ON FUNCTION public.user_has_permission(TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.user_has_permission(TEXT, UUID, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_organization_role(
    p_organization_id UUID,
    p_name TEXT,
    p_description TEXT,
    p_permission_codes TEXT[] DEFAULT ARRAY[]::TEXT[]
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_role_id UUID;
    v_codes TEXT[] := COALESCE(p_permission_codes, ARRAY[]::TEXT[]);
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.';
    END IF;
    IF p_organization_id IS NULL
       OR p_name IS NULL
       OR length(btrim(p_name)) NOT BETWEEN 2 AND 100 THEN
        RAISE EXCEPTION 'A valid organization and role name are required.';
    END IF;
    IF NOT public.user_has_permission('roles.manage', p_organization_id, NULL) THEN
        RAISE EXCEPTION 'Insufficient permission to manage organization roles.';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM unnest(v_codes) AS requested(code)
        LEFT JOIN public.permissions p ON p.code = requested.code
        WHERE requested.code IS NULL OR p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'One or more requested permission codes do not exist.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM unnest(v_codes) AS requested(code)
        WHERE NOT public.user_has_permission(requested.code, p_organization_id, NULL)
    ) THEN
        RAISE EXCEPTION 'You cannot grant permissions that you do not hold organization-wide.';
    END IF;

    INSERT INTO public.roles (organization_id, name, description, is_system)
    VALUES (p_organization_id, btrim(p_name), NULLIF(btrim(COALESCE(p_description, '')), ''), FALSE)
    RETURNING id INTO v_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT v_role_id, p.id
    FROM public.permissions p
    JOIN (SELECT DISTINCT code FROM unnest(v_codes) AS requested(code)) requested
      ON requested.code = p.code;

    RETURN v_role_id;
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
BEGIN
    SELECT r.organization_id INTO v_organization_id
    FROM public.roles r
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
        LEFT JOIN public.permissions p ON p.code = requested.code
        WHERE requested.code IS NULL OR p.id IS NULL
    ) THEN
        RAISE EXCEPTION 'One or more requested permission codes do not exist.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM unnest(v_codes) AS requested(code)
        WHERE NOT public.user_has_permission(requested.code, v_organization_id, NULL)
    ) THEN
        RAISE EXCEPTION 'You cannot grant permissions that you do not hold organization-wide.';
    END IF;

    DELETE FROM public.role_permissions WHERE role_id = p_role_id;

    INSERT INTO public.role_permissions (role_id, permission_id)
    SELECT p_role_id, p.id
    FROM public.permissions p
    JOIN (SELECT DISTINCT code FROM unnest(v_codes) AS requested(code)) requested
      ON requested.code = p.code;
END;
$function$;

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
BEGIN
    SELECT m.organization_id, m.branch_id, m.user_id
      INTO v_organization_id, v_branch_id, v_member_user_id
      FROM public.memberships m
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
      FROM public.roles r
     WHERE r.id = p_role_id
     FOR SHARE;

    IF NOT FOUND
       OR v_role_organization_id IS DISTINCT FROM v_organization_id
       OR v_role_is_system IS TRUE THEN
        RAISE EXCEPTION 'The selected role is not an assignable role in this organization.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.role_permissions rp
        JOIN public.permissions p ON p.id = rp.permission_id
        WHERE rp.role_id = p_role_id
          AND NOT public.user_has_permission(p.code, v_organization_id, v_branch_id)
    ) THEN
        RAISE EXCEPTION 'You cannot assign a role containing permissions you do not hold at this scope.';
    END IF;

    UPDATE public.memberships
       SET role_id = p_role_id,
           updated_at = NOW()
     WHERE id = p_membership_id;
END;
$function$;

-- All role, permission and membership mutations must pass through the
-- permission-checking RPCs; direct client-side table writes are denied.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.roles FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.role_permissions FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.permissions FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.memberships FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_membership_role(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_membership_role(UUID, UUID) TO authenticated;

COMMENT ON FUNCTION public.user_has_permission(TEXT, UUID, UUID)
IS 'Checks a permission within an organization and optional branch scope. A NULL target branch requires an organization-wide membership.';
COMMENT ON FUNCTION public.create_organization_role(UUID, TEXT, TEXT, TEXT[])
IS 'Creates an organization role and assigns only permissions held organization-wide by the caller.';
COMMENT ON FUNCTION public.replace_organization_role_permissions(UUID, TEXT[])
IS 'Atomically replaces role permissions, preventing permission escalation.';
COMMENT ON FUNCTION public.set_membership_role(UUID, UUID)
IS 'Changes another member role only within the caller managed scope and never grants permissions the caller does not hold.';

COMMIT;
