-- 5000: module 9 check (Projects, schema projects).
-- Needs 4903 (accounting.with_default_tax) applied first.
--
-- Bug: the four Projects invoice makers draft invoices with no VAT.
--   projects.invoice_milestone      (fixed price milestones)
--   projects.invoice_time           (time and materials hours)
--   projects.release_retention      (retention release on construction contracts)
--   projects.create_progress_claim  (progress claims, when the user leaves "tax rate" empty;
--                                    the "less retention" line never carried a rate at all)
-- A UAE company billing AED 10,000 of project work got an invoice of AED 10,000 with 0 VAT.
--
-- Fix: wrap each function's invoice lines in accounting.with_default_tax(tenant, lines), so a line
-- without a tax rate gets the company's default sales tax (shop default, else the only active
-- rate above 0, else nothing). In progress claims the retention line now takes the same rate as
-- the claim line (p_tax_rate), so a claim with an explicit rate is taxed on the net consistently.
-- Invoices stay drafts that a person reviews before sending.

DO $fix$
DECLARE
  fixes text[][] := ARRAY[
    ARRAY['projects.invoice_milestone(uuid,uuid,integer)',
          E'      jsonb_build_array(jsonb_build_object(''description'', left(p.name || '': '' || m.name, 500), ''quantity'', 1, ''unit_price'', m.amount)),\n',
          E'      accounting.with_default_tax(p_tenant, jsonb_build_array(jsonb_build_object(''description'', left(p.name || '': '' || m.name, 500), ''quantity'', 1, ''unit_price'', m.amount))),\n'],
    ARRAY['projects.invoice_time(uuid,uuid,date,date,text,integer)',
          E'accounting.base_currency(p_tenant), lines,\n      left(''Time on ''',
          E'accounting.base_currency(p_tenant), accounting.with_default_tax(p_tenant, lines),\n      left(''Time on '''],
    ARRAY['projects.release_retention(uuid,uuid,numeric,integer)',
          E'      jsonb_build_array(jsonb_build_object(''description'', left(p.name || '': release of retention'', 500), ''quantity'', 1, ''unit_price'', amt)),\n',
          E'      accounting.with_default_tax(p_tenant, jsonb_build_array(jsonb_build_object(''description'', left(p.name || '': release of retention'', 500), ''quantity'', 1, ''unit_price'', amt))),\n'],
    ARRAY['projects.create_progress_claim(uuid,uuid,date,jsonb,numeric,integer,uuid)',
          E'''quantity'', 1, ''unit_price'', -ret);',
          E'''quantity'', 1, ''unit_price'', -ret, ''tax_rate_id'', p_tax_rate);'],
    ARRAY['projects.create_progress_claim(uuid,uuid,date,jsonb,numeric,integer,uuid)',
          E'      lines, left(''Progress claim ''',
          E'      accounting.with_default_tax(p_tenant, lines), left(''Progress claim ''']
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
      RAISE EXCEPTION '5000: anchor % in % not found exactly once', i, fixes[i][1];
    END IF;
    EXECUTE replace(def, fixes[i][2], fixes[i][3]);
  END LOOP;
END
$fix$;
