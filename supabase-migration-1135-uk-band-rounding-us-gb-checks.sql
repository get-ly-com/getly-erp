-- 1135: UK PAYE band limits rounded as HMRC does, and the US and UK built-ins added to the official checks.
-- Official figures now carry their tax year: after it ends they are skipped and counted as 'expired'.
-- Checked 22 Nov 2026:
--   US  IRS Publication 15-T (2026), Annual Percentage Method, STANDARD withholding rate schedules (Form W-4 2020+,
--       Step 2 not checked, adjustment 8,600 single / 12,900 married filing jointly). The schedules are the 2026
--       brackets shifted by the standard deduction less the adjustment, so Get-ly's yearly calculation gives the same
--       amounts: monthly 5,000 single -> 418.33; 10,000 married -> 836.67; 20,000 single -> 4,008.67.
--   GB  HMRC PAYE (exact percentage method): free pay from the tax code (1257L -> 1,048.25 a month, K475 -> 396.58
--       added), taxable pay rounded down to the pound, tax rounded down to the penny, and each period's band limits
--       = yearly limit x periods / 12 ROUNDED UP to the pound (37,700 -> 3,142 a month; 125,140 -> 10,429). Get-ly
--       divided without rounding up, a few pence too high above the basic rate band (6,000 a month: 1,352.06 instead
--       of 1,352.00). Fixed in hr.uk_tax.

DO $do$
DECLARE d text := pg_get_functiondef('hr.uk_tax(text,numeric,jsonb,integer)'::regprocedure); n2 text;
BEGIN
  IF position('ceil((band->>''upto'')' IN d) = 0 THEN
    n2 := replace(d, $q$THEN (band->>'upto')::numeric / p_periods END;$q$, $q$THEN ceil((band->>'upto')::numeric / p_periods) END;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1135: uk_tax patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

CREATE OR REPLACE FUNCTION sysadmin.official_checks()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c record; got numeric; p jsonb; passed int := 0; expired int := 0; year_end date; fails jsonb := '[]'::jsonb;
BEGIN
  FOR c IN SELECT * FROM (VALUES
    ('NZ', 'weekly 180 (M code, incl. ACC)', 180::numeric, 22.05::numeric, 0.02::numeric, 'IRD IR340 2027'),
    ('NZ', 'weekly 995 (M code, incl. ACC)', 995, 170.53, 0.02, 'IRD IR340 2027'),
    ('NZ', 'weekly 2,995 (M code, incl. ACC)', 2995, 846.09, 0.02, 'IRD IR340 2027'),
    ('AU', 'weekly 1,134 scale 2', 1134, 181, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'weekly 2,899 scale 2', 2899, 768, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'weekly 3,653 scale 2', 3653, 1062, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'weekly 1,134 scale 1', 1134, 292, 0, 'ATO Schedule 1 sample data'),
    ('AU', 'monthly 3,066.33 scale 2', 3066.33, 286, 0, 'ATO Schedule 1 worked example'),
    ('ZA', 'yearly 150,180 under 65', 150180, 9212, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 300,981 under 65', 300981, 40827, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 300,981 age 65-74', 300981, 31062, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 300,981 age 75+', 300981, 27813, 1, 'SARS annual deduction tables 2027'),
    ('ZA', 'yearly 500,539 under 65', 500539, 98584, 1, 'SARS annual deduction tables 2027'),
    ('NL', 'monthly 1,665 with tax credit', 1665, 45.42, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('NL', 'monthly 4,167 with tax credit', 4167, 905.00, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('NL', 'monthly 4,167 without tax credit', 4167, 1506.42, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('NL', 'monthly 8,334 with tax credit', 8334, 3107.67, 0.15, 'Belastingdienst witte maandloon-tabel 2026'),
    ('IN', 'taxable 12,00,000 (rebate)', 1200000, 0, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 12,75,000', 1275000, 74100, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 14,25,000', 1425000, 97500, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 30,00,000', 3000000, 499200, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('IN', 'taxable 60,00,000 (surcharge)', 6000000, 1578720, 0, 'Income Tax Department calculator, tax year 2026-27'),
    ('PH', 'monthly 50,000', 50000, 5208.40, 0.10, 'BIR Annex E RR 11-2018'),
    ('PH', 'monthly 100,000', 100000, 16875.05, 0.10, 'BIR Annex E RR 11-2018'),
    ('PH', 'monthly 200,000', 200000, 43541.70, 0.10, 'BIR Annex E RR 11-2018'),
    ('MY', 'monthly 5,500, EPF 605, 3 children (category 3)', 5500, 110.00, 0.01, 'LHDN MTD specification 2026 example'),
    ('US', 'monthly 5,000 single', 5000, 418.33, 0.01, 'IRS Publication 15-T 2026 annual percentage method'),
    ('US', 'monthly 10,000 married', 10000, 836.67, 0.01, 'IRS Publication 15-T 2026 annual percentage method'),
    ('US', 'monthly 20,000 single', 20000, 4008.67, 0.01, 'IRS Publication 15-T 2026 annual percentage method'),
    ('GB', 'monthly 3,000 code 1257L', 3000, 390.20, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 6,000 code 1257L', 6000, 1352.00, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 12,000 code 1257L', 12000, 3778.10, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 3,000 code K475', 3000, 730.00, 0, 'HMRC PAYE month 1 (exact percentage method)'),
    ('GB', 'monthly 3,000 code BR', 3000, 600.00, 0, 'HMRC PAYE month 1 (exact percentage method)')
  ) v(country, label, amount, want, tol, src)
  LOOP
    -- Each official figure is for one tax year; once that year is over it no longer applies (load the new year's)
    year_end := CASE c.country WHEN 'NZ' THEN date '2027-03-31' WHEN 'AU' THEN date '2027-06-30' WHEN 'ZA' THEN date '2027-02-28'
         WHEN 'IN' THEN date '2027-03-31' WHEN 'GB' THEN date '2027-04-05' WHEN 'PH' THEN date '2099-12-31' ELSE date '2026-12-31' END;
    IF current_date > year_end THEN
      expired := expired + 1;
      CONTINUE;
    END IF;
    p := CASE WHEN c.country IN ('US', 'GB') THEN hr.rule_params_for(c.country) ELSE (SELECT params FROM hr.income_tax_tables WHERE country = c.country) END;
    got := CASE
      WHEN c.country = 'NZ' THEN
        round(((hr.generic_income_tax(p - 'social_caps', c.amount * 52)->>'tax')::numeric
               + least(c.amount * 52, 156641) * 1.75 / 100) / 52, 2)
      WHEN c.country = 'AU' AND c.label LIKE 'monthly%' THEN hr.ato_monthly(p->'ato_scale', c.amount)
      WHEN c.country = 'AU' AND c.label LIKE '%scale 1' THEN hr.ato_weekly(p #> '{options,0,patch,ato_scale}', c.amount)
      WHEN c.country = 'AU' THEN hr.ato_weekly(p->'ato_scale', c.amount)
      WHEN c.country = 'ZA' THEN round((hr.generic_income_tax(hr.apply_tax_options('ZA', p - 'social_caps',
          CASE WHEN c.label LIKE '%65-74' THEN '{"age":"65"}'::jsonb WHEN c.label LIKE '%75+' THEN '{"age":"75"}'::jsonb ELSE '{}'::jsonb END), c.amount)->>'tax')::numeric)
      WHEN c.country = 'NL' THEN round((hr.generic_income_tax(hr.apply_tax_options('NL', p,
          CASE WHEN c.label LIKE '%without%' THEN '{"no_tax_credit":true}'::jsonb ELSE '{}'::jsonb END), c.amount * 12)->>'tax')::numeric / 12, 2)
      WHEN c.country = 'IN' THEN (SELECT round((x->>'tax')::numeric + (x->>'surcharge')::numeric + (x->>'cess')::numeric)
          FROM (SELECT hr.generic_income_tax(p - 'social_caps', c.amount + 75000) x) q)
      WHEN c.country = 'PH' THEN round((hr.generic_income_tax(p - 'social_caps', c.amount * 12)->>'tax')::numeric / 12, 2)
      WHEN c.country = 'MY' THEN round((hr.generic_income_tax(hr.apply_tax_options('MY', p - 'social_caps', '{"children":3}')
          || '{"_social":{"EPF":7260}}'::jsonb, c.amount * 12)->>'tax')::numeric / 12, 2)
      -- US: the same sum hr.rule_calc does
      WHEN c.country = 'US' THEN round(hr.bracket_tax(p #> ARRAY['federal', CASE WHEN c.label LIKE '%married' THEN 'married' ELSE 'single' END, 'brackets'],
          greatest(c.amount * 12 - (p #>> ARRAY['federal', CASE WHEN c.label LIKE '%married' THEN 'married' ELSE 'single' END, 'standard_deduction'])::numeric, 0)) / 12, 2)
      WHEN c.country = 'GB' THEN (SELECT u.tax FROM hr.uk_tax(split_part(c.label, 'code ', 2), c.amount, p, 12) u)
    END;
    IF got IS NOT NULL AND abs(got - c.want) <= c.tol THEN passed := passed + 1;
    ELSE fails := fails || jsonb_build_object('report', 'official ' || c.country, 'check', format('%s: Get-ly %s, %s says %s', c.label, got, c.src, c.want)); END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'expired', expired, 'failures', fails);
END $$;
REVOKE ALL ON FUNCTION sysadmin.official_checks() FROM public, anon, authenticated;

DO $check$
DECLARE r jsonb := sysadmin.official_checks();
BEGIN
  IF NOT (r->>'ok')::boolean THEN RAISE EXCEPTION '1135: official checks fail: %', r->'failures'; END IF;
END
$check$;
