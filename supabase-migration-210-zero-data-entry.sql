-- Zero data entry: bills and receipts arrive by forwarded email, upload/photo, or (flagged) WhatsApp,
-- get read by Claude, and wait in the bill inbox (107) as a draft bill OR expense for one-click confirm.
-- Additive on top of 107: a kind per capture (bill | expense), a link to the expense it became, a 'whatsapp'
-- source, WhatsApp sender numbers per company, and server-only functions the inbound webhooks call with the
-- service role (they have no signed-in user, so they can't go through require_member).

ALTER TABLE accounting.bill_captures
  ADD COLUMN IF NOT EXISTS kind TEXT NOT NULL DEFAULT 'bill' CHECK (kind IN ('bill', 'expense')),
  ADD COLUMN IF NOT EXISTS expense_id UUID REFERENCES accounting.expenses(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS sender TEXT CHECK (length(sender) <= 320);
CREATE INDEX IF NOT EXISTS idx_bill_captures_expense ON accounting.bill_captures (expense_id);

-- Widen the source list (107 + einvoice) with whatsapp
ALTER TABLE accounting.bill_captures DROP CONSTRAINT IF EXISTS bill_captures_source_check;
ALTER TABLE accounting.bill_captures ADD CONSTRAINT bill_captures_source_check
  CHECK (source IN ('upload', 'email', 'einvoice', 'whatsapp'));

CREATE TABLE IF NOT EXISTS accounting.bill_capture_whatsapp_senders (
  phone TEXT PRIMARY KEY CHECK (phone ~ '^[0-9]{7,15}$'),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  created_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_bill_capture_wa_tenant ON accounting.bill_capture_whatsapp_senders (tenant_id);
ALTER TABLE accounting.bill_capture_whatsapp_senders ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.bill_capture_whatsapp_senders FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
GRANT SELECT ON accounting.bill_capture_whatsapp_senders TO authenticated;

-- ---------- signed-in user ----------
CREATE OR REPLACE FUNCTION accounting.bill_capture_set_kind(p_tenant uuid, p_capture uuid, p_kind text)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind NOT IN ('bill', 'expense') THEN RAISE EXCEPTION 'Pick bill or expense'; END IF;
  UPDATE accounting.bill_captures SET kind = p_kind, updated_at = now()
  WHERE id = p_capture AND tenant_id = p_tenant AND status NOT IN ('created', 'rejected');
  IF NOT FOUND THEN RAISE EXCEPTION 'This item has already been dealt with'; END IF;
  RETURN json_build_object('id', p_capture, 'kind', p_kind);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_link_expense(p_tenant uuid, p_capture uuid, p_expense uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.expenses WHERE id = p_expense AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That expense isn''t in this company';
  END IF;
  UPDATE accounting.bill_captures SET status = 'created', kind = 'expense', expense_id = p_expense, updated_at = now()
  WHERE id = p_capture AND tenant_id = p_tenant AND status NOT IN ('created', 'rejected');
  IF NOT FOUND THEN RAISE EXCEPTION 'This item has already been dealt with'; END IF;
  RETURN json_build_object('id', p_capture, 'status', 'created', 'expense_id', p_expense);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_whatsapp_add(p_tenant uuid, p_phone text)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v !~ '^[0-9]{7,15}$' THEN RAISE EXCEPTION 'Enter the number with its country code'; END IF;
  INSERT INTO accounting.bill_capture_whatsapp_senders (phone, tenant_id) VALUES (v, p_tenant)
  ON CONFLICT (phone) DO NOTHING;
  IF NOT EXISTS (SELECT 1 FROM accounting.bill_capture_whatsapp_senders WHERE phone = v AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That number is already linked to another company';
  END IF;
  RETURN json_build_object('phone', v);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_whatsapp_remove(p_tenant uuid, p_phone text)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.bill_capture_whatsapp_senders WHERE tenant_id = p_tenant AND phone = p_phone;
  RETURN json_build_object('success', true);
END;
$function$;

-- ---------- inbound webhooks (service role only) ----------
CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_tenant_by_token(p_token text)
 RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT tenant_id FROM accounting.bill_capture_settings WHERE inbox_token = lower(p_token);
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_tenant_by_phone(p_phone text)
 RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT tenant_id FROM accounting.bill_capture_whatsapp_senders WHERE phone = regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_add(p_tenant uuid, p_path text, p_name text, p_source text, p_sender text, p_kind text DEFAULT 'bill')
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_meta jsonb;
  v_id uuid;
BEGIN
  IF p_source NOT IN ('email', 'whatsapp') THEN RAISE EXCEPTION 'Unknown source'; END IF;
  IF p_path IS NULL OR split_part(p_path, '/', 1) <> p_tenant::text THEN RAISE EXCEPTION 'Wrong folder'; END IF;
  SELECT o.metadata INTO v_meta FROM storage.objects o WHERE o.bucket_id = 'bill-inbox' AND o.name = p_path;
  IF v_meta IS NULL THEN RAISE EXCEPTION 'Upload the file first'; END IF;
  INSERT INTO accounting.bill_captures (tenant_id, storage_path, file_name, mime_type, size_bytes, source, sender, kind, uploaded_by)
  VALUES (p_tenant, p_path, left(coalesce(nullif(btrim(p_name), ''), 'Bill'), 200), v_meta->>'mimetype',
    (v_meta->>'size')::bigint, p_source, left(p_sender, 320), CASE WHEN p_kind = 'expense' THEN 'expense' ELSE 'bill' END, NULL)
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'status', 'new');
END;
$function$;

-- Same as 107's bill_capture_save_extraction, without the signed-in member check
CREATE OR REPLACE FUNCTION accounting.bill_capture_srv_save(p_tenant uuid, p_capture uuid, p_data jsonb, p_confidence jsonb, p_error text DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c accounting.bill_captures;
BEGIN
  SELECT * INTO c FROM accounting.bill_captures WHERE id = p_capture AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status IN ('created', 'rejected') THEN RAISE EXCEPTION 'Already dealt with'; END IF;
  IF p_error IS NOT NULL OR p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN
    UPDATE accounting.bill_captures SET status = 'needs_review', error = left(coalesce(p_error, 'Nothing could be read'), 500),
      fields = coalesce(fields, '{"lines": []}'::jsonb), review_notes = ARRAY['The document couldn''t be read. Type the details in by hand.'],
      updated_at = now() WHERE id = c.id;
  ELSE
    UPDATE accounting.bill_captures SET extraction = p_data, fields = p_data,
      confidence = CASE WHEN jsonb_typeof(p_confidence) = 'object' THEN p_confidence ELSE '{}' END,
      error = NULL, vendor_id = NULL, vendor_score = NULL, po_id = NULL, account_id = NULL, updated_at = now()
    WHERE id = c.id;
    PERFORM accounting.bill_capture_match(p_tenant, c.id);
  END IF;
  RETURN (SELECT json_build_object('id', id, 'status', status) FROM accounting.bill_captures WHERE id = c.id);
END;
$function$;

REVOKE ALL ON FUNCTION accounting.bill_capture_set_kind(uuid, uuid, text), accounting.bill_capture_link_expense(uuid, uuid, uuid),
  accounting.bill_capture_whatsapp_add(uuid, text), accounting.bill_capture_whatsapp_remove(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_set_kind(uuid, uuid, text), accounting.bill_capture_link_expense(uuid, uuid, uuid),
  accounting.bill_capture_whatsapp_add(uuid, text), accounting.bill_capture_whatsapp_remove(uuid, text) TO authenticated;

REVOKE ALL ON FUNCTION accounting.bill_capture_srv_tenant_by_token(text), accounting.bill_capture_srv_tenant_by_phone(text),
  accounting.bill_capture_srv_add(uuid, text, text, text, text, text), accounting.bill_capture_srv_save(uuid, uuid, jsonb, jsonb, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_srv_tenant_by_token(text), accounting.bill_capture_srv_tenant_by_phone(text),
  accounting.bill_capture_srv_add(uuid, text, text, text, text, text), accounting.bill_capture_srv_save(uuid, uuid, jsonb, jsonb, text)
  TO service_role;

NOTIFY pgrst, 'reload schema';
