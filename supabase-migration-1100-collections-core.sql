-- 1100: Collections workspace, part 1: credit terms, early-payment discounts, promises to pay, credit hold.
-- Builds on what is already there, nothing is duplicated:
--   * customers.credit_limit (165/445) stays the credit limit; planning.credit_review (165) still flags orders.
--   * accounting.followup_notes (041) stays the one chase log; it gains an "action" so calls, emails,
--     WhatsApp, statements and promises all show in the same Follow-ups history.
--   * Discounts are booked with accounting.issue_credit (the normal credit note path), so the ledger,
--     tax and statements need no change.
-- Rules only, no AI.

-- 1. Company defaults -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS accounting.collection_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  hold_enabled BOOLEAN NOT NULL DEFAULT false,
  hold_days INT NOT NULL DEFAULT 60 CHECK (hold_days BETWEEN 1 AND 3650),
  block_over_limit BOOLEAN NOT NULL DEFAULT false,
  default_terms_days INT CHECK (default_terms_days BETWEEN 0 AND 365),
  discount_pct NUMERIC(5,2) CHECK (discount_pct > 0 AND discount_pct <= 20),
  discount_days INT CHECK (discount_days BETWEEN 1 AND 90),
  promise_grace_days INT NOT NULL DEFAULT 1 CHECK (promise_grace_days BETWEEN 0 AND 30),
  promise_email BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((discount_pct IS NULL) = (discount_days IS NULL))
);

-- 2. Per-customer terms (blank = use the company default) ------------------------------------------
CREATE TABLE IF NOT EXISTS accounting.customer_credit_terms (
  customer_id UUID PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  terms_days INT CHECK (terms_days BETWEEN 0 AND 365),
  discount_pct NUMERIC(5,2) CHECK (discount_pct >= 0 AND discount_pct <= 20),   -- 0 = never a discount for this customer
  discount_days INT CHECK (discount_days BETWEEN 1 AND 90),
  hold_days INT CHECK (hold_days BETWEEN 1 AND 3650),
  hold_released_until DATE,
  hold_release_note TEXT CHECK (length(hold_release_note) <= 500),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_customer_credit_terms_tenant ON accounting.customer_credit_terms (tenant_id);

-- 3. Early-payment terms fixed on each invoice when it is sent -------------------------------------
CREATE TABLE IF NOT EXISTS accounting.invoice_early_pay (
  invoice_id UUID PRIMARY KEY REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  discount_pct NUMERIC(5,2) NOT NULL CHECK (discount_pct > 0 AND discount_pct <= 20),
  discount_days INT NOT NULL,
  pay_by DATE NOT NULL,
  discount NUMERIC(18,2) NOT NULL CHECK (discount > 0),
  credit_note_id UUID REFERENCES accounting.credit_notes(id) ON DELETE SET NULL,
  applied_at TIMESTAMPTZ,
  problem TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_invoice_early_pay_tenant ON accounting.invoice_early_pay (tenant_id, pay_by);
CREATE INDEX IF NOT EXISTS idx_invoice_early_pay_credit ON accounting.invoice_early_pay (credit_note_id);

-- 4. Promises to pay ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS accounting.payment_promises (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  promised_date DATE NOT NULL,
  amount NUMERIC(18,2) NOT NULL CHECK (amount > 0 AND amount < 1e12),
  note TEXT CHECK (length(note) <= 1000),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'kept', 'broken', 'cancelled')),
  received NUMERIC(18,2) NOT NULL DEFAULT 0,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_by_email TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  resolved_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_payment_promises_tenant ON accounting.payment_promises (tenant_id, status, promised_date);
CREATE INDEX IF NOT EXISTS idx_payment_promises_customer ON accounting.payment_promises (customer_id, created_at DESC);

-- 5. The chase log gains what kind of step it was -------------------------------------------------
ALTER TABLE accounting.followup_notes ADD COLUMN IF NOT EXISTS action TEXT NOT NULL DEFAULT 'follow_up';
ALTER TABLE accounting.followup_notes DROP CONSTRAINT IF EXISTS followup_notes_action_check;
ALTER TABLE accounting.followup_notes ADD CONSTRAINT followup_notes_action_check
  CHECK (action IN ('follow_up', 'call', 'email', 'whatsapp', 'statement', 'visit', 'note', 'promise', 'promise_kept',
                    'promise_broken', 'hold_released', 'order_held'));
ALTER TABLE accounting.followup_notes ADD COLUMN IF NOT EXISTS promise_id UUID REFERENCES accounting.payment_promises(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_followup_notes_customer_created ON accounting.followup_notes (customer_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_followup_notes_promise ON accounting.followup_notes (promise_id);

-- RLS: members read their own company's rows; every write goes through the functions below
ALTER TABLE accounting.collection_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.customer_credit_terms ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.invoice_early_pay ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.payment_promises ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['collection_settings', 'customer_credit_terms', 'invoice_early_pay', 'payment_promises'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON accounting.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON accounting.%I FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON accounting.%I TO authenticated', t);
  END LOOP;
END $$;

-- 6. The terms that apply to one customer ---------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.coll_terms(p_tenant UUID, p_customer UUID)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT jsonb_build_object(
    'terms_days', coalesce(t.terms_days, s.default_terms_days),
    'discount_pct', CASE WHEN t.discount_pct = 0 THEN NULL WHEN t.discount_pct IS NOT NULL AND t.discount_days IS NOT NULL THEN t.discount_pct ELSE s.discount_pct END,
    'discount_days', CASE WHEN t.discount_pct = 0 THEN NULL WHEN t.discount_pct IS NOT NULL AND t.discount_days IS NOT NULL THEN t.discount_days ELSE s.discount_days END,
    'hold_enabled', coalesce(s.hold_enabled, false),
    'hold_days', coalesce(t.hold_days, s.hold_days, 60),
    'block_over_limit', coalesce(s.block_over_limit, false),
    'hold_released_until', t.hold_released_until,
    'own_terms', t.customer_id IS NOT NULL)
  FROM (SELECT 1) one
  LEFT JOIN accounting.collection_settings s ON s.tenant_id = p_tenant
  LEFT JOIN accounting.customer_credit_terms t ON t.customer_id = p_customer AND t.tenant_id = p_tenant
$$;

-- What an invoice could be settled for today with its early-payment discount (NULL = no discount today)
CREATE OR REPLACE FUNCTION accounting.early_pay_offer(p_invoice UUID)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT jsonb_build_object(
    'discount_pct', e.discount_pct, 'pay_by', e.pay_by, 'discount', least(e.discount, i.amount - i.amount_paid - i.amount_credited),
    'balance', i.amount - i.amount_paid - i.amount_credited,
    'pay_amount', round(i.amount - i.amount_paid - i.amount_credited - e.discount, 2),
    'currency', i.currency)
  FROM accounting.invoice_early_pay e
  JOIN accounting.invoices i ON i.id = e.invoice_id
  WHERE e.invoice_id = p_invoice AND e.applied_at IS NULL AND current_date <= e.pay_by
    AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > e.discount
$$;

-- The discount terms for the invoice page (also shows a discount already taken or a window that has passed)
CREATE OR REPLACE FUNCTION accounting.early_pay_for_invoice(p_tenant UUID, p_invoice UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE e accounting.invoice_early_pay;
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO e FROM accounting.invoice_early_pay WHERE invoice_id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('discount_pct', e.discount_pct, 'discount_days', e.discount_days, 'pay_by', e.pay_by,
    'discount', e.discount, 'applied_at', e.applied_at, 'problem', e.problem,
    'credit_number', (SELECT c.credit_number FROM accounting.credit_notes c WHERE c.id = e.credit_note_id),
    'offer', accounting.early_pay_offer(p_invoice));
END $$;

-- 7. Invoices: due date from payment terms, discount terms fixed when sent, discount taken when paid in time
CREATE OR REPLACE FUNCTION accounting.coll_invoice_terms()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t jsonb;
BEGIN
  IF NEW.due_date IS NULL AND NEW.customer_id IS NOT NULL THEN
    t := accounting.coll_terms(NEW.tenant_id, NEW.customer_id);
    IF (t->>'terms_days') IS NOT NULL THEN
      NEW.due_date := coalesce(NEW.invoice_date, current_date) + (t->>'terms_days')::int;
    END IF;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS b_coll_payment_terms ON accounting.invoices;
CREATE TRIGGER b_coll_payment_terms BEFORE INSERT ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION accounting.coll_invoice_terms();

CREATE OR REPLACE FUNCTION accounting.coll_invoice_early_pay()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  t jsonb;
  e accounting.invoice_early_pay;
  v_last DATE;
  v_left NUMERIC;
  v_credit UUID;
BEGIN
  -- Sent for the first time: fix the discount terms on the invoice
  IF OLD.status = 'draft' AND NEW.status IN ('sent', 'partial', 'paid') AND NEW.customer_id IS NOT NULL THEN
    t := accounting.coll_terms(NEW.tenant_id, NEW.customer_id);
    IF (t->>'discount_pct') IS NOT NULL AND round(NEW.amount * (t->>'discount_pct')::numeric / 100, 2) > 0 THEN
      INSERT INTO accounting.invoice_early_pay (invoice_id, tenant_id, discount_pct, discount_days, pay_by, discount)
      VALUES (NEW.id, NEW.tenant_id, (t->>'discount_pct')::numeric, (t->>'discount_days')::int,
              coalesce(NEW.invoice_date, current_date) + (t->>'discount_days')::int,
              round(NEW.amount * (t->>'discount_pct')::numeric / 100, 2))
      ON CONFLICT (invoice_id) DO NOTHING;
    END IF;
    RETURN NULL;
  END IF;

  -- A payment came in: if what is left is no more than the discount and it was paid in time, credit the rest
  IF NEW.status = 'partial' AND NEW.amount_paid > OLD.amount_paid THEN
    SELECT * INTO e FROM accounting.invoice_early_pay WHERE invoice_id = NEW.id AND applied_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT max(payment_date) INTO v_last FROM accounting.payments WHERE invoice_id = NEW.id AND voided_at IS NULL AND NOT coalesce(is_write_off, false);
    v_left := NEW.amount - NEW.amount_paid - NEW.amount_credited;
    IF v_last IS NULL OR v_last > e.pay_by OR v_left <= 0 OR v_left > e.discount + 0.01 THEN RETURN NULL; END IF;
    UPDATE accounting.invoice_early_pay SET applied_at = now() WHERE invoice_id = NEW.id;
    BEGIN
      v_credit := accounting.issue_credit(NEW.tenant_id, NEW, v_last, v_left,
        format('Early payment discount %s%% (paid by %s)', trim(to_char(e.discount_pct, 'FM990.##')), to_char(e.pay_by, 'DD Mon YYYY')), NULL);
      UPDATE accounting.invoice_early_pay SET credit_note_id = v_credit, problem = NULL WHERE invoice_id = NEW.id;
    EXCEPTION WHEN others THEN
      UPDATE accounting.invoice_early_pay SET applied_at = NULL, problem = left('The discount could not be booked: ' || SQLERRM, 300)
        WHERE invoice_id = NEW.id;
    END;
  END IF;
  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS zz_coll_early_pay ON accounting.invoices;
CREATE TRIGGER zz_coll_early_pay AFTER UPDATE ON accounting.invoices
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status OR NEW.amount_paid IS DISTINCT FROM OLD.amount_paid)
  EXECUTE FUNCTION accounting.coll_invoice_early_pay();

-- 8. Credit hold ----------------------------------------------------------------------------------
-- Why a new sales order for this customer must wait (NULL = it can go ahead)
CREATE OR REPLACE FUNCTION accounting.coll_hold_reason(p_tenant UUID, p_customer UUID, p_new_total NUMERIC DEFAULT 0)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  t jsonb := accounting.coll_terms(p_tenant, p_customer);
  v_name TEXT;
  v_limit NUMERIC;
  v_worst RECORD;
  v_owed NUMERIC;
  v_orders NUMERIC;
BEGIN
  IF p_customer IS NULL THEN RETURN NULL; END IF;
  IF (t->>'hold_released_until') IS NOT NULL AND (t->>'hold_released_until')::date >= current_date THEN RETURN NULL; END IF;
  SELECT name, credit_limit INTO v_name, v_limit FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant;

  IF (t->>'hold_enabled')::boolean THEN
    SELECT i.invoice_number, current_date - coalesce(i.due_date, i.invoice_date) AS days INTO v_worst
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.customer_id = p_customer AND i.status IN ('sent', 'partial')
      AND i.base_amount - i.base_settled > 0
      AND NOT EXISTS (SELECT 1 FROM accounting.invoice_disputes d WHERE d.invoice_id = i.id AND d.status IN ('open', 'investigating'))
    ORDER BY coalesce(i.due_date, i.invoice_date) LIMIT 1;
    IF FOUND AND v_worst.days > (t->>'hold_days')::int THEN
      RETURN format('%s is on credit hold: invoice %s is %s days overdue (hold starts after %s days).',
        coalesce(v_name, 'This customer'), v_worst.invoice_number, v_worst.days, t->>'hold_days');
    END IF;
  END IF;

  IF (t->>'block_over_limit')::boolean AND v_limit IS NOT NULL THEN
    SELECT coalesce(sum(i.base_amount - i.base_settled), 0) INTO v_owed FROM accounting.invoices i
      WHERE i.tenant_id = p_tenant AND i.customer_id = p_customer AND i.status IN ('sent', 'partial');
    SELECT coalesce(sum(o.total), 0) INTO v_orders FROM revenue.orders o
      WHERE o.tenant_id = p_tenant AND o.customer_id = p_customer AND o.status = 'open' AND o.invoice_id IS NULL;
    IF v_owed + v_orders + coalesce(p_new_total, 0) > v_limit THEN
      RETURN format('%s would owe %s with this order, over their credit limit of %s.',
        coalesce(v_name, 'This customer'), to_char(v_owed + v_orders + coalesce(p_new_total, 0), 'FM999,999,999,990.00'),
        to_char(v_limit, 'FM999,999,999,990.00'));
    END IF;
  END IF;
  RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION accounting.coll_order_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_reason TEXT; v_terms INT;
BEGIN
  IF NEW.customer_id IS NULL THEN RETURN NEW; END IF;
  v_reason := accounting.coll_hold_reason(NEW.tenant_id, NEW.customer_id, NEW.total);
  IF v_reason IS NOT NULL THEN
    RAISE EXCEPTION '% Take payment first, or release the hold in Accounting > Collections.', v_reason;
  END IF;
  -- The customer's own payment terms carry onto the order (and so onto its invoice)
  SELECT terms_days INTO v_terms FROM accounting.customer_credit_terms WHERE customer_id = NEW.customer_id AND tenant_id = NEW.tenant_id;
  IF v_terms IS NOT NULL THEN NEW.due_days := v_terms; END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS b_coll_credit_hold ON revenue.orders;
CREATE TRIGGER b_coll_credit_hold BEFORE INSERT ON revenue.orders
  FOR EACH ROW EXECUTE FUNCTION accounting.coll_order_guard();

REVOKE ALL ON FUNCTION accounting.coll_terms(UUID, UUID), accounting.early_pay_offer(UUID),
  accounting.coll_invoice_terms(), accounting.coll_invoice_early_pay(), accounting.coll_order_guard(),
  accounting.coll_hold_reason(UUID, UUID, NUMERIC) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.early_pay_for_invoice(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.early_pay_for_invoice(UUID, UUID) TO authenticated;
