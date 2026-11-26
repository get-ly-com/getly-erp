-- 990: EN 16931 e-invoices for Europe: XRechnung (Germany), ZUGFeRD / Factur-X XML and Peppol BIS Billing 3.0.
-- The XML is built in the browser by frontend/lib/en16931.ts from einvoice.eu_data. This migration adds what the
-- formats need and the ERP did not store yet:
--   einvoice.eu_seller        the company's details for EU e-invoices (VAT id, tax number, contact, IBAN, Peppol id)
--   einvoice.buyers           + buyer_reference (Leitweg-ID for German public buyers), endpoint_id (Peppol id), vat_treatment
--   accounting.receipt_emails + attachments, so "Email as XRechnung" goes through the existing invoice email queue (Resend)
-- Functions: einvoice.eu_data, eu_save_seller, eu_save_buyer, eu_email.

CREATE TABLE IF NOT EXISTS einvoice.eu_seller (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  legal_name text, trading_name text, street text, city text, postal_code text, country text CHECK (country IS NULL OR country ~ '^[A-Z]{2}$'),
  vat_id text, tax_number text, legal_id text, endpoint_id text,
  contact_name text, phone text, email text,
  iban text, bic text, account_name text, payment_terms text,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE einvoice.eu_seller ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON einvoice.eu_seller FROM PUBLIC, anon, authenticated;

ALTER TABLE einvoice.buyers ADD COLUMN IF NOT EXISTS buyer_reference text;
ALTER TABLE einvoice.buyers ADD COLUMN IF NOT EXISTS endpoint_id text;
ALTER TABLE einvoice.buyers ADD COLUMN IF NOT EXISTS vat_treatment text;
DO $$ BEGIN
  ALTER TABLE einvoice.buyers ADD CONSTRAINT buyers_vat_treatment_check CHECK (vat_treatment IS NULL OR vat_treatment IN ('domestic', 'reverse_charge', 'intra_eu', 'export'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

ALTER TABLE accounting.receipt_emails ADD COLUMN IF NOT EXISTS attachments jsonb;

-- ---------- Everything one document needs ----------
CREATE OR REPLACE FUNCTION einvoice.eu_data(p_tenant uuid, p_kind text, p_ref uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  i accounting.invoices; c accounting.credit_notes; cu accounting.customers; b einvoice.buyers; s einvoice.eu_seller;
  br jsonb := accounting.document_branding_core(p_tenant);
  gw einvoice.gateway_settings; v_lines jsonb; v_tax text; v_seller jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_kind = 'credit_note' THEN
    SELECT * INTO c FROM accounting.credit_notes WHERE id = p_ref AND tenant_id = p_tenant;
    IF c.id IS NULL THEN RAISE EXCEPTION 'Credit note not found'; END IF;
    IF c.voided_at IS NOT NULL THEN RAISE EXCEPTION 'This credit note was voided, so it has no e-invoice'; END IF;
    SELECT * INTO i FROM accounting.invoices WHERE id = c.invoice_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'invoice' THEN
    SELECT * INTO i FROM accounting.invoices WHERE id = p_ref AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Choose an invoice or a credit note';
  END IF;
  IF i.id IS NULL THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF p_kind = 'invoice' AND i.status = 'draft' THEN RAISE EXCEPTION 'Mark the invoice sent before making its e-invoice'; END IF;
  IF p_kind = 'invoice' AND i.status = 'void' THEN RAISE EXCEPTION 'This invoice was voided, so it has no e-invoice'; END IF;

  SELECT * INTO cu FROM accounting.customers WHERE id = i.customer_id AND tenant_id = p_tenant;
  SELECT * INTO b FROM einvoice.buyers WHERE customer_id = i.customer_id AND tenant_id = p_tenant;
  SELECT * INTO s FROM einvoice.eu_seller WHERE tenant_id = p_tenant;
  SELECT * INTO gw FROM einvoice.gateway_settings WHERE tenant_id = p_tenant;
  v_tax := upper(regexp_replace(coalesce(br->>'tax_number', (SELECT tax_number FROM accounting.settings WHERE tenant_id = p_tenant), ''), '\s', '', 'g'));

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', coalesce(nullif(l->>'description', ''), 'Item'),
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      -- null when the line's tax rate was deleted later; the browser then infers it from the invoice's stored tax
      'rate', CASE WHEN nullif(l->>'tax_rate_id', '') IS NULL THEN 0 ELSE t.rate END,
      'category', tc.category, 'exemption_code', tc.exemption_code, 'exemption_reason', tc.exemption_reason) ORDER BY o), '[]'::jsonb)
    INTO v_lines
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]'::jsonb END) WITH ORDINALITY AS x(l, o)
    LEFT JOIN accounting.tax_rates t ON t.tenant_id = p_tenant AND t.id::text = l->>'tax_rate_id'
    LEFT JOIN einvoice.tax_categories tc ON tc.tenant_id = p_tenant AND tc.tax_rate_id::text = l->>'tax_rate_id';

  -- Saved EU details first, then what the company already gave elsewhere (document branding, gateway settings)
  v_seller := jsonb_build_object(
    'name', coalesce(s.legal_name, br->>'legal_name', (SELECT name FROM public.tenants WHERE id = p_tenant)),
    'trading_name', s.trading_name,
    'street', coalesce(s.street, gw.sender_ids->>'street'),
    'city', coalesce(s.city, gw.sender_ids->>'city'),
    'postal_code', coalesce(s.postal_code, gw.sender_ids->>'postal_code'),
    'country', coalesce(s.country, gw.seller_country),
    'vat_id', coalesce(s.vat_id, gw.sender_ids->>'vat', CASE WHEN v_tax ~ '^[A-Z]{2}[A-Z0-9]{2,13}$' THEN v_tax END),
    'tax_number', s.tax_number,
    'legal_id', coalesce(s.legal_id, nullif(br->>'registration_number', '')),
    'endpoint_id', coalesce(s.endpoint_id, gw.sender_ids->>'peppol_id'),
    'contact_name', s.contact_name,
    'phone', coalesce(s.phone, nullif(br->>'phone', '')),
    'email', coalesce(s.email, nullif(br->>'email', '')),
    'iban', s.iban, 'bic', s.bic, 'account_name', s.account_name,
    'payment_terms', s.payment_terms);

  RETURN jsonb_build_object(
    'kind', p_kind,
    'number', CASE WHEN p_kind = 'credit_note' THEN c.credit_number ELSE i.invoice_number END,
    'issue_date', CASE WHEN p_kind = 'credit_note' THEN c.credit_date ELSE i.invoice_date END,
    'due_date', CASE WHEN p_kind = 'credit_note' THEN NULL ELSE i.due_date END,
    'currency', coalesce(i.currency, 'EUR'),
    'description', i.description,
    'amount', i.amount, 'tax_amount', i.tax_amount,
    'preceding', CASE WHEN p_kind = 'credit_note' THEN jsonb_build_object('number', i.invoice_number, 'date', i.invoice_date) END,
    'credit', CASE WHEN p_kind = 'credit_note' THEN jsonb_build_object('amount', c.amount, 'tax_amount', coalesce(c.tax_amount, 0), 'reason', c.reason) END,
    'customer_id', i.customer_id,
    'seller', v_seller,
    'seller_saved', s.tenant_id IS NOT NULL,
    'buyer', jsonb_build_object(
      'name', coalesce(cu.name, i.customer_name),
      'street', coalesce(b.street, CASE WHEN b.customer_id IS NULL THEN cu.address END),
      'city', b.city, 'postal_code', b.postal_code,
      'country', b.country,
      'vat_id', coalesce(b.vat_number, CASE WHEN upper(regexp_replace(coalesce(cu.tax_number, ''), '\s', '', 'g')) ~ '^[A-Z]{2}[A-Z0-9]{2,13}$'
        THEN upper(regexp_replace(cu.tax_number, '\s', '', 'g')) END),
      'endpoint_id', b.endpoint_id,
      'email', coalesce(nullif(btrim(cu.email), ''), nullif(btrim(i.customer_email), '')),
      'buyer_reference', b.buyer_reference,
      'vat_treatment', b.vat_treatment,
      'saved', b.customer_id IS NOT NULL),
    'lines', v_lines);
END $$;

-- ---------- The company's EU e-invoice details ----------
CREATE OR REPLACE FUNCTION einvoice.eu_save_seller(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v text; r einvoice.eu_seller;
  f text[] := ARRAY['legal_name', 'trading_name', 'street', 'city', 'postal_code', 'country', 'vat_id', 'tax_number', 'legal_id', 'endpoint_id',
    'contact_name', 'phone', 'email', 'iban', 'bic', 'account_name', 'payment_terms'];
  d jsonb := '{}';
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOREACH v IN ARRAY f LOOP
    d := d || jsonb_build_object(v, left(nullif(btrim(coalesce(p_data->>v, '')), ''), CASE WHEN v = 'payment_terms' THEN 500 ELSE 200 END));
  END LOOP;
  d := d || jsonb_build_object('country', upper(d->>'country'), 'vat_id', upper(regexp_replace(d->>'vat_id', '\s', '', 'g')),
    'iban', upper(regexp_replace(d->>'iban', '\s', '', 'g')), 'bic', upper(regexp_replace(d->>'bic', '\s', '', 'g')));
  IF d->>'country' IS NOT NULL AND d->>'country' !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code, like DE or BE'; END IF;
  IF d->>'vat_id' IS NOT NULL AND d->>'vat_id' !~ '^[A-Z]{2}[A-Z0-9+*.]{2,13}$' THEN RAISE EXCEPTION 'A VAT number starts with the country letters, like DE123456789'; END IF;
  IF d->>'iban' IS NOT NULL AND d->>'iban' !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{10,30}$' THEN RAISE EXCEPTION 'That IBAN does not look right. It starts with the country letters, like DE89 3704 0044 0532 0130 00'; END IF;
  IF d->>'bic' IS NOT NULL AND d->>'bic' !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' THEN RAISE EXCEPTION 'A BIC has 8 or 11 letters and digits, like COBADEFFXXX'; END IF;
  IF d->>'endpoint_id' IS NOT NULL AND d->>'endpoint_id' !~ '^([0-9]{4}|EM):\S{1,100}$' THEN RAISE EXCEPTION 'A Peppol ID looks like 0208:0123456789 (scheme, colon, number)'; END IF;
  IF d->>'email' IS NOT NULL AND d->>'email' !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'That email address does not look right'; END IF;
  INSERT INTO einvoice.eu_seller AS e (tenant_id, legal_name, trading_name, street, city, postal_code, country, vat_id, tax_number, legal_id, endpoint_id,
      contact_name, phone, email, iban, bic, account_name, payment_terms)
  VALUES (p_tenant, d->>'legal_name', d->>'trading_name', d->>'street', d->>'city', d->>'postal_code', d->>'country', d->>'vat_id', d->>'tax_number',
      d->>'legal_id', d->>'endpoint_id', d->>'contact_name', d->>'phone', d->>'email', d->>'iban', d->>'bic', d->>'account_name', d->>'payment_terms')
  ON CONFLICT (tenant_id) DO UPDATE SET legal_name = excluded.legal_name, trading_name = excluded.trading_name, street = excluded.street, city = excluded.city,
    postal_code = excluded.postal_code, country = excluded.country, vat_id = excluded.vat_id, tax_number = excluded.tax_number, legal_id = excluded.legal_id,
    endpoint_id = excluded.endpoint_id, contact_name = excluded.contact_name, phone = excluded.phone, email = excluded.email, iban = excluded.iban,
    bic = excluded.bic, account_name = excluded.account_name, payment_terms = excluded.payment_terms, updated_at = now()
  RETURNING * INTO r;
  RETURN to_jsonb(r) - 'tenant_id';
END $$;

CREATE OR REPLACE FUNCTION einvoice.eu_seller_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN (SELECT to_jsonb(e) - 'tenant_id' FROM einvoice.eu_seller e WHERE e.tenant_id = p_tenant);
END $$;

-- ---------- A customer's EU e-invoice details ----------
CREATE OR REPLACE FUNCTION einvoice.eu_save_buyer(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  b einvoice.buyers;
  v_country text; v_vat text; v_ep text; v_ref text; v_treat text;
  has jsonb := p_data;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO b FROM einvoice.buyers WHERE customer_id = p_customer AND tenant_id = p_tenant;
  -- Only the fields sent are changed
  v_country := upper(nullif(btrim(CASE WHEN has ? 'country' THEN has->>'country' ELSE b.country END), ''));
  v_vat := nullif(upper(regexp_replace(coalesce(CASE WHEN has ? 'vat_id' THEN has->>'vat_id' ELSE b.vat_number END, ''), '[\s.-]', '', 'g')), '');
  v_ep := nullif(regexp_replace(coalesce(CASE WHEN has ? 'endpoint_id' THEN has->>'endpoint_id' ELSE b.endpoint_id END, ''), '\s', '', 'g'), '');
  v_ref := left(nullif(btrim(coalesce(CASE WHEN has ? 'buyer_reference' THEN has->>'buyer_reference' ELSE b.buyer_reference END, '')), ''), 100);
  v_treat := nullif(CASE WHEN has ? 'vat_treatment' THEN has->>'vat_treatment' ELSE b.vat_treatment END, '');
  IF v_country IS NULL THEN RAISE EXCEPTION 'Choose the customer''s country first'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code, like DE or BE'; END IF;
  IF v_vat IS NOT NULL AND v_vat !~ '^[A-Z0-9]{5,20}$' THEN RAISE EXCEPTION 'Enter the VAT number without spaces or symbols'; END IF;
  IF v_ep IS NOT NULL AND v_ep !~ '^[0-9]{4}:\S{1,100}$' THEN RAISE EXCEPTION 'A Peppol ID looks like 0208:0123456789 (scheme, colon, number)'; END IF;
  IF v_treat IS NOT NULL AND v_treat NOT IN ('domestic', 'reverse_charge', 'intra_eu', 'export') THEN RAISE EXCEPTION 'Choose how VAT applies to this customer'; END IF;
  INSERT INTO einvoice.buyers (customer_id, tenant_id, vat_number, street, city, postal_code, country, buyer_reference, endpoint_id, vat_treatment)
  VALUES (p_customer, p_tenant, v_vat,
    left(nullif(btrim(coalesce(CASE WHEN has ? 'street' THEN has->>'street' ELSE b.street END, '')), ''), 200),
    left(nullif(btrim(coalesce(CASE WHEN has ? 'city' THEN has->>'city' ELSE b.city END, '')), ''), 100),
    left(nullif(btrim(coalesce(CASE WHEN has ? 'postal_code' THEN has->>'postal_code' ELSE b.postal_code END, '')), ''), 20),
    v_country, v_ref, v_ep, v_treat)
  ON CONFLICT (customer_id) DO UPDATE SET vat_number = excluded.vat_number, street = excluded.street, city = excluded.city,
    postal_code = excluded.postal_code, country = excluded.country, buyer_reference = excluded.buyer_reference,
    endpoint_id = excluded.endpoint_id, vat_treatment = excluded.vat_treatment, updated_at = now();
  -- The customer's email address lives on the customer
  IF has ? 'email' AND nullif(btrim(has->>'email'), '') IS NOT NULL THEN
    IF btrim(has->>'email') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'That email address does not look right'; END IF;
    UPDATE accounting.customers SET email = btrim(has->>'email') WHERE id = p_customer AND tenant_id = p_tenant;
  END IF;
END $$;

-- ---------- Email the e-invoice through the existing invoice email queue ----------
CREATE OR REPLACE FUNCTION einvoice.eu_email(p_tenant uuid, p_kind text, p_ref uuid, p_format text, p_xml text, p_to text DEFAULT NULL, p_message text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE d jsonb; v_to text; v_block text; v_id uuid; v_number text; v_label text; v_file text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind NOT IN ('invoice', 'credit_note') THEN RAISE EXCEPTION 'Choose an invoice or a credit note'; END IF;
  v_label := CASE p_format WHEN 'xrechnung' THEN 'XRechnung' WHEN 'zugferd' THEN 'ZUGFeRD' WHEN 'peppol' THEN 'Peppol BIS' END;
  IF v_label IS NULL THEN RAISE EXCEPTION 'Choose XRechnung, ZUGFeRD or Peppol BIS'; END IF;
  v_block := accounting.doc_email_blocker(p_tenant);
  IF v_block IS NOT NULL THEN RAISE EXCEPTION '%', v_block; END IF;
  IF char_length(coalesce(p_message, '')) > 2000 THEN RAISE EXCEPTION 'Keep the message under 2,000 characters'; END IF;
  IF p_xml IS NULL OR octet_length(p_xml) > 2000000 OR left(p_xml, 5) <> '<?xml' THEN RAISE EXCEPTION 'The e-invoice file is missing or too large'; END IF;
  d := accounting.doc_email_build(p_tenant, p_kind, p_ref, NULL, NULL);
  v_number := CASE WHEN p_kind = 'invoice' THEN (SELECT invoice_number FROM accounting.invoices WHERE id = p_ref AND tenant_id = p_tenant)
    ELSE (SELECT credit_number FROM accounting.credit_notes WHERE id = p_ref AND tenant_id = p_tenant) END;
  -- The file must be this document's e-invoice
  IF v_number IS NULL OR position('>' || replace(replace(replace(v_number, '&', '&amp;'), '<', '&lt;'), '>', '&gt;') || '<' IN p_xml) = 0 THEN
    RAISE EXCEPTION 'The e-invoice file does not match this document. Download it again';
  END IF;
  v_to := lower(btrim(coalesce(nullif(btrim(coalesce(p_to, '')), ''), d->>'to', '')));
  IF NOT accounting.doc_email_valid(v_to) THEN RAISE EXCEPTION 'Add an email address for % first', coalesce(d->>'name', 'this customer'); END IF;
  d := jsonb_set(d, '{subject}', to_jsonb(coalesce(d->>'subject', v_number) || ' (' || v_label || ' e-invoice attached)'));
  v_id := accounting.doc_email_queue(p_tenant, d, v_to, p_message);
  v_file := regexp_replace(v_number, '[^A-Za-z0-9._-]+', '-', 'g') || '-' || p_format || '.xml';
  UPDATE accounting.receipt_emails SET attachments = jsonb_build_array(jsonb_build_object(
      'filename', v_file, 'content', replace(encode(convert_to(p_xml, 'UTF8'), 'base64'), E'\n', ''))),
    details = coalesce(details, '{}'::jsonb) || jsonb_build_object('einvoice_format', p_format)
  WHERE id = v_id;
  RETURN jsonb_build_object('queued', true, 'to', v_to, 'file', v_file);
END $$;

-- ---------- The email sender now passes attachments to Resend (unchanged otherwise) ----------
CREATE OR REPLACE FUNCTION accounting.send_receipt_emails()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
      body := jsonb_strip_nulls(jsonb_build_object('from', '"' || replace(left(r.org, 80), '"', '') || '" <' || core.email_sender_address(r.tenant_id, sender) || '>', 'to', jsonb_build_array(r.to_address),
        'subject', r.subject, 'text', r.body, 'reply_to', r.reply_to, 'attachments', r.attachments)),
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
    UPDATE accounting.receipt_emails SET status = 'sending', request_id = request, sent_at = now(), attempts = attempts + 1 WHERE id = r.id;
    sent := sent + 1;
  END LOOP;
  RETURN jsonb_build_object('sent', sent, 'connected', true);
END;
$function$;

REVOKE ALL ON FUNCTION einvoice.eu_data(uuid, text, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.eu_save_seller(uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.eu_seller_get(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.eu_save_buyer(uuid, uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.eu_email(uuid, text, uuid, text, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.eu_data(uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.eu_save_seller(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.eu_seller_get(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.eu_save_buyer(uuid, uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.eu_email(uuid, text, uuid, text, text, text, text) TO authenticated;
