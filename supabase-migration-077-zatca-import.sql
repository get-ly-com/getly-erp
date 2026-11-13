-- Run after supabase-migration-076.
-- Recording ZATCA e-invoices issued elsewhere (first: InvoiceQ) in the books.
--
-- * The browser reads each ZATCA UBL 2.1 XML file and sends the fields it found plus the file itself.
--   einvoice.import_zatca records it as a posted invoice (or a credit note against the original),
--   under the document's own number, through the same triggers and functions as a typed invoice.
-- * The posted total must equal the document's tax-inclusive total exactly, or nothing is recorded.
-- * Each ZATCA UUID is recorded once per company, so importing the same files again is harmless.
-- * These documents were already cleared or reported by the other system, so they can never be
--   sent to ZATCA again from Get-ly (einvoice.block_reissue).
-- * p_dry runs the whole import and rolls it back, so the preview shows exactly what would happen.

CREATE TABLE einvoice.imports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('invoiceq', 'other')),
  zatca_uuid UUID NOT NULL,
  doc_kind TEXT NOT NULL CHECK (doc_kind IN ('invoice', 'credit', 'debit')),
  flow TEXT CHECK (flow IN ('standard', 'simplified')),
  number TEXT NOT NULL CHECK (length(number) BETWEEN 1 AND 120),
  issue_date DATE NOT NULL,
  buyer_name TEXT CHECK (length(buyer_name) <= 300),
  buyer_vat TEXT CHECK (length(buyer_vat) <= 30),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  total_excl NUMERIC(14, 2) NOT NULL,
  vat_total NUMERIC(14, 2) NOT NULL,
  total_incl NUMERIC(14, 2) NOT NULL,
  qr TEXT CHECK (length(qr) <= 4000),
  xml TEXT CHECK (length(xml) <= 500000),
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  credit_note_id UUID REFERENCES accounting.credit_notes(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, zatca_uuid)
);
CREATE INDEX idx_einvoice_imports_tenant ON einvoice.imports (tenant_id, issue_date DESC);
ALTER TABLE einvoice.imports ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON einvoice.imports FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON einvoice.imports TO authenticated;

CREATE FUNCTION einvoice.block_reissue()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM einvoice.imports i WHERE i.tenant_id = NEW.tenant_id
             AND (i.invoice_id = NEW.source_id OR i.credit_note_id = NEW.source_id)) THEN
    RAISE EXCEPTION 'This document was already cleared with ZATCA through InvoiceQ, so it can''t be sent again';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER a_block_reissue BEFORE INSERT ON einvoice.documents FOR EACH ROW EXECUTE FUNCTION einvoice.block_reissue();

-- p_doc: {provider, uuid, kind, flow, number, issue_date, billing_reference, currency, buyer_name, buyer_vat,
--         seller_vat, total_excl, vat_total, total_incl, qr, lines: [{description, quantity, unit_price, percent}]}
CREATE FUNCTION einvoice.import_zatca(p_tenant UUID, p_doc JSONB, p_xml TEXT, p_dry BOOLEAN DEFAULT true)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT; kind TEXT := p_doc->>'kind'; num TEXT := btrim(coalesce(p_doc->>'number', ''));
  issued DATE; total NUMERIC; vat NUMERIC; excl NUMERIC; cust UUID; inv accounting.invoices; orig accounting.invoices;
  line JSONB; items JSONB := '[]'::jsonb; rate_id UUID; pct NUMERIC; new_cn UUID; own_vat TEXT;
  result JSON; buyer TEXT; created_customer BOOLEAN := false;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  base := accounting.base_currency(p_tenant);

  IF coalesce(p_doc->>'uuid', '') !~ '^[0-9a-fA-F-]{36}$' THEN
    RETURN json_build_object('status', 'failed', 'message', 'The file has no ZATCA UUID');
  END IF;
  IF EXISTS (SELECT 1 FROM einvoice.imports WHERE tenant_id = p_tenant AND zatca_uuid = (p_doc->>'uuid')::uuid) THEN
    RETURN json_build_object('status', 'duplicate', 'message', 'Already recorded');
  END IF;
  IF kind NOT IN ('invoice', 'credit', 'debit') OR num = '' OR coalesce(p_doc->>'issue_date', '') !~ '^\d{4}-\d{2}-\d{2}$' THEN
    RETURN json_build_object('status', 'failed', 'message', 'The file is missing its number, date or document type');
  END IF;
  issued := (p_doc->>'issue_date')::date;
  total := round((p_doc->>'total_incl')::numeric, 2);
  vat := round((p_doc->>'vat_total')::numeric, 2);
  excl := round((p_doc->>'total_excl')::numeric, 2);
  IF upper(coalesce(p_doc->>'currency', '')) <> base THEN
    RETURN json_build_object('status', 'failed', 'message', format('It is in %s; only %s documents can be recorded for now', p_doc->>'currency', base));
  END IF;
  SELECT nullif(btrim(vat_number), '') INTO own_vat FROM einvoice.profiles WHERE tenant_id = p_tenant AND vat_number IS NOT NULL LIMIT 1;
  IF own_vat IS NOT NULL AND nullif(btrim(p_doc->>'seller_vat'), '') IS NOT NULL AND btrim(p_doc->>'seller_vat') <> own_vat THEN
    RETURN json_build_object('status', 'failed', 'message', format('It was issued by VAT number %s, not this company (%s)', p_doc->>'seller_vat', own_vat));
  END IF;

  BEGIN
    IF kind = 'credit' THEN
      SELECT * INTO orig FROM accounting.invoices WHERE tenant_id = p_tenant AND invoice_number = btrim(coalesce(p_doc->>'billing_reference', ''));
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Import the original invoice % first', coalesce(nullif(p_doc->>'billing_reference', ''), '(not given in the file)');
      END IF;
      -- Like accounting.create_credit_note, but with the document's own VAT: Get-ly would spread VAT
      -- across the whole original invoice, which is wrong when it mixed rates.
      IF orig.status NOT IN ('sent', 'partial') THEN RAISE EXCEPTION 'Invoice % has no balance left to credit', orig.invoice_number; END IF;
      IF total <= 0 OR vat < 0 OR vat > total THEN RAISE EXCEPTION 'The credit note amounts don''t add up'; END IF;
      IF total > orig.amount - orig.amount_paid - orig.amount_credited THEN
        RAISE EXCEPTION 'That is more than the % still owed on %', orig.amount - orig.amount_paid - orig.amount_credited, orig.invoice_number;
      END IF;
      PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 2));
      INSERT INTO accounting.credit_notes (tenant_id, invoice_id, credit_number, credit_date, amount, tax_amount, reason, refund_account_id, base_amount)
      VALUES (p_tenant, orig.id,
        'CN-' || lpad(((SELECT coalesce(max(substring(credit_number FROM '\d+$')::bigint), 0) + 1 FROM accounting.credit_notes WHERE tenant_id = p_tenant))::text, 4, '0'),
        issued, total, vat, left('ZATCA credit note ' || num, 200), NULL, total)
      RETURNING id INTO new_cn;
      PERFORM accounting.insert_entry(p_tenant, issued, 'Credit note ' || num || ' for ' || orig.invoice_number, 'credit_note', new_cn, NULL,
        jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1200'), 'credit', total))
        || CASE WHEN total - vat > 0 THEN jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', total - vat, 'cost_center_id', orig.cost_center_id)) ELSE '[]'::jsonb END
        || CASE WHEN vat > 0 THEN jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2100'), 'debit', vat)) ELSE '[]'::jsonb END);
      UPDATE accounting.invoices SET updated_at = now() WHERE id = orig.id;
      INSERT INTO einvoice.imports (tenant_id, provider, zatca_uuid, doc_kind, flow, number, issue_date, buyer_name, buyer_vat, currency,
        total_excl, vat_total, total_incl, qr, xml, invoice_id, credit_note_id, created_by)
      VALUES (p_tenant, coalesce(p_doc->>'provider', 'invoiceq'), (p_doc->>'uuid')::uuid, kind, p_doc->>'flow', num, issued,
        left(p_doc->>'buyer_name', 300), left(p_doc->>'buyer_vat', 30), base, excl, vat, total, left(p_doc->>'qr', 4000), left(p_xml, 500000),
        orig.id, new_cn, auth.uid());
      result := json_build_object('status', CASE WHEN p_dry THEN 'ready' ELSE 'recorded' END, 'kind', kind, 'number', num,
        'against', orig.invoice_number, 'total', total, 'vat', vat);
    ELSE
      -- The customer: by VAT number, then by name, else a new one
      buyer := coalesce(nullif(btrim(p_doc->>'buyer_name'), ''), CASE WHEN p_doc->>'flow' = 'simplified' THEN 'Cash customer' END);
      IF buyer IS NULL THEN RAISE EXCEPTION 'The file has no buyer name'; END IF;
      IF nullif(btrim(p_doc->>'buyer_vat'), '') IS NOT NULL THEN
        SELECT b.customer_id INTO cust FROM einvoice.buyers b JOIN accounting.customers c ON c.id = b.customer_id
          WHERE b.tenant_id = p_tenant AND b.vat_number = btrim(p_doc->>'buyer_vat') LIMIT 1;
      END IF;
      IF cust IS NULL THEN
        SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(buyer) ORDER BY created_at LIMIT 1;
      END IF;
      IF cust IS NULL THEN
        INSERT INTO accounting.customers (tenant_id, name) VALUES (p_tenant, left(buyer, 200)) RETURNING id INTO cust;
        created_customer := true;
      END IF;
      IF nullif(btrim(p_doc->>'buyer_vat'), '') IS NOT NULL THEN
        INSERT INTO einvoice.buyers (customer_id, tenant_id, vat_number) VALUES (cust, p_tenant, left(btrim(p_doc->>'buyer_vat'), 30))
        ON CONFLICT (customer_id) DO UPDATE SET vat_number = coalesce(einvoice.buyers.vat_number, EXCLUDED.vat_number);
      END IF;

      -- One tax rate per VAT percent, reusing the company's own
      FOR line IN SELECT * FROM jsonb_array_elements(coalesce(p_doc->'lines', '[]'::jsonb)) LOOP
        pct := round(coalesce((line->>'percent')::numeric, 0), 2);
        rate_id := NULL;
        IF pct > 0 THEN
          SELECT id INTO rate_id FROM accounting.tax_rates WHERE tenant_id = p_tenant AND is_active AND rate = pct ORDER BY created_at LIMIT 1;
          IF rate_id IS NULL THEN
            INSERT INTO accounting.tax_rates (tenant_id, name, rate) VALUES (p_tenant, 'VAT ' || pct::text || '%', pct) RETURNING id INTO rate_id;
          END IF;
        END IF;
        items := items || jsonb_build_object('description', left(coalesce(nullif(btrim(line->>'description'), ''), 'Item'), 300),
          'quantity', line->'quantity', 'unit_price', line->'unit_price', 'tax_rate_id', coalesce(rate_id::text, ''));
      END LOOP;
      IF jsonb_array_length(items) = 0 THEN RAISE EXCEPTION 'The file has no invoice lines'; END IF;

      INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_number, invoice_date, due_date, line_items, currency, description)
      VALUES (p_tenant, cust, num, issued, issued, items, base,
        left(format('ZATCA %s %s, recorded from %s (UUID %s)', CASE kind WHEN 'debit' THEN 'debit note' ELSE 'invoice' END, num,
          CASE WHEN p_doc->>'provider' = 'invoiceq' THEN 'InvoiceQ' ELSE 'another system' END, p_doc->>'uuid'), 500))
      RETURNING * INTO inv;
      UPDATE accounting.invoices SET status = 'sent' WHERE id = inv.id RETURNING * INTO inv;
      IF inv.amount <> total OR inv.tax_amount <> vat THEN
        RAISE EXCEPTION 'Get-ly works this out as % with % VAT, but the ZATCA document says % with % VAT', inv.amount, inv.tax_amount, total, vat;
      END IF;
      INSERT INTO einvoice.imports (tenant_id, provider, zatca_uuid, doc_kind, flow, number, issue_date, buyer_name, buyer_vat, currency,
        total_excl, vat_total, total_incl, qr, xml, invoice_id, created_by)
      VALUES (p_tenant, coalesce(p_doc->>'provider', 'invoiceq'), (p_doc->>'uuid')::uuid, kind, p_doc->>'flow', num, issued,
        left(buyer, 300), left(p_doc->>'buyer_vat', 30), base, excl, vat, total, left(p_doc->>'qr', 4000), left(p_xml, 500000), inv.id, auth.uid());
      result := json_build_object('status', CASE WHEN p_dry THEN 'ready' ELSE 'recorded' END, 'kind', kind, 'number', num,
        'customer', buyer, 'new_customer', created_customer, 'total', total, 'vat', vat, 'invoice_id', CASE WHEN p_dry THEN NULL ELSE inv.id END);
    END IF;
    IF p_dry THEN RAISE EXCEPTION USING ERRCODE = 'P0099', MESSAGE = 'dry run'; END IF;
  EXCEPTION
    WHEN SQLSTATE 'P0099' THEN RETURN result;
    WHEN OTHERS THEN RETURN json_build_object('status', 'failed', 'kind', kind, 'number', num, 'message', SQLERRM);
  END;
  RETURN result;
END;
$$;

CREATE FUNCTION einvoice.imports_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT coalesce(json_agg(json_build_object('id', i.id, 'provider', i.provider, 'kind', i.doc_kind, 'flow', i.flow, 'number', i.number,
      'issue_date', i.issue_date, 'buyer_name', i.buyer_name, 'total', i.total_incl, 'vat', i.vat_total, 'invoice_id', i.invoice_id,
      'uuid', i.zatca_uuid, 'created_at', i.created_at) ORDER BY i.issue_date DESC, i.created_at DESC), '[]'::json) INTO result
  FROM (SELECT * FROM einvoice.imports WHERE tenant_id = p_tenant ORDER BY issue_date DESC, created_at DESC LIMIT 300) i;
  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION einvoice.import_zatca(UUID, JSONB, TEXT, BOOLEAN), einvoice.imports_list(UUID) FROM public, anon;
GRANT EXECUTE ON FUNCTION einvoice.import_zatca(UUID, JSONB, TEXT, BOOLEAN), einvoice.imports_list(UUID) TO authenticated;
REVOKE ALL ON FUNCTION einvoice.block_reissue() FROM public, anon, authenticated;
NOTIFY pgrst, 'reload schema';
