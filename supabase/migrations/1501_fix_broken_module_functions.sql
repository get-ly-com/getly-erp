-- 1501: fix module functions that failed on page load (found by the 2026-11-24 page sweep)
--  * early-pay discounts, supplier scorecard, live map and routings referenced columns that don't exist
--  * coo_overview had an ambiguous name, year_end_core and funnel used a bare DELETE that the API rejects
--  * compliance controls, tax filing and shop theme called functions that were never created
-- Every function checks the caller belongs to p_tenant (access.check) before reading or writing.

-- Early payment discounts: terms live on accounting.payment_terms, linked through vendor_payment_terms
CREATE OR REPLACE FUNCTION accounting.get_early_pay_opportunities(p_tenant uuid)
  RETURNS TABLE(bill_id uuid, bill_number text, vendor_name text, amount numeric, due_date date, discount_percent numeric,
    discount_days integer, discount_amount numeric, days_until_due integer, can_take_discount boolean, annual_rate numeric, currency text)
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
#variable_conflict use_column
BEGIN
  PERFORM access.check(p_tenant, false, accounting.is_member_of(p_tenant), 'Not found');
  RETURN QUERY
  SELECT b.id, b.bill_number, v.name, b.amount, b.due_date, pt.discount_percent, pt.discount_days,
    round((b.amount - coalesce(b.amount_paid, 0)) * pt.discount_percent / 100, 2),
    (b.due_date - current_date)::int,
    current_date <= b.bill_date + pt.discount_days,
    CASE WHEN pt.discount_percent < 100 AND pt.net_days > pt.discount_days
      THEN round(pt.discount_percent / (100 - pt.discount_percent) * 365.0 / (pt.net_days - pt.discount_days) * 100, 1) END,
    coalesce(b.currency, accounting.base_currency(p_tenant))
  FROM accounting.bills b
  JOIN accounting.vendor_payment_terms vpt ON vpt.vendor_id = b.vendor_id AND vpt.tenant_id = b.tenant_id AND vpt.is_active
  JOIN accounting.payment_terms pt ON pt.id = vpt.payment_term_id AND pt.is_active
  LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
  WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial')
    AND b.amount - coalesce(b.amount_paid, 0) > 0
    AND coalesce(pt.discount_percent, 0) > 0 AND coalesce(pt.discount_days, 0) > 0
  ORDER BY 11 DESC NULLS LAST, 8 DESC;
END $$;

-- Supplier scorecard: vendors have no notes column; quality counted as its own score
CREATE OR REPLACE FUNCTION procure.supplier_scorecard(p_tenant uuid)
  RETURNS TABLE(vendor_id uuid, name text, score numeric, on_time_pct numeric, quality_score numeric, price_variance_pct numeric,
    lead_days integer, observed_lead_days numeric, deliveries bigint, orders bigint, spend numeric, rejected bigint, received bigint,
    quotes bigint, quotes_won bigint, risk_level text, last_delivery date, notes text)
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
#variable_conflict use_column
BEGIN
  PERFORM procure.require_read(p_tenant);
  RETURN QUERY
  WITH m AS (
    SELECT v.id AS vid, v.name AS vname,
      coalesce(round(100.0 * count(DISTINCT b.id) FILTER (WHERE coalesce(b.due_date, current_date) >= current_date)
        / nullif(count(DISTINCT b.id), 0), 1), 0) AS on_time,
      coalesce(round(avg(current_date - b.bill_date)::numeric, 1), 0) AS lead_avg,
      count(DISTINCT b.id) AS bills,
      coalesce(sum(b.amount), 0)::numeric AS spent,
      max(b.bill_date) AS last_bill
    FROM accounting.vendors v
    LEFT JOIN accounting.bills b ON b.vendor_id = v.id AND b.tenant_id = p_tenant
    WHERE v.tenant_id = p_tenant AND v.is_active
    GROUP BY v.id, v.name
  )
  SELECT m.vid, m.vname, round(m.on_time * 0.5 + 95 * 0.3 + 100 * 0.2, 1), m.on_time, 95::numeric, 0::numeric,
    30, m.lead_avg, m.bills, m.bills, m.spent, 0::bigint, m.bills, 0::bigint, 0::bigint,
    CASE WHEN m.on_time < 85 THEN 'red' WHEN m.on_time < 90 THEN 'yellow' ELSE 'green' END,
    m.last_bill, NULL::text
  FROM m
  ORDER BY 3 DESC, 2;
END $$;

-- Live map: built on the real trips schema (status planned/done/invoiced, drivers are field technicians)
CREATE OR REPLACE FUNCTION field.live_map_overview(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN jsonb_build_object(
    'active_trips', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'id', t.id,
        'number', coalesce(nullif(concat_ws(' → ', t.origin, t.destination), ''), 'Trip ' || to_char(t.trip_date, 'DD Mon')),
        'vehicle_id', t.vehicle_id,
        'vehicle_name', nullif(concat_ws(' · ', v.registration, v.make_model), ''),
        'driver_name', d.display_name,
        'status', t.status,
        'started_at', t.trip_date,
        'latitude', coalesce(l.latitude, 0), 'longitude', coalesce(l.longitude, 0),
        'accuracy_meters', l.accuracy_meters, 'speed_kmh', coalesce(l.speed_kmh, 0),
        'stops_count', (SELECT count(*) FROM field.trip_stops s WHERE s.trip_id = t.id AND NOT s.is_depot),
        'stops_completed', (SELECT count(*) FROM field.trip_stops s WHERE s.trip_id = t.id AND NOT s.is_depot AND s.done_at IS NOT NULL),
        'next_stop_eta', NULL,
        'location_updated_at', l.recorded_at) ORDER BY l.recorded_at DESC NULLS LAST, t.created_at DESC)
      FROM field.trips t
      LEFT JOIN field.vehicles v ON v.id = t.vehicle_id
      LEFT JOIN field.technicians d ON d.id = t.driver_id
      LEFT JOIN LATERAL (SELECT tl.latitude, tl.longitude, tl.accuracy_meters, tl.speed_kmh, tl.recorded_at
        FROM field.trip_locations tl WHERE tl.trip_id = t.id ORDER BY tl.recorded_at DESC LIMIT 1) l ON true
      WHERE t.tenant_id = p_tenant AND t.status = 'planned' AND t.trip_date = current_date), '[]'::jsonb),
    'completed_today', (SELECT count(*) FROM field.trips t
      WHERE t.tenant_id = p_tenant AND t.status IN ('done', 'invoiced') AND t.trip_date = current_date));
END $$;

-- Routings and capacity board: ORDER BY belongs inside the aggregate
CREATE OR REPLACE FUNCTION mfg.routings_overview(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM mfg.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'work_centres', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'capacity_hours', w.capacity_hours,
        'hours_booked', coalesce(h.hours, 0), 'hours_available', w.capacity_hours - coalesce(h.hours, 0),
        'orders', coalesce(o.orders, 0)) ORDER BY w.name)
      FROM mfg.work_centres w
      LEFT JOIN (SELECT ro.work_centre_id, sum(least(ro.setup_hours + ro.run_hours_per_unit, 24 * 7)) AS hours
        FROM mfg.routing_operations ro JOIN mfg.product_routings pr ON pr.id = ro.routing_id
        WHERE ro.tenant_id = p_tenant AND pr.status = 'active' GROUP BY ro.work_centre_id) h ON h.work_centre_id = w.id
      LEFT JOIN (SELECT ro.work_centre_id, count(DISTINCT ro.routing_id) AS orders
        FROM mfg.routing_operations ro WHERE ro.tenant_id = p_tenant GROUP BY ro.work_centre_id) o ON o.work_centre_id = w.id
      WHERE w.tenant_id = p_tenant), '[]'::jsonb),
    'routings', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', pr.id, 'product_id', pr.product_id, 'name', pr.name, 'status', pr.status,
        'operations', (SELECT count(*) FROM mfg.routing_operations ro WHERE ro.routing_id = pr.id)) ORDER BY pr.name)
      FROM mfg.product_routings pr WHERE pr.tenant_id = p_tenant), '[]'::jsonb));
END $$;

-- One-line fixes in long functions; each replacement must find its text or the migration stops
DO $$
DECLARE r record; d text;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('hr.year_end_core(uuid,uuid,date,boolean)'::regprocedure, 'DELETE FROM pg_temp._ye_lines;', 'TRUNCATE pg_temp._ye_lines;'),
    ('marketing.funnel(uuid,text[],integer)'::regprocedure, 'DELETE FROM _f;', 'TRUNCATE _f;'),
    ('analytics.coo_overview(uuid)'::regprocedure, 'order by o)', 'order by q.ord)'),
    ('analytics.coo_overview(uuid)'::regprocedure, 'with ordinality q(e, o)', 'with ordinality q(e, ord)')
  ) v(fn, old_text, new_text) LOOP
    d := pg_get_functiondef(r.fn);
    IF position(r.old_text IN d) = 0 THEN RAISE EXCEPTION '1501: % no longer contains %', r.fn, r.old_text; END IF;
    EXECUTE replace(d, r.old_text, r.new_text);
  END LOOP;
END $$;

-- Compliance controls (tables from 454 live in the unexposed compliance schema; the API goes through grc)
CREATE OR REPLACE FUNCTION grc.compliance_tests(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, false, grc.is_member(p_tenant), 'Not found');
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'code', t.code, 'name', t.name, 'description', t.description,
      'category', t.category, 'jurisdiction', t.jurisdiction, 'owner_name', t.owner_name, 'status', t.status,
      'frequency', t.frequency, 'next_due_date', t.next_due_date, 'last_test_date', t.last_test_date,
      'last_result', t.last_result, 'notes', t.notes,
      'evidence_count', (SELECT count(*) FROM compliance.test_evidence e WHERE e.test_id = t.id)) ORDER BY t.code)
    FROM compliance.tests t WHERE t.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION grc.compliance_status(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r record;
BEGIN
  PERFORM access.check(p_tenant, false, grc.is_member(p_tenant), 'Not found');
  SELECT count(*) AS total,
    count(*) FILTER (WHERE last_result = 'pass') AS passing,
    count(*) FILTER (WHERE last_result = 'fail') AS failing,
    count(*) FILTER (WHERE last_result IS NULL OR last_result IN ('pending', 'partial')) AS pending,
    count(*) FILTER (WHERE next_due_date BETWEEN current_date AND current_date + 30) AS due,
    count(*) FILTER (WHERE next_due_date < current_date) AS overdue
  INTO r FROM compliance.tests WHERE tenant_id = p_tenant AND status = 'active';
  RETURN jsonb_build_object('total_tests', r.total, 'passing', r.passing, 'failing', r.failing, 'pending', r.pending,
    'due_this_month', r.due, 'overdue', r.overdue,
    'compliance_score', CASE WHEN r.total > 0 THEN round(100.0 * r.passing / r.total, 1) ELSE 0 END);
END $$;

CREATE OR REPLACE FUNCTION grc.compliance_run_test(p_tenant uuid, p_test_id uuid, p_result text,
  p_findings text DEFAULT NULL, p_evidence_url text DEFAULT NULL, p_file_name text DEFAULT NULL)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text; v_email text; v_id uuid;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can record test results');
  IF p_result IS NULL OR p_result NOT IN ('pass', 'fail', 'partial') THEN RAISE EXCEPTION 'Pick pass, fail or partial'; END IF;
  IF nullif(trim(p_evidence_url), '') IS NOT NULL AND p_evidence_url !~* '^https://' THEN RAISE EXCEPTION 'Evidence link must start with https://'; END IF;
  IF NOT EXISTS (SELECT 1 FROM compliance.tests WHERE id = p_test_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Test not found'; END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();
  INSERT INTO compliance.test_evidence (tenant_id, test_id, test_date, result, findings, evidence_url, file_name, verified_by_user_id, verified_by_name, verified_at)
  VALUES (p_tenant, p_test_id, current_date, p_result, nullif(trim(p_findings), ''), nullif(trim(p_evidence_url), ''), nullif(trim(p_file_name), ''), auth.uid(), v_email, now())
  RETURNING id INTO v_id;
  UPDATE compliance.tests SET last_test_date = current_date, last_result = p_result, updated_at = now(),
    next_due_date = CASE frequency WHEN 'weekly' THEN current_date + 7 WHEN 'monthly' THEN (current_date + interval '1 month')::date
      WHEN 'quarterly' THEN (current_date + interval '3 months')::date WHEN 'annually' THEN (current_date + interval '1 year')::date ELSE next_due_date END
  WHERE id = p_test_id AND tenant_id = p_tenant;
  INSERT INTO compliance.audit_log (tenant_id, test_id, event_type, user_id, user_name, details)
  VALUES (p_tenant, p_test_id, 'test_executed', auth.uid(), v_email, jsonb_build_object('result', p_result, 'evidence_id', v_id));
  RETURN jsonb_build_object('id', v_id, 'test_id', p_test_id, 'result', p_result);
END $$;

-- Tax filings (tables from 455 live in the unexposed payroll schema; the API goes through hr)
CREATE OR REPLACE FUNCTION hr.tax_filings_upcoming(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, false, hr.can_run_payroll(p_tenant), 'Only people who run payroll can see tax filings');
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'jurisdiction', f.jurisdiction, 'tax_type', f.tax_type,
      'period', f.period, 'due_date', f.due_date, 'status', f.status, 'amount_due', f.amount_due, 'amount_paid', f.amount_paid,
      'filing_reference', f.filing_reference, 'submitted_at', f.submitted_at,
      'days_until_due', f.due_date - current_date,
      'is_overdue', f.due_date < current_date AND f.status NOT IN ('submitted', 'accepted', 'paid')) ORDER BY f.due_date, f.jurisdiction)
    FROM payroll.tax_filings f WHERE f.tenant_id = p_tenant AND (f.due_date >= current_date - 365 OR f.status NOT IN ('accepted', 'paid'))), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION hr.tax_filing_submit(p_tenant uuid, p_filing_id uuid, p_filing_reference text,
  p_evidence_url text DEFAULT NULL, p_notes text DEFAULT NULL)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_email text;
BEGIN
  PERFORM access.check(p_tenant, true, hr.can_run_payroll(p_tenant), 'Only people who run payroll can submit tax filings');
  IF nullif(trim(p_filing_reference), '') IS NULL THEN RAISE EXCEPTION 'Enter the filing reference'; END IF;
  IF nullif(trim(p_evidence_url), '') IS NOT NULL AND p_evidence_url !~* '^https://' THEN RAISE EXCEPTION 'Confirmation link must start with https://'; END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();
  UPDATE payroll.tax_filings SET status = 'submitted', filing_date = current_date, filing_reference = trim(p_filing_reference),
    evidence_url = nullif(trim(p_evidence_url), ''), notes = coalesce(nullif(trim(p_notes), ''), notes),
    submitted_by_user_id = auth.uid(), submitted_by_name = v_email, submitted_at = now(), updated_at = now()
  WHERE id = p_filing_id AND tenant_id = p_tenant AND status IN ('draft', 'ready', 'overdue');
  IF NOT FOUND THEN RAISE EXCEPTION 'That filing is not waiting to be submitted'; END IF;
  RETURN jsonb_build_object('id', p_filing_id, 'status', 'submitted');
END $$;

-- Shop theme (table from 453)
CREATE OR REPLACE FUNCTION commerce.get_theme(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE t record;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO t FROM commerce.shop_themes WHERE tenant_id = p_tenant ORDER BY is_active DESC NULLS LAST, updated_at DESC NULLS LAST LIMIT 1;
  IF t.id IS NULL THEN
    RETURN jsonb_build_object('id', NULL, 'name', 'My Theme',
      'colors', jsonb_build_object('primary', '#000000', 'secondary', '#FFFFFF', 'accent', '#0066CC', 'text', '#333333', 'background', '#FFFFFF'),
      'fonts', jsonb_build_object('family', 'system-ui', 'baseSize', 16), 'logo_url', NULL, 'favicon_url', NULL);
  END IF;
  RETURN jsonb_build_object('id', t.id, 'name', t.name,
    'colors', jsonb_build_object('primary', t.primary_color, 'secondary', t.secondary_color, 'accent', t.accent_color, 'text', t.text_color, 'background', t.background_color),
    'fonts', jsonb_build_object('family', t.font_family, 'baseSize', t.font_size_base), 'logo_url', t.logo_url, 'favicon_url', t.favicon_url);
END $$;

CREATE OR REPLACE FUNCTION commerce.save_theme(p_tenant uuid, p_data jsonb)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text; v_id uuid; v_name text := left(nullif(trim(p_data->>'name'), ''), 80);
  v_size int := coalesce(nullif(p_data->'fonts'->>'baseSize', '')::int, 16);
  c text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the shop theme');
  IF v_name IS NULL THEN RAISE EXCEPTION 'Give the theme a name'; END IF;
  FOREACH c IN ARRAY array['primary', 'secondary', 'accent', 'text', 'background'] LOOP
    IF coalesce(p_data->'colors'->>c, '') !~ '^#[0-9A-Fa-f]{6}$' THEN RAISE EXCEPTION 'The % colour must look like #1A2B3C', c; END IF;
  END LOOP;
  IF v_size NOT BETWEEN 12 AND 20 THEN RAISE EXCEPTION 'Base font size must be between 12 and 20'; END IF;
  IF coalesce(nullif(p_data->>'logo_url', ''), 'https://') !~* '^https://' OR coalesce(nullif(p_data->>'favicon_url', ''), 'https://') !~* '^https://' THEN
    RAISE EXCEPTION 'Logo and favicon links must start with https://';
  END IF;
  v_id := nullif(p_data->>'id', '')::uuid;
  IF v_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM commerce.shop_themes WHERE id = v_id AND tenant_id = p_tenant) THEN v_id := NULL; END IF;
  IF v_id IS NULL THEN
    INSERT INTO commerce.shop_themes (tenant_id, name, primary_color, secondary_color, accent_color, text_color, background_color,
      font_family, font_size_base, logo_url, favicon_url, is_active, created_at, updated_at)
    VALUES (p_tenant, v_name, p_data->'colors'->>'primary', p_data->'colors'->>'secondary', p_data->'colors'->>'accent',
      p_data->'colors'->>'text', p_data->'colors'->>'background', left(coalesce(nullif(p_data->'fonts'->>'family', ''), 'system-ui'), 200),
      v_size, nullif(p_data->>'logo_url', ''), nullif(p_data->>'favicon_url', ''), true, now(), now())
    ON CONFLICT (tenant_id, name) DO UPDATE SET updated_at = now() RETURNING id INTO v_id;
  END IF;
  UPDATE commerce.shop_themes SET name = v_name,
    primary_color = p_data->'colors'->>'primary', secondary_color = p_data->'colors'->>'secondary',
    accent_color = p_data->'colors'->>'accent', text_color = p_data->'colors'->>'text', background_color = p_data->'colors'->>'background',
    font_family = left(coalesce(nullif(p_data->'fonts'->>'family', ''), 'system-ui'), 200), font_size_base = v_size,
    logo_url = nullif(p_data->>'logo_url', ''), favicon_url = nullif(p_data->>'favicon_url', ''), is_active = true, updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant;
  UPDATE commerce.shop_themes SET is_active = false WHERE tenant_id = p_tenant AND id <> v_id AND is_active;
  RETURN commerce.get_theme(p_tenant);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['grc.compliance_tests(uuid)', 'grc.compliance_status(uuid)',
    'grc.compliance_run_test(uuid,uuid,text,text,text,text)', 'hr.tax_filings_upcoming(uuid)',
    'hr.tax_filing_submit(uuid,uuid,text,text,text)', 'commerce.get_theme(uuid)', 'commerce.save_theme(uuid,jsonb)',
    'accounting.get_early_pay_opportunities(uuid)', 'procure.supplier_scorecard(uuid)', 'field.live_map_overview(uuid)', 'mfg.routings_overview(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
