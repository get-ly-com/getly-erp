-- 8617 Credit limit guard on invoices and order edits.
-- Before this, accounting.coll_hold_reason was only checked when a sales order was created
-- (revenue.orders b_coll_credit_hold, BEFORE INSERT). Invoices raised directly, and orders
-- edited to a bigger total, skipped the credit hold and the over-limit block.
--
-- Same rules, same release path (Accounting > Collections), now also at:
--   1. an invoice being issued: inserted as sent/partial, or moved from draft to sent/partial
--   2. an open order whose total goes up
-- Fully paid invoices (cash sales) are never blocked. Voiding, paying and editing a sent
-- invoice are not affected. System jobs with no signed-in user (recurring invoices, imports)
-- are not blocked, so a scheduled run never fails silently; they keep the old behaviour.

CREATE OR REPLACE FUNCTION accounting.coll_invoice_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_reason TEXT;
  v_amount NUMERIC;
BEGIN
  IF NEW.customer_id IS NULL OR auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF NEW.status NOT IN ('sent', 'partial') THEN RETURN NEW; END IF;
  -- Only when the invoice is being issued now; it is not yet counted in what the customer owes
  IF TG_OP = 'UPDATE' AND OLD.status NOT IN ('draft') THEN RETURN NEW; END IF;

  v_amount := coalesce(NEW.base_amount, 0) - coalesce(NEW.base_settled, 0);
  IF v_amount <= 0 THEN RETURN NEW; END IF;

  v_reason := accounting.coll_hold_reason(NEW.tenant_id, NEW.customer_id, v_amount);
  IF v_reason IS NOT NULL THEN
    RAISE EXCEPTION '% Take payment first, or release the hold in Accounting > Collections.',
      replace(v_reason, 'with this order', 'with this invoice')
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $function$;

DROP TRIGGER IF EXISTS b_coll_credit_hold ON accounting.invoices;
CREATE TRIGGER b_coll_credit_hold
  BEFORE INSERT OR UPDATE OF status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION accounting.coll_invoice_guard();

CREATE OR REPLACE FUNCTION accounting.coll_order_raise_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_reason TEXT;
BEGIN
  IF NEW.customer_id IS NULL OR auth.uid() IS NULL OR NEW.status <> 'open' OR NEW.invoice_id IS NOT NULL THEN
    RETURN NEW;
  END IF;
  IF coalesce(NEW.total, 0) <= coalesce(OLD.total, 0) AND NEW.customer_id IS NOT DISTINCT FROM OLD.customer_id THEN
    RETURN NEW;
  END IF;
  -- The old total is already counted in open orders for the same customer; only the increase is new.
  v_reason := accounting.coll_hold_reason(NEW.tenant_id, NEW.customer_id,
    CASE WHEN NEW.customer_id IS NOT DISTINCT FROM OLD.customer_id
      THEN coalesce(NEW.total, 0) - coalesce(OLD.total, 0) ELSE coalesce(NEW.total, 0) END);
  IF v_reason IS NOT NULL THEN
    RAISE EXCEPTION '% Take payment first, or release the hold in Accounting > Collections.', v_reason
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $function$;

DROP TRIGGER IF EXISTS b_coll_credit_raise ON revenue.orders;
CREATE TRIGGER b_coll_credit_raise
  BEFORE UPDATE OF total, customer_id ON revenue.orders
  FOR EACH ROW EXECUTE FUNCTION accounting.coll_order_raise_guard();

REVOKE ALL ON FUNCTION accounting.coll_invoice_guard() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.coll_order_raise_guard() FROM PUBLIC, anon, authenticated;
