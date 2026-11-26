-- Sprint D (and the last Sprint C piece).
--
-- 1. Offline POS. The register keeps selling when the internet drops: each sale gets an id made on
--    the device, waits in the browser, and is sent when the connection is back. register_sale_once
--    remembers every id it has applied, so a retry never rings a sale up twice.
-- 2. Supplier quote portal. Each supplier invited to a request for quotes gets a private link. They
--    open it without an account, see the lines, and type their prices, delivery time and validity;
--    the quote lands in the comparison table next to the others, ready to award.
-- 3. Meeting recordings. A private storage bucket for meeting audio, one folder per company, so a
--    recording can be sent to a pay-per-minute speech-to-text service and then summarised.

-- 1. Offline POS -------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS commerce.offline_sales (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL CHECK (client_id ~ '^[A-Za-z0-9_-]{8,64}$'),
  result JSONB NOT NULL,
  rung_at TIMESTAMPTZ,
  applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  applied_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  PRIMARY KEY (tenant_id, client_id)
);
ALTER TABLE commerce.offline_sales ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION commerce.register_sale_once(p_tenant UUID, p_client_id TEXT, p_data JSONB, p_rung_at TIMESTAMPTZ DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_done JSONB;
  v_result JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_client_id IS NULL OR p_client_id !~ '^[A-Za-z0-9_-]{8,64}$' THEN RAISE EXCEPTION 'This sale has no valid id'; END IF;
  -- One at a time per sale id, so two retries racing each other still ring it up once
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':' || p_client_id, 0));
  SELECT o.result INTO v_done FROM commerce.offline_sales o WHERE o.tenant_id = p_tenant AND o.client_id = p_client_id;
  IF FOUND THEN RETURN v_done || jsonb_build_object('already_applied', true); END IF;

  v_result := to_jsonb(commerce.register_sale(p_tenant, p_data));
  INSERT INTO commerce.offline_sales (tenant_id, client_id, result, rung_at, applied_by)
  VALUES (p_tenant, p_client_id, v_result, p_rung_at, auth.uid());
  RETURN v_result;
END;
$$;
REVOKE ALL ON FUNCTION commerce.register_sale_once(UUID, TEXT, JSONB, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.register_sale_once(UUID, TEXT, JSONB, TIMESTAMPTZ) TO authenticated;

-- 2. Supplier quote portal ---------------------------------------------------------------------

ALTER TABLE procure.rfq_vendors ADD COLUMN IF NOT EXISTS portal_token TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS uq_rfq_vendors_portal_token ON procure.rfq_vendors (portal_token) WHERE portal_token IS NOT NULL;
ALTER TABLE procure.quotes ADD COLUMN IF NOT EXISTS from_portal BOOLEAN NOT NULL DEFAULT false;

-- The buyer gets (or makes) the private link for one supplier on one request
CREATE OR REPLACE FUNCTION procure.supplier_link(p_tenant UUID, p_rfq UUID, p_vendor UUID)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_token TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM procure.rfqs r WHERE r.id = p_rfq AND r.tenant_id = p_tenant AND r.status = 'open') THEN
    RAISE EXCEPTION 'This request for quotes is closed';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors v WHERE v.id = p_vendor AND v.tenant_id = p_tenant) THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  INSERT INTO procure.rfq_vendors (tenant_id, rfq_id, vendor_id) VALUES (p_tenant, p_rfq, p_vendor) ON CONFLICT DO NOTHING;
  SELECT rv.portal_token INTO v_token FROM procure.rfq_vendors rv WHERE rv.rfq_id = p_rfq AND rv.vendor_id = p_vendor;
  IF v_token IS NULL THEN
    v_token := translate(encode(extensions.gen_random_bytes(24), 'base64'), '+/=', '-_');
    UPDATE procure.rfq_vendors SET portal_token = v_token WHERE rfq_id = p_rfq AND vendor_id = p_vendor;
  END IF;
  RETURN v_token;
END;
$$;

-- What the supplier sees. Only this request, this supplier and the buyer's company name.
CREATE OR REPLACE FUNCTION procure.portal_rfq(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  rv procure.rfq_vendors;
  q procure.rfqs;
  v_quote procure.quotes;
BEGIN
  IF p_token IS NULL OR length(p_token) < 20 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO rv FROM procure.rfq_vendors WHERE portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO q FROM procure.rfqs WHERE id = rv.rfq_id;
  SELECT * INTO v_quote FROM procure.quotes WHERE rfq_id = rv.rfq_id AND vendor_id = rv.vendor_id;
  RETURN jsonb_build_object(
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = q.tenant_id),
    'supplier', (SELECT v.name FROM accounting.vendors v WHERE v.id = rv.vendor_id),
    'number', q.number, 'title', q.title, 'due_date', q.due_date, 'notes', q.notes, 'open', q.status = 'open',
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'line_no', l.line_no, 'description', coalesce(l.description, i.name), 'quantity', l.quantity,
               'unit_price', (SELECT ql.unit_price FROM procure.quote_lines ql WHERE ql.quote_id = v_quote.id AND ql.rfq_line_id = l.id)) ORDER BY l.line_no)
             FROM procure.rfq_lines l LEFT JOIN inventory.items i ON i.id = l.item_id WHERE l.rfq_id = q.id), '[]'::jsonb),
    'quote', CASE WHEN v_quote.id IS NULL THEN NULL ELSE jsonb_build_object('quote_ref', v_quote.quote_ref, 'valid_until', v_quote.valid_until,
             'lead_days', v_quote.lead_days, 'notes', v_quote.notes, 'total', v_quote.total, 'received_on', v_quote.received_on) END
  );
END;
$$;

-- The supplier sends (or changes) their quote while the request is open
CREATE OR REPLACE FUNCTION procure.portal_submit_quote(p_token TEXT, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  rv procure.rfq_vendors;
  q procure.rfqs;
  saved UUID;
  v_valid DATE := nullif(p_data->>'valid_until', '')::date;
  v_lead INT := nullif(p_data->>'lead_days', '')::int;
  v_prices JSONB := p_data->'prices';
  v_total NUMERIC;
BEGIN
  IF p_token IS NULL OR length(p_token) < 20 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO rv FROM procure.rfq_vendors WHERE portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO q FROM procure.rfqs WHERE id = rv.rfq_id FOR UPDATE;
  IF q.status <> 'open' THEN RAISE EXCEPTION 'This request for quotes is closed, so quotes can’t be changed'; END IF;
  IF v_valid IS NOT NULL AND v_valid < current_date THEN RAISE EXCEPTION 'The quote can’t already be expired'; END IF;
  IF v_lead IS NOT NULL AND v_lead NOT BETWEEN 0 AND 365 THEN RAISE EXCEPTION 'Delivery time is between 0 and 365 days'; END IF;
  IF length(p_data->>'quote_ref') > 60 THEN RAISE EXCEPTION 'Keep your reference under 60 characters'; END IF;
  IF length(p_data->>'notes') > 1000 THEN RAISE EXCEPTION 'Keep the notes under 1,000 characters'; END IF;
  IF jsonb_typeof(v_prices) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Enter at least one price'; END IF;
  v_prices := (SELECT coalesce(jsonb_agg(p), '[]'::jsonb) FROM jsonb_array_elements(v_prices) p WHERE coalesce(p->>'unit_price', '') <> '');
  IF jsonb_array_length(v_prices) = 0 THEN RAISE EXCEPTION 'Enter at least one price'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_prices) p WHERE p->>'unit_price' !~ '^\d{1,10}(\.\d{1,4})?$'
      OR NOT procure.is_uuid(p->>'rfq_line_id')
      OR NOT EXISTS (SELECT 1 FROM procure.rfq_lines l WHERE l.id = (p->>'rfq_line_id')::uuid AND l.rfq_id = q.id)) THEN
    RAISE EXCEPTION 'Each price is a number of zero or more, for a line on this request';
  END IF;

  INSERT INTO procure.quotes (tenant_id, rfq_id, vendor_id, quote_ref, received_on, valid_until, lead_days, notes, from_portal)
    VALUES (q.tenant_id, q.id, rv.vendor_id, nullif(btrim(coalesce(p_data->>'quote_ref', '')), ''), current_date, v_valid, v_lead,
      nullif(btrim(coalesce(p_data->>'notes', '')), ''), true)
    ON CONFLICT (rfq_id, vendor_id) DO UPDATE SET quote_ref = excluded.quote_ref, received_on = excluded.received_on,
      valid_until = excluded.valid_until, lead_days = excluded.lead_days, notes = excluded.notes, from_portal = true
    RETURNING id INTO saved;
  DELETE FROM procure.quote_lines WHERE quote_id = saved;
  INSERT INTO procure.quote_lines (tenant_id, quote_id, rfq_line_id, unit_price)
    SELECT DISTINCT ON ((p->>'rfq_line_id')::uuid) q.tenant_id, saved, (p->>'rfq_line_id')::uuid, (p->>'unit_price')::numeric
    FROM jsonb_array_elements(v_prices) p;
  UPDATE procure.quotes SET
      total = (SELECT coalesce(sum(round(l.quantity * ql.unit_price, 2)), 0) FROM procure.quote_lines ql JOIN procure.rfq_lines l ON l.id = ql.rfq_line_id WHERE ql.quote_id = saved),
      complete = NOT EXISTS (SELECT 1 FROM procure.rfq_lines l WHERE l.rfq_id = q.id
        AND NOT EXISTS (SELECT 1 FROM procure.quote_lines ql WHERE ql.quote_id = saved AND ql.rfq_line_id = l.id))
    WHERE id = saved
    RETURNING total INTO v_total;
  RETURN jsonb_build_object('total', v_total);
END;
$$;

REVOKE ALL ON FUNCTION procure.supplier_link(UUID, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION procure.supplier_link(UUID, UUID, UUID) TO authenticated;
REVOKE ALL ON FUNCTION procure.portal_rfq(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION procure.portal_submit_quote(TEXT, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION procure.portal_rfq(TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION procure.portal_submit_quote(TEXT, JSONB) TO anon, authenticated;
GRANT USAGE ON SCHEMA procure TO anon;

-- 3. Meeting recordings ------------------------------------------------------------------------

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('meeting-audio', 'meeting-audio', false, 524288000,
        ARRAY['audio/mpeg', 'audio/mp4', 'audio/x-m4a', 'audio/wav', 'audio/x-wav', 'audio/webm', 'audio/ogg', 'video/mp4', 'video/webm'])
ON CONFLICT (id) DO NOTHING;

-- Files live under <company id>/<meeting id>/...; only members of that company can add or read them
DROP POLICY IF EXISTS meeting_audio_insert ON storage.objects;
CREATE POLICY meeting_audio_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'meeting-audio' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role <> 'viewer'));
DROP POLICY IF EXISTS meeting_audio_select ON storage.objects;
CREATE POLICY meeting_audio_select ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'meeting-audio' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS meeting_audio_delete ON storage.objects;
CREATE POLICY meeting_audio_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'meeting-audio' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role <> 'viewer'));

NOTIFY pgrst, 'reload schema';
