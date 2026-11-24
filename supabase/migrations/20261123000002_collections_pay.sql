-- 1102: Collections workspace, part 3: early-payment discounts on the public pay page, and one pay-all link
-- per customer statement. Same safety model as invoice links (953/960): the public page has no signed-in user,
-- every function needs the server key (einvoice.require_server), the gateway key never reaches the browser,
-- and money is only recorded after the company's own gateway says that exact payment was paid.

-- 1. The gateway a company has connected (same rules as public.paylink_context) --------------------
CREATE OR REPLACE FUNCTION accounting.paylink_gateway(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c commerce.card_connectors; v_secret TEXT; v_account BOOLEAN; v_reason TEXT;
BEGIN
  v_account := accounting.online_payments_on(p_tenant);
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = p_tenant AND is_active;
  IF FOUND AND c.secret_id IS NOT NULL THEN
    SELECT s.decrypted_secret INTO v_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id;
  END IF;
  v_reason := CASE
    WHEN c.tenant_id IS NULL THEN 'This company hasn’t connected a payment gateway yet.'
    WHEN c.provider = 'test' THEN 'This company is using the test simulator, which only works at the till.'
    WHEN v_secret IS NULL THEN 'This company’s payment gateway is missing its key.'
    WHEN NOT v_account THEN 'This company hasn’t chosen a bank account for online payments yet.'
    ELSE NULL END;
  RETURN jsonb_build_object('not_ready', v_reason,
    'gateway', CASE WHEN v_reason IS NULL THEN jsonb_build_object('provider', c.provider, 'partner', c.partner, 'mode', c.mode, 'config', c.config, 'secret', v_secret) END);
END $$;
REVOKE ALL ON FUNCTION accounting.paylink_gateway(UUID) FROM PUBLIC, anon, authenticated;

-- 2. Invoice pay link: show and charge the discounted amount while the discount window is open ------
CREATE OR REPLACE FUNCTION accounting.pay_link_info(p_token text)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
  SELECT json_build_object(
    'company', t.name,
    'invoice_number', i.invoice_number,
    'customer_name', i.customer_name,
    'invoice_date', i.invoice_date,
    'due_date', i.due_date,
    'currency', i.currency,
    'amount', i.amount,
    'subtotal', i.subtotal,
    'tax_amount', i.tax_amount,
    'seller_tax_number', coalesce(
      (SELECT s.tax_number FROM accounting.settings s WHERE s.tenant_id = l.tenant_id),
      (SELECT p.vat_number FROM einvoice.profiles p WHERE p.tenant_id = l.tenant_id LIMIT 1)),
    'customer_tax_number', (SELECT c.tax_number FROM accounting.customers c WHERE c.id = i.customer_id AND c.tenant_id = l.tenant_id),
    'balance', CASE WHEN i.status IN ('sent', 'partial') THEN greatest(i.amount - i.amount_paid - i.amount_credited, 0) ELSE 0 END,
    'early', accounting.early_pay_offer(i.id),
    'status', CASE
      WHEN i.status = 'void' THEN 'void'
      WHEN i.status = 'paid' OR i.amount - i.amount_paid - i.amount_credited <= 0 THEN 'paid'
      WHEN i.status IN ('sent', 'partial') THEN 'open'
      ELSE 'closed' END,
    'account_ready', EXISTS (
      SELECT 1 FROM accounting.settings s
      JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
      WHERE s.tenant_id = l.tenant_id AND a.is_cash AND a.is_active
    )
  )
  FROM accounting.payment_links l
  JOIN accounting.invoices i ON i.id = l.invoice_id AND i.tenant_id = l.tenant_id
  JOIN public.tenants t ON t.id = l.tenant_id
  WHERE p_token ~ '^[0-9a-f]{64}$' AND l.token = p_token;
$function$;

CREATE OR REPLACE FUNCTION public.paylink_context(p_key text, p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  link accounting.payment_links;
  inv accounting.invoices;
  g jsonb;
  v_balance NUMERIC;
  v_early jsonb;
BEGIN
  SELECT * INTO link FROM accounting.payment_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  PERFORM einvoice.require_server(p_key, NULL);

  SELECT * INTO inv FROM accounting.invoices WHERE id = link.invoice_id AND tenant_id = link.tenant_id;
  v_balance := CASE WHEN inv.status IN ('sent', 'partial') THEN greatest(inv.amount - inv.amount_paid - inv.amount_credited, 0) ELSE 0 END;
  -- Paid in full inside the discount window: charge the discounted amount; the rest is credited automatically (1100)
  v_early := accounting.early_pay_offer(inv.id);
  IF v_early IS NOT NULL THEN v_balance := (v_early->>'pay_amount')::numeric; END IF;
  g := accounting.paylink_gateway(link.tenant_id);

  RETURN jsonb_build_object(
    'tenant_id', link.tenant_id,
    'link_id', link.id,
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = link.tenant_id),
    'invoice_number', inv.invoice_number,
    'customer_name', inv.customer_name,
    'customer_email', inv.customer_email,
    'currency', upper(inv.currency),
    'balance', v_balance,
    'early', v_early,
    'status', CASE
      WHEN inv.status = 'void' THEN 'void'
      WHEN inv.status = 'paid' OR inv.amount - inv.amount_paid - inv.amount_credited <= 0 THEN 'paid'
      WHEN inv.status IN ('sent', 'partial') THEN 'open'
      ELSE 'closed' END,
    'not_ready', g->>'not_ready',
    'gateway', g->'gateway'
  );
END;
$function$;

-- 3. Pay-all statement payments ------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS accounting.statement_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  link_id UUID NOT NULL REFERENCES accounting.statement_links(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  session_id TEXT NOT NULL UNIQUE,
  provider TEXT NOT NULL,
  mode TEXT,
  amount NUMERIC(18,2) NOT NULL CHECK (amount > 0),
  currency TEXT NOT NULL,
  items JSONB NOT NULL CHECK (jsonb_typeof(items) = 'array'),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'paid', 'review')),
  payment_ids UUID[] NOT NULL DEFAULT '{}',
  pay_url TEXT,
  reference TEXT,
  note TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  paid_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_statement_payments_link ON accounting.statement_payments (link_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_statement_payments_tenant ON accounting.statement_payments (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_statement_payments_customer ON accounting.statement_payments (customer_id);
ALTER TABLE accounting.statement_payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON accounting.statement_payments;
CREATE POLICY tenant_rows ON accounting.statement_payments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
REVOKE ALL ON accounting.statement_payments FROM PUBLIC, anon;
GRANT SELECT ON accounting.statement_payments TO authenticated;

-- What the customer can pay in one go: undisputed open invoices in the currency they owe most in.
-- Invoices in other currencies keep their own pay links.
CREATE OR REPLACE FUNCTION public.statement_link_context(p_key text, p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  link accounting.statement_links;
  cu accounting.customers;
  v_cur TEXT;
  g jsonb;
  v_items jsonb;
  v_other jsonb;
  v_disputed NUMERIC;
  v_total NUMERIC;
BEGIN
  SELECT * INTO link FROM accounting.statement_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO cu FROM accounting.customers WHERE id = link.customer_id;

  SELECT x.currency INTO v_cur FROM accounting.coll_open_items(link.tenant_id) x
    WHERE x.customer_id = link.customer_id AND NOT x.disputed GROUP BY x.currency ORDER BY sum(x.base_balance) DESC LIMIT 1;
  v_cur := coalesce(v_cur, accounting.base_currency(link.tenant_id));

  SELECT coalesce(jsonb_agg(jsonb_build_object('invoice_id', x.invoice_id, 'invoice_number', x.invoice_number, 'invoice_date', x.invoice_date,
      'due_date', x.due_date, 'days', x.days, 'balance', x.balance,
      'pay_amount', coalesce((accounting.early_pay_offer(x.invoice_id)->>'pay_amount')::numeric, x.balance),
      'discount', coalesce((accounting.early_pay_offer(x.invoice_id)->>'discount')::numeric, 0),
      'pay_by', accounting.early_pay_offer(x.invoice_id)->>'pay_by') ORDER BY x.due_date, x.invoice_number), '[]'::jsonb)
    INTO v_items
    FROM accounting.coll_open_items(link.tenant_id) x WHERE x.customer_id = link.customer_id AND NOT x.disputed AND x.currency = v_cur;
  SELECT coalesce(jsonb_agg(jsonb_build_object('invoice_number', x.invoice_number, 'currency', x.currency, 'balance', x.balance,
      'due_date', x.due_date, 'pay_token', accounting.pay_token(link.tenant_id, x.invoice_id)) ORDER BY x.due_date), '[]'::jsonb)
    INTO v_other
    FROM accounting.coll_open_items(link.tenant_id) x WHERE x.customer_id = link.customer_id AND NOT x.disputed AND x.currency <> v_cur;
  SELECT coalesce(sum(x.balance), 0) INTO v_disputed FROM accounting.coll_open_items(link.tenant_id) x
    WHERE x.customer_id = link.customer_id AND x.disputed;
  SELECT coalesce(sum((e->>'pay_amount')::numeric), 0) INTO v_total FROM jsonb_array_elements(v_items) e;
  g := accounting.paylink_gateway(link.tenant_id);

  RETURN jsonb_build_object(
    'tenant_id', link.tenant_id, 'link_id', link.id,
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = link.tenant_id),
    'customer_name', cu.name, 'customer_email', cu.email,
    'currency', upper(v_cur), 'items', v_items, 'other_items', v_other, 'disputed', v_disputed,
    'total', v_total,
    'discount_total', (SELECT coalesce(sum((e->>'discount')::numeric), 0) FROM jsonb_array_elements(v_items) e),
    'status', CASE WHEN v_total > 0 THEN 'open' ELSE 'paid' END,
    'not_ready', g->>'not_ready', 'gateway', g->'gateway');
END $$;

CREATE OR REPLACE FUNCTION public.statement_link_started(p_key text, p_token text, p_provider text, p_mode text, p_ref text,
  p_amount numeric, p_currency text, p_pay_url text, p_items jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE link accounting.statement_links; v_id UUID; e jsonb; v_sum NUMERIC := 0; inv accounting.invoices;
BEGIN
  SELECT * INTO link FROM accounting.statement_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This payment link is not available'; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_ref, '') = '' OR length(p_ref) > 200 THEN RAISE EXCEPTION 'The gateway gave no payment reference'; END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 OR jsonb_array_length(p_items) > 200 THEN RAISE EXCEPTION 'Nothing to pay'; END IF;
  FOR e IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    SELECT * INTO inv FROM accounting.invoices WHERE id = (e->>'invoice_id')::uuid AND tenant_id = link.tenant_id AND customer_id = link.customer_id;
    IF NOT FOUND OR inv.status NOT IN ('sent', 'partial') OR upper(inv.currency) <> upper(p_currency)
       OR (e->>'amount')::numeric <= 0 OR (e->>'amount')::numeric > inv.amount - inv.amount_paid - inv.amount_credited THEN
      RAISE EXCEPTION 'The invoices changed. Please reload the page.';
    END IF;
    v_sum := v_sum + round((e->>'amount')::numeric, 2);
  END LOOP;
  IF v_sum <> round(p_amount, 2) THEN RAISE EXCEPTION 'The amounts do not add up. Please reload the page.'; END IF;
  INSERT INTO accounting.statement_payments (tenant_id, link_id, customer_id, session_id, provider, mode, amount, currency, items, pay_url)
  VALUES (link.tenant_id, link.id, link.customer_id, left(p_provider, 30) || ':' || p_ref, left(p_provider, 30), p_mode, round(p_amount, 2),
          upper(p_currency), p_items, left(p_pay_url, 1000))
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION public.statement_link_pending(p_key text, p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE link accounting.statement_links;
BEGIN
  SELECT * INTO link FROM accounting.statement_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RETURN '[]'::jsonb; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('session', s.session_id, 'provider', s.provider, 'amount', s.amount, 'currency', s.currency)
                                    ORDER BY s.created_at DESC)
    FROM (SELECT * FROM accounting.statement_payments WHERE link_id = link.id AND status = 'open' AND created_at > now() - interval '7 days'
          ORDER BY created_at DESC LIMIT 5) s), '[]'::jsonb);
END $$;

-- The gateway said paid: record one payment per invoice, all or nothing
CREATE OR REPLACE FUNCTION public.statement_link_paid(p_key text, p_token text, p_session text, p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  link accounting.statement_links;
  sp accounting.statement_payments;
  inv accounting.invoices;
  e jsonb;
  account UUID;
  rate NUMERIC;
  acting_user UUID;
  old_claims TEXT := current_setting('request.jwt.claims', true);
  old_sub TEXT := current_setting('request.jwt.claim.sub', true);
  v_amount NUMERIC;
  v_left NUMERIC := 0;
  v_ids UUID[] := '{}';
  v_ref TEXT := left(nullif(trim(coalesce(p_reference, '')), ''), 120);
  problem TEXT;
BEGIN
  SELECT * INTO link FROM accounting.statement_links WHERE p_token ~ '^[0-9a-f]{64}$' AND token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This payment link is not available'; END IF;
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO sp FROM accounting.statement_payments WHERE session_id = p_session AND link_id = link.id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  IF sp.status <> 'open' THEN RETURN jsonb_build_object('status', sp.status); END IF;

  SELECT s.online_payment_account_id INTO account FROM accounting.settings s
    JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
    WHERE s.tenant_id = sp.tenant_id AND a.is_cash AND a.is_active;
  SELECT m.user_id INTO acting_user FROM public.tenant_members m
    WHERE m.tenant_id = sp.tenant_id AND m.user_id = link.created_by AND m.role <> 'viewer';
  IF acting_user IS NULL THEN
    SELECT m.user_id INTO acting_user FROM public.tenant_members m
      WHERE m.tenant_id = sp.tenant_id AND m.role IN ('owner', 'admin') ORDER BY (m.role = 'owner') DESC, m.created_at LIMIT 1;
  END IF;

  IF account IS NULL THEN
    problem := 'No account is chosen for card payments, so this pay-all payment could not be recorded. Record it by hand.';
  ELSIF acting_user IS NULL THEN
    problem := 'Nobody in the company could record this pay-all payment. Record it by hand.';
  ELSE
    PERFORM set_config('request.jwt.claims', json_build_object('sub', acting_user, 'role', 'authenticated', 'email', 'Online card payment')::text, true);
    PERFORM set_config('request.jwt.claim.sub', acting_user::text, true);
    BEGIN
      FOR e IN SELECT * FROM jsonb_array_elements(sp.items) LOOP
        SELECT * INTO inv FROM accounting.invoices WHERE id = (e->>'invoice_id')::uuid AND tenant_id = sp.tenant_id FOR UPDATE;
        v_amount := CASE WHEN inv.status IN ('sent', 'partial') THEN least(round((e->>'amount')::numeric, 2), inv.amount - inv.amount_paid - inv.amount_credited) ELSE 0 END;
        v_left := v_left + round((e->>'amount')::numeric, 2) - greatest(v_amount, 0);
        CONTINUE WHEN v_amount <= 0;
        IF inv.currency = accounting.base_currency(sp.tenant_id) THEN
          rate := 1;
        ELSE
          SELECT r.rate INTO rate FROM accounting.exchange_rates r
            WHERE r.tenant_id = sp.tenant_id AND r.currency = inv.currency AND r.rate_date <= current_date ORDER BY r.rate_date DESC LIMIT 1;
          rate := coalesce(rate, inv.exchange_rate);
        END IF;
        v_ids := v_ids || accounting.record_payment(sp.tenant_id, inv.id, NULL, account, current_date, v_amount,
          'Card payment (statement)' || coalesce(' ' || v_ref, ''), rate);
      END LOOP;
    EXCEPTION WHEN raise_exception THEN
      problem := 'This pay-all payment could not be recorded: ' || SQLERRM || '. Record it by hand.';
      v_ids := '{}';
    END;
    PERFORM set_config('request.jwt.claims', coalesce(old_claims, ''), true);
    PERFORM set_config('request.jwt.claim.sub', coalesce(old_sub, ''), true);
  END IF;

  IF problem IS NULL AND v_left > 0.01 THEN
    problem := format('%s %s of this payment was for invoices already settled. Refund it or keep it as credit.', sp.currency, v_left);
  END IF;
  UPDATE accounting.statement_payments
    SET status = CASE WHEN problem IS NULL THEN 'paid' ELSE 'review' END, payment_ids = v_ids, reference = v_ref,
        note = left(problem, 500), paid_at = now()
    WHERE id = sp.id;
  IF cardinality(v_ids) > 0 THEN
    INSERT INTO accounting.followup_notes (tenant_id, customer_id, level_name, note, action, created_by_email)
    VALUES (sp.tenant_id, sp.customer_id, 'Paid online', format('Paid %s %s online from their statement link.', sp.currency, sp.amount), 'note', 'Get-ly');
  END IF;
  RETURN jsonb_build_object('status', CASE WHEN problem IS NULL THEN 'paid' ELSE 'review' END, 'payments', cardinality(v_ids));
END $$;

-- Pay-all payments for the Collections results tab (members)
CREATE OR REPLACE FUNCTION accounting.statement_payments_list(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.ar_is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'customer', c.name, 'amount', s.amount, 'currency', s.currency,
      'status', s.status, 'note', s.note, 'created_at', s.created_at, 'paid_at', s.paid_at, 'invoices', jsonb_array_length(s.items)) ORDER BY s.created_at DESC)
    FROM (SELECT * FROM accounting.statement_payments WHERE tenant_id = p_tenant AND status <> 'open' ORDER BY created_at DESC LIMIT 30) s
    JOIN accounting.customers c ON c.id = s.customer_id), '[]'::jsonb);
END $$;

REVOKE ALL ON FUNCTION public.statement_link_context(text, text), public.statement_link_started(text, text, text, text, text, numeric, text, text, jsonb),
  public.statement_link_pending(text, text), public.statement_link_paid(text, text, text, text) FROM PUBLIC;
-- Same as the invoice pay link functions: callable without sign-in, but useless without the server key
GRANT EXECUTE ON FUNCTION public.statement_link_context(text, text), public.statement_link_started(text, text, text, text, text, numeric, text, text, jsonb),
  public.statement_link_pending(text, text), public.statement_link_paid(text, text, text, text) TO anon, authenticated;
REVOKE ALL ON FUNCTION accounting.statement_payments_list(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.statement_payments_list(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
