-- 1503: the Tax filing checklist comes from the company's country pack instead of fixed US text.
-- Groups: each sales tax / VAT / GST return, payroll income tax withheld, social security, e-invoicing, corporate tax.

CREATE OR REPLACE FUNCTION hr.tax_filing_checklist(p_tenant uuid, p_country text DEFAULT NULL)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_country text; v_name text; v_status text; p jsonb; c record;
  v_groups jsonb := '[]'::jsonb; t jsonb; v_code text; v_freq text; v_due text; v_steps jsonb; v_rate numeric;
  v_ss text;
BEGIN
  PERFORM access.check(p_tenant, false, hr.can_run_payroll(p_tenant), 'Only people who run payroll can see tax filings');
  v_country := upper(coalesce(nullif(trim(p_country), ''), intelligence.company_country(p_tenant), 'US'));
  SELECT name, status, pack INTO v_name, v_status, p FROM accounting.country_packs WHERE country = v_country;
  IF p IS NULL THEN RAISE EXCEPTION 'No tax pack for country %', v_country; END IF;
  SELECT * INTO c FROM core.country_packs WHERE code = v_country;

  v_due := CASE WHEN c.tax_return_due_days IS NOT NULL THEN format('Due %s days after the period ends', c.tax_return_due_days) END;

  -- Sales tax / VAT / GST returns
  FOR t IN SELECT e FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p->'taxes') = 'array' THEN p->'taxes' ELSE '[]'::jsonb END) e LOOP
    v_code := coalesce(nullif(t->>'code', ''), 'tax');
    v_code := replace(v_code, '_', ' ');
    v_freq := coalesce(nullif(t->>'filing_frequency', ''),
      CASE c.tax_return_every WHEN 'month' THEN 'monthly' WHEN 'quarter' THEN 'quarterly' WHEN 'two_months' THEN 'every two months' WHEN 'year' THEN 'yearly' END);
    v_freq := replace(replace(v_freq, '_or_', ' or '), '_', ' ');
    SELECT max((r->>'rate')::numeric) INTO v_rate FROM jsonb_array_elements(coalesce(t->'rates', '[]'::jsonb)) r WHERE r->>'category' = 'standard';
    IF t->>'kind' IN ('sales_tax', 'sales') AND v_country = 'US' THEN
      v_steps := jsonb_build_array(
        'List the states and cities where you must collect sales tax',
        'Reconcile sales tax collected in the books to each state',
        'Check exemption certificates for tax-free sales',
        'File each state''s return and pay what is due',
        'Save the confirmation for each state');
    ELSE
      v_steps := jsonb_build_array(
        format('Reconcile %s on sales and purchases to the books for the period', v_code),
        format('Check every sales invoice shows what %s requires', v_name),
        format('Check purchase invoices before claiming back %s', v_code))
      || CASE WHEN (t->>'reverse_charge_b2b')::boolean THEN jsonb_build_array('Account for reverse-charge purchases from abroad') ELSE '[]'::jsonb END
      || jsonb_build_array(format('Submit the %s return', v_code), format('Pay any %s due and keep the payment proof', v_code));
    END IF;
    v_groups := v_groups || jsonb_build_object(
      'key', 'indirect_' || lower(replace(v_code, ' ', '_')), 'title', coalesce(nullif(split_part(t->>'name', ' (', 1), ''), v_code) || ' return',
      'detail', CASE WHEN v_rate IS NOT NULL THEN format('Standard rate %s%%', trim(to_char(v_rate, 'FM999990.##'))) END,
      'frequency', CASE WHEN t->>'kind' IN ('sales_tax', 'sales') AND v_country = 'US' THEN 'Set by each state' ELSE coalesce(initcap(left(v_freq, 1)) || substr(v_freq, 2), 'Check with the tax authority') END,
      'due', v_due, 'steps', v_steps);
  END LOOP;

  -- Income tax withheld from pay
  IF coalesce(p->'payroll'->>'income_tax', 'none') NOT IN ('none', '') THEN
    v_groups := v_groups || jsonb_build_object('key', 'payroll_income_tax', 'title', 'Income tax withheld from pay',
      'detail', p->'payroll'->>'income_tax', 'frequency', 'Every payroll', 'due', NULL,
      'steps', jsonb_build_array('Check each new joiner''s tax details before the first pay run',
        'Reconcile tax withheld to the payroll journal',
        'Report the pay run to the tax authority',
        'Pay the tax withheld by the deadline',
        'Keep payslips and the filing receipt'));
  END IF;

  -- Social security
  SELECT string_agg(s->>'name', '; ') INTO v_ss
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p->'payroll'->'social_security') = 'array' THEN p->'payroll'->'social_security' ELSE '[]'::jsonb END) s;
  IF v_ss IS NOT NULL THEN
    v_groups := v_groups || jsonb_build_object('key', 'social_security', 'title', 'Social security contributions',
      'detail', v_ss, 'frequency', 'Monthly', 'due', NULL,
      'steps', jsonb_build_array('Register new joiners and remove leavers',
        'Reconcile employee and employer contributions to payroll',
        'Submit the contribution return',
        'Pay the contributions and keep the receipt'));
  END IF;

  -- E-invoicing
  IF p->'einvoicing'->>'mandate' IN ('live', 'phased') THEN
    v_groups := v_groups || jsonb_build_object('key', 'einvoicing',
      'title', 'E-invoicing' || coalesce(' (' || nullif(split_part(p->'einvoicing'->>'system', ' (', 1), '') || ')', ''),
      'detail', CASE WHEN p->'einvoicing'->>'mandate' = 'phased' THEN 'Being phased in: check whether your business is in scope yet' ELSE 'In force' END,
      'frequency', 'Every invoice', 'due', NULL,
      'steps', jsonb_build_array('Check every invoice went through the e-invoicing system',
        'Fix and resend any rejected invoices',
        'Keep the cleared invoice records for the period'));
  END IF;

  -- Corporate income tax
  IF p->'corporate_tax' IS NOT NULL AND jsonb_typeof(p->'corporate_tax') = 'object' THEN
    v_groups := v_groups || jsonb_build_object('key', 'corporate_tax', 'title', 'Corporate income tax',
      'detail', CASE WHEN p->'corporate_tax'->>'rate' IS NOT NULL THEN 'Main rate ' || (p->'corporate_tax'->>'rate') || '%' END,
      'frequency', 'Yearly',
      'due', CASE WHEN c.fiscal_year_start IS NOT NULL THEN 'Tax year starts ' || to_char(to_date('2000-' || c.fiscal_year_start, 'YYYY-MM-DD'), 'FMDD Mon') END,
      'steps', jsonb_build_array('Close the books for the year',
        'Work out taxable profit from the accounts',
        'Pay any instalments due during the year',
        'File the corporate tax return',
        'Pay the balance and keep the receipt'));
  END IF;

  RETURN jsonb_build_object('country', v_country, 'country_name', v_name, 'verified', v_status = 'verified',
    'groups', v_groups,
    'countries', (SELECT jsonb_agg(jsonb_build_object('code', country, 'name', name) ORDER BY name) FROM accounting.country_packs));
END $$;

REVOKE ALL ON FUNCTION hr.tax_filing_checklist(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.tax_filing_checklist(uuid, text) TO authenticated;
