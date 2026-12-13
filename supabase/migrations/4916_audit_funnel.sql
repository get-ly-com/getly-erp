-- 4916: audit funnel numbers for the founder (platform admin only).
-- Three counts on the AI staff audit page: real companies audited, audits this week,
-- and price requests that came after an audit (same email, request made after the audit lead).
-- Demo tenants are left out of the company counts.

CREATE OR REPLACE FUNCTION planning.staff_audit_funnel()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_desk uuid := core.sales_desk();
BEGIN
  IF NOT public.platform_admin_me() THEN RAISE EXCEPTION 'Not found' USING errcode = '42501'; END IF;
  RETURN jsonb_build_object(
    'companies', (SELECT count(DISTINCT a.tenant_id) FROM planning.staff_audits a
                  WHERE NOT coalesce(demo.is_demo_tenant(a.tenant_id), false)),
    'audits_7d', (SELECT count(*) FROM planning.staff_audits a
                  WHERE a.run_at > now() - interval '7 days'
                    AND NOT coalesce(demo.is_demo_tenant(a.tenant_id), false)),
    'audits_all', (SELECT count(*) FROM planning.staff_audits a
                   WHERE NOT coalesce(demo.is_demo_tenant(a.tenant_id), false)),
    'price_requests', (SELECT count(DISTINCT p.id) FROM crm.leads p
                       JOIN crm.leads a ON a.tenant_id = v_desk AND a.campaign = 'free-audit'
                        AND lower(a.email) = lower(p.email) AND p.created_at >= a.created_at
                       WHERE p.tenant_id = v_desk AND p.campaign = 'price-request'),
    'demo_audits', (SELECT count(*) FROM planning.staff_audits a
                    WHERE coalesce(demo.is_demo_tenant(a.tenant_id), false)));
END $$;

REVOKE ALL ON FUNCTION planning.staff_audit_funnel() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.staff_audit_funnel() TO authenticated;
