-- 8691: the books check's paid-amount rules now match how the books really work.
--  * Bills: amount_paid = payments + supplier credits (capped at the bill), so a supplier
--    credit applied to a bill is no longer flagged.
--  * Invoices: amount_paid is capped at what was owed (amount less credit notes), so an
--    overpayment is no longer flagged as a mismatch.
--    (A credit note after full payment lowers amount_paid, which the cap also covers.)
DO $m$
DECLARE v_def text; v_new text;
BEGIN
  v_def := pg_get_functiondef('core.integrity_report(uuid)'::regprocedure);
  v_new := replace(v_def,
    'AND abs(coalesce(i.amount_paid,0) - coalesce(p.total,0)) > 0.005) s;',
    'AND abs(coalesce(i.amount_paid,0) - least(coalesce(p.total,0), greatest(coalesce(i.amount,0) - coalesce(i.amount_credited,0), 0))) > 0.005) s;');
  v_new := replace(v_new,
    'AND abs(coalesce(b.amount_paid,0) - coalesce(p.total,0)) > 0.005) s;',
    'AND abs(coalesce(b.amount_paid,0) - least(coalesce(p.total,0) + coalesce((SELECT sum(vc.amount) FROM accounting.vendor_credits vc WHERE vc.bill_id = b.id AND vc.tenant_id = p_tenant AND vc.voided_at IS NULL), 0), coalesce(b.amount,0))) > 0.005) s;');
  IF v_new = v_def OR position('vendor_credits vc' IN v_new) = 0 OR position('amount_credited,0), 0)))' IN v_new) = 0 THEN
    RAISE EXCEPTION 'integrity_report changed shape; 8691 not applied';
  END IF;
  EXECUTE v_new;
END $m$;
