-- 4903: modules 7-8 check (Field service, Scheduler).
-- Bug: invoices drafted from service work carry no tax. field.draft_invoice (completed jobs),
-- field.ro_invoice (repair orders) and scheduler.draft_invoice (bookings) build lines without
-- tax_rate_id, so a UAE company bills AED 360 of labour and parts with 0 VAT. On 2026-12-12
-- every such invoice in the database (4 field, 3 booking) had tax 0, in companies that have a
-- VAT rate. The shop only charged VAT because each product carries its own rate.
--
-- Fix: lines without a tax rate get the company's default sales tax:
--   1. the shop's default tax rate (commerce.settings.tax_rate_id), if set and active, else
--   2. the company's only active tax rate above 0, if it has exactly one, else
--   3. nothing (unchanged), so companies with several rates and no default see no change.
-- The invoices stay drafts that a person reviews before sending.
-- Left alone on purpose: clinic plan and studio invoices (healthcare and education are often
-- zero-rated or exempt) and the projects invoice makers (module 9, checked separately).

CREATE OR REPLACE FUNCTION accounting.default_sales_tax(p_tenant uuid)
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_rate uuid;
BEGIN
  SELECT r.id INTO v_rate
    FROM commerce.settings s
    JOIN accounting.tax_rates r ON r.id = s.tax_rate_id AND r.tenant_id = p_tenant AND r.is_active
    WHERE s.tenant_id = p_tenant;
  IF v_rate IS NOT NULL THEN
    RETURN v_rate;
  END IF;
  SELECT CASE WHEN count(*) = 1 THEN (array_agg(r.id))[1] END INTO v_rate
    FROM accounting.tax_rates r
    WHERE r.tenant_id = p_tenant AND r.is_active AND r.rate > 0;
  RETURN v_rate;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.with_default_tax(p_tenant uuid, p_lines jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_rate uuid := accounting.default_sales_tax(p_tenant);
BEGIN
  IF v_rate IS NULL OR p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN
    RETURN p_lines;
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(CASE WHEN nullif(x->>'tax_rate_id', '') IS NULL
                          THEN x || jsonb_build_object('tax_rate_id', v_rate) ELSE x END ORDER BY n)
      FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(x, n)), p_lines);
END;
$function$;

REVOKE ALL ON FUNCTION accounting.default_sales_tax(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.with_default_tax(uuid, jsonb) FROM PUBLIC, anon, authenticated;

DO $fix$
DECLARE
  fixes text[][] := ARRAY[
    ARRAY['field.draft_invoice(uuid)',
          E'  VALUES (j.tenant_id, cust, current_date + 14, 0, accounting.base_currency(j.tenant_id), lines,\n',
          E'  VALUES (j.tenant_id, cust, current_date + 14, 0, accounting.base_currency(j.tenant_id), accounting.with_default_tax(j.tenant_id, lines),\n'],
    ARRAY['field.ro_invoice(uuid,uuid)',
          E'  VALUES (p_tenant, cust, current_date + 14, 0, accounting.base_currency(p_tenant), lines,\n',
          E'  VALUES (p_tenant, cust, current_date + 14, 0, accounting.base_currency(p_tenant), accounting.with_default_tax(p_tenant, lines),\n'],
    ARRAY['scheduler.draft_invoice(uuid)',
          E'      jsonb_build_array(jsonb_build_object(''description'', left(svc.name || '' on '' || to_char(local_day, ''DD Mon YYYY''), 500),\n        ''quantity'', 1, ''unit_price'', svc.price)),\n',
          E'      accounting.with_default_tax(b.tenant_id, jsonb_build_array(jsonb_build_object(''description'', left(svc.name || '' on '' || to_char(local_day, ''DD Mon YYYY''), 500),\n        ''quantity'', 1, ''unit_price'', svc.price))),\n']
  ];
  i int;
  def text;
BEGIN
  FOR i IN 1 .. array_length(fixes, 1) LOOP
    def := pg_get_functiondef(fixes[i][1]::regprocedure);
    IF strpos(def, fixes[i][3]) > 0 THEN
      CONTINUE; -- already fixed
    END IF;
    IF (length(def) - length(replace(def, fixes[i][2], ''))) / length(fixes[i][2]) <> 1 THEN
      RAISE EXCEPTION '4903: anchor in % not found exactly once', fixes[i][1];
    END IF;
    EXECUTE replace(def, fixes[i][2], fixes[i][3]);
  END LOOP;
END
$fix$;
