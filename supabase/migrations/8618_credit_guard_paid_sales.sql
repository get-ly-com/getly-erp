-- 8618 Credit guard: let paid sales through.
-- 8617 checked an invoice the moment it became 'sent'. Till sales, shop orders and other
-- paid-at-once flows issue the invoice as sent and record the payment a moment later in the
-- same transaction, so a fully paid sale to a customer on hold or over the limit was refused.
-- The check now runs at the end of the transaction: if the invoice is still unpaid then,
-- it is a sale on account and the usual credit rules apply. Same message, same release path.

CREATE OR REPLACE FUNCTION accounting.coll_invoice_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_reason TEXT;
  v_status TEXT;
  v_open NUMERIC;
BEGIN
  IF NEW.customer_id IS NULL OR auth.uid() IS NULL THEN RETURN NULL; END IF;
  IF NEW.status NOT IN ('sent', 'partial') THEN RETURN NULL; END IF;
  -- Only when the invoice was issued in this transaction
  IF TG_OP = 'UPDATE' AND OLD.status NOT IN ('draft') THEN RETURN NULL; END IF;

  -- Read it as it stands now, after any payment taken with the sale
  SELECT status, coalesce(base_amount, 0) - coalesce(base_settled, 0) INTO v_status, v_open
    FROM accounting.invoices WHERE id = NEW.id;
  IF v_status IS NULL OR v_status NOT IN ('sent', 'partial') OR v_open <= 0 THEN RETURN NULL; END IF;

  -- The invoice is already counted in what the customer owes, so nothing is added on top
  v_reason := accounting.coll_hold_reason(NEW.tenant_id, NEW.customer_id, 0);
  IF v_reason IS NOT NULL THEN
    RAISE EXCEPTION '% Take payment first, or release the hold in Accounting > Collections.',
      replace(v_reason, 'with this order', 'with this invoice')
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NULL;
END $function$;

DROP TRIGGER IF EXISTS b_coll_credit_hold ON accounting.invoices;
CREATE CONSTRAINT TRIGGER b_coll_credit_hold
  AFTER INSERT OR UPDATE OF status ON accounting.invoices
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION accounting.coll_invoice_guard();

REVOKE ALL ON FUNCTION accounting.coll_invoice_guard() FROM PUBLIC, anon, authenticated;
