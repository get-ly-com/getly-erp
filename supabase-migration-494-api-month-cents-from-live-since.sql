-- Go-live month: only usage from live_since counts toward the card-required block (not pre-launch free usage).
CREATE OR REPLACE FUNCTION integrations.api_month_cents(p_tenant uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT integrations.api_cost(coalesce(sum(u.reads), 0), coalesce(sum(u.writes), 0))
  FROM integrations.api_usage u
  WHERE u.tenant_id = p_tenant
    AND u.day >= greatest(date_trunc('month', now() AT TIME ZONE 'UTC')::date,
                          coalesce((SELECT c.live_since FROM integrations.api_billing_config c LIMIT 1), '-infinity'::date));
$$;
