-- 343: Shared by mining, oil and gas, and energy:
--   * Reserves and resources: dated estimates per site by category (proved/probable/possible, measured/indicated/inferred,
--     contingent), with a reconciliation from one date to the next (opening, production, revisions, closing) and reserve life
--   * Regulator returns, built from the books and saved as a dated snapshot, then marked filed with the authority's reference:
--       production return (per site and month, with well volumes from allocations),
--       royalty return (royalties and levies charged in the period, by rule and site, payable to whom),
--       HSE statistics return (hours worked, lost-time and recordable injuries, LTIFR / TRIFR per million and per 200,000 hours,
--       severity rate, incidents by type and severity, list of incidents reported to the authority)
--   * Hours worked per site per month (the base for HSE frequency rates)

CREATE TABLE IF NOT EXISTS mfg.res_reserves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  as_of date NOT NULL,
  category text NOT NULL CHECK (category IN ('proved','probable','possible','contingent','measured','indicated','inferred')),
  product text NOT NULL,
  quantity numeric(18,3) NOT NULL CHECK (quantity >= 0),
  unit text NOT NULL,
  grade numeric(12,4),
  grade_unit text,
  standard text,
  evaluator text,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (site_id, as_of, category, product)
);

CREATE TABLE IF NOT EXISTS mfg.res_hours_worked (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES mfg.res_sites(id),
  month date NOT NULL,
  headcount int NOT NULL DEFAULT 0 CHECK (headcount >= 0),
  hours numeric(14,2) NOT NULL CHECK (hours >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (site_id, month)
);

CREATE TABLE IF NOT EXISTS mfg.res_returns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  kind text NOT NULL CHECK (kind IN ('production','royalty','hse')),
  site_id uuid REFERENCES mfg.res_sites(id),
  period_from date NOT NULL,
  period_to date NOT NULL,
  figures jsonb NOT NULL,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','filed')),
  authority text,
  reference text,
  filed_on date,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------- reserves
CREATE OR REPLACE FUNCTION mfg.res_reserve_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; q numeric := NULLIF(p_data->>'quantity','')::numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, NULLIF(p_data->>'site_id','')::uuid, true);
  IF NULLIF(p_data->>'as_of','') IS NULL THEN RAISE EXCEPTION 'Enter the date of the estimate'; END IF;
  IF COALESCE(p_data->>'category','') NOT IN ('proved','probable','possible','contingent','measured','indicated','inferred') THEN RAISE EXCEPTION 'Choose the category'; END IF;
  IF COALESCE(trim(p_data->>'product'),'') = '' OR COALESCE(trim(p_data->>'unit'),'') = '' THEN RAISE EXCEPTION 'Enter the product and its unit, for example Oil in barrels or Ore in tonnes'; END IF;
  IF q IS NULL OR q < 0 THEN RAISE EXCEPTION 'Enter the quantity'; END IF;
  INSERT INTO mfg.res_reserves (tenant_id, site_id, as_of, category, product, quantity, unit, grade, grade_unit, standard, evaluator, notes, created_by)
  VALUES (p_tenant, (p_data->>'site_id')::uuid, (p_data->>'as_of')::date, p_data->>'category', left(trim(p_data->>'product'),60), q, left(trim(p_data->>'unit'),20),
    NULLIF(p_data->>'grade','')::numeric, NULLIF(trim(p_data->>'grade_unit'),''), NULLIF(trim(p_data->>'standard'),''), NULLIF(trim(p_data->>'evaluator'),''),
    NULLIF(trim(p_data->>'notes'),''), auth.uid())
  ON CONFLICT (site_id, as_of, category, product) DO UPDATE SET quantity = EXCLUDED.quantity, unit = EXCLUDED.unit, grade = EXCLUDED.grade, grade_unit = EXCLUDED.grade_unit,
    standard = EXCLUDED.standard, evaluator = EXCLUDED.evaluator, notes = EXCLUDED.notes
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_reserve_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM mfg.res_reserves WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Estimate not found'; END IF;
END $$;

-- Reconciles each site/category/product from the latest estimate on or before p_from to the latest on or before p_to.
-- Production in between comes from logged production in the same unit; revisions are what is left over.
CREATE OR REPLACE FUNCTION mfg.res_reserves_report(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period'; END IF;
  RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object('site', s.name, 'category', k.category, 'product', k.product, 'unit', k.unit,
      'opening', o.quantity, 'opening_date', o.as_of, 'closing', c.quantity, 'closing_date', c.as_of, 'closing_grade', c.grade, 'grade_unit', c.grade_unit,
      'standard', c.standard, 'evaluator', c.evaluator,
      'production', pr.q,
      'revisions', CASE WHEN o.quantity IS NOT NULL AND c.quantity IS NOT NULL AND c.as_of > o.as_of THEN c.quantity - o.quantity + COALESCE(pr.q,0) END,
      'reserve_life_years', CASE WHEN k.category IN ('proved','probable') AND pr.q > 0 AND c.as_of > COALESCE(o.as_of, p_from)
        THEN round(c.quantity / (pr.q * 365.0 / GREATEST(c.as_of - COALESCE(o.as_of, p_from), 1)), 1) END)
      ORDER BY s.name, k.product, array_position(ARRAY['proved','probable','possible','measured','indicated','inferred','contingent'], k.category)), '[]')
    FROM (SELECT DISTINCT site_id, category, product, unit FROM mfg.res_reserves WHERE tenant_id = p_tenant AND as_of <= p_to) k
    JOIN mfg.res_sites s ON s.id = k.site_id
    LEFT JOIN LATERAL (SELECT * FROM mfg.res_reserves r WHERE r.site_id = k.site_id AND r.category = k.category AND r.product = k.product AND r.as_of <= p_from ORDER BY r.as_of DESC LIMIT 1) o ON true
    LEFT JOIN LATERAL (SELECT * FROM mfg.res_reserves r WHERE r.site_id = k.site_id AND r.category = k.category AND r.product = k.product AND r.as_of <= p_to ORDER BY r.as_of DESC LIMIT 1) c ON true
    LEFT JOIN LATERAL (SELECT sum(p.quantity) q FROM mfg.res_production p WHERE p.site_id = k.site_id AND lower(p.unit) = lower(k.unit)
                         AND p.log_date > COALESCE(o.as_of, p_from) AND p.log_date <= COALESCE(c.as_of, p_to)) pr ON true);
END $$;

-- ---------------------------------------------------------------- hours worked
CREATE OR REPLACE FUNCTION mfg.res_hours_worked_save(p_tenant uuid, p_site uuid, p_month date, p_hours numeric, p_headcount int DEFAULT 0) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM mfg.res_editor(p_tenant);
  PERFORM mfg.res_site_check(p_tenant, p_site, true);
  IF p_month IS NULL OR p_hours IS NULL OR p_hours < 0 THEN RAISE EXCEPTION 'Enter the month and the hours worked'; END IF;
  INSERT INTO mfg.res_hours_worked (tenant_id, site_id, month, hours, headcount)
  VALUES (p_tenant, p_site, date_trunc('month', p_month)::date, p_hours, COALESCE(p_headcount,0))
  ON CONFLICT (site_id, month) DO UPDATE SET hours = EXCLUDED.hours, headcount = EXCLUDED.headcount RETURNING id INTO v;
  RETURN v;
END $$;

-- ---------------------------------------------------------------- returns
CREATE OR REPLACE FUNCTION mfg.res_return_figures(p_tenant uuid, p_kind text, p_site uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE hrs numeric; lti int; rec int; lost int; fat int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_site IS NOT NULL THEN PERFORM mfg.res_site_check(p_tenant, p_site, true); END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period'; END IF;
  IF p_kind = 'production' THEN
    RETURN jsonb_build_object(
      'rows', (SELECT COALESCE(jsonb_agg(jsonb_build_object('site', s.name, 'kind', s.kind, 'licence', s.licence_ref, 'month', x.mon, 'unit', x.unit,
          'quantity', x.q, 'value', x.v, 'producing_days', x.days) ORDER BY s.name, x.mon), '[]')
        FROM (SELECT site_id, date_trunc('month', log_date)::date mon, unit, sum(quantity) q, sum(value) v, count(DISTINCT log_date) days FROM mfg.res_production
              WHERE tenant_id = p_tenant AND log_date BETWEEN p_from AND p_to AND (p_site IS NULL OR site_id = p_site) GROUP BY 1,2,3) x
        JOIN mfg.res_sites s ON s.id = x.site_id),
      'wells', (SELECT COALESCE(jsonb_agg(jsonb_build_object('well', s.name, 'facility', a.facility, 'from', a.period_from, 'to', a.period_to, 'days_on', l.days_on,
          'oil_bbl', l.oil_bbl, 'gas_mcf', l.gas_mcf, 'water_bbl', l.water_bbl) ORDER BY s.name, a.period_from), '[]')
        FROM mfg.og_allocation_lines l JOIN mfg.og_allocations a ON a.id = l.allocation_id JOIN mfg.res_sites s ON s.id = l.site_id
        WHERE a.tenant_id = p_tenant AND a.period_from >= p_from AND a.period_to <= p_to AND (p_site IS NULL OR l.site_id = p_site)),
      'totals', (SELECT COALESCE(jsonb_object_agg(unit, q), '{}') FROM (SELECT unit, sum(quantity) q FROM mfg.res_production
        WHERE tenant_id = p_tenant AND log_date BETWEEN p_from AND p_to AND (p_site IS NULL OR site_id = p_site) GROUP BY unit) t));
  ELSIF p_kind = 'royalty' THEN
    RETURN jsonb_build_object(
      'rows', (SELECT COALESCE(jsonb_agg(jsonb_build_object('rule', x.rule, 'payable_to', x.payable_to, 'site', x.site, 'licence', x.licence, 'basis', x.basis, 'rate', x.rate,
          'quantity', x.q, 'unit', x.unit, 'value', x.v, 'amount', x.amt) ORDER BY x.payable_to NULLS LAST, x.rule, x.site), '[]')
        FROM (SELECT r.name rule, r.payable_to, s.name site, s.licence_ref licence, r.basis, r.rate, sum(p.quantity) q, max(p.unit) unit, sum(p.value) v, sum(l.amount) amt
              FROM mfg.res_levy_lines l JOIN mfg.res_levy_rules r ON r.id = l.rule_id JOIN mfg.res_production p ON p.id = l.production_id JOIN mfg.res_sites s ON s.id = p.site_id
              WHERE l.tenant_id = p_tenant AND p.log_date BETWEEN p_from AND p_to AND (p_site IS NULL OR p.site_id = p_site)
              GROUP BY r.id, r.name, r.payable_to, s.id, s.name, s.licence_ref, r.basis, r.rate) x),
      'total', (SELECT COALESCE(sum(l.amount),0) FROM mfg.res_levy_lines l JOIN mfg.res_production p ON p.id = l.production_id
        WHERE l.tenant_id = p_tenant AND p.log_date BETWEEN p_from AND p_to AND (p_site IS NULL OR p.site_id = p_site)),
      'not_yet_charged', (SELECT count(*) FROM mfg.res_production p WHERE p.tenant_id = p_tenant AND p.log_date BETWEEN p_from AND p_to AND (p_site IS NULL OR p.site_id = p_site)
        AND EXISTS (SELECT 1 FROM mfg.res_levy_rules r WHERE r.tenant_id = p_tenant AND r.active AND (r.site_id IS NULL OR r.site_id = p.site_id)
                    AND NOT EXISTS (SELECT 1 FROM mfg.res_levy_lines l WHERE l.rule_id = r.id AND l.production_id = p.id))));
  ELSIF p_kind = 'hse' THEN
    SELECT COALESCE(sum(hours),0) INTO hrs FROM mfg.res_hours_worked WHERE tenant_id = p_tenant AND month BETWEEN date_trunc('month', p_from) AND p_to AND (p_site IS NULL OR site_id = p_site);
    SELECT count(*) FILTER (WHERE lost_days > 0 AND kind = 'injury'), count(*) FILTER (WHERE people_hurt > 0), COALESCE(sum(lost_days),0), count(*) FILTER (WHERE severity = 'critical' AND people_hurt > 0)
    INTO lti, rec, lost, fat FROM mfg.res_incidents WHERE tenant_id = p_tenant AND occurred_on BETWEEN p_from AND p_to AND (p_site IS NULL OR site_id = p_site);
    RETURN jsonb_build_object('hours_worked', hrs,
      'headcount', (SELECT max(headcount) FROM mfg.res_hours_worked WHERE tenant_id = p_tenant AND month BETWEEN date_trunc('month', p_from) AND p_to AND (p_site IS NULL OR site_id = p_site)),
      'lost_time_injuries', lti, 'recordable_injuries', rec, 'days_lost', lost, 'critical_injuries', fat,
      'ltifr_per_million', round(lti * 1000000.0 / NULLIF(hrs,0), 2), 'trifr_per_million', round(rec * 1000000.0 / NULLIF(hrs,0), 2),
      'ltir_per_200k', round(lti * 200000.0 / NULLIF(hrs,0), 2), 'trir_per_200k', round(rec * 200000.0 / NULLIF(hrs,0), 2),
      'severity_rate_per_million', round(lost * 1000000.0 / NULLIF(hrs,0), 2),
      'by_kind', (SELECT COALESCE(jsonb_object_agg(kind, n), '{}') FROM (SELECT kind, count(*) n FROM mfg.res_incidents WHERE tenant_id = p_tenant AND occurred_on BETWEEN p_from AND p_to AND (p_site IS NULL OR site_id = p_site) GROUP BY kind) x),
      'by_severity', (SELECT COALESCE(jsonb_object_agg(severity, n), '{}') FROM (SELECT severity, count(*) n FROM mfg.res_incidents WHERE tenant_id = p_tenant AND occurred_on BETWEEN p_from AND p_to AND (p_site IS NULL OR site_id = p_site) GROUP BY severity) x),
      'reportable', (SELECT COALESCE(jsonb_agg(jsonb_build_object('date', i.occurred_on, 'site', s.name, 'kind', i.kind, 'severity', i.severity, 'title', i.title,
          'people_hurt', i.people_hurt, 'lost_days', i.lost_days, 'reported', i.reported_to_authority, 'status', i.status) ORDER BY i.occurred_on), '[]')
        FROM mfg.res_incidents i LEFT JOIN mfg.res_sites s ON s.id = i.site_id
        WHERE i.tenant_id = p_tenant AND i.occurred_on BETWEEN p_from AND p_to AND (p_site IS NULL OR i.site_id = p_site)
          AND (i.reported_to_authority OR i.severity IN ('high','critical') OR i.lost_days > 0)),
      'open_actions', (SELECT count(*) FROM mfg.res_incident_actions a JOIN mfg.res_incidents i ON i.id = a.incident_id
        WHERE i.tenant_id = p_tenant AND a.done_on IS NULL AND (p_site IS NULL OR i.site_id = p_site)),
      'missing_hours', hrs = 0);
  END IF;
  RAISE EXCEPTION 'Choose production, royalty or HSE';
END $$;

CREATE OR REPLACE FUNCTION mfg.res_return_build(p_tenant uuid, p_kind text, p_site uuid, p_from date, p_to date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; f jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  f := mfg.res_return_figures(p_tenant, p_kind, p_site, p_from, p_to);
  IF p_kind = 'hse' AND (f->>'missing_hours')::boolean THEN RAISE EXCEPTION 'Enter hours worked for this period first, so the injury rates can be worked out'; END IF;
  IF p_kind = 'royalty' AND (f->>'not_yet_charged')::int > 0 THEN RAISE EXCEPTION 'Some production in this period has not had royalties worked out. Post royalties for the period first.'; END IF;
  INSERT INTO mfg.res_returns (tenant_id, kind, site_id, period_from, period_to, figures, created_by)
  VALUES (p_tenant, p_kind, p_site, p_from, p_to, f, auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_return_file(p_tenant uuid, p_id uuid, p_authority text, p_reference text, p_filed_on date DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF COALESCE(trim(p_authority),'') = '' THEN RAISE EXCEPTION 'Enter who it was filed with'; END IF;
  UPDATE mfg.res_returns SET status = 'filed', authority = left(trim(p_authority),120), reference = NULLIF(left(trim(p_reference),120),''),
    filed_on = COALESCE(p_filed_on, current_date)
  WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Return not found or already filed'; END IF;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_return_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM mfg.res_returns WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a draft return can be removed'; END IF;
END $$;

CREATE OR REPLACE FUNCTION mfg.res_reports_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'sites', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind, 'unit', unit) ORDER BY name), '[]') FROM mfg.res_sites WHERE tenant_id = p_tenant),
    'reserves', (SELECT COALESCE(jsonb_agg(to_jsonb(r) || jsonb_build_object('site', s.name) ORDER BY r.as_of DESC, s.name), '[]') FROM mfg.res_reserves r JOIN mfg.res_sites s ON s.id = r.site_id WHERE r.tenant_id = p_tenant),
    'hours', (SELECT COALESCE(jsonb_agg(to_jsonb(h) || jsonb_build_object('site', s.name) ORDER BY h.month DESC, s.name), '[]') FROM mfg.res_hours_worked h JOIN mfg.res_sites s ON s.id = h.site_id WHERE h.tenant_id = p_tenant),
    'returns', (SELECT COALESCE(jsonb_agg(to_jsonb(r) || jsonb_build_object('site', s.name) ORDER BY r.period_to DESC, r.created_at DESC), '[]') FROM mfg.res_returns r LEFT JOIN mfg.res_sites s ON s.id = r.site_id WHERE r.tenant_id = p_tenant)
  );
END $$;

-- ---------------------------------------------------------------- RLS and grants
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['mfg.res_reserves','mfg.res_hours_worked','mfg.res_returns'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON %s', t);
    EXECUTE format('CREATE POLICY tenant_read ON %s FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'mfg' AND p.proname IN ('res_reserve_save','res_reserve_remove','res_reserves_report','res_hours_worked_save','res_return_figures',
      'res_return_build','res_return_file','res_return_remove','res_reports_overview')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
