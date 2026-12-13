-- 4917: "Money owed to you" in the AI staff audit counted the same invoices more than once
-- (payment reminders, payment plans and late-payment risk all look at the same open invoices).
-- The owed total is now capped at what customers actually still owe in the company's currency.
-- Per-job amounts in "Biggest jobs" are unchanged.

CREATE OR REPLACE FUNCTION planning.staff_audit_build(p_tenant uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH runs AS (
    SELECT r.* FROM planning.ai_staff_runs r
    WHERE r.tenant_id = p_tenant
      AND r.run_at >= (SELECT max(x.run_at) FROM planning.ai_staff_runs x WHERE x.tenant_id = p_tenant) - interval '1 hour'
  ), f AS (
    SELECT r.staff, s.title, s.ord, fi->>'agent' AS agent, fi->>'name' AS name,
      coalesce((fi->>'found')::int, 0) AS found,
      p.title AS what, p.total, p.currency,
      planning.audit_money_group(fi->>'agent') AS grp,
      (fi->>'agent') = ANY (planning.audit_auto_agents()) AS auto,
      coalesce(st.prep_min, 3) AS prep_min
    FROM runs r
    JOIN planning.ai_staff s ON s.key = r.staff
    CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.findings) = 'array' THEN r.findings ELSE '[]'::jsonb END) fi
    LEFT JOIN planning.agent_proposals p ON p.tenant_id = p_tenant AND p.id = nullif(fi->>'proposal', '')::uuid
    LEFT JOIN planning.agent_staff st ON st.agent = fi->>'agent'
  ), base AS (SELECT accounting.base_currency(p_tenant) AS cur
  ), open_ar AS (
    SELECT coalesce(sum(greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0)), 0) AS owed
    FROM accounting.invoices i, base
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.currency = base.cur)
  SELECT jsonb_build_object(
    'run_at', (SELECT max(run_at) FROM runs),
    'staff_checked', (SELECT count(*) FROM runs),
    'currency', (SELECT cur FROM base),
    'found', coalesce((SELECT sum(found) FROM f), 0),
    'minutes', coalesce((SELECT sum(found * prep_min) FROM f), 0),
    'hours', round(coalesce((SELECT sum(found * prep_min) FROM f), 0) / 60.0, 1),
    'on_its_own', coalesce((SELECT sum(found) FROM f WHERE auto), 0),
    'money', (SELECT coalesce(jsonb_agg(jsonb_build_object('group', g.k, 'label', g.label,
                'amount', round(CASE WHEN g.k = 'owed' THEN least(coalesce(m.amount, 0), (SELECT owed FROM open_ar))
                                     ELSE coalesce(m.amount, 0) END, 2),
                'jobs', coalesce(m.jobs, 0)) ORDER BY g.n), '[]'::jsonb)
              FROM (VALUES (1, 'owed', 'Money owed to you'), (2, 'sales', 'Sales waiting to close or invoice'),
                           (3, 'spend', 'Bills and orders to check')) g(n, k, label)
              LEFT JOIN (SELECT f.grp, sum(f.total) AS amount, sum(f.found) AS jobs FROM f, base
                          WHERE f.grp IS NOT NULL AND f.total > 0 AND coalesce(f.currency, base.cur) = base.cur
                          GROUP BY f.grp) m ON m.grp = g.k),
    'top', (SELECT coalesce(jsonb_agg(t ORDER BY (t->>'amount')::numeric DESC NULLS LAST, (t->>'found')::int DESC), '[]'::jsonb)
            FROM (SELECT jsonb_build_object('agent', f.agent, 'staff', f.title, 'what', coalesce(f.what, f.name),
                    'found', f.found, 'auto', f.auto,
                    'amount', CASE WHEN f.grp IS NOT NULL AND f.total > 0 AND coalesce(f.currency, base.cur) = base.cur
                                   THEN round(f.total, 2) END) AS t
                  FROM f, base ORDER BY CASE WHEN f.grp IS NOT NULL THEN f.total END DESC NULLS LAST, f.found DESC LIMIT 8) q),
    'staff', (SELECT coalesce(jsonb_agg(jsonb_build_object('staff', x.staff, 'title', x.title, 'found', x.found,
                'hours', round(x.minutes / 60.0, 1), 'on_its_own', x.auto_found, 'duties', x.duties) ORDER BY x.found DESC, x.ord), '[]'::jsonb)
              FROM (SELECT f.staff, f.title, min(f.ord) AS ord, sum(f.found) AS found, sum(f.found * f.prep_min) AS minutes,
                      sum(f.found) FILTER (WHERE f.auto) AS auto_found,
                      jsonb_agg(jsonb_build_object('name', f.name, 'found', f.found, 'auto', f.auto) ORDER BY f.found DESC) AS duties
                    FROM f GROUP BY f.staff, f.title) x)
  );
$$;
