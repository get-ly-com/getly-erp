-- Migration 116: country and industry packs (onboarding wizard)
--
--   accounting.country_packs   reference store, one JSON pack per country (format: data/country-packs/SCHEMA.md).
--                              Readable by every signed-in user, written only by accounting.load_country_pack
--                              (service role: scripts/generate-country-packs.js output, or a later migration).
--   accounting.industry_packs  reference store, seeded below for 10 industries.
--   accounting.tenant_modules  which apps a company has switched on (written by industry packs; the app can read it).
--   accounting.tenant_packs    what was installed for a company and what the install did.
--
--   install_country_pack / install_industry_pack only ever INSERT what is missing, so running them again is safe
--   and never overwrites anything a user has edited. The ERP chart of accounts stays as it is; a country's local
--   statutory chart is kept as a mapping (and a local GAAP book is opened when the pack says one is needed).

-- ---------------------------------------------------------------- tables

CREATE TABLE accounting.country_packs (
  country TEXT PRIMARY KEY CHECK (country ~ '^[A-Z]{2}$'),
  name TEXT NOT NULL,
  version INTEGER NOT NULL DEFAULT 1,
  status TEXT NOT NULL DEFAULT 'starter' CHECK (status IN ('starter', 'verified')),
  verified_by TEXT,
  pack JSONB NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE accounting.industry_packs (
  code TEXT PRIMARY KEY CHECK (code ~ '^[a-z_]+$'),
  name TEXT NOT NULL,
  version INTEGER NOT NULL DEFAULT 1,
  pack JSONB NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE accounting.tenant_modules (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  module_key TEXT NOT NULL,
  enabled BOOLEAN NOT NULL DEFAULT true,
  source TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, module_key)
);

CREATE TABLE accounting.tenant_packs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('country', 'industry')),
  code TEXT NOT NULL,
  version INTEGER NOT NULL,
  installed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  installed_by UUID,
  result JSONB NOT NULL DEFAULT '{}',
  UNIQUE (tenant_id, kind, code)
);
CREATE INDEX tenant_packs_tenant_idx ON accounting.tenant_packs (tenant_id);

ALTER TABLE accounting.country_packs ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.industry_packs ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tenant_modules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tenant_packs ENABLE ROW LEVEL SECURITY;

CREATE POLICY read_all ON accounting.country_packs FOR SELECT TO authenticated USING (true);
CREATE POLICY read_all ON accounting.industry_packs FOR SELECT TO authenticated USING (true);
CREATE POLICY tenant_rows ON accounting.tenant_modules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tenant_packs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));

GRANT SELECT ON accounting.country_packs, accounting.industry_packs, accounting.tenant_modules, accounting.tenant_packs TO authenticated;

-- ---------------------------------------------------------------- loader (service role only)

-- ERP account codes a local statutory account may map to
CREATE OR REPLACE FUNCTION accounting.pack_ifrs_codes()
 RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT ARRAY['1000','1200','1250','1290','1300','1400','1500','1550','1590','1595','1700','1800','1890','1950',
    '2000','2100','2150','2160','2170','2200','2300','2400','2450','2500','2510','2550','2600','2700','2750','2800',
    '2900','2910','2950','3000','3100','3200','3300','3350','3400','4000','5000','5100','5110','6000','6100','6150',
    '6160','6170','6180','6190','6200','6210','6220','6300','6310','7000','7100','7110','7150','7200','7300','8000'];
$function$;

CREATE OR REPLACE FUNCTION accounting.load_country_pack(p_pack jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_country TEXT := upper(coalesce(p_pack->>'country', ''));
  v_status TEXT := coalesce(nullif(p_pack->>'status', ''), 'starter');
  v_bad TEXT;
  v_warn JSONB;
  v_version INTEGER;
BEGIN
  IF jsonb_typeof(p_pack) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Pack must be a JSON object'; END IF;
  IF coalesce(p_pack->>'schema_version', '') <> '1' THEN RAISE EXCEPTION 'Pack schema_version must be 1'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Pack country must be an ISO 3166 alpha-2 code'; END IF;
  IF nullif(trim(coalesce(p_pack->>'name', '')), '') IS NULL THEN RAISE EXCEPTION 'Pack % has no name', v_country; END IF;
  IF v_status NOT IN ('starter', 'verified') THEN RAISE EXCEPTION 'Pack % status must be starter or verified', v_country; END IF;
  IF p_pack #>> '{locale,currency}' IS NOT NULL AND p_pack #>> '{locale,currency}' !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Pack % currency must be an ISO 4217 code', v_country;
  END IF;

  -- every rate is a percentage between 0 and 100
  SELECT x INTO v_bad FROM (
    SELECT r->>'rate' x FROM jsonb_array_elements(coalesce(p_pack->'taxes', '[]')) t, jsonb_array_elements(coalesce(t->'rates', '[]')) r
    UNION ALL SELECT w->>'rate' FROM jsonb_array_elements(coalesce(p_pack->'withholding', '[]')) w
    UNION ALL SELECT p_pack #>> '{corporate_tax,rate}'
    UNION ALL SELECT s->>'employer_pct' FROM jsonb_array_elements(coalesce(p_pack #> '{payroll,social_security}', '[]')) s
    UNION ALL SELECT s->>'employee_pct' FROM jsonb_array_elements(coalesce(p_pack #> '{payroll,social_security}', '[]')) s) q
  WHERE x IS NOT NULL AND (x !~ '^-?[0-9]+(\.[0-9]+)?$' OR x::numeric < 0 OR x::numeric > 100) LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'Pack % has a rate outside 0-100: %', v_country, v_bad; END IF;

  SELECT c->>'code' INTO v_bad FROM jsonb_array_elements(coalesce(p_pack->'coa', '[]')) c
  WHERE c->>'ifrs_code' IS NULL OR NOT (c->>'ifrs_code' = ANY (accounting.pack_ifrs_codes())) LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'Pack % account % maps to an unknown ERP account code', v_country, v_bad; END IF;

  -- an account whose type does not match the ERP account it maps to is a warning, not a rejection
  SELECT coalesce(jsonb_agg('Account ' || (c->>'code') || ' (' || coalesce(c->>'type', 'no type') || ') maps to ERP '
      || (c->>'ifrs_code') || ' (' || coalesce(e.t, '?') || ')'), '[]') INTO v_warn
  FROM jsonb_array_elements(coalesce(p_pack->'coa', '[]')) c
  LEFT JOIN (SELECT a.code, min(a.type) t FROM accounting.accounts a WHERE a.is_system GROUP BY a.code) e ON e.code = c->>'ifrs_code'
  WHERE c->>'type' IS DISTINCT FROM e.t;
  IF p_pack #>> '{einvoicing,mandate}' IS NOT NULL AND NOT (p_pack #>> '{einvoicing,mandate}' IN ('live', 'phased', 'planned', 'none', 'unknown')) THEN
    v_warn := v_warn || to_jsonb('Unknown einvoicing.mandate ' || (p_pack #>> '{einvoicing,mandate}'));
  END IF;

  INSERT INTO accounting.country_packs AS cp (country, name, version, status, verified_by, pack, updated_at)
  VALUES (v_country, trim(p_pack->>'name'), 1, v_status, nullif(p_pack->>'verified_by', ''), p_pack, now())
  ON CONFLICT (country) DO UPDATE SET name = excluded.name, status = excluded.status, verified_by = excluded.verified_by,
    pack = excluded.pack, updated_at = now(),
    version = CASE WHEN cp.pack = excluded.pack THEN cp.version ELSE cp.version + 1 END
  RETURNING version INTO v_version;

  RETURN jsonb_build_object('country', v_country, 'version', v_version, 'status', v_status, 'warnings', v_warn);
END;
$function$;

-- ---------------------------------------------------------------- country install

CREATE OR REPLACE FUNCTION accounting.install_country_pack(p_tenant uuid, p_country text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  cp accounting.country_packs;
  p JSONB;
  v_cur TEXT;
  v_res JSONB := '{}';
  v_n INTEGER;
  v_jur UUID;
  v_tax JSONB;
  v_rate JSONB;
  v_cat TEXT;
  v_added_rates INTEGER := 0;
  v_added_simple INTEGER := 0;
  v_skipped INTEGER := 0;
  v_wht INTEGER := 0;
  w JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO cp FROM accounting.country_packs WHERE country = upper(coalesce(p_country, ''));
  IF cp.country IS NULL THEN RAISE EXCEPTION 'There is no pack for that country yet'; END IF;
  p := cp.pack;
  v_cur := p #>> '{locale,currency}';

  -- base currency: only set when the company has not chosen one and has not posted anything yet
  IF v_cur IS NOT NULL THEN
    INSERT INTO accounting.settings (tenant_id, base_currency) SELECT p_tenant, v_cur
      WHERE NOT EXISTS (SELECT 1 FROM accounting.journal_entries j WHERE j.tenant_id = p_tenant)
      ON CONFLICT (tenant_id) DO NOTHING;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    IF v_n = 0 THEN
      UPDATE accounting.settings SET base_currency = v_cur, updated_at = now()
      WHERE tenant_id = p_tenant AND (base_currency IS NULL OR (base_currency = 'USD' AND v_cur <> 'USD'))
        AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries j WHERE j.tenant_id = p_tenant);
      GET DIAGNOSTICS v_n = ROW_COUNT;
    END IF;
    v_res := v_res || jsonb_build_object('base_currency', CASE WHEN v_n > 0 THEN 'set to ' || v_cur
      ELSE 'kept ' || coalesce((SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant), 'unset') END);
    -- primary book follows the base currency only while it has nothing in it
    UPDATE accounting.books b SET currency = v_cur WHERE b.tenant_id = p_tenant AND b.is_primary AND b.currency <> v_cur
      AND v_n > 0;
  END IF;
  -- the ERP has no fiscal year / locale settings table yet; keep them in the result for the app to use
  v_res := v_res || jsonb_build_object('locale', p->'locale');

  -- corporate tax rate (only when the company has none)
  IF (p #>> '{corporate_tax,rate}') IS NOT NULL THEN
    INSERT INTO accounting.tax_settings (tenant_id, corporate_rate)
    VALUES (p_tenant, (p #>> '{corporate_tax,rate}')::numeric) ON CONFLICT (tenant_id) DO NOTHING;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_res := v_res || jsonb_build_object('corporate_tax', CASE WHEN v_n > 0 THEN 'set' ELSE 'kept existing' END);
  END IF;

  -- local GAAP book
  IF coalesce((p #>> '{gaap,local_book_needed}')::boolean, false) THEN
    PERFORM accounting.ensure_primary_book(p_tenant);
    INSERT INTO accounting.books (tenant_id, code, name, basis, currency, notes)
    VALUES (p_tenant, 'LOCAL-' || cp.country, coalesce(p #>> '{gaap,framework}', 'Local GAAP') || ' (' || cp.name || ')',
      'local_gaap', coalesce(v_cur, accounting.base_currency(p_tenant), 'USD'),
      'Opened by the ' || cp.name || ' country pack. Local statutory accounts map to ERP accounts as listed in the pack.')
    ON CONFLICT (tenant_id, code) DO NOTHING;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_res := v_res || jsonb_build_object('local_book', CASE WHEN v_n > 0 THEN 'created' ELSE 'already there' END);
  ELSE
    v_res := v_res || jsonb_build_object('local_book', 'not needed');
  END IF;
  v_res := v_res || jsonb_build_object('coa_mapping', jsonb_array_length(coalesce(p->'coa', '[]')));

  -- tax engine: country jurisdiction (global one if it exists, else the company's own) and missing rates
  -- a tax with no rates (e.g. US sales tax, set per state) installs nothing
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(p->'taxes', '[]')) t, jsonb_array_elements(coalesce(t->'rates', '[]')) r
             WHERE r->>'rate' IS NOT NULL) THEN
    SELECT id INTO v_jur FROM accounting.tax_jurisdictions
      WHERE country = cp.country AND level = 'country' AND (tenant_id IS NULL OR tenant_id = p_tenant)
      ORDER BY (tenant_id IS NULL) DESC LIMIT 1;
    IF v_jur IS NULL THEN
      INSERT INTO accounting.tax_jurisdictions (tenant_id, code, name, level, country, tax_name)
      VALUES (p_tenant, cp.country, cp.name, 'country', cp.country, coalesce(p #>> '{taxes,0,name}', 'Sales tax'))
      ON CONFLICT DO NOTHING RETURNING id INTO v_jur;
      IF v_jur IS NULL THEN
        SELECT id INTO v_jur FROM accounting.tax_jurisdictions WHERE tenant_id = p_tenant AND code = cp.country;
      END IF;
    END IF;

    FOR v_tax IN SELECT * FROM jsonb_array_elements(p->'taxes') LOOP
      FOR v_rate IN SELECT * FROM jsonb_array_elements(coalesce(v_tax->'rates', '[]')) LOOP
        CONTINUE WHEN v_rate->>'rate' IS NULL;
        v_cat := lower(regexp_replace(coalesce(nullif(v_rate->>'category', ''), 'standard'), '[^a-zA-Z0-9]+', '_', 'g'));
        -- only the main indirect tax feeds the standard engine categories; others get their own category
        -- several rates in one category (e.g. India GST 5/12/28 all "reduced"): one category per rate
        IF (SELECT count(*) FROM jsonb_array_elements(v_tax->'rates') r2 WHERE r2->>'category' IS NOT DISTINCT FROM v_rate->>'category') > 1 THEN
          v_cat := v_cat || '_' || replace(trim_scale((v_rate->>'rate')::numeric)::text, '.', '_');
          v_cat := rtrim(v_cat, '_');
        END IF;
        IF coalesce(v_tax->>'kind', 'other') NOT IN ('vat', 'gst', 'sales_tax') THEN
          v_cat := lower(regexp_replace(coalesce(v_tax->>'code', 'tax'), '[^a-zA-Z0-9]+', '_', 'g')) || '_' || v_cat;
        END IF;
        IF NOT EXISTS (SELECT 1 FROM accounting.tax_categories WHERE code = v_cat AND (tenant_id IS NULL OR tenant_id = p_tenant)) THEN
          INSERT INTO accounting.tax_categories (tenant_id, code, name, fallback, description)
          VALUES (p_tenant, v_cat, initcap(replace(v_cat, '_', ' ')),
            CASE WHEN v_cat LIKE '%exempt%' THEN 'exempt' WHEN v_cat LIKE '%zero%' THEN 'zero' ELSE 'standard' END,
            'Added by the ' || cp.name || ' country pack')
          ON CONFLICT DO NOTHING;
        END IF;
        IF EXISTS (SELECT 1 FROM accounting.tax_jurisdiction_rates r WHERE r.jurisdiction_id = v_jur AND r.category_code = v_cat
            AND (r.tenant_id IS NULL OR r.tenant_id = p_tenant)) THEN
          v_skipped := v_skipped + 1;
        ELSE
          INSERT INTO accounting.tax_jurisdiction_rates (tenant_id, jurisdiction_id, category_code, rate, effective_from, note, is_starter)
          VALUES (p_tenant, v_jur, v_cat, (v_rate->>'rate')::numeric, coalesce(nullif(v_rate->>'from', '')::date, '2000-01-01'),
            coalesce(v_tax->>'name', 'Tax') || ' from the ' || cp.name || ' country pack', cp.status = 'starter');
          v_added_rates := v_added_rates + 1;
        END IF;
        -- simple invoice-line rate list
        IF v_cat NOT LIKE '%exempt%' THEN
          INSERT INTO accounting.tax_rates (tenant_id, name, rate)
          SELECT p_tenant, n, (v_rate->>'rate')::numeric
          FROM (SELECT coalesce(v_tax->>'name', 'Tax') || ' ' || trim_scale((v_rate->>'rate')::numeric)::text || '%'
                 || CASE WHEN coalesce(v_rate->>'category', 'standard') = 'standard' THEN '' ELSE ' (' || (v_rate->>'category') || ')' END n) x
          WHERE NOT EXISTS (SELECT 1 FROM accounting.tax_rates t WHERE t.tenant_id = p_tenant AND t.name = x.n);
          GET DIAGNOSTICS v_n = ROW_COUNT;
          v_added_simple := v_added_simple + v_n;
        END IF;
      END LOOP;
    END LOOP;
  END IF;
  v_res := v_res || jsonb_build_object('tax_rates_added', v_added_rates, 'tax_rates_kept', v_skipped, 'invoice_tax_rates_added', v_added_simple);

  -- withholding tax rules (rates above zero only)
  FOR w IN SELECT * FROM jsonb_array_elements(coalesce(p->'withholding', '[]')) LOOP
    CONTINUE WHEN coalesce(nullif(w->>'rate', '')::numeric, 0) <= 0 OR (w->>'rate')::numeric >= 100;
    INSERT INTO accounting.wht_rules (tenant_id, name, vendor_type, service_category, rate)
    SELECT p_tenant, cp.country || ' WHT: ' || replace(coalesce(w->>'service', 'services'), '_', ' '),
      CASE WHEN coalesce(w->>'service', '') LIKE 'non_resident%' THEN 'non_resident' END,
      nullif(w->>'service', ''), (w->>'rate')::numeric
    WHERE NOT EXISTS (SELECT 1 FROM accounting.wht_rules r WHERE r.tenant_id = p_tenant
      AND r.name = cp.country || ' WHT: ' || replace(coalesce(w->>'service', 'services'), '_', ' '));
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_wht := v_wht + v_n;
  END LOOP;
  IF v_wht > 0 THEN PERFORM accounting.wht_accounts(p_tenant); END IF;
  v_res := v_res || jsonb_build_object('wht_rules_added', v_wht);

  -- public holidays
  INSERT INTO hr.holidays (tenant_id, holiday_date, name)
  SELECT p_tenant, (h->>'date')::date, left(h->>'name', 200)
  FROM jsonb_array_elements(coalesce(p->'holidays', '[]')) h
  WHERE h->>'date' ~ '^\d{4}-\d{2}-\d{2}$' AND nullif(h->>'name', '') IS NOT NULL
  ON CONFLICT (tenant_id, holiday_date) DO NOTHING;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_res := v_res || jsonb_build_object('holidays_added', v_n, 'status', cp.status);

  INSERT INTO accounting.tenant_packs (tenant_id, kind, code, version, installed_by, result)
  VALUES (p_tenant, 'country', cp.country, cp.version, auth.uid(), v_res)
  ON CONFLICT (tenant_id, kind, code) DO UPDATE SET version = excluded.version, installed_at = now(),
    installed_by = excluded.installed_by, result = excluded.result;
  RETURN v_res;
END;
$function$;

-- ---------------------------------------------------------------- industry install

CREATE OR REPLACE FUNCTION accounting.install_industry_pack(p_tenant uuid, p_code text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  ip accounting.industry_packs;
  v_mod INTEGER; v_acc INTEGER; v_items INTEGER;
  v_res JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO ip FROM accounting.industry_packs WHERE code = lower(coalesce(p_code, ''));
  IF ip.code IS NULL THEN RAISE EXCEPTION 'That industry was not found'; END IF;

  -- switch modules on, but never switch back on one the company turned off
  INSERT INTO accounting.tenant_modules (tenant_id, module_key, enabled, source)
  SELECT p_tenant, m, true, 'industry:' || ip.code FROM jsonb_array_elements_text(coalesce(ip.pack->'modules', '[]')) m
  ON CONFLICT (tenant_id, module_key) DO NOTHING;
  GET DIAGNOSTICS v_mod = ROW_COUNT;

  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a->>'code', a->>'name', a->>'type', false, false
  FROM jsonb_array_elements(coalesce(ip.pack->'accounts', '[]')) a
  ON CONFLICT (tenant_id, code) DO NOTHING;
  GET DIAGNOSTICS v_acc = ROW_COUNT;

  INSERT INTO inventory.items (tenant_id, sku, name, price, unit)
  SELECT p_tenant, i->>'sku', i->>'name', coalesce(nullif(i->>'price', '')::numeric, 0), nullif(i->>'unit', '')
  FROM jsonb_array_elements(coalesce(ip.pack->'items', '[]')) i
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_items = ROW_COUNT;

  v_res := jsonb_build_object('modules_enabled', v_mod, 'accounts_added', v_acc, 'items_added', v_items);
  INSERT INTO accounting.tenant_packs (tenant_id, kind, code, version, installed_by, result)
  VALUES (p_tenant, 'industry', ip.code, ip.version, auth.uid(), v_res)
  ON CONFLICT (tenant_id, kind, code) DO UPDATE SET version = excluded.version, installed_at = now(),
    installed_by = excluded.installed_by, result = excluded.result;
  RETURN v_res;
END;
$function$;

-- ---------------------------------------------------------------- overview

CREATE OR REPLACE FUNCTION accounting.setup_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_country BOOLEAN; v_industry BOOLEAN;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_country := EXISTS (SELECT 1 FROM accounting.tenant_packs WHERE tenant_id = p_tenant AND kind = 'country');
  v_industry := EXISTS (SELECT 1 FROM accounting.tenant_packs WHERE tenant_id = p_tenant AND kind = 'industry');
  RETURN jsonb_build_object(
    'company', (SELECT jsonb_build_object('name', t.name, 'base_currency', s.base_currency) FROM public.tenants t
      LEFT JOIN accounting.settings s ON s.tenant_id = t.id WHERE t.id = p_tenant),
    'countries', coalesce((SELECT jsonb_agg(jsonb_build_object('country', c.country, 'name', c.name, 'status', c.status,
        'verified_by', c.verified_by, 'version', c.version, 'currency', c.pack #>> '{locale,currency}') ORDER BY c.name)
      FROM accounting.country_packs c), '[]'),
    'industries', coalesce((SELECT jsonb_agg(jsonb_build_object('code', i.code, 'name', i.name,
        'summary', i.pack->>'summary', 'version', i.version) ORDER BY i.name) FROM accounting.industry_packs i), '[]'),
    'installed', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', tp.kind, 'code', tp.code, 'version', tp.version,
        'installed_at', tp.installed_at, 'result', tp.result) ORDER BY tp.installed_at)
      FROM accounting.tenant_packs tp WHERE tp.tenant_id = p_tenant), '[]'),
    'checklist', jsonb_build_array(
      jsonb_build_object('key', 'company', 'title', 'Company details', 'href', '/saas/team',
        'done', EXISTS (SELECT 1 FROM public.tenants t JOIN accounting.settings s ON s.tenant_id = t.id
          WHERE t.id = p_tenant AND nullif(trim(t.name), '') IS NOT NULL AND s.base_currency IS NOT NULL)),
      jsonb_build_object('key', 'country', 'title', 'Country pack installed', 'href', '/saas/setup', 'done', v_country),
      jsonb_build_object('key', 'industry', 'title', 'Industry pack installed', 'href', '/saas/setup', 'done', v_industry),
      jsonb_build_object('key', 'opening', 'title', 'Opening balances imported', 'href', '/saas/setup/import',
        'done', EXISTS (SELECT 1 FROM accounting.journal_entries j WHERE j.tenant_id = p_tenant
          AND (j.source_type = 'opening_balance' OR j.memo ILIKE '%opening balance%'))),
      jsonb_build_object('key', 'bank', 'title', 'Bank connected', 'href', '/saas/accounting/bank-feeds',
        'done', EXISTS (SELECT 1 FROM accounting.feed_connections f WHERE f.tenant_id = p_tenant)
          OR EXISTS (SELECT 1 FROM accounting.bank_lines b WHERE b.tenant_id = p_tenant)),
      jsonb_build_object('key', 'invoice', 'title', 'First invoice', 'href', '/saas/accounting?new=1',
        'done', EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = p_tenant))));
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.pack_ifrs_codes() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.load_country_pack(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.install_country_pack(uuid, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.install_industry_pack(uuid, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.setup_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.load_country_pack(jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION accounting.install_country_pack(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.install_industry_pack(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.setup_overview(uuid) TO authenticated;

-- ---------------------------------------------------------------- industry pack seed
-- Module keys match frontend/lib/nav.ts. Account codes avoid the ERP's system codes.

INSERT INTO accounting.industry_packs (code, name, pack) VALUES
('retail', 'Retail', '{
  "summary": "Shops selling goods in store and online.",
  "modules": ["accounting", "inventory", "shop", "crm", "marketing", "hr", "analytics"],
  "accounts": [{"code": "4010", "name": "In-store sales", "type": "revenue"}, {"code": "4020", "name": "Online sales", "type": "revenue"},
               {"code": "5010", "name": "Stock shrinkage", "type": "expense"}, {"code": "6410", "name": "Card processing fees", "type": "expense"}],
  "workflows": ["Daily till close and cash count", "Weekly stock reorder from reorder levels", "Monthly stock take"],
  "kpis": ["Gross margin %", "Sales per day", "Stock turnover", "Average basket value"],
  "items": [{"sku": "SAMPLE-001", "name": "Sample product", "price": 10, "unit": "each"}]}'),
('manufacturing', 'Manufacturing', '{
  "summary": "Making products from raw materials with bills of materials and work orders.",
  "modules": ["accounting", "inventory", "manufacturing", "procurement", "supply_chain", "hr", "analytics"],
  "accounts": [{"code": "1410", "name": "Raw materials", "type": "asset"}, {"code": "1420", "name": "Work in progress", "type": "asset"},
               {"code": "1430", "name": "Finished goods", "type": "asset"}, {"code": "5020", "name": "Production overheads", "type": "expense"},
               {"code": "5030", "name": "Direct labour", "type": "expense"}],
  "workflows": ["Bill of materials per product", "Work orders from sales demand", "Quality check before finished goods"],
  "kpis": ["Production cost per unit", "Scrap rate", "On-time completion", "Capacity used"],
  "items": [{"sku": "RM-001", "name": "Sample raw material", "price": 0, "unit": "kg"}, {"sku": "FG-001", "name": "Sample finished product", "price": 50, "unit": "each"}]}'),
('services', 'Professional services', '{
  "summary": "Consultancies and agencies billing time and fixed fees.",
  "modules": ["accounting", "projects", "crm", "scheduler", "docs", "hr", "analytics"],
  "accounts": [{"code": "4030", "name": "Consulting fees", "type": "revenue"}, {"code": "4040", "name": "Reimbursed expenses", "type": "revenue"},
               {"code": "6420", "name": "Subcontractors", "type": "expense"}],
  "workflows": ["Timesheets weekly", "Invoice billable hours monthly", "Project budget versus actual"],
  "kpis": ["Utilisation %", "Effective hourly rate", "Work in progress unbilled", "Debtor days"],
  "items": [{"sku": "SRV-HOUR", "name": "Consulting hour", "price": 100, "unit": "hour"}]}'),
('saas', 'Software and SaaS', '{
  "summary": "Recurring software subscriptions.",
  "modules": ["accounting", "subscriptions", "revenue", "crm", "chat", "analytics", "integrations"],
  "accounts": [{"code": "4050", "name": "Subscription revenue", "type": "revenue"}, {"code": "4060", "name": "Implementation fees", "type": "revenue"},
               {"code": "5040", "name": "Hosting costs", "type": "expense"}, {"code": "6430", "name": "Software tools", "type": "expense"}],
  "workflows": ["Recurring invoices from subscriptions", "Monthly revenue recognition", "Churn review"],
  "kpis": ["MRR", "Net revenue retention", "Churn %", "CAC payback months"],
  "items": [{"sku": "PLAN-MONTHLY", "name": "Monthly plan", "price": 49, "unit": "month"}]}'),
('construction', 'Construction', '{
  "summary": "Contractors running jobs with progress billing and retentions.",
  "modules": ["accounting", "projects", "field", "inventory", "procurement", "hr", "docs"],
  "accounts": [{"code": "1260", "name": "Retentions receivable", "type": "asset"}, {"code": "2180", "name": "Retentions payable", "type": "liability"},
               {"code": "4070", "name": "Contract revenue", "type": "revenue"}, {"code": "5050", "name": "Site costs", "type": "expense"},
               {"code": "6440", "name": "Plant hire", "type": "expense"}],
  "workflows": ["Job costing per project", "Progress billing with retention", "Subcontractor payment certificates"],
  "kpis": ["Job margin %", "Cost to complete", "Retentions outstanding", "Billing versus work done"],
  "items": [{"sku": "MAT-001", "name": "Sample building material", "price": 0, "unit": "each"}]}'),
('nonprofit', 'Non-profit', '{
  "summary": "Charities and associations tracking donations and grants.",
  "modules": ["accounting", "crm", "marketing", "projects", "docs", "governance"],
  "accounts": [{"code": "4080", "name": "Donations", "type": "revenue"}, {"code": "4090", "name": "Grant income", "type": "revenue"},
               {"code": "3500", "name": "Restricted funds", "type": "equity"}, {"code": "6450", "name": "Programme costs", "type": "expense"},
               {"code": "6460", "name": "Fundraising costs", "type": "expense"}],
  "workflows": ["Record restricted and unrestricted funds", "Grant reporting by project", "Donor receipts"],
  "kpis": ["Programme spend %", "Cost to raise 1", "Donor retention", "Months of reserves"],
  "items": []}'),
('trading', 'Wholesale and trading', '{
  "summary": "Buying and reselling goods, often across borders.",
  "modules": ["accounting", "inventory", "procurement", "supply_chain", "crm", "finance"],
  "accounts": [{"code": "4100", "name": "Wholesale sales", "type": "revenue"}, {"code": "5060", "name": "Freight and duty in", "type": "expense"},
               {"code": "6470", "name": "Freight out", "type": "expense"}],
  "workflows": ["Purchase orders with landed cost", "Three-way match on bills", "Foreign currency revaluation monthly"],
  "kpis": ["Gross margin %", "Stock days", "Debtor days", "Creditor days"],
  "items": [{"sku": "TRD-001", "name": "Sample traded good", "price": 20, "unit": "each"}]}'),
('healthcare', 'Healthcare', '{
  "summary": "Clinics and practices booking patients and billing treatments.",
  "modules": ["accounting", "scheduler", "crm", "inventory", "hr", "docs"],
  "accounts": [{"code": "4110", "name": "Patient fees", "type": "revenue"}, {"code": "4120", "name": "Insurance claims income", "type": "revenue"},
               {"code": "1270", "name": "Insurance claims receivable", "type": "asset"}, {"code": "5070", "name": "Medical supplies", "type": "expense"}],
  "workflows": ["Appointments to invoices", "Insurance claim follow-up", "Supplies reorder"],
  "kpis": ["Revenue per patient", "Claims outstanding days", "No-show rate", "Utilisation of rooms"],
  "items": [{"sku": "CONSULT", "name": "Consultation", "price": 80, "unit": "visit"}]}'),
('hospitality', 'Hospitality', '{
  "summary": "Restaurants, cafes and hotels.",
  "modules": ["accounting", "shop", "inventory", "scheduler", "hr", "analytics"],
  "accounts": [{"code": "4130", "name": "Food sales", "type": "revenue"}, {"code": "4140", "name": "Beverage sales", "type": "revenue"},
               {"code": "4150", "name": "Room revenue", "type": "revenue"}, {"code": "5080", "name": "Food cost", "type": "expense"},
               {"code": "5090", "name": "Beverage cost", "type": "expense"}, {"code": "2190", "name": "Tips payable", "type": "liability"}],
  "workflows": ["Daily sales close from the register", "Weekly stock count of food and drink", "Staff rota against sales"],
  "kpis": ["Food cost %", "Labour cost %", "Average cover spend", "Occupancy %"],
  "items": [{"sku": "MENU-001", "name": "Sample menu item", "price": 12, "unit": "each"}]}'),
('education', 'Education', '{
  "summary": "Schools, academies and training providers.",
  "modules": ["accounting", "crm", "scheduler", "learning", "hr", "docs", "subscriptions"],
  "accounts": [{"code": "4160", "name": "Tuition fees", "type": "revenue"}, {"code": "4170", "name": "Course fees", "type": "revenue"},
               {"code": "2210", "name": "Fees received in advance", "type": "liability"}, {"code": "6480", "name": "Teaching materials", "type": "expense"}],
  "workflows": ["Term invoicing", "Fees in advance released each month", "Enrolment to invoice"],
  "kpis": ["Fee collection %", "Revenue per student", "Staff to student ratio", "Fees overdue"],
  "items": [{"sku": "TERM-FEE", "name": "Term fee", "price": 1000, "unit": "term"}]}')
ON CONFLICT (code) DO UPDATE SET name = excluded.name, pack = excluded.pack, updated_at = now(),
  version = CASE WHEN accounting.industry_packs.pack = excluded.pack THEN accounting.industry_packs.version ELSE accounting.industry_packs.version + 1 END;

NOTIFY pgrst, 'reload schema';
