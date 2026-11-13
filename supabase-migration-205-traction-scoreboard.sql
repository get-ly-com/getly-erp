-- 205: Weekly traction for the platform admin overview: waitlist, sign-ups, companies creating invoices, invoices.
-- Platform admins and demo companies are excluded. Applied live 2026-11-13.
CREATE OR REPLACE FUNCTION public.platform_traction() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN (
    WITH w AS (SELECT generate_series(date_trunc('week', now()) - interval '7 weeks', date_trunc('week', now()), interval '1 week') AS wk),
    real_t AS (SELECT DISTINCT m.tenant_id FROM public.tenant_members m WHERE NOT coalesce(demo.is_demo_tenant(m.tenant_id), false)),
    founders AS (SELECT u.id FROM auth.users u JOIN sysadmin.admins a ON a.user_id = u.id)
    SELECT jsonb_agg(jsonb_build_object(
      'week', to_char(w.wk, 'YYYY-MM-DD'),
      'waitlist', (SELECT count(*) FROM public.getly_waitlist g WHERE g.created_at >= w.wk AND g.created_at < w.wk + interval '1 week'),
      'signups', (SELECT count(*) FROM auth.users u WHERE u.created_at >= w.wk AND u.created_at < w.wk + interval '1 week' AND u.id NOT IN (SELECT id FROM founders)),
      'active_companies', (SELECT count(DISTINCT i.tenant_id) FROM accounting.invoices i JOIN real_t r ON r.tenant_id = i.tenant_id
          WHERE i.created_at >= w.wk AND i.created_at < w.wk + interval '1 week'
            AND NOT EXISTS (SELECT 1 FROM public.tenant_members m JOIN founders f ON f.id = m.user_id WHERE m.tenant_id = i.tenant_id)),
      'invoices', (SELECT count(*) FROM accounting.invoices i JOIN real_t r ON r.tenant_id = i.tenant_id
          WHERE i.created_at >= w.wk AND i.created_at < w.wk + interval '1 week'
            AND NOT EXISTS (SELECT 1 FROM public.tenant_members m JOIN founders f ON f.id = m.user_id WHERE m.tenant_id = i.tenant_id))
    ) ORDER BY w.wk) FROM w);
END $$;
REVOKE ALL ON FUNCTION public.platform_traction() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.platform_traction() TO authenticated;
