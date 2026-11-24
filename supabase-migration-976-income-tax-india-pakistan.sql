-- 976: Income tax on pay runs for India and Pakistan.
-- Generic rule packs (957) could hold plain brackets only. Income tax now also supports a tax-free allowance,
-- a rebate with marginal relief, surcharge tiers on the tax and a cess, worked out a month at a time on
-- twelve times the month's gross. Starting tables, checked against PwC tax summaries:
--   India FY 2026-27, new (default) regime: standard deduction INR 75,000; slabs 0/5/10/15/20/25/30% at
--   4L/8L/12L/16L/20L/24L; rebate up to INR 60,000 when income is INR 12L or less, with marginal relief just
--   above; surcharge 10/15/25% over INR 50L/1Cr/2Cr; 4% health and education cess. (PwC, reviewed 12 May 2026)
--   Pakistan tax year 2027 (from 1 July 2026), salaried individuals: 0/1/11/20/25/29/32/35% at
--   0.6m/1.2m/2.2m/3.2m/4.1m/5.6m/7m; no surcharge on salary income (Finance Act 2026). (PwC, reviewed 24 Aug 2026)
-- Not built in: India's old regime and marginal relief on surcharge; Pakistan's non-salaried rates.
-- Social insurance lines charged on the minimum wage rather than salary (e.g. Pakistan EOBI) are now flagged.

-- 1. Starting income tax tables by country
CREATE TABLE IF NOT EXISTS hr.income_tax_tables (
  country text PRIMARY KEY CHECK (country ~ '^[A-Z]{2}$'),
  tax_year text NOT NULL,
  params jsonb NOT NULL CHECK (jsonb_typeof(params) = 'object'),
  sources text[] NOT NULL DEFAULT '{}',
  checked_on date NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE hr.income_tax_tables ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.income_tax_tables FROM PUBLIC, anon, authenticated;

INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on) VALUES
('IN', 'FY 2026-27, new regime', jsonb_build_object(
  'tax_year', 'FY 2026-27, new (default) regime',
  'basis', 'New tax regime, the default. The old regime, and marginal relief on surcharge, are not built in.',
  'allowance', 75000,
  'brackets', '[{"from":0,"rate":0},{"from":400000,"rate":5},{"from":800000,"rate":10},{"from":1200000,"rate":15},{"from":1600000,"rate":20},{"from":2000000,"rate":25},{"from":2400000,"rate":30}]'::jsonb,
  'rebate', jsonb_build_object('max_income', 1200000, 'max_amount', 60000, 'marginal_relief', true),
  'surcharge', '[{"over":5000000,"rate":10},{"over":10000000,"rate":15},{"over":20000000,"rate":25}]'::jsonb,
  'cess_pct', 4, 'cess_label', 'Health and education cess'),
  ARRAY['https://taxsummaries.pwc.com/india/individual/taxes-on-personal-income'], '2026-11-21'),
('PK', 'Tax year 2027 (1 July 2026 to 30 June 2027)', jsonb_build_object(
  'tax_year', 'Tax year 2027 (1 July 2026 to 30 June 2027)',
  'basis', 'Rates for salaried individuals (salary is more than 75% of taxable income). No surcharge on salary income from tax year 2027.',
  'allowance', 0,
  'brackets', '[{"from":0,"rate":0},{"from":600000,"rate":1},{"from":1200000,"rate":11},{"from":2200000,"rate":20},{"from":3200000,"rate":25},{"from":4100000,"rate":29},{"from":5600000,"rate":32},{"from":7000000,"rate":35}]'::jsonb,
  'rebate', NULL, 'surcharge', '[]'::jsonb, 'cess_pct', 0),
  ARRAY['https://taxsummaries.pwc.com/pakistan/individual/taxes-on-personal-income', 'https://taxsummaries.pwc.com/pakistan/individual/significant-developments'], '2026-11-21')
ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources,
  checked_on = EXCLUDED.checked_on, updated_at = now();

-- 2. Yearly income tax from a generic pack's income_tax settings
CREATE OR REPLACE FUNCTION hr.generic_income_tax(p jsonb, p_annual numeric)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO ''
AS $function$
DECLARE
  taxable NUMERIC := greatest(coalesce(p_annual, 0) - coalesce((p->>'allowance')::numeric, 0), 0);
  tax NUMERIC := 0;
  rate NUMERIC := 0;
  surcharge NUMERIC := 0;
  cess NUMERIC := 0;
BEGIN
  IF jsonb_typeof(p->'brackets') <> 'array' OR jsonb_array_length(p->'brackets') = 0 THEN
    RETURN jsonb_build_object('taxable', taxable, 'tax', 0, 'surcharge', 0, 'cess', 0);
  END IF;
  tax := hr.bracket_tax(p->'brackets', taxable);
  IF jsonb_typeof(p->'rebate') = 'object' AND jsonb_typeof(p #> '{rebate,max_income}') = 'number' THEN
    IF taxable <= (p #>> '{rebate,max_income}')::numeric THEN
      tax := greatest(tax - least(tax, coalesce((p #>> '{rebate,max_amount}')::numeric, tax)), 0);
    ELSIF coalesce((p #>> '{rebate,marginal_relief}')::boolean, false) THEN
      tax := least(tax, taxable - (p #>> '{rebate,max_income}')::numeric);
    END IF;
  END IF;
  IF jsonb_typeof(p->'surcharge') = 'array' THEN
    SELECT (x->>'rate')::numeric INTO rate FROM jsonb_array_elements(p->'surcharge') x
      WHERE taxable > (x->>'over')::numeric ORDER BY (x->>'over')::numeric DESC LIMIT 1;
    surcharge := tax * coalesce(rate, 0) / 100;
  END IF;
  cess := (tax + surcharge) * coalesce((p->>'cess_pct')::numeric, 0) / 100;
  RETURN jsonb_build_object('taxable', taxable, 'tax', round(tax, 2), 'surcharge', round(surcharge, 2), 'cess', round(cess, 2));
END;
$function$;

-- 3. Starting rules: use the country's income tax table when there is one; flag minimum-wage-based lines
CREATE OR REPLACE FUNCTION hr.pack_payroll_params(p_country text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path TO ''
AS $function$
DECLARE
  cp accounting.country_packs;
  tt hr.income_tax_tables;
  x JSONB;
  ord BIGINT;
  v_name TEXT;
  v_label TEXT;
  v_applies TEXT;
  m TEXT[];
  v_cap NUMERIC;
  social JSONB := '[]'::jsonb;
  checks JSONB := '[]'::jsonb;
  tax_note TEXT;
  income_tax JSONB;
  gcc BOOLEAN := p_country IN ('BH', 'KW', 'OM', 'QA', 'SA', 'AE');
BEGIN
  SELECT * INTO cp FROM accounting.country_packs WHERE country = p_country;
  IF NOT FOUND OR jsonb_typeof(cp.pack #> '{payroll,social_security}') <> 'array' THEN
    RETURN NULL;
  END IF;
  FOR x, ord IN SELECT e, o FROM jsonb_array_elements(cp.pack #> '{payroll,social_security}') WITH ORDINALITY AS t(e, o) LOOP
    CONTINUE WHEN jsonb_typeof(x->'employee_pct') <> 'number' AND jsonb_typeof(x->'employer_pct') <> 'number';
    v_name := btrim(coalesce(x->>'name', ''));
    v_label := left(nullif(btrim(regexp_replace(v_name, '\s*\(.*$', '')), ''), 80);
    v_label := coalesce(v_label, 'Social insurance ' || ord);
    v_applies := CASE
      WHEN v_name ~* '(^|[-,(]\s?)(expatriates|non-nationals|foreign (staff|employees|workers))' THEN 'non_national'
      WHEN v_name ~* '(nationals|citizens|bahrainis|omani employees|qatari employees|kuwaiti)' THEN 'national'
      ELSE 'all' END;
    v_cap := NULL;
    m := CASE WHEN v_name !~* '(\meach\M|employer /|[0-9]%\s*/\s*[0-9])' THEN
      regexp_match(v_name, '(ceiling|cap|capped at|up to|maximum)[^0-9]{0,25}\m[A-Z]{3} ([0-9][0-9,]*(\.[0-9]+)?)(?![0-9.,]*\s*[kKmM]\M)\s*(/\s*(month|yr|year|wk))?', 'i') END;
    IF m IS NOT NULL THEN
      v_cap := replace(m[2], ',', '')::numeric;
      IF lower(coalesce(m[5], '')) IN ('yr', 'year') THEN v_cap := round(v_cap / 12, 2);
      ELSIF lower(coalesce(m[5], '')) = 'wk' THEN v_cap := round(v_cap * 52 / 12, 2);
      END IF;
    ELSIF v_name ~* '(ceiling|cap|max|up to|insurable|minimum wage|min\. wage)' THEN
      -- Includes lines charged on the minimum wage rather than salary: set the cap to that wage
      checks := checks || to_jsonb('social.' || (jsonb_array_length(social)) || '.max_wage');
    END IF;
    IF jsonb_typeof(x->'employee_pct') <> 'number' OR jsonb_typeof(x->'employer_pct') <> 'number' THEN
      checks := checks || to_jsonb('social.' || (jsonb_array_length(social)) || '.rates');
    END IF;
    social := social || jsonb_build_array(jsonb_build_object(
      'code', 'si_' || (jsonb_array_length(social) + 1),
      'label', v_label,
      'note', CASE WHEN v_name <> v_label THEN v_name END,
      'applies', v_applies,
      'employee', CASE WHEN jsonb_typeof(x->'employee_pct') = 'number' THEN (x->>'employee_pct')::numeric ELSE 0 END,
      'employer', CASE WHEN jsonb_typeof(x->'employer_pct') = 'number' THEN (x->>'employer_pct')::numeric ELSE 0 END,
      'max_wage', v_cap));
  END LOOP;
  IF jsonb_array_length(social) = 0 THEN
    RETURN NULL;
  END IF;
  tax_note := nullif(btrim(cp.pack #>> '{payroll,income_tax}'), '');
  SELECT * INTO tt FROM hr.income_tax_tables WHERE country = p_country;
  IF FOUND THEN
    income_tax := tt.params || jsonb_build_object('note', tax_note, 'sources', to_jsonb(tt.sources), 'checked_on', tt.checked_on);
  ELSE
    income_tax := jsonb_build_object('note', tax_note, 'allowance', 0, 'brackets', '[]'::jsonb);
    IF tax_note IS NOT NULL AND tax_note !~* '^(none|no |nil|n/a)' THEN
      checks := checks || '"income_tax.brackets"'::jsonb;
    END IF;
  END IF;
  RETURN jsonb_build_object(
    'source', 'country_pack',
    'pack_status', cp.status,
    'pack_updated', cp.updated_at::date,
    'wage_parts', CASE WHEN gcc THEN '["basic","housing"]'::jsonb ELSE '["basic","housing","transport","other"]'::jsonb END,
    'social', social,
    'income_tax', income_tax,
    'end_of_service_note', nullif(btrim(cp.pack #>> '{payroll,end_of_service}'), ''),
    'to_check', checks || '"wage_parts"'::jsonb);
END;
$function$;

-- 4. Checks on save for the new settings
CREATE OR REPLACE FUNCTION hr.check_generic_rule_params(p_params jsonb)
RETURNS void
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO ''
AS $function$
DECLARE
  item JSONB;
  last_from NUMERIC := -1;
BEGIN
  IF jsonb_typeof(p_params->'social') <> 'array' THEN
    RAISE EXCEPTION 'The social insurance lines are missing';
  END IF;
  IF jsonb_array_length(p_params->'social') > 30 THEN
    RAISE EXCEPTION 'Keep it to 30 social insurance lines or fewer';
  END IF;
  FOR item IN SELECT * FROM jsonb_array_elements(p_params->'social') LOOP
    IF length(btrim(coalesce(item->>'label', ''))) NOT BETWEEN 1 AND 80 THEN
      RAISE EXCEPTION 'Give each social insurance line a name of up to 80 characters';
    END IF;
    IF coalesce(item->>'applies', 'all') NOT IN ('all', 'national', 'non_national') THEN
      RAISE EXCEPTION 'Each line applies to everyone, nationals or non-nationals';
    END IF;
    PERFORM hr.param_num(item, '{employee}', item->>'label' || ', employee', 0, 60);
    PERFORM hr.param_num(item, '{employer}', item->>'label' || ', employer', 0, 60);
    IF item ? 'max_wage' AND jsonb_typeof(item->'max_wage') <> 'null' THEN
      PERFORM hr.param_num(item, '{max_wage}', item->>'label' || ', highest wage counted', 0.01, 1e9);
    END IF;
  END LOOP;
  IF p_params #> '{income_tax,brackets}' IS NOT NULL THEN
    IF jsonb_typeof(p_params #> '{income_tax,brackets}') <> 'array' THEN
      RAISE EXCEPTION 'Income tax brackets must be a list';
    END IF;
    FOR item IN SELECT * FROM jsonb_array_elements(p_params #> '{income_tax,brackets}') LOOP
      PERFORM hr.param_num(item, '{rate}', 'Each bracket''s rate', 0, 100);
      IF hr.param_num(item, '{from}', 'Each bracket''s start', 0, 1e12) <= last_from THEN
        RAISE EXCEPTION 'Brackets must go up in order';
      END IF;
      last_from := (item->>'from')::numeric;
    END LOOP;
  END IF;
  IF jsonb_typeof(p_params #> '{income_tax,allowance}') = 'number' THEN
    PERFORM hr.param_num(p_params, '{income_tax,allowance}', 'Tax-free allowance', 0, 1e12);
  END IF;
  IF jsonb_typeof(p_params #> '{income_tax,cess_pct}') = 'number' THEN
    PERFORM hr.param_num(p_params, '{income_tax,cess_pct}', 'Cess', 0, 20);
  END IF;
  IF jsonb_typeof(p_params #> '{income_tax,rebate}') = 'object' THEN
    PERFORM hr.param_num(p_params, '{income_tax,rebate,max_income}', 'Rebate income limit', 0, 1e12);
    IF jsonb_typeof(p_params #> '{income_tax,rebate,max_amount}') = 'number' THEN
      PERFORM hr.param_num(p_params, '{income_tax,rebate,max_amount}', 'Largest rebate', 0, 1e12);
    END IF;
  END IF;
  IF p_params #> '{income_tax,surcharge}' IS NOT NULL AND jsonb_typeof(p_params #> '{income_tax,surcharge}') <> 'null' THEN
    IF jsonb_typeof(p_params #> '{income_tax,surcharge}') <> 'array' THEN
      RAISE EXCEPTION 'Surcharge tiers must be a list';
    END IF;
    last_from := -1;
    FOR item IN SELECT * FROM jsonb_array_elements(p_params #> '{income_tax,surcharge}') LOOP
      PERFORM hr.param_num(item, '{rate}', 'Each surcharge rate', 0, 100);
      IF hr.param_num(item, '{over}', 'Each surcharge threshold', 0, 1e12) <= last_from THEN
        RAISE EXCEPTION 'Surcharge tiers must go up in order';
      END IF;
      last_from := (item->>'over')::numeric;
    END LOOP;
  END IF;
END;
$function$;

-- 5. Pay calculation: income tax, surcharge and cess as separate lines
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)'::regprocedure);
  old_block TEXT := E'      annual := gross * 12;\n      amt := round(hr.bracket_tax(k #> ''{income_tax,brackets}'',\n        greatest(annual - coalesce((k #>> ''{income_tax,allowance}'')::numeric, 0), 0)) / 12, 2);\n      v_tax := v_tax + amt;\n      items := items || hr.item(''tax'', ''income_tax'', ''Income tax'', amt, NULL, gross);';
  new_block TEXT := E'      gt := hr.generic_income_tax(k->''income_tax'', gross * 12);\n'
    || E'      amt := round((gt->>''tax'')::numeric / 12, 2); v_tax := v_tax + amt;\n'
    || E'      items := items || hr.item(''tax'', ''income_tax'', ''Income tax'', amt, NULL, round((gt->>''taxable'')::numeric / 12, 2));\n'
    || E'      IF (gt->>''surcharge'')::numeric > 0 THEN\n'
    || E'        amt := round((gt->>''surcharge'')::numeric / 12, 2); v_tax := v_tax + amt;\n'
    || E'        items := items || hr.item(''tax'', ''income_tax_surcharge'', ''Surcharge on income tax'', amt);\n'
    || E'      END IF;\n'
    || E'      IF (gt->>''cess'')::numeric > 0 THEN\n'
    || E'        amt := round((gt->>''cess'')::numeric / 12, 2); v_tax := v_tax + amt;\n'
    || E'        items := items || hr.item(''tax'', ''income_tax_cess'', coalesce(k #>> ''{income_tax,cess_label}'', ''Cess''), amt, (k #>> ''{income_tax,cess_pct}'')::numeric);\n'
    || E'      END IF;';
BEGIN
  IF position('generic_income_tax' IN def) = 0 THEN
    IF position(old_block IN def) = 0 THEN
      RAISE EXCEPTION '976: income tax block not found in hr.rule_calc';
    END IF;
    def := replace(def, old_block, new_block);
    def := replace(def, E'  si_wage NUMERIC;\nBEGIN', E'  si_wage NUMERIC;\n  gt JSONB;\nBEGIN');
    IF position('gt JSONB' IN def) = 0 THEN
      RAISE EXCEPTION '976: could not declare gt in hr.rule_calc';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;

REVOKE EXECUTE ON FUNCTION hr.generic_income_tax(jsonb, numeric) FROM PUBLIC, anon, authenticated;

-- 6. (976b) Starting caps for social insurance lines charged on a fixed base. Pakistan EOBI is 1% employee and 5%
-- employer of the minimum wage, not of salary. Default cap: federal PKR 37,000; provinces differ (Sindh PKR 43,000
-- and a federal PKR 40,700 from July 2026 are reported). The line stays flagged for the company to check.
UPDATE hr.income_tax_tables
SET params = params || jsonb_build_object('social_caps', jsonb_build_object('EOBI', jsonb_build_object('max_wage', 37000,
      'note', 'EOBI is 1% employee and 5% employer of the minimum wage, not of salary. Set the highest wage counted to the minimum wage where the person works: PKR 37,000 federal is the default; PKR 40,700 federal from July 2026 and PKR 43,000 in Sindh are reported.'))),
    updated_at = now()
WHERE country = 'PK';

DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.pack_payroll_params(text)'::regprocedure);
BEGIN
  IF position('social_caps' IN def) = 0 THEN
    def := replace(def,
      E'  IF FOUND THEN\n    income_tax := tt.params || jsonb_build_object(',
      E'  IF FOUND THEN\n'
      || E'    IF jsonb_typeof(tt.params->''social_caps'') = ''object'' THEN\n'
      || E'      SELECT jsonb_agg(CASE WHEN tt.params->''social_caps'' ? (s->>''label'') THEN s || (tt.params->''social_caps''->(s->>''label'')) ELSE s END ORDER BY o)\n'
      || E'        INTO social FROM jsonb_array_elements(social) WITH ORDINALITY AS q(s, o);\n'
      || E'    END IF;\n'
      || E'    income_tax := (tt.params - ''social_caps'') || jsonb_build_object(');
    IF position('social_caps' IN def) = 0 THEN
      RAISE EXCEPTION '976b: could not patch hr.pack_payroll_params';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;

-- 7. (976c) The country picker says which countries come with income tax worked out
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.payroll_countries(uuid)'::regprocedure);
BEGIN
  IF position('income_tax_tables' IN def) = 0 THEN
    def := replace(def, E'''built_in'', c.country IN (''SA'', ''AE'', ''GB'', ''US''))',
      E'''built_in'', c.country IN (''SA'', ''AE'', ''GB'', ''US''), ''income_tax'', c.country IN (''GB'', ''US'') OR EXISTS (SELECT 1 FROM hr.income_tax_tables t WHERE t.country = c.country))');
    IF position('income_tax_tables' IN def) = 0 THEN
      RAISE EXCEPTION '976c: could not patch hr.payroll_countries';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;
