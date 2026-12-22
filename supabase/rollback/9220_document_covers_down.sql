-- Undo 9220. Put the previous app version back first. Saved cover and closing text is dropped the next time a company saves its letterhead.
DROP FUNCTION IF EXISTS accounting.document_credit_note_einvoice(uuid, uuid);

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

CREATE OR REPLACE FUNCTION accounting.save_document_branding(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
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
  /*genome-track*/ BEGIN PERFORM platform.track('accounting.save_document_branding', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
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
END $function$;

