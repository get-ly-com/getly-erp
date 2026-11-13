-- Bill inbox: capture supplier bills from a PDF or photo, read them with AI, review, then create a real bill.
-- Files live in the private 'bill-inbox' bucket at '<tenant_id>/<uuid>-<file name>'.
-- Flow: upload (status new) -> the accounting service reads the file with Claude and calls
--   accounting.bill_capture_save_extraction (status extracted, or needs_review when something is unsure)
--   -> the person checks it side by side with the document and edits -> the page creates the bill through
--   the existing POST /bills path (so the 098 approval and 3-way match triggers still run), then calls
--   accounting.bill_capture_link_bill (status created). Rejecting sets status rejected.
-- Inbound email: each company can get an inbox token (bills+<token>@<your mail domain>). Only the token is
--   stored here; routing mail to the bucket is not part of this migration (needs a mail provider webhook
--   that uploads the attachment and calls bill_capture_add with source 'email').

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('bill-inbox', 'bill-inbox', false, 10485760, ARRAY['application/pdf', 'image/jpeg', 'image/png'])
ON CONFLICT (id) DO NOTHING;

CREATE TABLE accounting.bill_capture_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  inbox_token TEXT NOT NULL UNIQUE CHECK (inbox_token ~ '^[a-z0-9]{12,40}$'),
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);
ALTER TABLE accounting.bill_capture_settings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.bill_capture_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
GRANT SELECT ON accounting.bill_capture_settings TO authenticated;

CREATE TABLE accounting.bill_captures (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  storage_path TEXT NOT NULL UNIQUE CHECK (length(storage_path) <= 500),
  file_name TEXT NOT NULL CHECK (length(btrim(file_name)) BETWEEN 1 AND 200),
  mime_type TEXT NOT NULL CHECK (mime_type IN ('application/pdf', 'image/jpeg', 'image/png')),
  size_bytes BIGINT NOT NULL CHECK (size_bytes > 0 AND size_bytes <= 10485760),
  source TEXT NOT NULL DEFAULT 'upload' CHECK (source IN ('upload', 'email')),
  status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'extracted', 'needs_review', 'created', 'rejected')),
  extraction JSONB,          -- what the AI read, untouched
  fields JSONB,              -- what the person reviewed (starts as the extraction)
  confidence JSONB,          -- 0..1 per field
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  vendor_score NUMERIC(4, 3),
  po_id UUID REFERENCES accounting.purchase_orders(id) ON DELETE SET NULL,
  account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  duplicate_bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  duplicate_capture_id UUID REFERENCES accounting.bill_captures(id) ON DELETE SET NULL,
  duplicate_reason TEXT,
  review_notes TEXT[] NOT NULL DEFAULT '{}',
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE SET NULL,
  error TEXT CHECK (length(error) <= 500),
  reject_reason TEXT CHECK (length(reject_reason) <= 500),
  uploaded_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX idx_bill_captures_tenant ON accounting.bill_captures (tenant_id, status, created_at DESC);
CREATE INDEX idx_bill_captures_vendor ON accounting.bill_captures (vendor_id);
CREATE INDEX idx_bill_captures_po ON accounting.bill_captures (po_id);
CREATE INDEX idx_bill_captures_account ON accounting.bill_captures (account_id);
CREATE INDEX idx_bill_captures_dup_bill ON accounting.bill_captures (duplicate_bill_id);
CREATE INDEX idx_bill_captures_dup_capture ON accounting.bill_captures (duplicate_capture_id);
CREATE INDEX idx_bill_captures_bill ON accounting.bill_captures (bill_id);
CREATE INDEX idx_bill_captures_uploaded_by ON accounting.bill_captures (uploaded_by);
ALTER TABLE accounting.bill_captures ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.bill_captures FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
GRANT SELECT ON accounting.bill_captures TO authenticated;

-- ---------- helpers ----------
CREATE OR REPLACE FUNCTION accounting.bill_capture_uuid(p_value text)
 RETURNS uuid LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN p_value::uuid END;
$function$;

-- Lower-case words without company suffixes, for fuzzy vendor names
CREATE OR REPLACE FUNCTION accounting.bill_capture_words(p_name text)
 RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT coalesce(array_agg(DISTINCT w), '{}') FROM unnest(regexp_split_to_array(
    lower(regexp_replace(coalesce(p_name, ''), '[^[:alnum:] ]+', ' ', 'g')), '\s+')) w
  WHERE w <> '' AND w NOT IN ('ltd', 'limited', 'llc', 'inc', 'co', 'corp', 'corporation', 'plc', 'gmbh', 'pvt',
    'private', 'company', 'the', 'and', 'sa', 'srl', 'bv', 'pty', 'llp', 'fze', 'fzco', 'fzllc');
$function$;

-- 0..1 word overlap (Jaccard), 1 when the cleaned names are equal
CREATE OR REPLACE FUNCTION accounting.bill_capture_name_score(p_a text, p_b text)
 RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  WITH a AS (SELECT accounting.bill_capture_words(p_a) w), b AS (SELECT accounting.bill_capture_words(p_b) w)
  SELECT CASE WHEN cardinality(a.w) = 0 OR cardinality(b.w) = 0 THEN 0
    WHEN a.w @> b.w AND b.w @> a.w THEN 1
    ELSE round((SELECT count(*) FROM unnest(a.w) x WHERE x = ANY (b.w))::numeric
      / (SELECT count(DISTINCT y) FROM unnest(a.w || b.w) y), 3) END
  FROM a, b;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_clean_ref(p_ref text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT nullif(lower(regexp_replace(coalesce(p_ref, ''), '[^[:alnum:]]', '', 'g')), '');
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_num(p_value jsonb)
 RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) NOT IN ('number', 'string') THEN RETURN NULL; END IF;
  RETURN round((p_value #>> '{}')::numeric, 2);
EXCEPTION WHEN others THEN RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_date(p_value text)
 RETURNS date LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
BEGIN
  IF p_value IS NULL OR p_value !~ '^\d{4}-\d{2}-\d{2}$' THEN RETURN NULL; END IF;
  RETURN p_value::date;
EXCEPTION WHEN others THEN RETURN NULL;
END;
$function$;

-- ---------- storage rules ('<tenant>/<file>') ----------
CREATE OR REPLACE FUNCTION accounting.bill_capture_can_read_file(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members tm
    WHERE tm.tenant_id = accounting.bill_capture_uuid((storage.foldername(p_name))[1]) AND tm.user_id = auth.uid());
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_can_upload_file(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(array_length(storage.foldername(p_name), 1), 0) = 1
    AND EXISTS (SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = accounting.bill_capture_uuid((storage.foldername(p_name))[1])
        AND tm.user_id = auth.uid() AND tm.role <> 'viewer')
    AND (SELECT coalesce(sum(coalesce((o.metadata->>'size')::bigint, 0)), 0) FROM storage.objects o
      WHERE o.bucket_id = 'bill-inbox' AND o.name LIKE (storage.foldername(p_name))[1] || '/%') < 1073741824;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_can_delete_file(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members tm
    WHERE tm.tenant_id = accounting.bill_capture_uuid((storage.foldername(p_name))[1])
      AND tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin'));
$function$;

DROP POLICY IF EXISTS bill_inbox_read ON storage.objects;
DROP POLICY IF EXISTS bill_inbox_upload ON storage.objects;
DROP POLICY IF EXISTS bill_inbox_delete ON storage.objects;
CREATE POLICY bill_inbox_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'bill-inbox' AND accounting.bill_capture_can_read_file(name));
CREATE POLICY bill_inbox_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'bill-inbox' AND accounting.bill_capture_can_upload_file(name));
CREATE POLICY bill_inbox_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'bill-inbox' AND accounting.bill_capture_can_delete_file(name));

-- ---------- matching ----------
-- Works out vendor, purchase order, expense account and duplicates for one capture, and sets the status.
CREATE OR REPLACE FUNCTION accounting.bill_capture_match(p_tenant uuid, p_capture uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c accounting.bill_captures;
  f jsonb;
  v_name text; v_tax text; v_ref text; v_po_text text;
  v_total numeric; v_date date;
  v_vendor uuid; v_score numeric;
  v_po uuid; v_account uuid;
  v_dup_bill uuid; v_dup_capture uuid; v_dup_reason text;
  v_notes text[] := '{}';
  v_lines_sum numeric;
BEGIN
  SELECT * INTO c FROM accounting.bill_captures WHERE id = p_capture AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR c.status IN ('created', 'rejected') OR c.fields IS NULL THEN RETURN; END IF;
  f := c.fields;
  v_name := nullif(btrim(f->>'vendor_name'), '');
  v_tax := accounting.bill_capture_clean_ref(f->>'vendor_tax_id');
  v_ref := accounting.bill_capture_clean_ref(f->>'bill_number');
  v_po_text := accounting.bill_capture_clean_ref(f->>'po_number');
  v_total := accounting.bill_capture_num(f->'total');
  v_date := accounting.bill_capture_date(f->>'bill_date');

  -- Vendor: kept if already chosen, else tax id seen on an earlier capture, else best name match
  v_vendor := c.vendor_id;
  v_score := CASE WHEN c.vendor_id IS NOT NULL THEN coalesce(c.vendor_score, 1) END;
  IF v_vendor IS NULL AND v_tax IS NOT NULL THEN
    SELECT bc.vendor_id INTO v_vendor FROM accounting.bill_captures bc
    JOIN accounting.vendors v ON v.id = bc.vendor_id AND v.tenant_id = p_tenant
    WHERE bc.tenant_id = p_tenant AND bc.id <> c.id AND bc.vendor_id IS NOT NULL
      AND accounting.bill_capture_clean_ref(bc.fields->>'vendor_tax_id') = v_tax
    ORDER BY bc.created_at DESC LIMIT 1;
    IF v_vendor IS NOT NULL THEN v_score := 1; END IF;
  END IF;
  IF v_vendor IS NULL AND v_name IS NOT NULL THEN
    SELECT v.id, accounting.bill_capture_name_score(v.name, v_name) INTO v_vendor, v_score
    FROM accounting.vendors v WHERE v.tenant_id = p_tenant AND coalesce(v.is_active, true)
    ORDER BY accounting.bill_capture_name_score(v.name, v_name) DESC, v.created_at LIMIT 1;
    IF coalesce(v_score, 0) < 0.5 THEN v_vendor := NULL; v_score := NULL; END IF;
  END IF;
  IF v_vendor IS NULL THEN
    v_notes := array_append(v_notes, ('No matching vendor was found. Choose one or add the vendor first.')::text);
  ELSIF v_score < 1 THEN
    v_notes := array_append(v_notes, ('The vendor was matched by a similar name. Check it is the right one.')::text);
  END IF;

  -- Purchase order: the number printed on the bill, for this vendor if we know it
  v_po := c.po_id;
  IF v_po IS NULL AND v_po_text IS NOT NULL THEN
    SELECT po.id INTO v_po FROM accounting.purchase_orders po
    WHERE po.tenant_id = p_tenant AND accounting.bill_capture_clean_ref(po.po_number) = v_po_text
      AND (v_vendor IS NULL OR po.vendor_id = v_vendor)
    ORDER BY po.order_date DESC NULLS LAST LIMIT 1;
    IF v_po IS NULL THEN v_notes := array_append(v_notes, ('The bill mentions a purchase order that wasn''t found.')::text); END IF;
  END IF;
  IF v_po IS NOT NULL AND v_vendor IS NULL THEN
    SELECT po.vendor_id INTO v_vendor FROM accounting.purchase_orders po WHERE po.id = v_po;
  END IF;

  -- Expense account: the one most used on this vendor's latest bills
  v_account := c.account_id;
  IF v_account IS NULL AND v_vendor IS NOT NULL THEN
    SELECT accounting.bill_capture_uuid(l->>'account_id') INTO v_account
    FROM (SELECT b.line_items, b.created_at FROM accounting.bills b
          WHERE b.tenant_id = p_tenant AND b.vendor_id = v_vendor AND b.status <> 'void'
          ORDER BY b.created_at DESC LIMIT 5) b
    CROSS JOIN LATERAL jsonb_array_elements(b.line_items) l
    JOIN accounting.accounts a ON a.id = accounting.bill_capture_uuid(l->>'account_id') AND a.tenant_id = p_tenant
    GROUP BY 1 ORDER BY count(*) DESC, max(b.created_at) DESC LIMIT 1;
  END IF;

  -- Duplicates: same vendor and bill number, or same amount within 3 days
  IF v_vendor IS NOT NULL AND v_ref IS NOT NULL THEN
    SELECT b.id INTO v_dup_bill FROM accounting.bills b
    WHERE b.tenant_id = p_tenant AND b.vendor_id = v_vendor AND b.status <> 'void'
      AND accounting.bill_capture_clean_ref(b.vendor_ref) = v_ref LIMIT 1;
    IF v_dup_bill IS NOT NULL THEN v_dup_reason := 'A bill from this vendor with the same number already exists.'; END IF;
  END IF;
  IF v_dup_bill IS NULL AND v_total IS NOT NULL AND v_date IS NOT NULL THEN
    SELECT b.id INTO v_dup_bill FROM accounting.bills b
    WHERE b.tenant_id = p_tenant AND b.status <> 'void' AND b.amount = v_total
      AND abs(b.bill_date - v_date) <= 3 AND (v_vendor IS NULL OR b.vendor_id = v_vendor) LIMIT 1;
    IF v_dup_bill IS NOT NULL THEN v_dup_reason := 'A bill for the same amount within 3 days already exists.'; END IF;
  END IF;
  IF v_dup_bill IS NULL THEN
    SELECT bc.id INTO v_dup_capture FROM accounting.bill_captures bc
    WHERE bc.tenant_id = p_tenant AND bc.id <> c.id AND bc.status NOT IN ('rejected', 'created') AND bc.fields IS NOT NULL
      AND bc.created_at < c.created_at
      AND ((v_ref IS NOT NULL AND accounting.bill_capture_clean_ref(bc.fields->>'bill_number') = v_ref
            AND (v_vendor IS NULL OR bc.vendor_id IS NULL OR bc.vendor_id = v_vendor))
        OR (v_total IS NOT NULL AND v_date IS NOT NULL AND accounting.bill_capture_num(bc.fields->'total') = v_total
            AND abs(accounting.bill_capture_date(bc.fields->>'bill_date') - v_date) <= 3
            AND (v_vendor IS NULL OR bc.vendor_id IS NULL OR bc.vendor_id = v_vendor)))
    ORDER BY bc.created_at LIMIT 1;
    IF v_dup_capture IS NOT NULL THEN v_dup_reason := 'The same bill is already waiting in the inbox.'; END IF;
  END IF;
  IF v_dup_reason IS NOT NULL THEN v_notes := array_append(v_notes, (v_dup_reason)::text); END IF;

  -- Sanity checks on what was read
  IF v_total IS NULL THEN v_notes := array_append(v_notes, ('The total couldn''t be read.')::text); END IF;
  IF v_date IS NULL THEN v_notes := array_append(v_notes, ('The bill date couldn''t be read.')::text); END IF;
  SELECT round(sum(coalesce(accounting.bill_capture_num(l->'amount'),
      round(coalesce(accounting.bill_capture_num(l->'quantity'), 1) * coalesce(accounting.bill_capture_num(l->'unit_price'), 0), 2))
      + coalesce(accounting.bill_capture_num(l->'tax'), 0)), 2)
    INTO v_lines_sum FROM jsonb_array_elements(CASE WHEN jsonb_typeof(f->'lines') = 'array' THEN f->'lines' ELSE '[]' END) l;
  IF v_total IS NOT NULL AND v_lines_sum IS NOT NULL AND abs(v_lines_sum - v_total) > 0.05 THEN
    v_notes := array_append(v_notes, ('The lines don''t add up to the total. The tax may be shown only on the total.')::text);
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_each(coalesce(c.confidence, '{}')) e
             WHERE jsonb_typeof(e.value) = 'number' AND (e.value)::numeric < 0.7) THEN
    v_notes := array_append(v_notes, ('Some fields were hard to read. They are marked for checking.')::text);
  END IF;

  UPDATE accounting.bill_captures SET
    vendor_id = v_vendor, vendor_score = v_score, po_id = v_po, account_id = v_account,
    duplicate_bill_id = v_dup_bill, duplicate_capture_id = v_dup_capture, duplicate_reason = v_dup_reason,
    review_notes = v_notes,
    status = CASE WHEN cardinality(v_notes) = 0 THEN 'extracted' ELSE 'needs_review' END,
    updated_at = now()
  WHERE id = c.id;
END;
$function$;

-- ---------- what the page and the service call ----------
CREATE OR REPLACE FUNCTION accounting.bill_capture_add(p_tenant uuid, p_path text, p_name text, p_source text DEFAULT 'upload')
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_meta jsonb;
  v_id uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_path IS NULL OR split_part(p_path, '/', 1) <> p_tenant::text OR coalesce(array_length(storage.foldername(p_path), 1), 0) <> 1 THEN
    RAISE EXCEPTION 'That file isn''t in this company''s inbox';
  END IF;
  SELECT o.metadata INTO v_meta FROM storage.objects o WHERE o.bucket_id = 'bill-inbox' AND o.name = p_path;
  IF v_meta IS NULL THEN RAISE EXCEPTION 'Upload the file first'; END IF;
  IF coalesce(v_meta->>'mimetype', '') NOT IN ('application/pdf', 'image/jpeg', 'image/png') THEN
    RAISE EXCEPTION 'Add a PDF, JPEG or PNG';
  END IF;
  INSERT INTO accounting.bill_captures (tenant_id, storage_path, file_name, mime_type, size_bytes, source)
  VALUES (p_tenant, p_path, left(coalesce(nullif(btrim(p_name), ''), 'Bill'), 200), v_meta->>'mimetype',
    (v_meta->>'size')::bigint, CASE WHEN p_source = 'email' THEN 'email' ELSE 'upload' END)
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'status', 'new');
END;
$function$;

-- The accounting service saves what Claude read (or why it couldn't)
CREATE OR REPLACE FUNCTION accounting.bill_capture_save_extraction(p_tenant uuid, p_capture uuid, p_data jsonb, p_confidence jsonb, p_error text DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c accounting.bill_captures;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM accounting.bill_captures WHERE id = p_capture AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status IN ('created', 'rejected') THEN RAISE EXCEPTION 'This bill has already been dealt with'; END IF;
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

CREATE OR REPLACE FUNCTION accounting.bill_capture_list(p_tenant uuid, p_status text DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'counts', (SELECT coalesce(json_object_agg(s, n), '{}') FROM (
      SELECT status s, count(*) n FROM accounting.bill_captures WHERE tenant_id = p_tenant GROUP BY status) x),
    'items', (SELECT coalesce(json_agg(json_build_object(
        'id', bc.id, 'file_name', bc.file_name, 'mime_type', bc.mime_type, 'source', bc.source, 'status', bc.status,
        'vendor_name', coalesce(v.name, bc.fields->>'vendor_name'), 'vendor_matched', bc.vendor_id IS NOT NULL,
        'bill_number', bc.fields->>'bill_number', 'bill_date', bc.fields->>'bill_date',
        'total', accounting.bill_capture_num(bc.fields->'total'), 'currency', bc.fields->>'currency',
        'duplicate', bc.duplicate_reason IS NOT NULL, 'notes', cardinality(bc.review_notes),
        'bill_id', bc.bill_id, 'created_at', bc.created_at) ORDER BY bc.created_at DESC), '[]')
      FROM (SELECT * FROM accounting.bill_captures WHERE tenant_id = p_tenant
            AND (p_status IS NULL OR status = p_status) ORDER BY created_at DESC LIMIT 300) bc
      LEFT JOIN accounting.vendors v ON v.id = bc.vendor_id));
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_get(p_tenant uuid, p_capture uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c accounting.bill_captures;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM accounting.bill_captures WHERE id = p_capture AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'id', c.id, 'file_name', c.file_name, 'storage_path', c.storage_path, 'mime_type', c.mime_type,
    'source', c.source, 'status', c.status, 'fields', coalesce(c.fields, '{"lines": []}'), 'extraction', c.extraction,
    'confidence', coalesce(c.confidence, '{}'), 'vendor_id', c.vendor_id, 'vendor_score', c.vendor_score,
    'po_id', c.po_id, 'account_id', c.account_id, 'review_notes', c.review_notes, 'error', c.error,
    'reject_reason', c.reject_reason, 'bill_id', c.bill_id, 'created_at', c.created_at,
    'bill_number', (SELECT b.bill_number FROM accounting.bills b WHERE b.id = c.bill_id),
    'duplicate', CASE WHEN c.duplicate_reason IS NULL THEN NULL ELSE json_build_object(
      'reason', c.duplicate_reason,
      'bill', (SELECT json_build_object('id', b.id, 'bill_number', b.bill_number, 'vendor_ref', b.vendor_ref,
                 'bill_date', b.bill_date, 'amount', b.amount, 'currency', b.currency, 'status', b.status)
               FROM accounting.bills b WHERE b.id = c.duplicate_bill_id),
      'capture', (SELECT json_build_object('id', d.id, 'file_name', d.file_name, 'status', d.status)
                  FROM accounting.bill_captures d WHERE d.id = c.duplicate_capture_id)) END,
    'purchase_orders', (SELECT coalesce(json_agg(json_build_object('id', po.id, 'po_number', po.po_number,
        'vendor_id', po.vendor_id, 'amount', po.amount, 'status', po.status) ORDER BY po.order_date DESC), '[]')
      FROM accounting.purchase_orders po WHERE po.tenant_id = p_tenant
        AND (po.id = c.po_id OR (c.vendor_id IS NOT NULL AND po.vendor_id = c.vendor_id AND po.status IN ('approved', 'pending')))),
    'vendor_suggestions', (SELECT coalesce(json_agg(x ORDER BY x.score DESC), '[]') FROM (
      SELECT v.id, v.name, accounting.bill_capture_name_score(v.name, c.fields->>'vendor_name') score
      FROM accounting.vendors v WHERE v.tenant_id = p_tenant
        AND accounting.bill_capture_name_score(v.name, c.fields->>'vendor_name') > 0
      ORDER BY 3 DESC LIMIT 5) x));
END;
$function$;

-- Saves what the person edited, then matches again
CREATE OR REPLACE FUNCTION accounting.bill_capture_update(p_tenant uuid, p_capture uuid, p_fields jsonb,
  p_vendor uuid DEFAULT NULL, p_po uuid DEFAULT NULL, p_account uuid DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c accounting.bill_captures;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM accounting.bill_captures WHERE id = p_capture AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status IN ('created', 'rejected') THEN RAISE EXCEPTION 'This bill has already been dealt with'; END IF;
  IF p_fields IS NULL OR jsonb_typeof(p_fields) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_vendor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Vendor not found';
  END IF;
  IF p_po IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.purchase_orders WHERE id = p_po AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Purchase order not found';
  END IF;
  IF p_account IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Account not found';
  END IF;
  UPDATE accounting.bill_captures SET fields = p_fields, vendor_id = p_vendor,
    vendor_score = CASE WHEN p_vendor IS NULL THEN NULL WHEN p_vendor IS NOT DISTINCT FROM c.vendor_id THEN c.vendor_score ELSE 1 END,
    po_id = p_po, account_id = p_account, updated_at = now()
  WHERE id = c.id;
  -- A vendor the person picked counts as confirmed
  IF p_vendor IS NOT NULL THEN UPDATE accounting.bill_captures SET vendor_score = 1 WHERE id = c.id; END IF;
  PERFORM accounting.bill_capture_match(p_tenant, c.id);
  RETURN accounting.bill_capture_get(p_tenant, c.id);
END;
$function$;

-- After the page has created the bill through POST /bills, this ties it to the capture and the purchase order
CREATE OR REPLACE FUNCTION accounting.bill_capture_link_bill(p_tenant uuid, p_capture uuid, p_bill uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  c accounting.bill_captures;
  b accounting.bills;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM accounting.bill_captures WHERE id = p_capture AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status IN ('created', 'rejected') THEN RAISE EXCEPTION 'This bill has already been dealt with'; END IF;
  SELECT * INTO b FROM accounting.bills WHERE id = p_bill AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.bill_captures WHERE bill_id = p_bill AND id <> c.id) THEN
    RAISE EXCEPTION 'That bill is already linked to another document';
  END IF;
  -- Link the purchase order so the 3-way match applies (only while the bill is still a draft)
  IF c.po_id IS NOT NULL AND b.po_id IS NULL AND b.status = 'draft'
     AND EXISTS (SELECT 1 FROM accounting.purchase_orders po WHERE po.id = c.po_id AND po.vendor_id = b.vendor_id) THEN
    UPDATE accounting.bills SET po_id = c.po_id, updated_at = now() WHERE id = b.id;
  END IF;
  UPDATE accounting.bill_captures SET status = 'created', bill_id = b.id, vendor_id = b.vendor_id, updated_at = now() WHERE id = c.id;
  RETURN json_build_object('id', c.id, 'status', 'created', 'bill_id', b.id, 'bill_number', b.bill_number);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_reject(p_tenant uuid, p_capture uuid, p_reason text)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.bill_captures SET status = 'rejected', reject_reason = left(nullif(btrim(p_reason), ''), 500), updated_at = now()
  WHERE id = p_capture AND tenant_id = p_tenant AND status NOT IN ('created', 'rejected');
  IF NOT FOUND THEN RAISE EXCEPTION 'This bill can''t be rejected'; END IF;
  RETURN json_build_object('id', p_capture, 'status', 'rejected');
END;
$function$;

-- Puts a rejected document back in the queue
CREATE OR REPLACE FUNCTION accounting.bill_capture_reopen(p_tenant uuid, p_capture uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.bill_captures SET status = CASE WHEN fields IS NULL THEN 'new' ELSE 'needs_review' END,
    reject_reason = NULL, updated_at = now()
  WHERE id = p_capture AND tenant_id = p_tenant AND status = 'rejected';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only rejected bills can be reopened'; END IF;
  PERFORM accounting.bill_capture_match(p_tenant, p_capture);
  RETURN accounting.bill_capture_get(p_tenant, p_capture);
END;
$function$;

-- The company's inbound email token. Members see it; owners and admins create or change it.
CREATE OR REPLACE FUNCTION accounting.bill_capture_inbox(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object('token', (SELECT inbox_token FROM accounting.bill_capture_settings WHERE tenant_id = p_tenant));
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_new_token(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_token text := substr(md5(gen_random_uuid()::text || clock_timestamp()::text), 1, 20);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.bill_capture_settings (tenant_id, inbox_token) VALUES (p_tenant, v_token)
  ON CONFLICT (tenant_id) DO UPDATE SET inbox_token = EXCLUDED.inbox_token, updated_at = now();
  RETURN json_build_object('token', v_token);
END;
$function$;

REVOKE ALL ON FUNCTION accounting.bill_capture_uuid(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_words(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_name_score(text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_clean_ref(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_num(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_date(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_can_read_file(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_can_upload_file(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_can_delete_file(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_match(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.bill_capture_add(uuid, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_save_extraction(uuid, uuid, jsonb, jsonb, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_list(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_get(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_update(uuid, uuid, jsonb, uuid, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_link_bill(uuid, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_reject(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_reopen(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_inbox(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.bill_capture_new_token(uuid) FROM PUBLIC, anon;

-- Storage policies run as the signed-in user, so they need the file checks
GRANT EXECUTE ON FUNCTION accounting.bill_capture_uuid(text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_can_read_file(text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_can_upload_file(text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_can_delete_file(text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_add(uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_save_extraction(uuid, uuid, jsonb, jsonb, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_list(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_get(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_update(uuid, uuid, jsonb, uuid, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_link_bill(uuid, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_reject(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_reopen(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_inbox(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.bill_capture_new_token(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
