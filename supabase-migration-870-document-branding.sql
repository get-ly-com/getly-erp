-- 870: Branded documents. One letterhead per company (logo, legal name, address, tax and registration numbers,
-- bank details, payment terms, footer note, accent colour, paper size) plus per-document options for the
-- invoice, quote, purchase order, receipt and payslip. The print views share one component
-- (frontend/components/BrandedDocument.tsx) and print CSS, so "Save as PDF" in the browser gives a proper A4 page.
--
-- Also adds two print helpers: accounting.document_purchase_order (a PO print view did not exist) and
-- accounting.document_einvoice (the signed ZATCA QR for an invoice, so it prints on the invoice itself).
--
-- Logos live in the public bucket doc-logos at doc-logos/<tenant>/<random>.<png|jpg|webp>. Public because the
-- logo goes on documents sent to customers and suppliers; only owners and admins of that company can upload,
-- replace or delete files in its folder, and only members can list it. No SVG (it can carry scripts).
--
-- Reads need membership only (any role, viewers too: they print documents). Writes need accounting.require_manager
-- (owners and admins, or anyone the Access Brain allows). Every DELETE and UPDATE has a WHERE (pg_safeupdate).

CREATE TABLE IF NOT EXISTS accounting.document_branding (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  legal_name TEXT,
  address TEXT,
  tax_label TEXT NOT NULL DEFAULT 'Tax number',
  tax_number TEXT,
  registration_number TEXT,
  phone TEXT,
  email TEXT,
  website TEXT,
  bank_details TEXT,
  payment_terms TEXT,
  footer_note TEXT,
  accent_color TEXT NOT NULL DEFAULT '#1f2937' CHECK (accent_color ~ '^#[0-9a-f]{6}$'),
  logo_path TEXT,
  paper TEXT NOT NULL DEFAULT 'A4' CHECK (paper IN ('A4', 'Letter')),
  options JSONB NOT NULL DEFAULT '{}'::jsonb,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE accounting.document_branding ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.document_branding FROM anon, authenticated;

-- What each document shows when the company has not chosen
CREATE OR REPLACE FUNCTION accounting.document_option_defaults()
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT '{
    "invoice":        {"title": "Invoice",         "show_logo": true, "show_tax_number": true,  "show_bank": true,  "show_terms": true,  "note": ""},
    "quote":          {"title": "Quote",           "show_logo": true, "show_tax_number": true,  "show_bank": false, "show_terms": true,  "note": ""},
    "purchase_order": {"title": "Purchase order",  "show_logo": true, "show_tax_number": true,  "show_bank": false, "show_terms": true,  "note": ""},
    "receipt":        {"title": "Payment receipt", "show_logo": true, "show_tax_number": true,  "show_bank": false, "show_terms": false, "note": ""},
    "payslip":        {"title": "Payslip",         "show_logo": true, "show_tax_number": false, "show_bank": false, "show_terms": false, "note": ""}
  }'::jsonb;
$$;

CREATE OR REPLACE FUNCTION accounting.is_member_of(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid());
$$;

-- The letterhead as the print views use it. Blank fields fall back to the e-invoicing seller profile, then the company name.
CREATE OR REPLACE FUNCTION accounting.document_branding(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE b accounting.document_branding; ep record; v_role text; v_defaults jsonb := accounting.document_option_defaults();
  v_opts jsonb := '{}'::jsonb; k text; v_addr text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO b FROM accounting.document_branding WHERE tenant_id = p_tenant;
  SELECT p.seller_name, p.vat_number, p.seller_id, p.street, p.building, p.district, p.city, p.postal_code
    INTO ep FROM einvoice.profiles p WHERE p.tenant_id = p_tenant ORDER BY p.updated_at DESC NULLS LAST LIMIT 1;
  v_addr := nullif(concat_ws(', ', nullif(btrim(concat_ws(' ', ep.building, ep.street)), ''), ep.district,
    nullif(btrim(concat_ws(' ', ep.city, ep.postal_code)), '')), '');

  FOR k IN SELECT jsonb_object_keys(v_defaults) LOOP
    v_opts := v_opts || jsonb_build_object(k, (v_defaults->k) || coalesce(b.options->k, '{}'::jsonb));
  END LOOP;

  RETURN jsonb_build_object(
    'saved', b.tenant_id IS NOT NULL,
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'legal_name', coalesce(nullif(b.legal_name, ''), nullif(ep.seller_name, ''), (SELECT name FROM public.tenants WHERE id = p_tenant)),
    'address', coalesce(nullif(b.address, ''), v_addr),
    'tax_label', coalesce(b.tax_label, CASE WHEN ep.vat_number IS NOT NULL THEN 'VAT number' ELSE 'Tax number' END),
    'tax_number', coalesce(nullif(b.tax_number, ''), nullif(ep.vat_number, '')),
    'registration_number', coalesce(nullif(b.registration_number, ''), nullif(ep.seller_id, '')),
    'phone', b.phone, 'email', b.email, 'website', b.website,
    'bank_details', b.bank_details, 'payment_terms', b.payment_terms, 'footer_note', b.footer_note,
    'accent_color', coalesce(b.accent_color, '#1f2937'),
    'logo_path', b.logo_path,
    'paper', coalesce(b.paper, 'A4'),
    'options', v_opts,
    'updated_at', b.updated_at,
    'can_edit', v_role IN ('owner', 'admin'));
END $$;

CREATE OR REPLACE FUNCTION accounting.save_document_branding(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_defaults jsonb := accounting.document_option_defaults();
  v_in jsonb := CASE WHEN jsonb_typeof(p_data->'options') = 'object' THEN p_data->'options' ELSE '{}'::jsonb END;
  v_opts jsonb := '{}'::jsonb; k text; o jsonb; v_title text; v_note text;
  v_legal text := nullif(btrim(coalesce(p_data->>'legal_name', '')), '');
  v_address text := nullif(btrim(coalesce(p_data->>'address', '')), '');
  v_tax_label text := coalesce(nullif(btrim(coalesce(p_data->>'tax_label', '')), ''), 'Tax number');
  v_tax text := nullif(btrim(coalesce(p_data->>'tax_number', '')), '');
  v_reg text := nullif(btrim(coalesce(p_data->>'registration_number', '')), '');
  v_phone text := nullif(btrim(coalesce(p_data->>'phone', '')), '');
  v_email text := nullif(lower(btrim(coalesce(p_data->>'email', ''))), '');
  v_web text := nullif(btrim(coalesce(p_data->>'website', '')), '');
  v_bank text := nullif(btrim(coalesce(p_data->>'bank_details', '')), '');
  v_terms text := nullif(btrim(coalesce(p_data->>'payment_terms', '')), '');
  v_footer text := nullif(btrim(coalesce(p_data->>'footer_note', '')), '');
  v_color text := coalesce(nullif(lower(btrim(coalesce(p_data->>'accent_color', ''))), ''), '#1f2937');
  v_paper text := coalesce(nullif(btrim(coalesce(p_data->>'paper', '')), ''), 'A4');
  v_logo text := nullif(btrim(coalesce(p_data->>'logo_path', '')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(v_legal) > 200 THEN RAISE EXCEPTION 'Keep the legal name under 200 characters'; END IF;
  IF char_length(v_address) > 500 THEN RAISE EXCEPTION 'Keep the address under 500 characters'; END IF;
  IF char_length(v_tax_label) > 40 THEN RAISE EXCEPTION 'Keep the tax label under 40 characters'; END IF;
  IF char_length(v_tax) > 50 THEN RAISE EXCEPTION 'Keep the tax number under 50 characters'; END IF;
  IF char_length(v_reg) > 60 THEN RAISE EXCEPTION 'Keep the registration number under 60 characters'; END IF;
  IF char_length(v_phone) > 40 THEN RAISE EXCEPTION 'Keep the phone number under 40 characters'; END IF;
  IF v_email IS NOT NULL AND (v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR char_length(v_email) > 200) THEN
    RAISE EXCEPTION 'Check the email address'; END IF;
  IF char_length(v_web) > 200 THEN RAISE EXCEPTION 'Keep the website under 200 characters'; END IF;
  IF char_length(v_bank) > 600 THEN RAISE EXCEPTION 'Keep the bank details under 600 characters'; END IF;
  IF char_length(v_terms) > 600 THEN RAISE EXCEPTION 'Keep the payment terms under 600 characters'; END IF;
  IF char_length(v_footer) > 400 THEN RAISE EXCEPTION 'Keep the footer note under 400 characters'; END IF;
  IF v_color !~ '^#[0-9a-f]{6}$' THEN RAISE EXCEPTION 'Pick a colour like #1f6feb'; END IF;
  IF v_paper NOT IN ('A4', 'Letter') THEN RAISE EXCEPTION 'Paper size is A4 or Letter'; END IF;
  IF v_logo IS NOT NULL THEN
    IF v_logo !~ ('^' || p_tenant::text || '/[A-Za-z0-9-]{1,60}\.(png|jpg|jpeg|webp)$') THEN
      RAISE EXCEPTION 'Upload the logo again'; END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'doc-logos' AND name = v_logo) THEN
      RAISE EXCEPTION 'The logo upload did not finish. Upload it again.'; END IF;
  END IF;

  -- Only known document kinds and known keys are kept
  FOR k IN SELECT jsonb_object_keys(v_defaults) LOOP
    o := CASE WHEN jsonb_typeof(v_in->k) = 'object' THEN v_in->k ELSE '{}'::jsonb END;
    v_title := coalesce(nullif(btrim(coalesce(o->>'title', '')), ''), v_defaults->k->>'title');
    v_note := btrim(coalesce(o->>'note', ''));
    IF char_length(v_title) > 40 THEN RAISE EXCEPTION 'Keep document titles under 40 characters'; END IF;
    IF char_length(v_note) > 400 THEN RAISE EXCEPTION 'Keep document notes under 400 characters'; END IF;
    v_opts := v_opts || jsonb_build_object(k, jsonb_build_object(
      'title', v_title,
      'show_logo', coalesce((o->>'show_logo')::boolean, (v_defaults->k->>'show_logo')::boolean),
      'show_tax_number', coalesce((o->>'show_tax_number')::boolean, (v_defaults->k->>'show_tax_number')::boolean),
      'show_bank', coalesce((o->>'show_bank')::boolean, (v_defaults->k->>'show_bank')::boolean),
      'show_terms', coalesce((o->>'show_terms')::boolean, (v_defaults->k->>'show_terms')::boolean),
      'note', v_note));
  END LOOP;

  INSERT INTO accounting.document_branding AS d (tenant_id, legal_name, address, tax_label, tax_number, registration_number,
    phone, email, website, bank_details, payment_terms, footer_note, accent_color, logo_path, paper, options, updated_by, updated_at)
  VALUES (p_tenant, v_legal, v_address, v_tax_label, v_tax, v_reg, v_phone, v_email, v_web, v_bank, v_terms, v_footer,
    v_color, v_logo, v_paper, v_opts, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET legal_name = EXCLUDED.legal_name, address = EXCLUDED.address,
    tax_label = EXCLUDED.tax_label, tax_number = EXCLUDED.tax_number, registration_number = EXCLUDED.registration_number,
    phone = EXCLUDED.phone, email = EXCLUDED.email, website = EXCLUDED.website, bank_details = EXCLUDED.bank_details,
    payment_terms = EXCLUDED.payment_terms, footer_note = EXCLUDED.footer_note, accent_color = EXCLUDED.accent_color,
    logo_path = EXCLUDED.logo_path, paper = EXCLUDED.paper, options = EXCLUDED.options,
    updated_by = EXCLUDED.updated_by, updated_at = now()
  WHERE d.tenant_id = p_tenant;

  RETURN accounting.document_branding(p_tenant);
END $$;

-- Delete path: back to the defaults. Returns the old logo path so the page can remove the file too.
CREATE OR REPLACE FUNCTION accounting.reset_document_branding(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_logo text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.document_branding WHERE tenant_id = p_tenant RETURNING logo_path INTO v_logo;
  RETURN jsonb_build_object('removed_logo', v_logo, 'branding', accounting.document_branding(p_tenant));
END $$;

-- Purchase order print view: the order, its lines and the supplier
CREATE OR REPLACE FUNCTION accounting.document_purchase_order(p_tenant uuid, p_po uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE o accounting.purchase_orders; v jsonb; v_lines jsonb; v_sub numeric;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO o FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT jsonb_build_object('name', x.name, 'email', x.email, 'phone', x.phone, 'address', x.address, 'tax_number', x.tax_number)
    INTO v FROM accounting.vendors x WHERE x.id = o.vendor_id AND x.tenant_id = p_tenant;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', l->>'description',
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 0),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'amount', round(coalesce(nullif(l->>'quantity', '')::numeric, 0) * coalesce(nullif(l->>'unit_price', '')::numeric, 0), 2),
      'tax', (SELECT t.name FROM accounting.tax_rates t WHERE t.tenant_id = p_tenant
                AND t.id::text = nullif(l->>'tax_rate_id', ''))) ORDER BY n), '[]'::jsonb),
    coalesce(sum(round(coalesce(nullif(l->>'quantity', '')::numeric, 0) * coalesce(nullif(l->>'unit_price', '')::numeric, 0), 2)), 0)
  INTO v_lines, v_sub
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(o.line_items) = 'array' THEN o.line_items ELSE '[]'::jsonb END) WITH ORDINALITY AS e(l, n);

  RETURN jsonb_build_object(
    'id', o.id, 'number', o.po_number, 'status', o.status, 'order_date', o.order_date, 'expected_date', o.expected_date,
    'currency', o.currency, 'notes', o.notes, 'total', o.amount,
    'subtotal', CASE WHEN jsonb_array_length(v_lines) > 0 THEN v_sub ELSE o.amount END,
    'tax', CASE WHEN jsonb_array_length(v_lines) > 0 THEN greatest(round(o.amount - v_sub, 2), 0) ELSE 0 END,
    'approved', o.status IN ('approved', 'billed'),
    'approved_at', CASE WHEN o.status IN ('approved', 'billed') THEN o.decided_at END,
    'supplier_promised_date', o.supplier_promised_date,
    'vendor', coalesce(v, '{}'::jsonb), 'lines', v_lines);
END $$;

-- The signed e-invoice for an invoice (if any), so its QR prints on the invoice
CREATE OR REPLACE FUNCTION accounting.document_einvoice(p_tenant uuid, p_invoice uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT jsonb_build_object('number', d.number, 'status', d.status, 'qr', d.qr, 'uuid', d.uuid, 'issued_at', d.issue_at)
    INTO r FROM einvoice.documents d
   WHERE d.tenant_id = p_tenant AND d.source_type = 'invoice' AND d.source_id = p_invoice
     AND d.status IN ('cleared', 'reported', 'demo') AND d.qr IS NOT NULL
   ORDER BY d.created_at DESC LIMIT 1;
  RETURN r;
END $$;

-- Logo storage: doc-logos/<tenant>/<file>
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('doc-logos', 'doc-logos', true, 1048576, ARRAY['image/png', 'image/jpeg', 'image/webp'])
ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.can_manage_document_logo(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE folders text[] := storage.foldername(p_name); v_tenant uuid;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 1 THEN RETURN false; END IF;
  BEGIN v_tenant := folders[1]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
END $$;

CREATE OR REPLACE FUNCTION accounting.can_see_document_logo(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE folders text[] := storage.foldername(p_name); v_tenant uuid;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 1 THEN RETURN false; END IF;
  BEGIN v_tenant := folders[1]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN accounting.is_member_of(v_tenant);
END $$;

DROP POLICY IF EXISTS doc_logos_read ON storage.objects;
CREATE POLICY doc_logos_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'doc-logos' AND accounting.can_see_document_logo(name));
DROP POLICY IF EXISTS doc_logos_upload ON storage.objects;
CREATE POLICY doc_logos_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'doc-logos' AND accounting.can_manage_document_logo(name));
DROP POLICY IF EXISTS doc_logos_delete ON storage.objects;
CREATE POLICY doc_logos_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'doc-logos' AND accounting.can_manage_document_logo(name));

REVOKE ALL ON FUNCTION accounting.document_option_defaults(), accounting.is_member_of(uuid),
  accounting.document_branding(uuid), accounting.save_document_branding(uuid, jsonb), accounting.reset_document_branding(uuid),
  accounting.document_purchase_order(uuid, uuid), accounting.document_einvoice(uuid, uuid),
  accounting.can_manage_document_logo(text), accounting.can_see_document_logo(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.document_branding(uuid), accounting.save_document_branding(uuid, jsonb),
  accounting.reset_document_branding(uuid), accounting.document_purchase_order(uuid, uuid), accounting.document_einvoice(uuid, uuid),
  accounting.can_manage_document_logo(text), accounting.can_see_document_logo(text) TO authenticated;

-- What the invoice print needs beyond the invoice API: the buyer's address and tax number, and the e-invoice QR
CREATE OR REPLACE FUNCTION accounting.document_invoice_extras(p_tenant uuid, p_invoice uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE i record; c jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT id, customer_id INTO i FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF i.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT jsonb_build_object('address', x.address, 'tax_number', x.tax_number, 'phone', x.phone)
    INTO c FROM accounting.customers x WHERE x.id = i.customer_id AND x.tenant_id = p_tenant;
  RETURN jsonb_build_object('customer', coalesce(c, '{}'::jsonb), 'einvoice', accounting.document_einvoice(p_tenant, p_invoice));
END $$;
REVOKE ALL ON FUNCTION accounting.document_invoice_extras(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.document_invoice_extras(uuid, uuid) TO authenticated;
