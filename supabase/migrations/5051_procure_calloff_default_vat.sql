-- 5051: module 14 follow-up (Procurement). Same gap as 5050, for blanket-order call-offs.
-- Bug: procure.create_calloff copies each blanket line's tax_rate_id onto the purchase order. A blanket
-- line saved without a rate gives a call-off PO, and the bill made from it, 0 input VAT.
-- Fix: pass the call-off lines through accounting.with_default_tax (4903, live): a line without a rate
-- gets the company's default (shop default, else the only active rate above 0, else unchanged).
-- Lines whose blanket line carries a rate keep it. The PO's bill stays a draft a person reviews.

DO $fix$
DECLARE
  fn text := 'procure.create_calloff(uuid,uuid,jsonb)';
  fixes text[][] := ARRAY[
    ARRAY[E'v_rate,\n    (SELECT jsonb_agg(jsonb_strip_nulls(',
          E'v_rate,\n    accounting.with_default_tax(p_tenant, (SELECT jsonb_agg(jsonb_strip_nulls('],
    ARRAY[E'      JOIN procure.blanket_lines l ON l.id = c.line_id),\n    ''Call-off on ''',
          E'      JOIN procure.blanket_lines l ON l.id = c.line_id)),\n    ''Call-off on ''']
  ];
  i int;
  def text;
BEGIN
  IF to_regprocedure('accounting.with_default_tax(uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION '5051: needs accounting.with_default_tax (migration 4903)';
  END IF;
  def := pg_get_functiondef(fn::regprocedure);
  IF strpos(def, fixes[1][2]) > 0 AND strpos(def, fixes[2][2]) > 0 THEN
    RETURN; -- already fixed
  END IF;
  FOR i IN 1 .. array_length(fixes, 1) LOOP
    IF (length(def) - length(replace(def, fixes[i][1], ''))) / length(fixes[i][1]) <> 1 THEN
      RAISE EXCEPTION '5051: anchor % in % not found exactly once', i, fn;
    END IF;
    def := replace(def, fixes[i][1], fixes[i][2]);
  END LOOP;
  EXECUTE def;
END
$fix$;
