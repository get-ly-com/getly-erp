-- 329: Public sector (pack public_sector): property tax and rates billing. Run after 193b.
-- A property register (reference, address, owner billed through customers, rating category, valuation, exemption).
-- Each category has a rate (percent of valuation per year), a fixed charge and a minimum bill.
--   yearly rates = max(valuation x rate% + fixed charge, minimum) x (100 - exemption%) / 100   (fully exempt = 0)
-- The yearly billing run raises one invoice per instalment for each property (due dates spread over the year), income
-- on the category's fund. Each fiscal year is billed once. Arrears are the unpaid rates invoices per property.

CREATE TABLE accounting.ps_rate_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  rate_pct numeric NOT NULL CHECK (rate_pct BETWEEN 0 AND 100),
  fixed_charge numeric NOT NULL DEFAULT 0 CHECK (fixed_charge >= 0),
  minimum numeric NOT NULL DEFAULT 0 CHECK (minimum >= 0),
  fund_id uuid REFERENCES accounting.funds(id),
  active boolean NOT NULL DEFAULT true,
  UNIQUE (tenant_id, name)
);

CREATE TABLE accounting.ps_properties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reference text NOT NULL CHECK (length(btrim(reference)) BETWEEN 1 AND 40),
  address text NOT NULL CHECK (length(btrim(address)) BETWEEN 1 AND 300),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  category_id uuid NOT NULL REFERENCES accounting.ps_rate_categories(id),
  valuation numeric NOT NULL CHECK (valuation >= 0),
  exemption_pct numeric NOT NULL DEFAULT 0 CHECK (exemption_pct BETWEEN 0 AND 100),
  exemption_reason text CHECK (length(exemption_reason) <= 200),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, reference)
);

CREATE TABLE accounting.ps_rate_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  fiscal_year int NOT NULL,
  instalments int NOT NULL CHECK (instalments BETWEEN 1 AND 12),
  first_due date NOT NULL,
  bills int NOT NULL,
  total numeric NOT NULL,
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, fiscal_year)
);

CREATE TABLE accounting.ps_rate_bills (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_id uuid NOT NULL REFERENCES accounting.ps_rate_runs(id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES accounting.ps_properties(id),
  valuation numeric NOT NULL,
  annual numeric NOT NULL,
  invoice_ids uuid[] NOT NULL,
  UNIQUE (run_id, property_id)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['ps_rate_categories', 'ps_properties', 'ps_rate_runs', 'ps_rate_bills'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION accounting.ps_rate_amount(p_valuation numeric, p_rate numeric, p_fixed numeric, p_min numeric, p_exempt numeric)
 RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT round(greatest(p_valuation * p_rate / 100 + p_fixed, p_min) * (100 - p_exempt) / 100, 2); $$;

CREATE OR REPLACE FUNCTION accounting.ps_rate_category_save(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_fund uuid := nullif(p_data->>'fund_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Name the category (for example Residential)'; END IF;
  IF coalesce(nullif(p_data->>'rate_pct', '')::numeric, -1) NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Enter the rate as a percentage of the valuation'; END IF;
  IF v_fund IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = v_fund AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a fund'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.ps_rate_categories (tenant_id, name, rate_pct, fixed_charge, minimum, fund_id)
      VALUES (p_tenant, btrim(left(p_data->>'name', 80)), (p_data->>'rate_pct')::numeric, coalesce(nullif(p_data->>'fixed_charge', '')::numeric, 0),
        coalesce(nullif(p_data->>'minimum', '')::numeric, 0), v_fund) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ps_rate_categories SET name = btrim(left(p_data->>'name', 80)), rate_pct = (p_data->>'rate_pct')::numeric,
      fixed_charge = coalesce(nullif(p_data->>'fixed_charge', '')::numeric, 0), minimum = coalesce(nullif(p_data->>'minimum', '')::numeric, 0), fund_id = v_fund,
      active = coalesce((p_data->>'active')::boolean, active) WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Category not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- p_data: {id?, reference, address, customer_id | owner_name + owner_email, category_id | category (name), valuation, exemption_pct, exemption_reason, active}
CREATE OR REPLACE FUNCTION accounting.ps_property_upsert_internal(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_cust uuid := nullif(p_data->>'customer_id', '')::uuid; v_cat uuid := nullif(p_data->>'category_id', '')::uuid;
BEGIN
  IF btrim(coalesce(p_data->>'reference', '')) = '' OR btrim(coalesce(p_data->>'address', '')) = '' THEN RAISE EXCEPTION 'Each property needs a reference and an address'; END IF;
  IF coalesce(nullif(p_data->>'valuation', '')::numeric, -1) < 0 THEN RAISE EXCEPTION 'Enter the valuation for %', p_data->>'reference'; END IF;
  IF v_cat IS NULL THEN SELECT id INTO v_cat FROM accounting.ps_rate_categories WHERE tenant_id = p_tenant AND lower(name) = lower(btrim(p_data->>'category')); END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.ps_rate_categories WHERE id = v_cat AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Unknown rating category for %', p_data->>'reference'; END IF;
  IF v_cust IS NULL AND btrim(coalesce(p_data->>'owner_name', '')) <> '' THEN
    SELECT id INTO v_cust FROM accounting.customers WHERE tenant_id = p_tenant
      AND ((nullif(btrim(p_data->>'owner_email'), '') IS NOT NULL AND lower(email) = lower(btrim(p_data->>'owner_email'))) OR lower(name) = lower(btrim(p_data->>'owner_name')))
      ORDER BY created_at LIMIT 1;
    IF v_cust IS NULL THEN
      INSERT INTO accounting.customers (tenant_id, name, email, address) VALUES (p_tenant, btrim(left(p_data->>'owner_name', 160)), nullif(lower(btrim(p_data->>'owner_email')), ''),
        btrim(left(p_data->>'address', 300))) RETURNING id INTO v_cust;
    END IF;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick the owner who is billed for %', p_data->>'reference'; END IF;
  INSERT INTO accounting.ps_properties (tenant_id, reference, address, customer_id, category_id, valuation, exemption_pct, exemption_reason)
    VALUES (p_tenant, upper(btrim(left(p_data->>'reference', 40))), btrim(left(p_data->>'address', 300)), v_cust, v_cat, (p_data->>'valuation')::numeric,
      coalesce(nullif(p_data->>'exemption_pct', '')::numeric, 0), nullif(btrim(left(p_data->>'exemption_reason', 200)), ''))
    ON CONFLICT (tenant_id, reference) DO UPDATE SET address = EXCLUDED.address, customer_id = EXCLUDED.customer_id, category_id = EXCLUDED.category_id,
      valuation = EXCLUDED.valuation, exemption_pct = EXCLUDED.exemption_pct, exemption_reason = EXCLUDED.exemption_reason,
      active = coalesce((p_data->>'active')::boolean, accounting.ps_properties.active)
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_property_save(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.ps_property_upsert_internal(p_tenant, p_data);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_property_import(p_tenant uuid, p_rows jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r jsonb; n int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no properties'; END IF;
  IF jsonb_array_length(p_rows) > 20000 THEN RAISE EXCEPTION 'Load at most 20,000 properties at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    PERFORM accounting.ps_property_upsert_internal(p_tenant, r - 'id' - 'customer_id' - 'category_id');
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('saved', n);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_rates_run(p_tenant uuid, p_fy int, p_instalments int, p_first_due date, p_apply boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; v_run uuid; v_n int := coalesce(p_instalments, 1); i int; v_each numeric; v_inv uuid; v_invs uuid[]; v_cc uuid; v_bills int := 0; v_total numeric := 0; lines jsonb := '[]';
BEGIN
  IF p_apply THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  IF p_fy IS NULL THEN RAISE EXCEPTION 'Choose the fiscal year to bill'; END IF;
  IF v_n NOT BETWEEN 1 AND 12 OR 12 % v_n <> 0 THEN RAISE EXCEPTION 'Instalments must be 1, 2, 3, 4, 6 or 12'; END IF;
  IF p_first_due IS NULL THEN RAISE EXCEPTION 'Choose the first due date'; END IF;
  IF p_apply AND EXISTS (SELECT 1 FROM accounting.ps_rate_runs WHERE tenant_id = p_tenant AND fiscal_year = p_fy) THEN RAISE EXCEPTION 'Rates for % are already billed', p_fy; END IF;
  IF p_apply THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 32901));
    INSERT INTO accounting.ps_rate_runs (tenant_id, fiscal_year, instalments, first_due, bills, total) VALUES (p_tenant, p_fy, v_n, p_first_due, 0, 0) RETURNING id INTO v_run;
  END IF;
  FOR r IN SELECT p.*, c.name AS cat, c.fund_id, accounting.ps_rate_amount(p.valuation, c.rate_pct, c.fixed_charge, c.minimum, p.exemption_pct) AS annual
      FROM accounting.ps_properties p JOIN accounting.ps_rate_categories c ON c.id = p.category_id
      WHERE p.tenant_id = p_tenant AND p.active AND c.active ORDER BY p.reference LOOP
    IF r.annual <= 0 THEN CONTINUE; END IF;
    v_bills := v_bills + 1; v_total := v_total + r.annual;
    IF NOT p_apply THEN
      IF v_bills <= 500 THEN lines := lines || jsonb_build_object('reference', r.reference, 'address', r.address, 'category', r.cat, 'valuation', r.valuation, 'annual', r.annual); END IF;
      CONTINUE;
    END IF;
    SELECT cost_center_id INTO v_cc FROM accounting.funds WHERE id = r.fund_id;
    v_each := round(r.annual / v_n, 2); v_invs := '{}';
    FOR i IN 1..v_n LOOP
      v_inv := accounting.issue_invoice_from_lines(p_tenant, r.customer_id, least((p_first_due + make_interval(months => (i - 1) * 12 / v_n))::date, current_date),
        (p_first_due + make_interval(months => (i - 1) * 12 / v_n))::date, NULL, NULL, v_cc,
        jsonb_build_array(jsonb_build_object('description', left(format('Rates %s, %s %s (instalment %s of %s)', p_fy, r.reference, r.address, i, v_n), 500), 'quantity', 1,
          'unit_price', CASE WHEN i = v_n THEN r.annual - v_each * (v_n - 1) ELSE v_each END)),
        left(format('Rates %s %s', p_fy, r.reference), 500), true);
      v_invs := v_invs || v_inv;
    END LOOP;
    INSERT INTO accounting.ps_rate_bills (tenant_id, run_id, property_id, valuation, annual, invoice_ids) VALUES (p_tenant, v_run, r.id, r.valuation, r.annual, v_invs);
  END LOOP;
  IF p_apply THEN
    IF v_bills = 0 THEN RAISE EXCEPTION 'No properties to bill'; END IF;
    UPDATE accounting.ps_rate_runs SET bills = v_bills, total = v_total WHERE id = v_run;
  END IF;
  RETURN jsonb_build_object('fiscal_year', p_fy, 'bills', v_bills, 'total', v_total, 'instalments', v_n, 'lines', lines, 'applied', p_apply);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_rates_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', accounting.ps_can_edit(p_tenant), 'fiscal_year', accounting.ps_fy(p_tenant, current_date),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM (SELECT * FROM accounting.customers WHERE tenant_id = p_tenant AND is_active ORDER BY name LIMIT 2000) c), '[]'),
    'categories', coalesce((SELECT jsonb_agg(to_jsonb(c) - 'tenant_id' ORDER BY c.name) FROM accounting.ps_rate_categories c WHERE c.tenant_id = p_tenant), '[]'),
    'properties', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'reference', p.reference, 'address', p.address, 'customer_id', p.customer_id, 'owner', cu.name,
        'category_id', p.category_id, 'category', c.name, 'valuation', p.valuation, 'exemption_pct', p.exemption_pct, 'exemption_reason', p.exemption_reason, 'active', p.active,
        'annual', accounting.ps_rate_amount(p.valuation, c.rate_pct, c.fixed_charge, c.minimum, p.exemption_pct),
        'arrears', (SELECT coalesce(sum(i.amount - i.amount_paid - coalesce(i.amount_credited, 0)), 0) FROM accounting.ps_rate_bills b JOIN accounting.invoices i ON i.id = ANY (b.invoice_ids)
          WHERE b.property_id = p.id AND i.status IN ('sent', 'partial') AND i.due_date < current_date)) ORDER BY p.reference)
      FROM (SELECT * FROM accounting.ps_properties WHERE tenant_id = p_tenant ORDER BY reference LIMIT 2000) p
      JOIN accounting.ps_rate_categories c ON c.id = p.category_id JOIN accounting.customers cu ON cu.id = p.customer_id), '[]'),
    'property_count', (SELECT count(*) FROM accounting.ps_properties WHERE tenant_id = p_tenant),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('fiscal_year', fiscal_year, 'instalments', instalments, 'first_due', first_due, 'bills', bills, 'total', total, 'created_at', created_at,
        'collected', (SELECT coalesce(sum(i.amount_paid), 0) FROM accounting.ps_rate_bills b JOIN accounting.invoices i ON i.id = ANY (b.invoice_ids) WHERE b.run_id = r.id)) ORDER BY fiscal_year DESC)
      FROM accounting.ps_rate_runs r WHERE r.tenant_id = p_tenant), '[]'));
END;
$$;

REVOKE ALL ON FUNCTION accounting.ps_property_upsert_internal(uuid, jsonb) FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['ps_rate_category_save(uuid,jsonb)', 'ps_property_save(uuid,jsonb)', 'ps_property_import(uuid,jsonb)',
    'ps_rates_run(uuid,integer,integer,date,boolean)', 'ps_rates_overview(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
