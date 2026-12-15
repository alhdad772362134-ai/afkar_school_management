BEGIN;
-- Branch-scoped members may only enumerate branches explicitly assigned to them.
CREATE OR REPLACE FUNCTION public.user_belongs_to_branch(b_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
 SELECT EXISTS (
   SELECT 1 FROM public.memberships m
   JOIN public.branches b ON b.organization_id = m.organization_id
   WHERE m.user_id = (SELECT auth.uid()) AND m.is_active IS TRUE
     AND b.id = b_id AND (m.branch_id IS NULL OR m.branch_id = b.id)
 );
$function$;

CREATE OR REPLACE FUNCTION public.user_can_view_membership(target_organization_id UUID, target_branch_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
 SELECT EXISTS (
   SELECT 1 FROM public.memberships m
   WHERE m.user_id = (SELECT auth.uid())
     AND m.organization_id = target_organization_id AND m.is_active IS TRUE
     AND (m.branch_id IS NULL OR target_branch_id IS NULL OR m.branch_id = target_branch_id)
 );
$function$;

CREATE OR REPLACE FUNCTION public.user_can_view_profile(target_user_id UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
 SELECT target_user_id = (SELECT auth.uid()) OR EXISTS (
   SELECT 1 FROM public.memberships own_m
   JOIN public.memberships target_m ON target_m.organization_id = own_m.organization_id
   WHERE own_m.user_id = (SELECT auth.uid()) AND target_m.user_id = target_user_id
     AND own_m.is_active IS TRUE AND target_m.is_active IS TRUE
     AND (own_m.branch_id IS NULL OR target_m.branch_id IS NULL OR own_m.branch_id = target_m.branch_id)
 );
$function$;

REVOKE ALL ON FUNCTION public.user_belongs_to_branch(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.user_can_view_membership(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.user_can_view_profile(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.user_belongs_to_branch(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.user_can_view_membership(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.user_can_view_profile(UUID) TO authenticated;

DROP POLICY IF EXISTS "Users can view branches in their organization" ON public.branches;
CREATE POLICY "Users can view branches in their organization" ON public.branches
 FOR SELECT TO authenticated USING (public.user_belongs_to_branch(id));
DROP POLICY IF EXISTS "Users can view memberships in their organization" ON public.memberships;
CREATE POLICY "Users can view memberships in their organization" ON public.memberships
 FOR SELECT TO authenticated USING (public.user_can_view_membership(organization_id, branch_id));
DROP POLICY IF EXISTS "Users can view own profile and colleagues in same org" ON public.profiles;
CREATE POLICY "Users can view own profile and colleagues in same org" ON public.profiles
 FOR SELECT TO authenticated USING (public.user_can_view_profile(id));
COMMIT;
