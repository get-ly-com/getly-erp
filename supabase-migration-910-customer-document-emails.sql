-- 910: Email invoices, quotes, statements and credit notes to customers, and remittance advice to suppliers after a
-- payment run. Recurring invoices set to "send straight away" now really email the customer, and those plans run by
-- themselves each morning.
--
-- No new sending path: every email goes into the existing receipt queue (accounting.receipt_emails, migration 447),
-- which accounting.send_receipt_emails() sends every 5 minutes through the Resend connection. Migration 911 makes that
-- sender use the company's own verified domain, so these emails pick it up with no change here. Demo companies never
-- send. The queue gets a "kind" and one link column per document type; receipts keep working exactly as before.
--
-- RPCs (members, except remittance which needs an owner or admin like paying the run):
--   accounting.doc_email_compose(p_tenant, p_kind, p_ref, p_from, p_to)  preview: to, subject, body, ready, history
--   accounting.doc_email_send(p_tenant, p_kind, p_ref, p_to, p_message, p_from, p_to_date)  queue one email
--   accounting.remittance_send(p_tenant, p_run, p_message)  queue one advice per supplier with an email address
-- Kinds: invoice | quote | credit_note (p_ref = the document id), statement (p_ref = customer id, p_from/p_to dates),
-- remittance (p_ref = payment run id; compose only, send with remittance_send).
-- Additive only. Every UPDATE/DELETE has a WHERE clause (pg_safeupdate).

-- 1. The queue learns other document kinds
ALTER TABLE accounting.receipt_emails ALTER COLUMN payment_id DROP NOT NULL;
ALTER TABLE accounting.receipt_emails
  ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'receipt',
  ADD COLUMN IF NOT EXISTS invoice_id uuid REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS credit_note_id uuid REFERENCES accounting.credit_notes(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS quote_id uuid REFERENCES crm.quotes(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS customer_id uuid REFERENCES accounting.customers(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS vendor_id uuid REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS run_id uuid REFERENCES accounting.ap_payment_runs(id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS details jsonb;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'receipt_emails_kind_check' AND conrelid = 'accounting.receipt_emails'::regclass) THEN
    ALTER TABLE accounting.receipt_emails ADD CONSTRAINT receipt_emails_kind_check
      CHECK (kind IN ('receipt', 'invoice', 'quote', 'statement', 'credit_note', 'remittance'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'receipt_emails_kind_ref_check' AND conrelid = 'accounting.receipt_emails'::regclass) THEN
    ALTER TABLE accounting.receipt_emails ADD CONSTRAINT receipt_emails_kind_ref_check CHECK (
      (kind = 'receipt' AND payment_id IS NOT NULL) OR (kind = 'invoice' AND invoice_id IS NOT NULL)
      OR (kind = 'credit_note' AND credit_note_id IS NOT NULL) OR (kind = 'quote' AND quote_id IS NOT NULL)
      OR (kind = 'statement' AND customer_id IS NOT NULL) OR (kind = 'remittance' AND run_id IS NOT NULL AND vendor_id IS NOT NULL));
  END IF;
END $$;
CREATE INDEX IF NOT EXISTS idx_receipt_emails_invoice ON accounting.receipt_emails (invoice_id, created_at DESC) WHERE invoice_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_receipt_emails_credit ON accounting.receipt_emails (credit_note_id) WHERE credit_note_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_receipt_emails_quote ON accounting.receipt_emails (quote_id, created_at DESC) WHERE quote_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_receipt_emails_customer ON accounting.receipt_emails (customer_id, created_at DESC) WHERE customer_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_receipt_emails_vendor ON accounting.receipt_emails (vendor_id) WHERE vendor_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_receipt_emails_run ON accounting.receipt_emails (run_id, created_at DESC) WHERE run_id IS NOT NULL;

-- The "receipt sent" setup step should only count receipts
CREATE OR REPLACE FUNCTION core.step_receipt_sent(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SET search_path TO ''
AS $function$ SELECT EXISTS (SELECT 1 FROM accounting.receipt_emails x WHERE x.tenant_id = p_tenant AND x.kind = 'receipt') $function$;

-- 2. Helpers
CREATE OR REPLACE FUNCTION accounting.doc_money(p_amount numeric, p_currency text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT btrim(coalesce(p_currency, '') || ' ' || to_char(coalesce(p_amount, 0), 'FM999G999G999G990D00')) $$;

CREATE OR REPLACE FUNCTION accounting.doc_email_valid(p_to text)
 RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT coalesce(p_to, '') ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND length(p_to) <= 200 $$;

-- Why the company cannot send yet, or NULL when it can
CREATE OR REPLACE FUNCTION accounting.doc_email_blocker(p_tenant uuid)
 RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT CASE
    WHEN coalesce(demo.is_demo_tenant(p_tenant), false) THEN 'Demo companies do not send emails.'
    WHEN NOT accounting.email_connected() THEN 'Email is not connected yet. Print or save the document as a PDF and send it yourself.'
  END
$$;

-- The sign-off: legal name, then optional bank details and payment terms (document branding, migration 870)
CREATE OR REPLACE FUNCTION accounting.doc_email_footer(p_tenant uuid, p_money boolean)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE b jsonb := accounting.document_branding_core(p_tenant); v text := '';
BEGIN
  IF p_money AND nullif(btrim(coalesce(b->>'bank_details', '')), '') IS NOT NULL THEN
    v := v || E'\n\nBank details:\n' || (b->>'bank_details');
  END IF;
  IF p_money AND nullif(btrim(coalesce(b->>'payment_terms', '')), '') IS NOT NULL THEN
    v := v || E'\n\nPayment terms: ' || (b->>'payment_terms');
  END IF;
  v := v || E'\n\nReply to this email if you have any questions.\n\n' || coalesce(b->>'legal_name', b->>'company', '');
  IF nullif(b->>'phone', '') IS NOT NULL THEN v := v || E'\n' || (b->>'phone'); END IF;
  IF nullif(b->>'website', '') IS NOT NULL THEN v := v || E'\n' || (b->>'website'); END IF;
  RETURN v;
END $$;

-- 3. Builds the email for one document. Raises a plain message when the document cannot be emailed.
-- Returns { kind, to, name, subject, intro, body_main, refs: {invoice_id|credit_note_id|quote_id|customer_id}, details }
CREATE OR REPLACE FUNCTION accounting.doc_email_build(p_tenant uuid, p_kind text, p_ref uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_company text := coalesce((accounting.document_branding_core(p_tenant))->>'legal_name', (SELECT name FROM public.tenants WHERE id = p_tenant));
  i accounting.invoices; c accounting.credit_notes; q crm.quotes; cu accounting.customers;
  v_to text; v_name text; v_subject text; v_body text := ''; v_lines text := ''; l jsonb; n int := 0;
  v_balance numeric; v_link text; v_cur text; s json; v_from date; v_until date;
BEGIN
  IF p_kind = 'invoice' THEN
    SELECT * INTO i FROM accounting.invoices WHERE id = p_ref AND tenant_id = p_tenant;
    IF i.id IS NULL THEN RAISE EXCEPTION 'Invoice not found'; END IF;
    IF i.status = 'draft' THEN RAISE EXCEPTION 'Mark the invoice sent before emailing it'; END IF;
    IF i.status = 'void' THEN RAISE EXCEPTION 'This invoice was voided, so it cannot be emailed'; END IF;
    SELECT * INTO cu FROM accounting.customers WHERE id = i.customer_id;
    v_to := coalesce(nullif(btrim(cu.email), ''), nullif(btrim(i.customer_email), ''));
    v_name := coalesce(cu.name, i.customer_name);
    v_cur := i.currency;
    FOR l IN SELECT x FROM jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]'::jsonb END) x LOOP
      n := n + 1;
      IF n <= 30 THEN
        v_lines := v_lines || format(E'- %s: %s x %s = %s\n', coalesce(l->>'description', 'Item'),
          coalesce(nullif(l->>'quantity', ''), '1')::numeric::text, accounting.doc_money((l->>'unit_price')::numeric, NULL),
          accounting.doc_money(coalesce(nullif(l->>'quantity', ''), '1')::numeric * coalesce(nullif(l->>'unit_price', ''), '0')::numeric, NULL));
      END IF;
    END LOOP;
    IF n > 30 THEN v_lines := v_lines || format(E'- and %s more lines\n', n - 30); END IF;
    v_balance := greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0);
    IF v_balance > 0 AND accounting.online_payments_on(p_tenant) THEN
      v_link := accounting.app_url() || '/pay/' || accounting.pay_token(p_tenant, i.id);
    END IF;
    v_subject := format('Invoice %s from %s', i.invoice_number, v_company);
    v_body := format(E'Invoice: %s\nDate: %s\nDue: %s\n%s\n%s%s%sTotal: %s\n%s%sBalance due: %s',
      i.invoice_number, to_char(i.invoice_date, 'DD Mon YYYY'), coalesce(to_char(i.due_date, 'DD Mon YYYY'), 'On receipt'),
      coalesce(E'\n' || nullif(i.description, '') || E'\n', ''),
      v_lines,
      CASE WHEN coalesce(i.tax_amount, 0) <> 0 THEN E'\nSubtotal: ' || accounting.doc_money(i.subtotal, v_cur) || E'\n' ELSE E'\n' END,
      CASE WHEN coalesce(i.tax_amount, 0) <> 0 THEN 'Tax: ' || accounting.doc_money(i.tax_amount, v_cur) || E'\n' ELSE '' END,
      accounting.doc_money(i.amount, v_cur),
      CASE WHEN coalesce(i.amount_paid, 0) > 0 THEN 'Paid so far: ' || accounting.doc_money(i.amount_paid, v_cur) || E'\n' ELSE '' END,
      CASE WHEN coalesce(i.amount_credited, 0) > 0 THEN 'Credited: ' || accounting.doc_money(i.amount_credited, v_cur) || E'\n' ELSE '' END,
      accounting.doc_money(v_balance, v_cur))
      || coalesce(E'\n\nPay online: ' || v_link, '')
      || accounting.doc_email_footer(p_tenant, v_balance > 0);
    RETURN jsonb_build_object('kind', p_kind, 'to', v_to, 'name', v_name, 'subject', v_subject,
      'intro', CASE WHEN v_balance > 0 THEN 'Please find your invoice below.' ELSE 'Here is a copy of your invoice. It is paid in full, thank you.' END,
      'body_main', v_body, 'refs', jsonb_build_object('invoice_id', i.id, 'customer_id', i.customer_id), 'number', i.invoice_number);

  ELSIF p_kind = 'credit_note' THEN
    SELECT * INTO c FROM accounting.credit_notes WHERE id = p_ref AND tenant_id = p_tenant;
    IF c.id IS NULL THEN RAISE EXCEPTION 'Credit note not found'; END IF;
    IF c.voided_at IS NOT NULL THEN RAISE EXCEPTION 'This credit note was voided, so it cannot be emailed'; END IF;
    SELECT * INTO i FROM accounting.invoices WHERE id = c.invoice_id;
    SELECT * INTO cu FROM accounting.customers WHERE id = i.customer_id;
    v_to := coalesce(nullif(btrim(cu.email), ''), nullif(btrim(i.customer_email), ''));
    v_name := coalesce(cu.name, i.customer_name);
    v_balance := greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0);
    v_subject := format('Credit note %s from %s', c.credit_number, v_company);
    v_body := format(E'Credit note: %s\nDate: %s\nFor invoice: %s\nAmount credited: %s\n%sReason: %s\n\n%s',
      c.credit_number, to_char(c.credit_date, 'DD Mon YYYY'), i.invoice_number, accounting.doc_money(c.amount, i.currency),
      CASE WHEN coalesce(c.tax_amount, 0) <> 0 THEN 'Of which tax: ' || accounting.doc_money(c.tax_amount, i.currency) || E'\n' ELSE '' END,
      c.reason,
      CASE WHEN c.refund_account_id IS NOT NULL THEN 'This amount was refunded to you.'
           WHEN v_balance > 0 THEN 'Still owed on ' || i.invoice_number || ': ' || accounting.doc_money(v_balance, i.currency)
           ELSE i.invoice_number || ' has nothing left to pay.' END)
      || accounting.doc_email_footer(p_tenant, false);
    RETURN jsonb_build_object('kind', p_kind, 'to', v_to, 'name', v_name, 'subject', v_subject,
      'intro', 'We have issued a credit note on your account.', 'body_main', v_body,
      'refs', jsonb_build_object('credit_note_id', c.id, 'invoice_id', i.id, 'customer_id', i.customer_id), 'number', c.credit_number);

  ELSIF p_kind = 'quote' THEN
    SELECT * INTO q FROM crm.quotes WHERE id = p_ref AND tenant_id = p_tenant;
    IF q.id IS NULL THEN RAISE EXCEPTION 'Quote not found'; END IF;
    IF q.status NOT IN ('draft', 'sent', 'accepted') THEN RAISE EXCEPTION 'A % quote cannot be emailed. Put it back to draft first.', q.status; END IF;
    SELECT coalesce(nullif(btrim(ct.email), ''), nullif(btrim(ac.email), '')), coalesce(ct.name, co.name, ac.name)
      INTO v_to, v_name
      FROM (SELECT 1) one
      LEFT JOIN crm.contacts ct ON ct.id = q.contact_id
      LEFT JOIN crm.companies co ON co.id = q.company_id
      LEFT JOIN accounting.customers ac ON ac.id = coalesce(ct.customer_id, co.customer_id);
    v_cur := accounting.base_currency(p_tenant);
    FOR l IN SELECT x FROM jsonb_array_elements(CASE WHEN jsonb_typeof(q.line_items) = 'array' THEN q.line_items ELSE '[]'::jsonb END) x LOOP
      n := n + 1;
      IF n <= 30 THEN
        v_lines := v_lines || format(E'- %s: %s x %s%s = %s\n', coalesce(l->>'description', 'Item'),
          coalesce(nullif(l->>'quantity', ''), '1')::numeric::text, accounting.doc_money((l->>'unit_price')::numeric, NULL),
          CASE WHEN coalesce(nullif(l->>'discount', ''), '0')::numeric <> 0 THEN ' less ' || (l->>'discount')::numeric::text || '%' ELSE '' END,
          accounting.doc_money(coalesce(nullif(l->>'net', ''), '0')::numeric, NULL));
      END IF;
    END LOOP;
    IF n > 30 THEN v_lines := v_lines || format(E'- and %s more lines\n', n - 30); END IF;
    v_subject := format('Quote %s from %s', q.quote_number, v_company);
    v_body := format(E'Quote: %s\nDate: %s\n%s\n%s\nSubtotal: %s\nTax: %s\nTotal: %s\n\nPayment is due %s days after the invoice.%s',
      q.quote_number, to_char(q.issue_date, 'DD Mon YYYY'),
      CASE WHEN q.valid_until IS NOT NULL THEN 'Valid until: ' || to_char(q.valid_until, 'DD Mon YYYY') ELSE '' END,
      v_lines, accounting.doc_money(q.subtotal, v_cur), accounting.doc_money(q.tax_amount, v_cur), accounting.doc_money(q.total, v_cur),
      q.due_days, coalesce(E'\n\n' || nullif(q.notes, ''), ''))
      || E'\n\nTo go ahead, reply to this email and we will confirm.'
      || accounting.doc_email_footer(p_tenant, false);
    RETURN jsonb_build_object('kind', p_kind, 'to', v_to, 'name', v_name, 'subject', v_subject,
      'intro', 'Thank you for asking. Here is our quote.', 'body_main', v_body,
      'refs', jsonb_build_object('quote_id', q.id), 'number', q.quote_number, 'status', q.status);

  ELSIF p_kind = 'statement' THEN
    SELECT * INTO cu FROM accounting.customers WHERE id = p_ref AND tenant_id = p_tenant;
    IF cu.id IS NULL THEN RAISE EXCEPTION 'Customer not found'; END IF;
    v_until := coalesce(p_to, current_date);
    v_from := coalesce(p_from, (date_trunc('month', v_until) - interval '2 months')::date);
    s := accounting.customer_statement(p_tenant, cu.id, v_from, v_until);
    v_cur := s->>'currency';
    FOR l IN SELECT x FROM jsonb_array_elements((s->'lines')::jsonb) x LOOP
      n := n + 1;
      IF n <= 40 THEN
        v_lines := v_lines || format(E'%s  %s  %s  %s\n', to_char((l->>'date')::date, 'DD Mon YYYY'), coalesce(l->>'reference', ''),
          CASE WHEN (l->>'charge')::numeric > 0 THEN 'charge ' || accounting.doc_money((l->>'charge')::numeric, NULL)
               ELSE 'credit ' || accounting.doc_money((l->>'credit')::numeric, NULL) END,
          'balance ' || accounting.doc_money((l->>'balance')::numeric, NULL));
      END IF;
    END LOOP;
    IF n > 40 THEN v_lines := v_lines || format(E'and %s more lines\n', n - 40); END IF;
    IF n = 0 THEN v_lines := E'Nothing happened in this period.\n'; END IF;
    v_body := format(E'Statement of account\nFrom %s to %s\n\nOpening balance: %s\n\n%s\nClosing balance: %s',
      to_char(v_from, 'DD Mon YYYY'), to_char(v_until, 'DD Mon YYYY'), accounting.doc_money((s->>'opening')::numeric, v_cur),
      v_lines, accounting.doc_money((s->>'closing')::numeric, v_cur));
    n := 0; v_lines := '';
    FOR l IN SELECT x FROM jsonb_array_elements((s->'open_invoices')::jsonb) x LOOP
      n := n + 1;
      IF n <= 30 THEN
        v_lines := v_lines || format(E'- %s due %s: %s%s\n', l->>'invoice_number',
          coalesce(to_char((l->>'due_date')::date, 'DD Mon YYYY'), 'on receipt'), accounting.doc_money((l->>'open')::numeric, v_cur),
          CASE WHEN (l->>'days_overdue')::int > 0 THEN format(' (%s days overdue)', l->>'days_overdue') ELSE '' END);
      END IF;
    END LOOP;
    IF n > 0 THEN v_body := v_body || E'\n\nStill to pay:\n' || rtrim(v_lines, E'\n'); END IF;
    v_body := v_body || accounting.doc_email_footer(p_tenant, (s->>'closing')::numeric > 0);
    RETURN jsonb_build_object('kind', p_kind, 'to', nullif(btrim(cu.email), ''), 'name', cu.name,
      'subject', format('Statement of account from %s', v_company),
      'intro', 'Here is your statement of account.', 'body_main', v_body,
      'refs', jsonb_build_object('customer_id', cu.id), 'number', NULL,
      'details', jsonb_build_object('from', v_from, 'to', v_until));
  ELSE
    RAISE EXCEPTION 'Choose an invoice, quote, statement or credit note';
  END IF;
END $$;

-- Remittance advice for one supplier in a paid run
CREATE OR REPLACE FUNCTION accounting.remittance_build(p_tenant uuid, p_run uuid, p_vendor uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r accounting.ap_payment_runs; v accounting.vendors; v_lines text := ''; x record; v_total numeric := 0; v_disc numeric := 0;
  v_cur text; v_company text := coalesce((accounting.document_branding_core(p_tenant))->>'legal_name', (SELECT name FROM public.tenants WHERE id = p_tenant));
BEGIN
  SELECT * INTO r FROM accounting.ap_payment_runs WHERE id = p_run AND tenant_id = p_tenant;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Payment run not found'; END IF;
  IF r.status <> 'paid' THEN RAISE EXCEPTION 'Mark the run paid before sending remittance advice'; END IF;
  SELECT * INTO v FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant;
  FOR x IN SELECT b.bill_number, b.vendor_ref, b.bill_date, b.currency, l.gross, l.discount, l.cash
      FROM accounting.ap_payment_run_lines l JOIN accounting.bills b ON b.id = l.bill_id
      WHERE l.run_id = p_run AND b.vendor_id = p_vendor ORDER BY b.bill_date, b.bill_number LOOP
    v_cur := x.currency;
    v_lines := v_lines || format(E'- %s: %s%s\n',
      CASE WHEN nullif(btrim(coalesce(x.vendor_ref, '')), '') IS NOT NULL
        THEN format('Your invoice %s (our ref %s, %s)', x.vendor_ref, x.bill_number, to_char(x.bill_date, 'DD Mon YYYY'))
        ELSE format('Our ref %s, dated %s', x.bill_number, to_char(x.bill_date, 'DD Mon YYYY')) END,
      accounting.doc_money(x.cash, x.currency),
      CASE WHEN x.discount > 0 THEN ' after early-payment discount of ' || accounting.doc_money(x.discount, x.currency) ELSE '' END);
    v_total := v_total + x.cash; v_disc := v_disc + x.discount;
  END LOOP;
  IF v_lines = '' THEN RAISE EXCEPTION 'This supplier has no bills in the run'; END IF;
  RETURN jsonb_build_object('kind', 'remittance', 'to', nullif(btrim(v.email), ''), 'name', v.name, 'vendor_id', v.id,
    'subject', format('Remittance advice from %s, payment run %s', v_company, r.run_number),
    'intro', 'We have paid the invoices below.',
    'body_main', format(E'Payment date: %s\nPayment run: %s\n\n%s\nTotal paid: %s%s',
      to_char(r.pay_date, 'DD Mon YYYY'), r.run_number, v_lines, accounting.doc_money(v_total, v_cur),
      CASE WHEN v_disc > 0 THEN E'\nEarly-payment discounts taken: ' || accounting.doc_money(v_disc, v_cur) ELSE '' END)
      || E'\n\nThe money should reach your account within a few working days.'
      || accounting.doc_email_footer(p_tenant, false),
    'total', v_total, 'currency', v_cur);
END $$;

-- Puts the greeting, the optional personal message and the document together
CREATE OR REPLACE FUNCTION accounting.doc_email_text(p_doc jsonb, p_message text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
  SELECT format(E'Dear %s,\n\n%s\n\n%s', coalesce(nullif(p_doc->>'name', ''), 'customer'),
    coalesce(nullif(btrim(coalesce(p_message, '')), ''), p_doc->>'intro'), p_doc->>'body_main')
$$;

-- What was already sent for one document
CREATE OR REPLACE FUNCTION accounting.doc_email_history(p_tenant uuid, p_kind text, p_ref uuid)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('to', e.to_address, 'status', e.status, 'error', e.error,
      'at', coalesce(e.sent_at, e.created_at), 'subject', e.subject) ORDER BY e.created_at DESC), '[]'::jsonb)
  FROM (SELECT * FROM accounting.receipt_emails e
        WHERE e.tenant_id = p_tenant AND e.kind = p_kind
          AND p_ref = CASE p_kind WHEN 'invoice' THEN e.invoice_id WHEN 'credit_note' THEN e.credit_note_id WHEN 'quote' THEN e.quote_id
                                  WHEN 'statement' THEN e.customer_id WHEN 'remittance' THEN e.run_id END
        ORDER BY e.created_at DESC LIMIT 20) e
$$;

-- Internal: one row in the queue, with a short repeat guard
CREATE OR REPLACE FUNCTION accounting.doc_email_queue(p_tenant uuid, p_doc jsonb, p_to text, p_message text, p_run uuid DEFAULT NULL)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; v_kind text := p_doc->>'kind'; v_ref jsonb := coalesce(p_doc->'refs', '{}'::jsonb);
BEGIN
  IF (SELECT count(*) FROM accounting.receipt_emails e WHERE e.tenant_id = p_tenant AND e.kind = v_kind AND e.to_address = p_to
        AND e.created_at > now() - interval '10 minutes'
        AND CASE v_kind WHEN 'invoice' THEN e.invoice_id WHEN 'credit_note' THEN e.credit_note_id WHEN 'quote' THEN e.quote_id
                        WHEN 'remittance' THEN e.run_id ELSE e.customer_id END
          IS NOT DISTINCT FROM CASE v_kind WHEN 'invoice' THEN (v_ref->>'invoice_id')::uuid WHEN 'credit_note' THEN (v_ref->>'credit_note_id')::uuid
                        WHEN 'quote' THEN (v_ref->>'quote_id')::uuid WHEN 'remittance' THEN p_run ELSE (v_ref->>'customer_id')::uuid END) >= 3 THEN
    RAISE EXCEPTION 'This was just sent to %. Try again in a few minutes.', p_to;
  END IF;
  INSERT INTO accounting.receipt_emails (tenant_id, kind, to_address, subject, body, requested_by,
      invoice_id, credit_note_id, quote_id, customer_id, vendor_id, run_id, details)
  VALUES (p_tenant, v_kind, p_to, left(p_doc->>'subject', 200), accounting.doc_email_text(p_doc, p_message), auth.uid(),
      CASE WHEN v_kind IN ('invoice', 'credit_note') THEN (v_ref->>'invoice_id')::uuid END,
      (v_ref->>'credit_note_id')::uuid, (v_ref->>'quote_id')::uuid,
      CASE WHEN v_kind IN ('invoice', 'credit_note', 'statement') THEN (v_ref->>'customer_id')::uuid END,
      (p_doc->>'vendor_id')::uuid, p_run, p_doc->'details')
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- 4. Public RPCs
CREATE OR REPLACE FUNCTION accounting.doc_email_compose(p_tenant uuid, p_kind text, p_ref uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d jsonb; v_vendor record; v_list jsonb := '[]'::jsonb; v_first jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_kind = 'remittance' THEN
    FOR v_vendor IN SELECT DISTINCT b.vendor_id FROM accounting.ap_payment_run_lines l JOIN accounting.bills b ON b.id = l.bill_id
        WHERE l.run_id = p_ref AND l.tenant_id = p_tenant LOOP
      d := accounting.remittance_build(p_tenant, p_ref, v_vendor.vendor_id);
      v_first := coalesce(v_first, d);
      v_list := v_list || jsonb_build_array(jsonb_build_object('vendor_id', d->>'vendor_id', 'name', d->>'name', 'to', d->>'to',
        'total', d->'total', 'currency', d->>'currency'));
    END LOOP;
    IF v_first IS NULL THEN RAISE EXCEPTION 'Payment run not found'; END IF;
    RETURN jsonb_build_object('kind', p_kind, 'recipients', v_list, 'subject', v_first->>'subject',
      'intro', v_first->>'intro', 'body', accounting.doc_email_text(v_first, NULL),
      'blocked', accounting.doc_email_blocker(p_tenant), 'history', accounting.doc_email_history(p_tenant, p_kind, p_ref));
  END IF;
  d := accounting.doc_email_build(p_tenant, p_kind, p_ref, p_from, p_to);
  RETURN jsonb_build_object('kind', p_kind, 'to', d->>'to', 'name', d->>'name', 'subject', d->>'subject', 'intro', d->>'intro',
    'body', accounting.doc_email_text(d, NULL), 'number', d->>'number', 'details', d->'details',
    'marks_sent', p_kind = 'quote' AND d->>'status' = 'draft',
    'blocked', accounting.doc_email_blocker(p_tenant), 'history', accounting.doc_email_history(p_tenant, p_kind, p_ref));
END $$;

CREATE OR REPLACE FUNCTION accounting.doc_email_send(p_tenant uuid, p_kind text, p_ref uuid, p_to text DEFAULT NULL,
  p_message text DEFAULT NULL, p_from date DEFAULT NULL, p_to_date date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d jsonb; v_to text; v_block text; v_marked boolean := false;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind NOT IN ('invoice', 'quote', 'statement', 'credit_note') THEN RAISE EXCEPTION 'Choose an invoice, quote, statement or credit note'; END IF;
  v_block := accounting.doc_email_blocker(p_tenant);
  IF v_block IS NOT NULL THEN RAISE EXCEPTION '%', v_block; END IF;
  IF char_length(coalesce(p_message, '')) > 2000 THEN RAISE EXCEPTION 'Keep the message under 2,000 characters'; END IF;
  d := accounting.doc_email_build(p_tenant, p_kind, p_ref, p_from, p_to_date);
  v_to := lower(btrim(coalesce(nullif(btrim(coalesce(p_to, '')), ''), d->>'to', '')));
  IF NOT accounting.doc_email_valid(v_to) THEN RAISE EXCEPTION 'Add an email address for % first', coalesce(d->>'name', 'this customer'); END IF;
  -- Emailing a draft quote sends it (the discount approval guard on quotes still applies)
  IF p_kind = 'quote' AND d->>'status' = 'draft' THEN
    PERFORM crm.set_quote_status(p_tenant, p_ref, 'sent');
    v_marked := true;
  END IF;
  PERFORM accounting.doc_email_queue(p_tenant, d, v_to, p_message);
  RETURN jsonb_build_object('queued', true, 'to', v_to, 'marked_sent', v_marked);
END $$;

CREATE OR REPLACE FUNCTION accounting.remittance_send(p_tenant uuid, p_run uuid, p_message text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_block text; x record; d jsonb; v_to text; v_queued int := 0; v_skipped jsonb := '[]'::jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  v_block := accounting.doc_email_blocker(p_tenant);
  IF v_block IS NOT NULL THEN RAISE EXCEPTION '%', v_block; END IF;
  IF char_length(coalesce(p_message, '')) > 2000 THEN RAISE EXCEPTION 'Keep the message under 2,000 characters'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.ap_payment_runs WHERE id = p_run AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Payment run not found'; END IF;
  FOR x IN SELECT DISTINCT b.vendor_id FROM accounting.ap_payment_run_lines l JOIN accounting.bills b ON b.id = l.bill_id
      WHERE l.run_id = p_run AND l.tenant_id = p_tenant LOOP
    d := accounting.remittance_build(p_tenant, p_run, x.vendor_id);
    v_to := lower(btrim(coalesce(d->>'to', '')));
    IF NOT accounting.doc_email_valid(v_to) THEN
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('name', d->>'name', 'reason', 'No email address'));
      CONTINUE;
    END IF;
    BEGIN
      PERFORM accounting.doc_email_queue(p_tenant, d, v_to, p_message, p_run);
      v_queued := v_queued + 1;
    EXCEPTION WHEN raise_exception THEN
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('name', d->>'name', 'reason', 'Sent a few minutes ago'));
    END;
  END LOOP;
  RETURN jsonb_build_object('queued', v_queued, 'skipped', v_skipped);
END $$;

-- 5. Recurring invoices: "send straight away" now emails the customer, and those plans run by themselves.
-- Quietly queues the invoice email; returns false (never raises) when it cannot send.
CREATE OR REPLACE FUNCTION accounting.recurring_email_invoice(p_tenant uuid, p_invoice uuid)
 RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d jsonb; v_to text;
BEGIN
  IF accounting.doc_email_blocker(p_tenant) IS NOT NULL THEN RETURN false; END IF;
  d := accounting.doc_email_build(p_tenant, 'invoice', p_invoice, NULL, NULL);
  v_to := lower(btrim(coalesce(d->>'to', '')));
  IF NOT accounting.doc_email_valid(v_to) THEN RETURN false; END IF;
  d := d || jsonb_build_object('intro', 'Here is your invoice for this period.');
  PERFORM accounting.doc_email_queue(p_tenant, d, v_to, NULL);
  RETURN true;
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END $$;

-- The loop from run_recurring_invoices, shared by the button and the morning job. p_only_auto: only plans set to send.
CREATE OR REPLACE FUNCTION accounting.recurring_run_core(p_tenant uuid, p_through date, p_only_auto boolean)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  plan accounting.recurring_invoices;
  step_months INT;
  run_date DATE;
  created INT := 0;
  new_id UUID;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7));
  FOR plan IN
    SELECT * FROM accounting.recurring_invoices WHERE tenant_id = p_tenant AND is_active AND (NOT p_only_auto OR auto_send) FOR UPDATE
  LOOP
    step_months := CASE plan.frequency WHEN 'monthly' THEN 1 WHEN 'quarterly' THEN 3 ELSE 12 END;
    LOOP
      run_date := (plan.start_date + make_interval(months => plan.runs_done * step_months))::date;
      EXIT WHEN run_date > p_through OR run_date > plan.end_date;
      new_id := accounting.issue_invoice_from_lines(
        p_tenant, plan.customer_id, run_date, run_date + plan.due_days, plan.currency, plan.exchange_rate,
        plan.cost_center_id, plan.line_items, plan.name, plan.auto_send);
      IF plan.auto_send THEN PERFORM accounting.recurring_email_invoice(p_tenant, new_id); END IF;
      plan.runs_done := plan.runs_done + 1;
      created := created + 1;
    END LOOP;
    UPDATE accounting.recurring_invoices SET runs_done = plan.runs_done WHERE id = plan.id;
  END LOOP;
  RETURN created;
END $$;

CREATE OR REPLACE FUNCTION accounting.run_recurring_invoices(p_tenant uuid, p_through date)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_through IS NULL THEN
    RAISE EXCEPTION 'Choose a date';
  END IF;
  RETURN accounting.recurring_run_core(p_tenant, p_through, false);
END;
$function$;

-- Morning job: plans set to "send straight away" create and email today's invoices. One company failing does not
-- stop the others. Demo companies are skipped.
CREATE OR REPLACE FUNCTION accounting.run_recurring_auto()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t uuid; v_made int := 0; v_failed int := 0;
BEGIN
  FOR t IN SELECT DISTINCT r.tenant_id FROM accounting.recurring_invoices r
      WHERE r.is_active AND r.auto_send AND NOT coalesce(demo.is_demo_tenant(r.tenant_id), false) LOOP
    BEGIN
      v_made := v_made + accounting.recurring_run_core(t, current_date, true);
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1;
    END;
  END LOOP;
  RETURN jsonb_build_object('invoices', v_made, 'companies_failed', v_failed);
END $$;

DO $$ BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'recurring-invoices-auto';
  PERFORM cron.schedule('recurring-invoices-auto', '40 5 * * *', 'SELECT accounting.run_recurring_auto()');
END $$;

-- 6. Grants: only the three RPCs are callable from the app
REVOKE ALL ON FUNCTION accounting.doc_money(numeric, text), accounting.doc_email_valid(text), accounting.doc_email_blocker(uuid),
  accounting.doc_email_footer(uuid, boolean), accounting.doc_email_build(uuid, text, uuid, date, date),
  accounting.remittance_build(uuid, uuid, uuid), accounting.doc_email_text(jsonb, text), accounting.doc_email_history(uuid, text, uuid),
  accounting.doc_email_queue(uuid, jsonb, text, text, uuid), accounting.recurring_email_invoice(uuid, uuid),
  accounting.recurring_run_core(uuid, date, boolean), accounting.run_recurring_auto()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.doc_email_compose(uuid, text, uuid, date, date),
  accounting.doc_email_send(uuid, text, uuid, text, text, date, date), accounting.remittance_send(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.doc_email_compose(uuid, text, uuid, date, date),
  accounting.doc_email_send(uuid, text, uuid, text, text, date, date), accounting.remittance_send(uuid, uuid, text) TO authenticated;
