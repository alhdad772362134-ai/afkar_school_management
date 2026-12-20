-- Local development only. This short-lived allowlist entry permits the
-- explicitly created local Auth user admin@afkar.local to bootstrap one
-- initial organization. Never copy this development email to a hosted project.
INSERT INTO public.initial_admin_allowlist (email, authorized_by, expires_at)
VALUES (
  'admin@afkar.local',
  'local-development-seed',
  NOW() + INTERVAL '30 days'
)
ON CONFLICT (email) DO UPDATE
SET authorized_by = EXCLUDED.authorized_by,
    expires_at = EXCLUDED.expires_at,
    consumed_at = NULL,
    consumed_by = NULL;
