-- 957: Payroll reads the country packs.
-- Until now payroll rule packs existed only for SA, AE, GB and US; every other employee fell back to the flat HR
-- rates, while the 214 country packs held social insurance rates that payroll never read. Now any country whose
-- pack lists social insurance can be added as a payroll rule pack: its lines (who pays, employee %, employer %,
-- wage cap) are copied in as an editable starting point and worked out on every pay run. Optional income tax
-- brackets can be added per pack. SA, AE, GB and US keep their hand-built rules.

-- 1. Any two-letter country may hold a rule pack
ALTER TABLE hr.rule_packs DROP CONSTRAINT IF EXISTS rule_packs_country_check;
ALTER TABLE hr.rule_packs ADD CONSTRAINT rule_packs_country_check CHECK (country ~ '^[A-Z]{2}$');

-- 2. Starting rules for a country, built from its country pack
CREATE OR REPLACE FUNCTION hr.pack_payroll_params(p_country text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path TO ''
AS $function$
DECLARE
  cp accounting.country_packs;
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
    -- Who pays: read only clear wording; anything else applies to everyone and can be changed in the editor
    v_applies := CASE
      WHEN v_name ~* '(^|[-,(]\s?)(expatriates|non-nationals|foreign (staff|employees|workers))' THEN 'non_national'
      WHEN v_name ~* '(nationals|citizens|bahrainis|omani employees|qatari employees|kuwaiti)' THEN 'national'
      ELSE 'all' END;
    -- Wage cap: only an amount written as a currency code and number after ceiling/cap/up to, e.g. "KWD 2,750/month"
    v_cap := NULL;
    -- Amounts in thousands or millions (500k, 7.2m), caps on the contribution itself (each, employer / employee)
    -- and rate tiers (3%/22%) are not read; those lines are flagged to check instead.
    m := CASE WHEN v_name !~* '(\meach\M|employer /|[0-9]%\s*/\s*[0-9])' THEN
      regexp_match(v_name, '(ceiling|cap|capped at|up to|maximum)[^0-9]{0,25}\m[A-Z]{3} ([0-9][0-9,]*(\.[0-9]+)?)(?![0-9.,]*\s*[kKmM]\M)\s*(/\s*(month|yr|year|wk))?', 'i') END;
    IF m IS NOT NULL THEN
      v_cap := replace(m[2], ',', '')::numeric;
      IF lower(coalesce(m[5], '')) IN ('yr', 'year') THEN v_cap := round(v_cap / 12, 2);
      ELSIF lower(coalesce(m[5], '')) = 'wk' THEN v_cap := round(v_cap * 52 / 12, 2);
      END IF;
    ELSIF v_name ~* '(ceiling|cap|max|up to|insurable)' THEN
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
  IF tax_note IS NOT NULL AND tax_note !~* '^(none|no |nil|n/a)' THEN
    checks := checks || '"income_tax.brackets"'::jsonb;
  END IF;
  RETURN jsonb_build_object(
    'source', 'country_pack',
    'pack_status', cp.status,
    'pack_updated', cp.updated_at::date,
    'wage_parts', CASE WHEN gcc THEN '["basic","housing"]'::jsonb ELSE '["basic","housing","transport","other"]'::jsonb END,
    'social', social,
    'income_tax', jsonb_build_object('note', tax_note, 'allowance', 0, 'brackets', '[]'::jsonb),
    'end_of_service_note', nullif(btrim(cp.pack #>> '{payroll,end_of_service}'), ''),
    'to_check', checks || '"wage_parts"'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION hr.rule_params_for(p_country text)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
  SELECT coalesce(hr.default_rule_params(p_country), hr.pack_payroll_params(p_country));
$function$;

-- 3. Countries a company can add as a payroll rule pack
CREATE OR REPLACE FUNCTION hr.payroll_countries(p_tenant uuid)
RETURNS json
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('country', c.country, 'name', c.name, 'status', c.status,
      'built_in', c.country IN ('SA', 'AE', 'GB', 'US')) ORDER BY c.name)
    FROM accounting.country_packs c
    WHERE c.country IN ('SA', 'AE', 'GB', 'US')
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(c.pack #> '{payroll,social_security}') = 'array'
           THEN c.pack #> '{payroll,social_security}' ELSE '[]'::jsonb END) x
         WHERE jsonb_typeof(x->'employee_pct') = 'number' OR jsonb_typeof(x->'employer_pct') = 'number')), '[]'::json);
END;
$function$;

-- 4. Adding a pack works for every such country
CREATE OR REPLACE FUNCTION hr.add_rule_pack(p_tenant uuid, p_country text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_params JSONB := hr.rule_params_for(upper(coalesce(p_country, '')));
  base_name TEXT;
  v_currency TEXT;
  v_name TEXT;
  n INT := 1;
  new_id UUID;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  p_country := upper(coalesce(p_country, ''));
  IF v_params IS NULL THEN
    RAISE EXCEPTION 'Get-ly has no payroll figures for that country yet. Choose another country.';
  END IF;
  base_name := CASE p_country WHEN 'SA' THEN 'Saudi Arabia' WHEN 'AE' THEN 'United Arab Emirates'
    WHEN 'GB' THEN 'United Kingdom 2026/27' WHEN 'US' THEN 'United States 2026'
    ELSE (SELECT name FROM accounting.country_packs WHERE country = p_country) END;
  v_currency := CASE p_country WHEN 'SA' THEN 'SAR' WHEN 'AE' THEN 'AED' WHEN 'GB' THEN 'GBP' WHEN 'US' THEN 'USD'
    ELSE (SELECT pack #>> '{locale,currency}' FROM accounting.country_packs WHERE country = p_country) END;
  IF v_currency IS NULL OR v_currency !~ '^[A-Z]{3}$' THEN v_currency := 'USD'; END IF;
  v_name := left(base_name, 70);
  WHILE EXISTS (SELECT 1 FROM hr.rule_packs WHERE tenant_id = p_tenant AND name = v_name) LOOP
    n := n + 1;
    v_name := left(base_name, 70) || ' (' || n || ')';
  END LOOP;
  INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params)
    VALUES (p_tenant, p_country, v_name, v_currency, v_params)
    RETURNING id INTO new_id;
  RETURN (SELECT row_to_json(p) FROM hr.rule_packs p WHERE id = new_id);
END;
$function$;

-- 5. Checking rules on save: the four hand-built countries keep their checks; everyone else uses the generic shape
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
    IF jsonb_typeof(p_params #> '{income_tax,allowance}') = 'number' THEN
      PERFORM hr.param_num(p_params, '{income_tax,allowance}', 'Tax-free allowance', 0, 1e12);
    END IF;
  END IF;
END;
$function$;

DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.check_rule_params(text,jsonb)'::regprocedure);
BEGIN
  IF position('check_generic_rule_params' IN def) = 0 THEN
    def := replace(def,
      E'  ELSE\n    RAISE EXCEPTION ''Choose Saudi Arabia, United Arab Emirates, United Kingdom or United States'';',
      E'  ELSE\n    PERFORM hr.check_generic_rule_params(p_params);');
    IF position('check_generic_rule_params' IN def) = 0 THEN
      RAISE EXCEPTION '957: could not patch hr.check_rule_params';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;

-- 6. The pay calculation: a generic branch for packs built from country packs
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.rule_calc(uuid,uuid,date,date,text,numeric,numeric,numeric,numeric)'::regprocedure);
  generic TEXT := $generic$
  ELSIF k ? 'social' THEN
    wage := hr.wage_of(coalesce(k->'wage_parts', '["basic","housing","transport","other"]'::jsonb), basic, housing, transport, other);
    FOR si IN SELECT e AS x, o AS ord FROM jsonb_array_elements(k->'social') WITH ORDINALITY AS t(e, o) LOOP
      CONTINUE WHEN coalesce(si.x->>'applies', 'all') = 'national' AND NOT coalesce(prof.is_national, false);
      CONTINUE WHEN coalesce(si.x->>'applies', 'all') = 'non_national' AND coalesce(prof.is_national, false);
      si_wage := wage;
      IF jsonb_typeof(si.x->'max_wage') = 'number' THEN
        si_wage := least(si_wage, (si.x->>'max_wage')::numeric);
      END IF;
      rate_e := coalesce((si.x->>'employee')::numeric, 0);
      rate_r := coalesce((si.x->>'employer')::numeric, 0);
      IF rate_e > 0 THEN
        amt := round(si_wage * rate_e / 100, 2); v_employee := v_employee + amt;
        items := items || hr.item('employee', coalesce(si.x->>'code', 'si_' || si.ord), si.x->>'label', amt, rate_e, si_wage);
      END IF;
      IF rate_r > 0 THEN
        amt := round(si_wage * rate_r / 100, 2); v_employer := v_employer + amt;
        items := items || hr.item('employer', coalesce(si.x->>'code', 'si_' || si.ord) || '_employer', (si.x->>'label') || ' (employer)', amt, rate_r, si_wage);
      END IF;
    END LOOP;
    IF jsonb_typeof(k #> '{income_tax,brackets}') = 'array' AND jsonb_array_length(k #> '{income_tax,brackets}') > 0 THEN
      annual := gross * 12;
      amt := round(hr.bracket_tax(k #> '{income_tax,brackets}',
        greatest(annual - coalesce((k #>> '{income_tax,allowance}')::numeric, 0), 0)) / 12, 2);
      v_tax := v_tax + amt;
      items := items || hr.item('tax', 'income_tax', 'Income tax', amt, NULL, gross);
    ELSIF k ? 'to_check' AND (k->'to_check') ? 'income_tax.brackets' THEN
      items := items || hr.item('info', 'tax_note', 'Income tax is not worked out yet. Add the brackets under Payroll rules.', 0);
    END IF;
  END IF;
$generic$;
BEGIN
  IF position('k ? ''social''' IN def) = 0 THEN
    def := replace(def, E'  q_pay NUMERIC;\nBEGIN', E'  q_pay NUMERIC;\n  si RECORD;\n  si_wage NUMERIC;\nBEGIN');
    -- The US branch is the last one: close it with the generic branch instead
    def := replace(def,
      E'        items := items || hr.item(''employer'', ''futa'', ''Federal unemployment (FUTA)'', amt, (k #>> ''{futa,rate}'')::numeric, wage);\n      END IF;\n    END IF;\n  END IF;',
      E'        items := items || hr.item(''employer'', ''futa'', ''Federal unemployment (FUTA)'', amt, (k #>> ''{futa,rate}'')::numeric, wage);\n      END IF;\n    END IF;' || rtrim(generic, E'\n'));
    IF position('k ? ''social''' IN def) = 0 OR position('si_wage NUMERIC' IN def) = 0 THEN
      RAISE EXCEPTION '957: could not patch hr.rule_calc';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;

-- 7. Setup screen: show the country name for every pack, not only the four
DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('hr.payroll_setup(uuid)'::regprocedure);
BEGIN
  IF position('country_name' IN def) = 0 THEN
    def := replace(def, E'json_build_object(''id'', p.id, ''country'', p.country, ''name'', p.name,',
      E'json_build_object(''id'', p.id, ''country'', p.country, ''country_name'', (SELECT c.name FROM accounting.country_packs c WHERE c.country = p.country), ''name'', p.name,');
    IF position('country_name' IN def) = 0 THEN
      RAISE EXCEPTION '957: could not patch hr.payroll_setup';
    END IF;
    EXECUTE def;
  END IF;
END;
$migration$;

-- 8. Who may call what
REVOKE EXECUTE ON FUNCTION hr.pack_payroll_params(text), hr.rule_params_for(text), hr.check_generic_rule_params(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION hr.payroll_countries(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.payroll_countries(uuid) TO authenticated;
