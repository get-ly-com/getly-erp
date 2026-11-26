-- 447: Payment receipts. Every payment received against an invoice gets a printable receipt with a stable number
-- (RCT-000001 per company, given the first time the receipt is opened or emailed), what is still owed after it,
-- and, when the invoice is tagged to a fund's cost center, "Donation to <fund>" with a thank-you line.
-- Emailing a receipt queues it; it goes out every 5 minutes through the same Resend connection as invoice
-- reminders (migration 062 / 326). Demo companies never send. Part payments (deposits) get their own receipt.

CREATE TABLE IF NOT EXISTS accounting.payment_receipts (
  payment_id uuid PRIMARY KEY REFERENCES accounting.payments(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE IF NOT EXISTS accounting.receipt_emails (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  payment_id uuid NOT NULL REFERENCES accounting.payments(id) ON DELETE CASCADE,
  to_address text NOT NULL,
  subject text NOT NULL,
  body text NOT NULL,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'sent', 'failed')),
  request_id bigint,
  error text,
  attempts int NOT NULL DEFAULT 0,
  requested_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  sent_at timestamptz
);
CREATE INDEX IF NOT EXISTS idx_receipt_emails_status ON accounting.receipt_emails (status) WHERE status IN ('queued', 'sending');
CREATE INDEX IF NOT EXISTS idx_receipt_emails_payment ON accounting.receipt_emails (payment_id, created_at DESC);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['payment_receipts', 'receipt_emails'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS members_read ON accounting.%I', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- Gives the payment its receipt number once; later calls return the same number.
CREATE OR REPLACE FUNCTION accounting.receipt_number(p_tenant uuid, p_payment uuid)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v text;
BEGIN
  SELECT number INTO v FROM accounting.payment_receipts WHERE payment_id = p_payment;
  IF v IS NOT NULL THEN RETURN v; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('receipt:' || p_tenant::text));
  SELECT number INTO v FROM accounting.payment_receipts WHERE payment_id = p_payment;
  IF v IS NOT NULL THEN RETURN v; END IF;
  v := 'RCT-' || lpad(((SELECT count(*) FROM accounting.payment_receipts WHERE tenant_id = p_tenant) + 1)::text, 6, '0');
  INSERT INTO accounting.payment_receipts (payment_id, tenant_id, number) VALUES (p_payment, p_tenant, v);
  RETURN v;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.payment_receipt(p_tenant uuid, p_payment uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE p record; i record; v_fund text; v_paid numeric; v_number text; v_customer record;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO p FROM accounting.payments WHERE id = p_payment AND tenant_id = p_tenant;
  IF p.id IS NULL OR p.invoice_id IS NULL THEN RAISE EXCEPTION 'This payment has no receipt'; END IF;
  IF p.is_write_off THEN RAISE EXCEPTION 'A write-off is not a payment, so it has no receipt'; END IF;
  SELECT * INTO i FROM accounting.invoices WHERE id = p.invoice_id;
  SELECT c.name, c.email, c.address, c.tax_number INTO v_customer FROM accounting.customers c WHERE c.id = i.customer_id;

  SELECT f.name INTO v_fund FROM accounting.funds f
  WHERE f.tenant_id = p_tenant AND f.cost_center_id IS NOT NULL AND (
    f.cost_center_id = i.cost_center_id
    OR f.cost_center_id::text IN (SELECT l->>'cost_center_id' FROM jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]'::jsonb END) l))
  ORDER BY (f.cost_center_id = i.cost_center_id) DESC NULLS LAST, f.name LIMIT 1;

  -- What was owed right after this payment: earlier and same-day-earlier payments count, later ones do not
  SELECT coalesce(sum(x.amount), 0) INTO v_paid FROM accounting.payments x
  WHERE x.invoice_id = p.invoice_id AND x.voided_at IS NULL
    AND (x.payment_date, x.created_at, x.id) <= (p.payment_date, p.created_at, p.id);

  v_number := CASE WHEN p.voided_at IS NULL THEN accounting.receipt_number(p_tenant, p.id)
                   ELSE (SELECT number FROM accounting.payment_receipts WHERE payment_id = p.id) END;

  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'number', v_number,
    'payment', jsonb_build_object('id', p.id, 'date', p.payment_date, 'amount', p.amount, 'reference', p.reference, 'voided', p.voided_at IS NOT NULL,
      'method', (SELECT a.name FROM accounting.accounts a WHERE a.id = p.account_id)),
    'invoice', jsonb_build_object('id', i.id, 'number', i.invoice_number, 'date', i.invoice_date, 'total', i.amount, 'currency', i.currency,
      'description', i.description,
      'balance_after', greatest(i.amount - v_paid - coalesce(i.amount_credited, 0), 0),
      'balance_now', greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0)),
    'customer', jsonb_build_object('name', coalesce(v_customer.name, i.customer_name), 'email', coalesce(nullif(v_customer.email, ''), i.customer_email),
      'address', v_customer.address, 'tax_number', v_customer.tax_number),
    'fund', v_fund,
    'email_ready', accounting.email_connected() AND NOT coalesce(demo.is_demo_tenant(p_tenant), false),
    'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('to', e.to_address, 'status', e.status, 'error', e.error, 'at', coalesce(e.sent_at, e.created_at)) ORDER BY e.created_at DESC)
      FROM accounting.receipt_emails e WHERE e.payment_id = p.id), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.payment_receipt_email(p_tenant uuid, p_payment uuid, p_to text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r jsonb; v_to text; v_cur text; v_body text; v_amount text; v_owed text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN RAISE EXCEPTION 'Demo companies do not send emails'; END IF;
  IF NOT accounting.email_connected() THEN RAISE EXCEPTION 'Email is not connected yet, so receipts cannot be sent. Print the receipt instead.'; END IF;
  r := accounting.payment_receipt(p_tenant, p_payment);
  IF (r->'payment'->>'voided')::boolean THEN RAISE EXCEPTION 'This payment was voided, so its receipt cannot be sent'; END IF;
  v_to := lower(btrim(coalesce(nullif(p_to, ''), r->'customer'->>'email', '')));
  IF v_to !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Add an email address for this customer first'; END IF;
  IF (SELECT count(*) FROM accounting.receipt_emails WHERE payment_id = p_payment AND created_at > now() - interval '10 minutes') >= 3 THEN
    RAISE EXCEPTION 'This receipt was just sent. Try again in a few minutes.';
  END IF;

  v_cur := coalesce(r->'invoice'->>'currency', '');
  v_amount := btrim(v_cur || ' ' || to_char((r->'payment'->>'amount')::numeric, 'FM999G999G999G990D00'));
  v_owed := btrim(v_cur || ' ' || to_char((r->'invoice'->>'balance_after')::numeric, 'FM999G999G999G990D00'));
  v_body := format(E'Dear %s,\n\n%s\n\nReceipt: %s\nDate: %s\nAmount received: %s\n%sFor invoice: %s\n%s\n%s\n\n%s',
    coalesce(r->'customer'->>'name', 'customer'),
    CASE WHEN r->>'fund' IS NOT NULL THEN format('Thank you for your donation to %s. Your generosity makes our work possible.', r->>'fund')
         ELSE 'Thank you for your payment. This email is your receipt.' END,
    r->>'number', to_char((r->'payment'->>'date')::date, 'DD Mon YYYY'), v_amount,
    coalesce('Reference: ' || nullif(r->'payment'->>'reference', '') || E'\n', ''),
    r->'invoice'->>'number',
    CASE WHEN (r->'invoice'->>'balance_after')::numeric > 0 THEN 'Still owed after this payment: ' || v_owed ELSE 'This invoice is now paid in full.' END,
    'Reply to this email if anything looks wrong.',
    r->>'company');

  INSERT INTO accounting.receipt_emails (tenant_id, payment_id, to_address, subject, body, requested_by)
  VALUES (p_tenant, p_payment, v_to, left(format('Receipt %s from %s', r->>'number', r->>'company'), 200), v_body, auth.uid());
  RETURN jsonb_build_object('queued', true, 'to', v_to);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.send_receipt_emails()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r record; api_key text; sender text; sent int := 0; request bigint;
BEGIN
  FOR r IN SELECT g.id, g.sent_at, h.status_code, h.content, h.error_msg, h.timed_out
    FROM accounting.receipt_emails g LEFT JOIN net._http_response h ON h.id = g.request_id WHERE g.status = 'sending' LOOP
    IF r.status_code BETWEEN 200 AND 299 THEN UPDATE accounting.receipt_emails SET status = 'sent', error = NULL WHERE id = r.id;
    ELSIF r.status_code IS NOT NULL OR r.timed_out OR r.error_msg IS NOT NULL THEN
      UPDATE accounting.receipt_emails SET status = 'failed', error = left(coalesce('The email service answered ' || r.status_code || ': ' || r.content, r.error_msg, 'No answer'), 300) WHERE id = r.id;
    ELSIF r.sent_at < now() - interval '30 minutes' THEN UPDATE accounting.receipt_emails SET status = 'failed', error = 'No answer from the email service' WHERE id = r.id;
    END IF;
  END LOOP;
  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  IF api_key IS NULL OR sender IS NULL THEN RETURN jsonb_build_object('sent', 0, 'connected', false); END IF;
  FOR r IN SELECT g.*, t.name AS org, s.reply_to FROM accounting.receipt_emails g JOIN public.tenants t ON t.id = g.tenant_id
      LEFT JOIN accounting.reminder_settings s ON s.tenant_id = g.tenant_id
      WHERE g.status = 'queued' AND NOT coalesce(demo.is_demo_tenant(g.tenant_id), false) ORDER BY g.created_at LIMIT 50 LOOP
    request := net.http_post(url := 'https://api.resend.com/emails',
      body := jsonb_strip_nulls(jsonb_build_object('from', '"' || replace(left(r.org, 80), '"', '') || '" <' || sender || '>', 'to', jsonb_build_array(r.to_address),
        'subject', r.subject, 'text', r.body, 'reply_to', r.reply_to)),
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
    UPDATE accounting.receipt_emails SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = r.id;
    sent := sent + 1;
  END LOOP;
  RETURN jsonb_build_object('sent', sent, 'connected', true);
END;
$$;

DO $$ BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'receipt-emails-send';
  PERFORM cron.schedule('receipt-emails-send', '*/5 * * * *', 'SELECT accounting.send_receipt_emails()');
END $$;

REVOKE ALL ON FUNCTION accounting.send_receipt_emails(), accounting.receipt_number(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.payment_receipt(uuid, uuid), accounting.payment_receipt_email(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.payment_receipt(uuid, uuid), accounting.payment_receipt_email(uuid, uuid, text) TO authenticated;
