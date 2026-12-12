-- 5050: module 14 check (Procurement, schema procure).
-- Bug: purchase orders raised from an approved purchase request (procure.order_request) or from an
-- awarded request for quotes (procure.award_rfq) build their lines without tax_rate_id, so a UAE
-- VAT-registered company orders AED 1,000 of stock and the PO, and the bill made from it by
-- accounting.bill_purchase_order, carry 0 input VAT. On 2026-12-12 every bill linked to a PO in
-- the database (3) had tax 0.
--
-- Fix: lines without a tax rate get the company's default tax via accounting.with_default_tax
-- (from 4903: the shop default rate, else the only active rate above 0, else unchanged).
-- Lines that already carry a rate (e.g. from a supplier quote) are left alone. The bill stays a
-- draft that a person reviews, so a VAT-free supplier can still be corrected before posting.
-- Not changed: procure.create_calloff (blanket call-offs) builds lines inline; low traffic.

DO $fix$
DECLARE
  fixes text[][] := ARRAY[
    ARRAY['procure.order_request(uuid,uuid,uuid,date)',
          E'coalesce(p_expected, r.needed_by), NULL, NULL,\n    order_lines, ',
          E'coalesce(p_expected, r.needed_by), NULL, NULL,\n    accounting.with_default_tax(p_tenant, order_lines), '],
    ARRAY['procure.award_rfq(uuid,uuid,uuid,date)',
          E'r.needed_by), NULL, NULL, order_lines,\n',
          E'r.needed_by), NULL, NULL, accounting.with_default_tax(p_tenant, order_lines),\n']
  ];
  i int;
  def text;
BEGIN
  IF to_regprocedure('accounting.with_default_tax(uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION '5050: needs accounting.with_default_tax (migration 4903)';
  END IF;
  FOR i IN 1 .. array_length(fixes, 1) LOOP
    def := pg_get_functiondef(fixes[i][1]::regprocedure);
    IF strpos(def, fixes[i][3]) > 0 THEN
      CONTINUE; -- already fixed
    END IF;
    IF (length(def) - length(replace(def, fixes[i][2], ''))) / length(fixes[i][2]) <> 1 THEN
      RAISE EXCEPTION '5050: anchor in % not found exactly once', fixes[i][1];
    END IF;
    EXECUTE replace(def, fixes[i][2], fixes[i][3]);
  END LOOP;
END
$fix$;
