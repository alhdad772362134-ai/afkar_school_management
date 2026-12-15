-- ============================================================================
-- Afkar School Management - Migration 002: Security, RLS & Constraints Fix
-- Safe for existing data, strict security, schema public helper functions, and atomic constraints.
-- ============================================================================

BEGIN;

-- Remove policies that depend on the legacy auth-schema helper functions
-- before attempting to drop those functions.
DROP POLICY IF EXISTS "Users can view their organizations" ON public.organizations;
DROP POLICY IF EXISTS "Users can view branches in their organization" ON public.branches;
DROP POLICY IF EXISTS "Users can view memberships in their organization" ON public.memberships;

-- The sync queue is intentionally device-local (Drift). Do not silently
-- discard queued work: abort if the legacy cloud table contains any rows.
DO $sync_queue_guard$
DECLARE
    v_has_rows BOOLEAN;
BEGIN
    IF to_regclass('public.sync_queue') IS NOT NULL THEN
        EXECUTE 'SELECT EXISTS (SELECT 1 FROM public.sync_queue LIMIT 1)' INTO v_has_rows;
        IF v_has_rows THEN
            RAISE EXCEPTION 'MIGRATION ABORTED: public.sync_queue contains data. Export/reconcile it before removing the legacy cloud queue.';
        END IF;
        EXECUTE 'DROP POLICY IF EXISTS "Users can manage their sync queue" ON public.sync_queue';
        EXECUTE 'DROP TABLE public.sync_queue';
    END IF;
END $sync_queue_guard$;

-- Drop legacy helpers only after their dependent policies have been removed.
DROP FUNCTION IF EXISTS auth.user_belongs_to_org(UUID);
DROP FUNCTION IF EXISTS auth.user_belongs_to_branch(UUID);

-- 2. Create secure helper functions strictly in schema 'public' with SET search_path = ''
CREATE OR REPLACE FUNCTION public.user_belongs_to_org(org_id UUID)
RETURNS BOOLEAN AS $$
BEGIN
    RETURN EXISTS (
        SELECT 1 FROM public.memberships
        WHERE user_id = auth.uid()
          AND organization_id = org_id
          AND is_active = TRUE
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';

CREATE OR REPLACE FUNCTION public.user_belongs_to_branch(b_id UUID)
RETURNS BOOLEAN AS $$
BEGIN
    RETURN EXISTS (
        SELECT 1 FROM public.memberships m
        JOIN public.branches b ON b.organization_id = m.organization_id
        WHERE m.user_id = auth.uid()
          AND m.is_active = TRUE
          AND (m.branch_id IS NULL OR m.branch_id = b_id)
          AND b.id = b_id
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';

REVOKE EXECUTE ON FUNCTION public.user_belongs_to_org(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.user_belongs_to_org(UUID) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.user_belongs_to_branch(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.user_belongs_to_branch(UUID) TO authenticated;

-- 3. Role Consistency & Protection Triggers
CREATE OR REPLACE FUNCTION public.verify_membership_role_consistency()
RETURNS TRIGGER AS $$
DECLARE
    v_role_org_id UUID;
    v_is_system BOOLEAN;
BEGIN
    SELECT organization_id, is_system INTO v_role_org_id, v_is_system
    FROM public.roles
    WHERE id = NEW.role_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Role ID % does not exist', NEW.role_id;
    END IF;

    -- Global roles (organization_id IS NULL) are only permitted if is_system = TRUE
    IF v_role_org_id IS NULL AND v_is_system IS NOT TRUE THEN
        RAISE EXCEPTION 'Global role must have is_system = TRUE';
    END IF;

    -- Organization-specific roles must match membership organization
    IF v_role_org_id IS NOT NULL AND v_role_org_id <> NEW.organization_id THEN
        RAISE EXCEPTION 'Role organization (%) does not match membership organization (%)', v_role_org_id, NEW.organization_id;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';

DROP TRIGGER IF EXISTS tr_verify_membership_role ON public.memberships;
CREATE TRIGGER tr_verify_membership_role
    BEFORE INSERT OR UPDATE ON public.memberships
    FOR EACH ROW
    EXECUTE FUNCTION public.verify_membership_role_consistency();

-- Prevent changing role organization_id if memberships exist referencing it
CREATE OR REPLACE FUNCTION public.prevent_role_org_change()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.organization_id IS DISTINCT FROM NEW.organization_id THEN
        -- UPDATE holds a conflicting row lock on this role. Membership inserts
        -- acquire FOR SHARE in verify_membership_role_consistency, serializing
        -- both operations and closing the check/insert race.
        IF EXISTS (SELECT 1 FROM public.memberships WHERE role_id = OLD.id) THEN
            RAISE EXCEPTION 'Cannot change organization_id of a role that has memberships';
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';

DROP TRIGGER IF EXISTS tr_prevent_role_org_change ON public.roles;
CREATE TRIGGER tr_prevent_role_org_change
    BEFORE UPDATE ON public.roles
    FOR EACH ROW
    EXECUTE FUNCTION public.prevent_role_org_change();

-- 4. Branch Composite Key and Memberships Composite Foreign Key
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'branches_id_org_idx'
    ) THEN
        ALTER TABLE public.branches ADD CONSTRAINT branches_id_org_idx UNIQUE (id, organization_id);
    END IF;
END $$;

-- Check and abort if any membership has a branch_id that does not belong to its organization
DO $$
DECLARE
    v_invalid_count INT;
BEGIN
    SELECT COUNT(*) INTO v_invalid_count
    FROM public.memberships m
    JOIN public.branches b ON b.id = m.branch_id
    WHERE m.organization_id <> b.organization_id;

    IF v_invalid_count > 0 THEN
        RAISE EXCEPTION 'MIGRATION ABORTED: Found % memberships where branch organization does not match membership organization. Manual review required.', v_invalid_count;
    END IF;
END $$;

ALTER TABLE public.memberships DROP CONSTRAINT IF EXISTS memberships_branch_org_fkey;
ALTER TABLE public.memberships
    ADD CONSTRAINT memberships_branch_org_fkey
    FOREIGN KEY (branch_id, organization_id)
    REFERENCES public.branches(id, organization_id)
    ON DELETE CASCADE;

-- 5. Duplicate Memberships Check & NULLS NOT DISTINCT Unique Constraint
DO $$
DECLARE
    v_dup_count INT;
BEGIN
    SELECT COUNT(*) INTO v_dup_count FROM (
        SELECT user_id, organization_id, branch_id
        FROM public.memberships
        GROUP BY user_id, organization_id, branch_id
        HAVING COUNT(*) > 1
    ) t;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'MIGRATION ABORTED: Found % duplicate membership records. Resolve duplicates before applying unique constraint.', v_dup_count;
    END IF;
END $$;

ALTER TABLE public.memberships DROP CONSTRAINT IF EXISTS memberships_user_id_organization_id_branch_id_key;
ALTER TABLE public.memberships DROP CONSTRAINT IF EXISTS memberships_user_org_branch_unique;

ALTER TABLE public.memberships
    ADD CONSTRAINT memberships_user_org_branch_unique
    UNIQUE NULLS NOT DISTINCT (user_id, organization_id, branch_id);

-- 6. Comprehensive RLS Policies using public helper functions
DROP POLICY IF EXISTS "Users can view their organizations" ON public.organizations;
DROP POLICY IF EXISTS "Users can view branches in their organization" ON public.branches;
DROP POLICY IF EXISTS "Users can view own profile and colleagues in same org" ON public.profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON public.profiles;
DROP POLICY IF EXISTS "Users can view memberships in their organization" ON public.memberships;
DROP POLICY IF EXISTS "Users can view roles in their org or global roles" ON public.roles;
DROP POLICY IF EXISTS "Authenticated users can view permissions" ON public.permissions;
DROP POLICY IF EXISTS "Authenticated users can view role permissions" ON public.role_permissions;

ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.memberships ENABLE ROW LEVEL SECURITY;

-- Client policies are explicitly limited to authenticated users.
CREATE POLICY "Users can view their organizations" ON public.organizations
    FOR SELECT TO authenticated
    USING (public.user_belongs_to_org(id));

CREATE POLICY "Users can view branches in their organization" ON public.branches
    FOR SELECT TO authenticated
    USING (public.user_belongs_to_org(organization_id));

CREATE POLICY "Users can view own profile and colleagues in same org" ON public.profiles
    FOR SELECT TO authenticated
    USING (
        id = (SELECT auth.uid()) OR
        EXISTS (
            SELECT 1 FROM public.memberships m1
            JOIN public.memberships m2 ON m1.organization_id = m2.organization_id
            WHERE m1.user_id = (SELECT auth.uid())
              AND m2.user_id = profiles.id
              AND m1.is_active = TRUE
              AND m2.is_active = TRUE
        )
    );

-- Intentionally deny direct profile UPDATE to mobile clients. Future profile
-- edits must use a trusted server path with an explicit field allowlist.

CREATE POLICY "Users can view roles in their org or global roles" ON public.roles
    FOR SELECT TO authenticated
    USING (
        (organization_id IS NULL AND is_system = TRUE) OR public.user_belongs_to_org(organization_id)
    );

CREATE POLICY "Authenticated users can view permissions" ON public.permissions
    FOR SELECT TO authenticated USING (true);

CREATE POLICY "Authenticated users can view role permissions" ON public.role_permissions
    FOR SELECT TO authenticated USING (
        EXISTS (
            SELECT 1 FROM public.roles r
            WHERE r.id = role_permissions.role_id
              AND ((r.organization_id IS NULL AND r.is_system = TRUE) OR public.user_belongs_to_org(r.organization_id))
        )
    );

CREATE POLICY "Users can view memberships in their organization" ON public.memberships
    FOR SELECT TO authenticated
    USING (public.user_belongs_to_org(organization_id));

COMMIT;
