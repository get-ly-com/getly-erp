-- 4914: AI staff audit. A business brings in its own data, all AI staff run once
-- (planning.run_staff, 4910), and this turns what they found into a one-page report:
-- how many jobs, the money involved, the hours a person would spend finding and
-- preparing them, and how many the AI staff could finish on their own once allowed.
-- Every audit is kept, so the founder can see who ran one (platform admins only).
--
-- Honest numbers only:
--   money   adds proposal totals only for agents whose total is money at stake (not reorders), in the company's
--           base currency, in three groups (owed to you, sales waiting, spend to check)
--   hours   found items x the agent's prep minutes from 4908 (an estimate, labelled so)
--   on its own  items of agents that have an auto path today (4906 limits, 4913 follow-ups,
--               and the six run-on-their-own agents on the Agents page)

CREATE TABLE IF NOT EXISTS planning.staff_audits (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id  uuid NOT NULL,
  run_at     timestamptz NOT NULL DEFAULT now(),
  run_by     uuid,
  found      int NOT NULL DEFAULT 0,
  minutes    numeric NOT NULL DEFAULT 0,
  on_its_own int NOT NULL DEFAULT 0,
  money      numeric NOT NULL DEFAULT 0,
  currency   text,
  report     jsonb NOT NULL
);
CREATE INDEX IF NOT EXISTS staff_audits_tenant_idx ON planning.staff_audits (tenant_id, run_at DESC);
CREATE INDEX IF NOT EXISTS staff_audits_run_idx ON planning.staff_audits (run_at DESC);
ALTER TABLE planning.staff_audits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.staff_audits FROM PUBLIC, anon, authenticated;

-- Which agents' totals are money, and in which group.
CREATE OR REPLACE FUNCTION planning.audit_money_group(p_agent text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE
    WHEN p_agent IN ('collections', 'prepay', 'payment_plan', 'dunning_retry') THEN 'owed'
    WHEN p_agent IN ('quotes', 'quote_to_proforma', 'uninvoiced_delivery', 'renewals') THEN 'sales'
    WHEN p_agent IN ('billcheck', 'chase', 'purchase_request', 'travel_spend') THEN 'spend'  -- reorders are new spending, not money at stake
  END
$$;

-- Agents with a path to finish on their own today.
CREATE OR REPLACE FUNCTION planning.audit_auto_agents()
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT planning.follow_up_agents()
    || '{collections,purchasing,banking,triage,bills,stock,timesheet_approve,purchase_request,travel_spend}'::text[]
$$;

-- Build the report from the latest run of each AI staff member (one audit's runs are
-- minutes apart; anything older than an hour before the newest run is left out).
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
  ), base AS (SELECT accounting.base_currency(p_tenant) AS cur)
  SELECT jsonb_build_object(
    'run_at', (SELECT max(run_at) FROM runs),
    'staff_checked', (SELECT count(*) FROM runs),
    'currency', (SELECT cur FROM base),
    'found', coalesce((SELECT sum(found) FROM f), 0),
    'minutes', coalesce((SELECT sum(found * prep_min) FROM f), 0),
    'hours', round(coalesce((SELECT sum(found * prep_min) FROM f), 0) / 60.0, 1),
    'on_its_own', coalesce((SELECT sum(found) FROM f WHERE auto), 0),
    'money', (SELECT coalesce(jsonb_agg(jsonb_build_object('group', g.k, 'label', g.label,
                'amount', round(coalesce(m.amount, 0), 2), 'jobs', coalesce(m.jobs, 0)) ORDER BY g.n), '[]'::jsonb)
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

-- Owners and admins: build the report from the runs just made and keep it.
CREATE OR REPLACE FUNCTION planning.staff_audit(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r jsonb; v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM planning.ai_staff_runs WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Run the AI staff first';
  END IF;
  r := planning.staff_audit_build(p_tenant);
  INSERT INTO planning.staff_audits (tenant_id, run_by, found, minutes, on_its_own, money, currency, report)
  VALUES (p_tenant, auth.uid(), (r->>'found')::int, (r->>'minutes')::numeric, (r->>'on_its_own')::int,
          (SELECT coalesce(sum((m->>'amount')::numeric), 0) FROM jsonb_array_elements(r->'money') m), r->>'currency', r)
  RETURNING id INTO v_id;
  RETURN r || jsonb_build_object('id', v_id);
END $$;

-- Anyone in the company: the last kept report (for coming back to it or printing).
CREATE OR REPLACE FUNCTION planning.staff_audit_latest(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT a.report || jsonb_build_object('id', a.id) FROM planning.staff_audits a
          WHERE a.tenant_id = p_tenant ORDER BY a.run_at DESC LIMIT 1);
END $$;

-- Founder view: every audit run, newest first, so someone can follow up.
CREATE OR REPLACE FUNCTION planning.staff_audits_all(p_limit int DEFAULT 200)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT public.platform_admin_me() THEN RAISE EXCEPTION 'Not found' USING errcode = '42501'; END IF;
  RETURN (SELECT coalesce(jsonb_agg(x ORDER BY x->>'run_at' DESC), '[]'::jsonb) FROM (
    SELECT jsonb_build_object('id', a.id, 'run_at', a.run_at, 'tenant_id', a.tenant_id, 'company', t.name,
      'trade', (SELECT i.code FROM core.tenant_industry i WHERE i.tenant_id = a.tenant_id),
      'run_by', (SELECT u.email FROM auth.users u WHERE u.id = a.run_by),
      'found', a.found, 'hours', round(a.minutes / 60.0, 1), 'on_its_own', a.on_its_own,
      'money', a.money, 'currency', a.currency) AS x
    FROM planning.staff_audits a LEFT JOIN public.tenants t ON t.id = a.tenant_id
    ORDER BY a.run_at DESC LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000)) q);
END $$;

REVOKE ALL ON FUNCTION planning.audit_money_group(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.audit_auto_agents() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.staff_audit_build(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION planning.staff_audit(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.staff_audit_latest(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.staff_audits_all(int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.staff_audit(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.staff_audit_latest(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.staff_audits_all(int) TO authenticated;
