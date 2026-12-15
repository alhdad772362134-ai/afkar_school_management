\set ON_ERROR_STOP on
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000001',true);
DO $t$ DECLARE n int; BEGIN
 SELECT count(*) INTO n FROM public.branches;
 IF n<>1 OR NOT EXISTS(SELECT 1 FROM public.branches WHERE id='20000000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'Branch A isolation failed (% branches)',n; END IF;
 SELECT count(*) INTO n FROM public.memberships; IF n<>2 THEN RAISE EXCEPTION 'Branch A membership visibility failed (%)',n; END IF;
 SELECT count(*) INTO n FROM public.profiles; IF n<>2 THEN RAISE EXCEPTION 'Branch A profile visibility failed (%)',n; END IF;
 SELECT count(*) INTO n FROM public.organizations; IF n<>1 THEN RAISE EXCEPTION 'Org A isolation failed (%)',n; END IF;
 UPDATE public.profiles SET full_name='Unauthorized Change' WHERE id='30000000-0000-0000-0000-000000000001';
 GET DIAGNOSTICS n=ROW_COUNT; IF n<>0 THEN RAISE EXCEPTION 'Direct profile update affected % rows',n; END IF;
END $t$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000002',true);
DO $t$ DECLARE n int; BEGIN
 SELECT count(*) INTO n FROM public.branches;
 IF n<>1 OR NOT EXISTS(SELECT 1 FROM public.branches WHERE id='20000000-0000-0000-0000-000000000002') THEN RAISE EXCEPTION 'Branch B isolation failed (%)',n; END IF;
 SELECT count(*) INTO n FROM public.profiles; IF n<>2 THEN RAISE EXCEPTION 'Branch B profile visibility failed (%)',n; END IF;
END $t$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000003',true);
DO $t$ DECLARE n int; BEGIN
 SELECT count(*) INTO n FROM public.branches; IF n<>2 THEN RAISE EXCEPTION 'Org-wide branch visibility failed (%)',n; END IF;
 SELECT count(*) INTO n FROM public.memberships; IF n<>3 THEN RAISE EXCEPTION 'Org-wide membership visibility failed (%)',n; END IF;
 SELECT count(*) INTO n FROM public.profiles; IF n<>3 THEN RAISE EXCEPTION 'Org-wide profile visibility failed (%)',n; END IF;
END $t$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-0000-0000-000000000004',true);
DO $t$ DECLARE n int; BEGIN
 SELECT count(*) INTO n FROM public.branches;
 IF n<>1 OR NOT EXISTS(SELECT 1 FROM public.branches WHERE id='20000000-0000-0000-0000-000000000003') THEN RAISE EXCEPTION 'Org Two branch isolation failed (%)',n; END IF;
 SELECT count(*) INTO n FROM public.organizations; IF n<>1 THEN RAISE EXCEPTION 'Org Two isolation failed (%)',n; END IF;
 SELECT count(*) INTO n FROM public.profiles; IF n<>1 THEN RAISE EXCEPTION 'Org Two profile isolation failed (%)',n; END IF;
END $t$;
RESET ROLE;
ROLLBACK;
