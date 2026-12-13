-- ============================================================================
-- Afkar School Management - Migration 002: Security, RLS & Constraints Fix
-- Safe for existing data, strict security, and local-only sync queue design.
-- ============================================================================

-- 1. Remove cloud sync_queue table if it exists (Sync queue is strictly local in Drift per architecture)
DROP TABLE IF EXISTS sync_queue CASCADE;

-- 2. Secure SECURITY DEFINER Functions with SET search_path = '' and Fully Qualified Names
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

-- Revoke execute from public and grant to authenticated
REVOKE EXECUTE ON FUNCTION public.user_belongs_to_org(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.user_belongs_to_org(UUID) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.user_belongs_to_branch(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.user_belongs_to_branch(UUID) TO authenticated;

-- 3. Role Consistency Trigger Function (Ensures role belongs to membership organization or is global system role)
CREATE OR REPLACE FUNCTION public.verify_membership_role_consistency()
RETURNS TRIGGER AS $$
DECLARE
    v_role_org_id UUID;
    v_is_system BOOLEAN;
BEGIN
    SELECT organization_id, is_system INTO v_role_org_id, v_is_system
    FROM public.roles
    WHERE id = NEW.role_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Role ID % does not exist', NEW.role_id;
    END IF;

    -- Role must be global (organization_id IS NULL) or belong to the same organization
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

-- 4. Handle Unique Constraint with branch_id = NULL using NULLS NOT DISTINCT
-- First check if old unique constraint exists and drop it safely
ALTER TABLE public.memberships DROP CONSTRAINT IF EXISTS memberships_user_id_organization_id_branch_id_key;

-- Add robust unique constraint treating NULL branch_id as distinct value
ALTER TABLE public.memberships
    ADD CONSTRAINT memberships_user_org_branch_unique
    UNIQUE NULLS NOT DISTINCT (user_id, organization_id, branch_id);

-- 5. Comprehensive & Secure RLS Policies for Roles, Permissions, and Memberships

-- Clean existing policies to avoid conflicts
DROP POLICY IF EXISTS "Users can view roles in their organization" ON public.roles;
DROP POLICY IF EXISTS "Users can view permissions" ON public.permissions;
DROP POLICY IF EXISTS "Users can view role permissions" ON public.role_permissions;
DROP POLICY IF EXISTS "Users can view memberships in their organization" ON public.memberships;

ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view roles in their org or global roles" ON public.roles
    FOR SELECT USING (
        organization_id IS NULL OR public.user_belongs_to_org(organization_id)
    );

CREATE POLICY "Authenticated users can view permissions" ON public.permissions
    FOR SELECT TO authenticated USING (true);

CREATE POLICY "Authenticated users can view role permissions" ON public.role_permissions
    FOR SELECT TO authenticated USING (
        EXISTS (
            SELECT 1 FROM public.roles r
            WHERE r.id = role_permissions.role_id
              AND (r.organization_id IS NULL OR public.user_belongs_to_org(r.organization_id))
        )
    );

CREATE POLICY "Users can view memberships in their organization" ON public.memberships
    FOR SELECT USING (public.user_belongs_to_org(organization_id));
