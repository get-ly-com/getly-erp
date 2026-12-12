-- 5160: module 25 follow-up (Workforce, schema workforce).
-- Gap: workforce.bill_engagement builds contractor bill lines with no tax rate, so a VAT-registered agency
-- billing AED 4,000 gives a 4,000 bill with 0 input VAT, and the company cannot reclaim the 5%.
-- Fix: when the supplier record behind the contractor (accounting.vendors) has a tax number, the lines go
-- through accounting.with_default_tax (4903, live) and get the company's default rate. Individuals with no
-- tax number keep VAT-free bills, as before. The bill stays a draft a person reviews.

DO $fix$
DECLARE
  fn text := 'workforce.bill_engagement(uuid,uuid,date,numeric)';
  a text := E'  INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date,';
  b text := E'  -- A VAT-registered supplier (tax number on file) charges the company''s default VAT rate\n'
         || E'  IF nullif(btrim((SELECT v.tax_number FROM accounting.vendors v WHERE v.id = v_vendor AND v.tenant_id = p_tenant)), '''') IS NOT NULL THEN\n'
         || E'    v_lines := accounting.with_default_tax(p_tenant, v_lines);\n'
         || E'  END IF;\n\n'
         || E'  INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date,';
  def text;
BEGIN
  IF to_regprocedure('accounting.with_default_tax(uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION '5160: needs accounting.with_default_tax (migration 4903)';
  END IF;
  def := pg_get_functiondef(fn::regprocedure);
  IF strpos(def, 'charges the company''s default VAT rate') > 0 THEN
    RETURN; -- already fixed
  END IF;
  IF (length(def) - length(replace(def, a, ''))) / length(a) <> 1 THEN
    RAISE EXCEPTION '5160: anchor in % not found exactly once', fn;
  END IF;
  EXECUTE replace(def, a, b);
END
$fix$;
