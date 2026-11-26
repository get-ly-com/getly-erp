-- 1075: ZATCA Phase 2 go-live readiness (Saudi Arabia).
-- A readiness check over what is already built (einvoice.profiles, documents, buyers, tax categories):
-- which integration wave applies from the company's VAT-taxable revenue, the deadline, and a checklist
-- with live counts. The company can type in past years' revenue when Get-ly does not have it.
-- The waves themselves live in the SA country pack (accounting.country_packs, pack.einvoicing.waves,
-- migration 1076) so they can be corrected without touching this function.

CREATE TABLE IF NOT EXISTS einvoice.zatca_go_live (
  tenant_id   UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  revenue     JSONB NOT NULL DEFAULT '{}'::jsonb,   -- {"2022": 1200000, "2023": ...} VAT-taxable revenue in SAR
  notified_wave INT,                                 -- the wave in ZATCA's notification, when the company has one
  notified_deadline DATE,                            -- the deadline in that notification
  updated_by  UUID,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE einvoice.zatca_go_live ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON einvoice.zatca_go_live FROM PUBLIC, anon, authenticated;

-- Saves the revenue the company typed in and the wave from ZATCA's notification (managers only)
CREATE OR REPLACE FUNCTION einvoice.zatca_save_go_live(p_tenant uuid, p_data jsonb)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_rev JSONB := '{}'::jsonb;
  k TEXT;
  v TEXT;
  v_wave INT := nullif(p_data->>'notified_wave', '')::int;
  v_deadline DATE := nullif(p_data->>'notified_deadline', '')::date;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR k, v IN SELECT key, value #>> '{}' FROM jsonb_each(coalesce(p_data->'revenue', '{}'::jsonb)) LOOP
    IF k !~ '^20[12][0-9]$' THEN RAISE EXCEPTION 'Revenue years look like 2023'; END IF;
    IF nullif(btrim(coalesce(v, '')), '') IS NULL THEN CONTINUE; END IF;
    IF btrim(v) !~ '^[0-9]+(\.[0-9]{1,2})?$' THEN RAISE EXCEPTION 'Enter revenue for % as a number in riyals', k; END IF;
    v_rev := v_rev || jsonb_build_object(k, btrim(v)::numeric);
  END LOOP;
  IF v_wave IS NOT NULL AND (v_wave < 1 OR v_wave > 40) THEN RAISE EXCEPTION 'Choose the wave number from ZATCA’s notification'; END IF;
  IF v_deadline IS NOT NULL AND (v_deadline < date '2023-01-01' OR v_deadline > current_date + 1500) THEN RAISE EXCEPTION 'That deadline date doesn’t look right'; END IF;
  INSERT INTO einvoice.zatca_go_live (tenant_id, revenue, notified_wave, notified_deadline, updated_by, updated_at)
  VALUES (p_tenant, v_rev, v_wave, v_deadline, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET revenue = excluded.revenue, notified_wave = excluded.notified_wave,
    notified_deadline = excluded.notified_deadline, updated_by = excluded.updated_by, updated_at = now();
END;
$function$;

-- The readiness check. Read-only; any member of the company can see it.
CREATE OR REPLACE FUNCTION einvoice.zatca_readiness(p_tenant uuid)
RETURNS json
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  p einvoice.profiles;
  g einvoice.zatca_go_live;
  v_base TEXT := accounting.base_currency(p_tenant);
  v_sar_rate NUMERIC := (SELECT sar_rate FROM einvoice.tax_settings WHERE tenant_id = p_tenant);
  v_pack JSONB := (SELECT pack->'einvoicing' FROM accounting.country_packs WHERE country = 'SA');
  v_books JSONB;
  v_revenue JSONB;
  v_wave JSONB;
  v_invoices JSONB;
  v_customers JSONB;
  v_docs JSONB;
  v_from DATE := current_date - 90;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT * INTO p FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca';
  SELECT * INTO g FROM einvoice.zatca_go_live WHERE tenant_id = p_tenant;

  -- Revenue Get-ly already has: invoices less credit notes, before VAT, in riyals when it can tell
  SELECT coalesce(jsonb_object_agg(y::text, round(total)), '{}'::jsonb) INTO v_books FROM (
    SELECT y, sum(amt) AS total FROM (
      SELECT extract(year FROM i.invoice_date)::int AS y,
        coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) *
        CASE WHEN upper(coalesce(i.currency, v_base)) = 'SAR' THEN 1
             WHEN v_base = 'SAR' THEN coalesce(nullif(i.exchange_rate, 0), 1)
             WHEN upper(coalesce(i.currency, v_base)) = v_base AND v_sar_rate IS NOT NULL THEN v_sar_rate
             ELSE NULL END AS amt
      FROM accounting.invoices i
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date >= date '2021-01-01'
      UNION ALL
      SELECT extract(year FROM n.credit_date)::int,
        -(n.amount - coalesce(n.tax_amount, 0)) *
        CASE WHEN upper(coalesce(i.currency, v_base)) = 'SAR' THEN 1
             WHEN v_base = 'SAR' THEN coalesce(nullif(i.exchange_rate, 0), 1)
             WHEN upper(coalesce(i.currency, v_base)) = v_base AND v_sar_rate IS NOT NULL THEN v_sar_rate
             ELSE NULL END
      FROM accounting.credit_notes n JOIN accounting.invoices i ON i.id = n.invoice_id
      WHERE n.tenant_id = p_tenant AND n.voided_at IS NULL AND n.credit_date >= date '2021-01-01'
    ) x WHERE amt IS NOT NULL GROUP BY y
  ) t;

  -- What the company typed wins over the books for the same year (the books may not go back that far)
  v_revenue := v_books || coalesce(g.revenue, '{}'::jsonb);

  -- The first wave (by deadline) whose threshold the company passed in one of the wave's revenue years
  SELECT w INTO v_wave FROM jsonb_array_elements(coalesce(v_pack->'waves', '[]'::jsonb)) w
  WHERE EXISTS (SELECT 1 FROM jsonb_array_elements_text(coalesce(w->'years', '[]'::jsonb)) yr
                WHERE (v_revenue->>yr)::numeric > (w->>'threshold')::numeric)
  ORDER BY coalesce(w->>'deadline', w->>'start')::date, (w->>'wave')::int LIMIT 1;

  -- Invoices from the last 90 days run through the same checks the e-invoice builder applies (lib/zatca/build.ts)
  WITH inv AS (
    SELECT i.id, i.invoice_number, i.invoice_date, i.customer_id, coalesce(c.name, i.customer_name) AS customer,
      upper(coalesce(i.currency, v_base)) AS cur, i.line_items,
      (b.customer_id IS NOT NULL AND (b.vat_number IS NOT NULL OR b.other_id IS NOT NULL)) AS b2b,
      b.street AS b_street, b.building AS b_building, b.district AS b_district, b.city AS b_city, b.postal_code AS b_postal,
      coalesce(b.country, 'SA') AS b_country, b.vat_number AS b_vat,
      EXISTS (SELECT 1 FROM einvoice.documents d WHERE d.source_type = 'invoice' AND d.source_id = i.id
              AND d.environment = coalesce(p.environment, 'developer') AND d.status NOT IN ('rejected', 'signing')) AS sent
    FROM accounting.invoices i
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    LEFT JOIN einvoice.buyers b ON b.customer_id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date >= v_from
  ), lines AS (
    SELECT inv.id, k.category, k.rate, k.exemption_code
    FROM inv, jsonb_array_elements(coalesce(inv.line_items, '[]'::jsonb)) l
    CROSS JOIN LATERAL einvoice.category_of(p_tenant, nullif(l->>'tax_rate_id', '')::uuid, 'sales') k
  ), issues AS (
    SELECT inv.id, inv.invoice_number, inv.customer, inv.sent, array_remove(ARRAY[
      CASE WHEN jsonb_array_length(coalesce(inv.line_items, '[]'::jsonb)) = 0 THEN 'No lines on the invoice' END,
      CASE WHEN inv.invoice_date > current_date THEN 'Dated in the future' END,
      CASE WHEN EXISTS (SELECT 1 FROM lines x WHERE x.id = inv.id AND x.category IN ('IMP', 'RCM')) THEN 'A line uses a purchase-only tax category' END,
      CASE WHEN EXISTS (SELECT 1 FROM lines x WHERE x.id = inv.id AND x.category = 'S' AND x.rate NOT IN (15, 5)) THEN 'A standard-rated line isn’t at 15%' END,
      CASE WHEN EXISTS (SELECT 1 FROM lines x WHERE x.id = inv.id AND x.category IN ('Z', 'E') AND x.exemption_code IS NULL) THEN 'A zero-rated or exempt line has no exemption reason' END,
      CASE WHEN inv.cur <> 'SAR' AND v_base <> 'SAR' AND NOT (inv.cur = v_base AND v_sar_rate IS NOT NULL) THEN 'Not in riyals and no riyal exchange rate set' END,
      CASE WHEN inv.b2b AND (inv.b_street IS NULL OR inv.b_city IS NULL OR inv.b_postal IS NULL
            OR (inv.b_country = 'SA' AND (inv.b_building IS NULL OR inv.b_district IS NULL))) THEN 'Customer address incomplete for a standard invoice' END,
      CASE WHEN inv.b2b AND inv.b_vat IS NOT NULL AND inv.b_country = 'SA' AND inv.b_vat !~ '^3[0-9]{13}3$' THEN 'Customer VAT number isn’t valid' END
    ], NULL) AS problems
    FROM inv
  )
  SELECT jsonb_build_object(
    'checked', (SELECT count(*) FROM issues),
    'failing', (SELECT count(*) FROM issues WHERE cardinality(problems) > 0),
    'failing_unsent', (SELECT count(*) FROM issues WHERE cardinality(problems) > 0 AND NOT sent),
    'reasons', coalesce((SELECT jsonb_agg(jsonb_build_object('reason', r, 'count', n) ORDER BY n DESC) FROM (
        SELECT r, count(*) n FROM issues, unnest(problems) r GROUP BY r) z), '[]'::jsonb),
    'examples', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'number', invoice_number, 'customer', customer, 'problems', problems))
        FROM (SELECT * FROM issues WHERE cardinality(problems) > 0 ORDER BY invoice_number DESC LIMIT 15) z), '[]'::jsonb)
  ) INTO v_invoices;

  -- Customers invoiced in the last year who look like businesses (a VAT number or ID anywhere) and what they lack
  WITH cust AS (
    SELECT c.id, c.name, c.tax_number, b.customer_id AS has_buyer, b.vat_number, b.other_id, b.street, b.building, b.district,
      b.city, b.postal_code, coalesce(b.country, 'SA') AS country
    FROM accounting.customers c
    LEFT JOIN einvoice.buyers b ON b.customer_id = c.id
    WHERE c.tenant_id = p_tenant AND c.is_active
      AND EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.customer_id = c.id AND i.invoice_date >= current_date - 365
                  AND i.status IN ('sent', 'partial', 'paid'))
  ), gaps AS (
    SELECT id, name, array_remove(ARRAY[
      CASE WHEN vat_number IS NULL AND other_id IS NULL THEN 'No VAT number or other ID on the e-invoice details' END,
      CASE WHEN vat_number IS NOT NULL AND country = 'SA' AND vat_number !~ '^3[0-9]{13}3$' THEN 'VAT number isn’t valid' END,
      CASE WHEN street IS NULL OR city IS NULL OR postal_code IS NULL OR (country = 'SA' AND (building IS NULL OR district IS NULL))
        THEN 'National address incomplete' END,
      CASE WHEN country = 'SA' AND building IS NOT NULL AND building !~ '^[0-9]{4}$' THEN 'Building number isn’t 4 digits' END,
      CASE WHEN country = 'SA' AND postal_code IS NOT NULL AND postal_code !~ '^[0-9]{5}$' THEN 'Postal code isn’t 5 digits' END
    ], NULL) AS problems
    FROM cust WHERE tax_number IS NOT NULL OR vat_number IS NOT NULL OR other_id IS NOT NULL
  )
  SELECT jsonb_build_object(
    'invoiced', (SELECT count(*) FROM cust),
    'business', (SELECT count(*) FROM gaps),
    'missing', (SELECT count(*) FROM gaps WHERE cardinality(problems) > 0),
    'list', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'problems', problems) ORDER BY name)
      FROM (SELECT * FROM gaps WHERE cardinality(problems) > 0 ORDER BY name LIMIT 50) z), '[]'::jsonb)
  ) INTO v_customers;

  SELECT jsonb_build_object(
    'total', count(*),
    'cleared', count(*) FILTER (WHERE d.status = 'cleared'),
    'reported', count(*) FILTER (WHERE d.status = 'reported'),
    'rejected', count(*) FILTER (WHERE d.status = 'rejected'),
    'failed', count(*) FILTER (WHERE d.status = 'failed'),
    'late', count(*) FILTER (WHERE d.flow = 'reporting' AND d.status IN ('queued', 'failed', 'submitting') AND d.report_by < now()),
    'tests', count(*) FILTER (WHERE d.source_type = 'test'),
    'last_test', (SELECT jsonb_agg(jsonb_build_object('id', t.id, 'number', t.number, 'flow', t.flow, 'status', t.status, 'zatca_status', t.zatca_status,
         'warnings', t.warnings, 'errors', t.errors, 'created_at', t.created_at) ORDER BY t.created_at DESC)
       FROM (SELECT * FROM einvoice.documents t WHERE t.tenant_id = p_tenant AND t.source_type = 'test'
             AND t.environment = coalesce(p.environment, 'developer') ORDER BY t.created_at DESC LIMIT 2) t)
  ) INTO v_docs
  FROM einvoice.documents d WHERE d.tenant_id = p_tenant AND d.environment = coalesce(p.environment, 'developer');

  RETURN json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'base_currency', v_base,
    'profile', CASE WHEN p.tenant_id IS NULL THEN NULL ELSE
      (to_jsonb(p) - 'lease_doc' - 'lease_until' - 'compliance_cert' - 'production_cert' - 'last_hash' - 'compliance_request_id' - 'production_request_id')
      || jsonb_build_object('has_compliance_cert', p.compliance_cert IS NOT NULL, 'has_production_cert', p.production_cert IS NOT NULL,
      -- the checks the readiness list needs, done here so the rules sit in one place
      'vat_ok', coalesce(p.vat_number ~ '^3[0-9]{13}3$', false),
      'cr_ok', CASE WHEN p.seller_id_scheme = 'CRN' THEN coalesce(p.seller_id ~ '^[0-9]{10}$', false) ELSE p.seller_id IS NOT NULL END,
      'address_ok', coalesce(p.building ~ '^[0-9]{4}$' AND p.postal_code ~ '^[0-9]{5}$' AND btrim(p.street) <> '' AND btrim(p.district) <> '' AND btrim(p.city) <> '', false),
      'additional_ok', p.plot IS NULL OR p.plot ~ '^[0-9]{4}$',
      'arabic_ok', coalesce(p.seller_name_ar ~ '[؀-ۿ]', false)
    ) END,
    'go_live', jsonb_build_object('revenue', coalesce(g.revenue, '{}'::jsonb), 'notified_wave', g.notified_wave,
      'notified_deadline', g.notified_deadline, 'updated_at', g.updated_at),
    'books_revenue', v_books,
    'revenue', v_revenue,
    'wave', v_wave,
    'waves', coalesce(v_pack->'waves', '[]'::jsonb),
    'rules', jsonb_build_object('reporting_hours', 24, 'penalties', coalesce(v_pack->'penalties', '[]'::jsonb),
      'notice_months', v_pack->'notice_months', 'sources', v_pack->'sources'),
    'invoices', v_invoices,
    'customers', v_customers,
    'documents', v_docs
  );
END;
$function$;

REVOKE ALL ON FUNCTION einvoice.zatca_readiness(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.zatca_save_go_live(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.zatca_readiness(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.zatca_save_go_live(uuid, jsonb) TO authenticated;
