-- Sprint A: two cross-cutting pieces every module builds on.
--
-- 1. Country packs. One registry of the local rules a company needs in each country it trades in:
--    currency, sales tax name and rates, fiscal year, week and weekend, date format, languages.
--    Each country's coverage across modules (e-invoicing schemes, payroll rule packs, tax
--    jurisdictions, per diems) is worked out live from those modules' own tables, so the page
--    shows what is ready and what is missing for every country a company works in.
-- 2. Record timeline. One feed of everything that happened to a contact or an employee across
--    the modules: deals, quotes, tickets, field jobs, bookings, invoices, orders, subscriptions,
--    projects, leave, expenses, advances and certificates. A stack of separate tools can't show this.

CREATE SCHEMA IF NOT EXISTS core;
GRANT USAGE ON SCHEMA core TO authenticated;

-- Expose the schema to the API
DO $$
DECLARE current_list TEXT;
BEGIN
  SELECT substr(setting, length('pgrst.db_schemas=') + 1) INTO current_list
  FROM pg_roles, unnest(rolconfig) AS setting
  WHERE rolname = 'authenticator' AND setting LIKE 'pgrst.db_schemas=%';
  current_list := coalesce(nullif(current_list, ''), 'public, graphql_public');
  IF NOT ('core' = ANY (SELECT trim(x) FROM unnest(string_to_array(current_list, ',')) AS x)) THEN
    EXECUTE format('ALTER ROLE authenticator SET pgrst.db_schemas = %L', current_list || ', core');
  END IF;
END $$;
NOTIFY pgrst, 'reload config';

-- 1. Country packs ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS core.country_packs (
  code TEXT PRIMARY KEY CHECK (code ~ '^[A-Z]{2}$'),
  name TEXT NOT NULL,
  region TEXT NOT NULL,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  languages TEXT[] NOT NULL DEFAULT '{}',
  tax_name TEXT,                       -- VAT, GST, SST, Sales tax; NULL where there is none
  tax_standard NUMERIC(5,2),           -- standard rate in percent; NULL where it is set locally
  tax_reduced NUMERIC(5,2)[] NOT NULL DEFAULT '{}',
  tax_note TEXT,
  fiscal_year_start TEXT NOT NULL DEFAULT '01-01' CHECK (fiscal_year_start ~ '^[0-1][0-9]-[0-3][0-9]$'),
  week_starts SMALLINT NOT NULL DEFAULT 1 CHECK (week_starts BETWEEN 1 AND 7),  -- ISO: 1 Monday ... 7 Sunday
  weekend SMALLINT[] NOT NULL DEFAULT '{6,7}',
  date_format TEXT NOT NULL DEFAULT 'DD/MM/YYYY',
  phone_prefix TEXT,
  checked_on DATE NOT NULL DEFAULT CURRENT_DATE
);
ALTER TABLE core.country_packs ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS read_all ON core.country_packs;
CREATE POLICY read_all ON core.country_packs FOR SELECT TO authenticated USING (true);
GRANT SELECT ON core.country_packs TO authenticated;

-- The countries each company trades in. One of them is home.
CREATE TABLE IF NOT EXISTS core.tenant_countries (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  country TEXT NOT NULL REFERENCES core.country_packs(code),
  is_home BOOLEAN NOT NULL DEFAULT false,
  added_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  added_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, country)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_core_tenant_home ON core.tenant_countries (tenant_id) WHERE is_home;
ALTER TABLE core.tenant_countries ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_rows ON core.tenant_countries;
CREATE POLICY member_rows ON core.tenant_countries FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid())));
GRANT SELECT ON core.tenant_countries TO authenticated;

-- Rates are the national standard rates as of November 2026. They are a starting point; the
-- tax engine and tax jurisdictions stay the source for what is charged on an invoice.
INSERT INTO core.country_packs (code, name, region, currency, languages, tax_name, tax_standard, tax_reduced, tax_note, fiscal_year_start, week_starts, weekend, date_format, phone_prefix) VALUES
 ('GB','United Kingdom','Europe','GBP','{en}','VAT',20,'{5,0}',NULL,'04-06',1,'{6,7}','DD/MM/YYYY','+44'),
 ('IE','Ireland','Europe','EUR','{en,ga}','VAT',23,'{13.5,9,0}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+353'),
 ('DE','Germany','Europe','EUR','{de}','VAT',19,'{7}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+49'),
 ('FR','France','Europe','EUR','{fr}','VAT',20,'{10,5.5,2.1}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+33'),
 ('IT','Italy','Europe','EUR','{it}','VAT',22,'{10,5,4}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+39'),
 ('ES','Spain','Europe','EUR','{es}','VAT',21,'{10,4}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+34'),
 ('PT','Portugal','Europe','EUR','{pt}','VAT',23,'{13,6}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+351'),
 ('NL','Netherlands','Europe','EUR','{nl}','VAT',21,'{9}',NULL,'01-01',1,'{6,7}','DD-MM-YYYY','+31'),
 ('BE','Belgium','Europe','EUR','{nl,fr,de}','VAT',21,'{12,6}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+32'),
 ('AT','Austria','Europe','EUR','{de}','VAT',20,'{13,10}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+43'),
 ('CH','Switzerland','Europe','CHF','{de,fr,it}','VAT',8.1,'{3.8,2.6}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+41'),
 ('PL','Poland','Europe','PLN','{pl}','VAT',23,'{8,5}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+48'),
 ('SE','Sweden','Europe','SEK','{sv}','VAT',25,'{12,6}',NULL,'01-01',1,'{6,7}','YYYY-MM-DD','+46'),
 ('TR','Turkey','Europe','TRY','{tr}','VAT',20,'{10,1}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+90'),
 ('SA','Saudi Arabia','Middle East','SAR','{ar,en}','VAT',15,'{}','ZATCA e-invoicing (Fatoora) applies','01-01',7,'{5,6}','DD/MM/YYYY','+966'),
 ('AE','United Arab Emirates','Middle East','AED','{ar,en}','VAT',5,'{0}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+971'),
 ('QA','Qatar','Middle East','QAR','{ar,en}',NULL,NULL,'{}','No VAT yet','01-01',7,'{5,6}','DD/MM/YYYY','+974'),
 ('OM','Oman','Middle East','OMR','{ar,en}','VAT',5,'{0}',NULL,'01-01',7,'{5,6}','DD/MM/YYYY','+968'),
 ('BH','Bahrain','Middle East','BHD','{ar,en}','VAT',10,'{0}',NULL,'01-01',7,'{5,6}','DD/MM/YYYY','+973'),
 ('KW','Kuwait','Middle East','KWD','{ar,en}',NULL,NULL,'{}','No VAT yet','04-01',7,'{5,6}','DD/MM/YYYY','+965'),
 ('EG','Egypt','Africa','EGP','{ar,en}','VAT',14,'{5}','ETA e-invoicing applies','07-01',7,'{5,6}','DD/MM/YYYY','+20'),
 ('NG','Nigeria','Africa','NGN','{en}','VAT',7.5,'{0}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+234'),
 ('KE','Kenya','Africa','KES','{en,sw}','VAT',16,'{8,0}','eTIMS invoicing applies','07-01',1,'{6,7}','DD/MM/YYYY','+254'),
 ('ZA','South Africa','Africa','ZAR','{en,af,zu}','VAT',15,'{0}',NULL,'03-01',1,'{6,7}','YYYY/MM/DD','+27'),
 ('PK','Pakistan','Asia','PKR','{ur,en}','Sales tax',18,'{}','Provinces set their own sales tax on services','07-01',1,'{6,7}','DD/MM/YYYY','+92'),
 ('IN','India','Asia','INR','{hi,en}','GST',18,'{5,0}','GST e-invoicing (IRN) applies above the turnover threshold','04-01',1,'{7}','DD/MM/YYYY','+91'),
 ('BD','Bangladesh','Asia','BDT','{bn,en}','VAT',15,'{10,7.5,5}',NULL,'07-01',7,'{5,6}','DD/MM/YYYY','+880'),
 ('MY','Malaysia','Asia','MYR','{ms,en}','SST',8,'{6,5}','Service tax 8%, sales tax 5% or 10%; MyInvois e-invoicing applies','01-01',1,'{6,7}','DD/MM/YYYY','+60'),
 ('SG','Singapore','Asia','SGD','{en,zh,ms,ta}','GST',9,'{0}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+65'),
 ('ID','Indonesia','Asia','IDR','{id}','VAT',12,'{}','12% headline; most goods charged at an effective 11%','01-01',1,'{6,7}','DD/MM/YYYY','+62'),
 ('PH','Philippines','Asia','PHP','{en,fil}','VAT',12,'{0}',NULL,'01-01',1,'{6,7}','MM/DD/YYYY','+63'),
 ('TH','Thailand','Asia','THB','{th}','VAT',7,'{0}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+66'),
 ('VN','Vietnam','Asia','VND','{vi}','VAT',10,'{8,5,0}','A temporary cut to 8% applies to many goods','01-01',1,'{6,7}','DD/MM/YYYY','+84'),
 ('JP','Japan','Asia','JPY','{ja}','Consumption tax',10,'{8}','Qualified invoice system applies','04-01',1,'{6,7}','YYYY/MM/DD','+81'),
 ('AU','Australia','Oceania','AUD','{en}','GST',10,'{0}',NULL,'07-01',1,'{6,7}','DD/MM/YYYY','+61'),
 ('NZ','New Zealand','Oceania','NZD','{en,mi}','GST',15,'{0}',NULL,'04-01',1,'{6,7}','DD/MM/YYYY','+64'),
 ('US','United States','Americas','USD','{en,es}','Sales tax',NULL,'{}','Set by state, county and city; use tax jurisdictions','01-01',7,'{6,7}','MM/DD/YYYY','+1'),
 ('CA','Canada','Americas','CAD','{en,fr}','GST',5,'{0}','Provinces add PST or HST','01-01',7,'{6,7}','YYYY-MM-DD','+1'),
 ('MX','Mexico','Americas','MXN','{es}','VAT',16,'{8,0}','CFDI e-invoicing applies','01-01',1,'{6,7}','DD/MM/YYYY','+52'),
 ('BR','Brazil','Americas','BRL','{pt}','ICMS / ISS',NULL,'{}','State and city taxes; NF-e e-invoicing; CBS/IBS reform phasing in','01-01',7,'{6,7}','DD/MM/YYYY','+55')
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, region = EXCLUDED.region, currency = EXCLUDED.currency, languages = EXCLUDED.languages,
  tax_name = EXCLUDED.tax_name, tax_standard = EXCLUDED.tax_standard, tax_reduced = EXCLUDED.tax_reduced, tax_note = EXCLUDED.tax_note,
  fiscal_year_start = EXCLUDED.fiscal_year_start, week_starts = EXCLUDED.week_starts, weekend = EXCLUDED.weekend,
  date_format = EXCLUDED.date_format, phone_prefix = EXCLUDED.phone_prefix, checked_on = CURRENT_DATE;

-- Every pack, with this company's coverage in each module
CREATE OR REPLACE FUNCTION core.country_packs_for(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'code', c.code, 'name', c.name, 'region', c.region, 'currency', c.currency, 'languages', c.languages,
      'tax_name', c.tax_name, 'tax_standard', c.tax_standard, 'tax_reduced', c.tax_reduced, 'tax_note', c.tax_note,
      'fiscal_year_start', c.fiscal_year_start, 'week_starts', c.week_starts, 'weekend', c.weekend,
      'date_format', c.date_format, 'phone_prefix', c.phone_prefix, 'checked_on', c.checked_on,
      'active', t.country IS NOT NULL, 'is_home', coalesce(t.is_home, false),
      'coverage', jsonb_build_object(
        'einvoice', EXISTS (SELECT 1 FROM einvoice.schemes s WHERE s.country = c.code),
        'payroll', EXISTS (SELECT 1 FROM hr.rule_packs r WHERE r.tenant_id = p_tenant AND r.country = c.code AND r.is_active),
        'tax', EXISTS (SELECT 1 FROM accounting.tax_jurisdictions j WHERE j.tenant_id = p_tenant AND j.country = c.code AND j.is_active),
        'per_diem', EXISTS (SELECT 1 FROM spend.per_diem_rates d WHERE d.tenant_id = p_tenant AND d.country = c.code)
                    OR EXISTS (SELECT 1 FROM revenue.travel_per_diems d WHERE d.tenant_id = p_tenant AND d.country = c.code)
      )
    ) ORDER BY (t.country IS NULL), NOT coalesce(t.is_home, false), c.name)
    FROM core.country_packs c
    LEFT JOIN core.tenant_countries t ON t.tenant_id = p_tenant AND t.country = c.code
  ), '[]'::jsonb);
END;
$$;

-- Owners and admins add or remove a country, or make it home
CREATE OR REPLACE FUNCTION core.set_country(p_tenant UUID, p_country TEXT, p_active BOOLEAN, p_home BOOLEAN DEFAULT false)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can change countries';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.country_packs WHERE code = p_country) THEN
    RAISE EXCEPTION 'We don’t have a pack for that country yet';
  END IF;
  IF NOT p_active THEN
    DELETE FROM core.tenant_countries WHERE tenant_id = p_tenant AND country = p_country;
    RETURN;
  END IF;
  IF p_home THEN
    UPDATE core.tenant_countries SET is_home = false WHERE tenant_id = p_tenant AND is_home AND country <> p_country;
  END IF;
  INSERT INTO core.tenant_countries (tenant_id, country, is_home, added_by)
  VALUES (p_tenant, p_country, p_home, auth.uid())
  ON CONFLICT (tenant_id, country) DO UPDATE SET is_home = EXCLUDED.is_home;
END;
$$;

-- 2. Record timeline ---------------------------------------------------------------------------

-- p_kind is 'contact' or 'employee'. Rows: at, module, kind, title, detail, status, amount, href.
CREATE OR REPLACE FUNCTION core.record_timeline(p_tenant UUID, p_kind TEXT, p_id UUID, p_limit INT DEFAULT 100)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_customer UUID;
  v_result JSONB;
  v_limit INT := least(greatest(coalesce(p_limit, 100), 1), 300);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;

  IF p_kind = 'contact' THEN
    SELECT c.customer_id INTO v_customer FROM crm.contacts c WHERE c.id = p_id AND c.tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;

    SELECT coalesce(jsonb_agg(e ORDER BY e->>'at' DESC), '[]'::jsonb) INTO v_result FROM (
      SELECT to_jsonb(x) e FROM (
        SELECT d.created_at::timestamptz AS at, 'CRM' AS module, 'deal' AS kind, d.title, NULL::text AS detail,
               CASE WHEN d.closed_at IS NOT NULL THEN 'closed' ELSE 'open' END AS status, d.value AS amount, '/saas/crm/deal/' || d.id AS href
          FROM crm.deals d WHERE d.tenant_id = p_tenant AND d.contact_id = p_id
        UNION ALL
        SELECT q.created_at::timestamptz, 'CRM', 'quote', 'Quote ' || coalesce(q.quote_number, ''), NULL, q.status, q.total, '/saas/crm/quote/' || q.id
          FROM crm.quotes q WHERE q.tenant_id = p_tenant AND q.contact_id = p_id
        UNION ALL
        SELECT t.created_at, 'Support', 'ticket', '#' || t.number || ' ' || t.subject, t.priority, t.status, NULL, '/saas/chat/tickets?id=' || t.id
          FROM chat.tickets t WHERE t.tenant_id = p_tenant AND t.contact_id = p_id
        UNION ALL
        SELECT b.starts_at, 'Scheduler', 'booking', 'Booking', b.location_type, b.status, NULL, '/saas/scheduler'
          FROM scheduler.bookings b WHERE b.tenant_id = p_tenant AND b.contact_id = p_id
        UNION ALL
        SELECT j.created_at, 'Field service', 'job', 'Job ' || j.number || ' ' || j.title, j.site_address, j.status, NULL, '/saas/field/jobs/' || j.id
          FROM field.jobs j WHERE j.tenant_id = p_tenant AND (j.contact_id = p_id OR (v_customer IS NOT NULL AND j.customer_id = v_customer))
        UNION ALL
        SELECT i.created_at::timestamptz, 'Accounting', 'invoice', 'Invoice ' || coalesce(i.invoice_number, ''), i.description, i.status, i.amount, '/saas/accounting/invoice/' || i.id
          FROM accounting.invoices i WHERE v_customer IS NOT NULL AND i.tenant_id = p_tenant AND i.customer_id = v_customer
        UNION ALL
        SELECT o.created_at, 'Shop', 'order', 'Order ' || o.number, o.channel, o.status, o.total, '/saas/shop/orders'
          FROM commerce.orders o WHERE v_customer IS NOT NULL AND o.tenant_id = p_tenant AND o.customer_id = v_customer
        UNION ALL
        SELECT r.created_at, 'Revenue', 'sales order', 'Sales order ' || r.number, NULL, r.status, r.total, '/saas/revenue/orders'
          FROM revenue.orders r WHERE v_customer IS NOT NULL AND r.tenant_id = p_tenant AND r.customer_id = v_customer
        UNION ALL
        SELECT s.created_at, 'Subscriptions', 'subscription', 'Subscription ' || s.number, s.interval_count || ' ' || s.interval_unit, s.status, s.mrr, '/saas/subscriptions/' || s.id
          FROM billing.subscriptions s WHERE v_customer IS NOT NULL AND s.tenant_id = p_tenant AND s.customer_id = v_customer
        UNION ALL
        SELECT p.created_at::timestamptz, 'Projects', 'project', coalesce(p.number || ' ', '') || p.name, NULL, p.status, coalesce(p.fixed_price, p.budget_amount), '/saas/projects/' || p.id
          FROM projects.projects p WHERE v_customer IS NOT NULL AND p.tenant_id = p_tenant AND p.customer_id = v_customer
      ) x ORDER BY x.at DESC NULLS LAST LIMIT v_limit
    ) rowset;

  ELSIF p_kind = 'employee' THEN
    -- Pay and leave details: managers see anyone, everyone else only themselves
    IF NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_id AND e.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
    IF NOT hr.is_manager(p_tenant) AND NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_id AND e.user_id = auth.uid()) THEN
      RAISE EXCEPTION 'Only owners, admins or the employee can see this';
    END IF;

    SELECT coalesce(jsonb_agg(e ORDER BY e->>'at' DESC), '[]'::jsonb) INTO v_result FROM (
      SELECT to_jsonb(x) e FROM (
        SELECT l.created_at::timestamptz AS at, 'HR' AS module, 'leave' AS kind, 'Leave, ' || l.days || ' days' AS title,
               to_char(l.start_date, 'DD Mon') || ' to ' || to_char(l.end_date, 'DD Mon YYYY') AS detail, l.status, NULL::numeric AS amount, '/saas/hr/leave' AS href
          FROM hr.leave_requests l WHERE l.tenant_id = p_tenant AND l.employee_id = p_id
        UNION ALL
        SELECT x.created_at::timestamptz, 'HR', 'expense', 'Expense claim ' || x.claim_number, x.description, x.status, x.amount, '/saas/hr/expenses'
          FROM hr.expense_claims x WHERE x.tenant_id = p_tenant AND x.employee_id = p_id
        UNION ALL
        SELECT a.created_at::timestamptz, 'Spend', 'advance', 'Advance', a.note, a.status, a.amount, '/saas/spend/advances'
          FROM spend.advances a WHERE a.tenant_id = p_tenant AND a.employee_id = p_id
        UNION ALL
        SELECT c.created_at, 'Learning', 'certificate', 'Certificate ' || coalesce(c.number, ''),
               CASE WHEN c.expires_on IS NOT NULL THEN 'Expires ' || to_char(c.expires_on, 'DD Mon YYYY') END, 'issued', NULL, '/saas/hr/learning/certificate/' || c.id
          FROM learning.certificates c WHERE c.tenant_id = p_tenant AND c.employee_id = p_id
        UNION ALL
        SELECT t.created_at, 'Travel', 'trip', 'Trip ' || coalesce(t.number::text, ''), NULL, t.status, NULL, '/saas/travel/trips/' || t.id
          FROM revenue.trips t WHERE t.tenant_id = p_tenant AND t.employee_id = p_id
      ) x ORDER BY x.at DESC NULLS LAST LIMIT v_limit
    ) rowset;
  ELSE
    RAISE EXCEPTION 'Unknown record kind';
  END IF;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION core.country_packs_for(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.set_country(UUID, TEXT, BOOLEAN, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.record_timeline(UUID, TEXT, UUID, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.country_packs_for(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION core.set_country(UUID, TEXT, BOOLEAN, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION core.record_timeline(UUID, TEXT, UUID, INT) TO authenticated;
