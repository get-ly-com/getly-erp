-- Migration 301: the lab/imaging results webhook lives in the public schema, which outside callers (no login) can reach.
-- The scheduler schema stays closed to anonymous callers.
REVOKE ALL ON FUNCTION scheduler.hosp_results_webhook(TEXT, JSONB) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.hosp_results_webhook(p_key TEXT, p_payload JSONB)
RETURNS JSONB LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT scheduler.hosp_results_webhook(p_key, p_payload)
$$;
REVOKE ALL ON FUNCTION public.hosp_results_webhook(TEXT, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.hosp_results_webhook(TEXT, JSONB) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';

-- 301b: how each ward bills (per day or per hour), for the ward settings form
CREATE OR REPLACE FUNCTION scheduler.hosp_ward_billing_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'read');
  RETURN jsonb_build_object('time_zone', scheduler.hosp_tz(p_tenant),
    'wards', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'billing', billing, 'hourly_rate', hourly_rate, 'daily_rate', daily_rate) ORDER BY position, name)
      FROM scheduler.hosp_wards WHERE tenant_id = p_tenant), '[]'::jsonb));
END $$;
REVOKE ALL ON FUNCTION scheduler.hosp_ward_billing_list(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.hosp_ward_billing_list(UUID) TO authenticated;
NOTIFY pgrst, 'reload schema';
