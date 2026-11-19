-- 431: Industry records
--   One engine for the structured records many industries keep: HACCP checks, care plans, treatment notes,
--   prescriptions, GMP batch records, weighbridge tickets, meter readings, crate deposits, damage photos.
--   Each industry pack declares its record types in pack->'record_types':
--     { code, name, link: customer|item|none, sign: bool, photos: bool,
--       fields: [{ key, label, type: text|longtext|number|date|check|select, options?, required? }],
--       balance?: { in: <field>, out: <field>, label }   -- running total per customer (crates out and back)
--       delta?:   { field: <field>, label }              -- usage since the last reading for the same customer
--     }
--   Signed records are locked; every create, change, signature and photo is kept in ir_events (audit trail).
--   Photos live in the private 'industry-records' bucket at '<tenant>/<record>/<file>'.
-- Additive only.

CREATE TABLE IF NOT EXISTS commerce.ir_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  type_code text NOT NULL CHECK (type_code ~ '^[a-z0-9_]{2,40}$'),
  number int NOT NULL,
  customer_id uuid REFERENCES accounting.customers(id),
  item_id uuid REFERENCES inventory.items(id),
  title text CHECK (length(title) <= 200),
  data jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(data) = 'object' AND pg_column_size(data) < 32768),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','done','failed','cancelled')),
  due_on date,
  photos text[] NOT NULL DEFAULT '{}',
  signatures jsonb NOT NULL DEFAULT '[]',
  locked boolean NOT NULL DEFAULT false,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, type_code, number)
);
CREATE INDEX IF NOT EXISTS ir_records_list_idx ON commerce.ir_records (tenant_id, type_code, created_at DESC);
CREATE INDEX IF NOT EXISTS ir_records_customer_idx ON commerce.ir_records (tenant_id, customer_id) WHERE customer_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS commerce.ir_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  record_id uuid NOT NULL REFERENCES commerce.ir_records(id) ON DELETE CASCADE,
  action text NOT NULL,
  detail jsonb,
  by_user uuid,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ir_events_record_idx ON commerce.ir_events (record_id, at);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['commerce.ir_records','commerce.ir_events'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- Record types available to a company: those of every industry pack it has installed
CREATE OR REPLACE FUNCTION commerce.ir_types(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(rt || jsonb_build_object('pack', ip.code, 'pack_name', ip.name) ORDER BY ip.name, rt->>'name')
    FROM accounting.industry_packs ip
    CROSS JOIN LATERAL jsonb_array_elements(coalesce(ip.pack->'record_types', '[]')) rt
    WHERE ip.code IN (SELECT code FROM accounting.tenant_packs WHERE tenant_id = p_tenant AND kind = 'industry'
                      UNION SELECT code FROM core.tenant_industry WHERE tenant_id = p_tenant)), '[]');
END $$;

CREATE OR REPLACE FUNCTION commerce.ir_type(p_tenant uuid, p_type text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT t FROM jsonb_array_elements(commerce.ir_types(p_tenant)) t WHERE t->>'code' = p_type LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION commerce.ir_log(p_tenant uuid, p_record uuid, p_action text, p_detail jsonb) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO commerce.ir_events (tenant_id, record_id, action, detail, by_user) VALUES (p_tenant, p_record, p_action, p_detail, auth.uid());
$$;

-- Checks the values against the type's fields and keeps only declared keys
CREATE OR REPLACE FUNCTION commerce.ir_clean(p_type jsonb, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE f jsonb; k text; v jsonb; out jsonb := '{}';
BEGIN
  FOR f IN SELECT * FROM jsonb_array_elements(coalesce(p_type->'fields', '[]')) LOOP
    k := f->>'key'; v := coalesce(p_data, '{}')->k;
    IF v IS NULL OR v = 'null'::jsonb OR v = '""'::jsonb THEN
      IF coalesce((f->>'required')::boolean, false) THEN RAISE EXCEPTION 'Fill in %', f->>'label'; END IF;
      CONTINUE;
    END IF;
    CASE f->>'type'
      WHEN 'number' THEN
        IF jsonb_typeof(v) = 'string' AND (v #>> '{}') ~ '^-?[0-9]+(\.[0-9]+)?$' THEN v := to_jsonb((v #>> '{}')::numeric); END IF;
        IF jsonb_typeof(v) <> 'number' THEN RAISE EXCEPTION '% must be a number', f->>'label'; END IF;
      WHEN 'check' THEN
        IF jsonb_typeof(v) = 'string' THEN v := to_jsonb(lower(v #>> '{}') IN ('true','yes','1','y','pass')); END IF;
        IF jsonb_typeof(v) <> 'boolean' THEN RAISE EXCEPTION '% must be yes or no', f->>'label'; END IF;
      WHEN 'date' THEN
        BEGIN v := to_jsonb(((v #>> '{}')::date)::text); EXCEPTION WHEN others THEN RAISE EXCEPTION '% must be a date', f->>'label'; END;
      WHEN 'select' THEN
        IF NOT (f->'options') ? (v #>> '{}') THEN RAISE EXCEPTION 'Choose a listed value for %', f->>'label'; END IF;
      ELSE
        v := to_jsonb(left(v #>> '{}', CASE WHEN f->>'type' = 'longtext' THEN 8000 ELSE 500 END));
    END CASE;
    out := out || jsonb_build_object(k, v);
  END LOOP;
  RETURN out;
END $$;

-- Create or change a record. Signed records cannot be changed.
CREATE OR REPLACE FUNCTION commerce.ir_save(p_tenant uuid, p_id uuid, p_type text, p_customer uuid, p_item uuid,
  p_title text, p_data jsonb, p_status text DEFAULT 'open', p_due date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t jsonb; r commerce.ir_records; d jsonb; prev numeric; cur numeric; n int;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  t := commerce.ir_type(p_tenant, p_type);
  IF t IS NULL THEN RAISE EXCEPTION 'That record type is not part of your industry pack'; END IF;
  IF coalesce(p_status, 'open') NOT IN ('open','done','failed','cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  IF t->>'link' = 'customer' AND p_customer IS NULL THEN RAISE EXCEPTION 'Choose who this is for'; END IF;
  IF t->>'link' = 'item' AND p_item IS NULL THEN RAISE EXCEPTION 'Choose the item'; END IF;
  IF p_customer IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF p_item IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  d := commerce.ir_clean(t, p_data);

  -- Usage since the last reading for the same customer (meter readings)
  IF t ? 'delta' AND p_customer IS NOT NULL AND d ? (t->'delta'->>'field') THEN
    cur := (d->>(t->'delta'->>'field'))::numeric;
    SELECT (data->>(t->'delta'->>'field'))::numeric INTO prev FROM commerce.ir_records
      WHERE tenant_id = p_tenant AND type_code = p_type AND customer_id = p_customer AND id IS DISTINCT FROM p_id AND status <> 'cancelled'
        AND data ? (t->'delta'->>'field') ORDER BY created_at DESC, number DESC LIMIT 1;
    IF prev IS NOT NULL AND cur < prev THEN RAISE EXCEPTION 'This reading (%) is lower than the last one (%)', cur, prev; END IF;
    d := d || jsonb_build_object('_previous', prev, '_usage', CASE WHEN prev IS NULL THEN NULL ELSE cur - prev END);
  END IF;

  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || p_type, 0));
    SELECT coalesce(max(number), 0) + 1 INTO n FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = p_type;
    INSERT INTO commerce.ir_records (tenant_id, type_code, number, customer_id, item_id, title, data, status, due_on, created_by)
    VALUES (p_tenant, p_type, n, p_customer, p_item, nullif(btrim(p_title), ''), d, coalesce(p_status, 'open'), p_due, auth.uid()) RETURNING * INTO r;
    PERFORM commerce.ir_log(p_tenant, r.id, 'created', d);
  ELSE
    SELECT * INTO r FROM commerce.ir_records WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF r.id IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;
    IF r.type_code <> p_type THEN RAISE EXCEPTION 'A record cannot change type'; END IF;
    IF r.locked THEN RAISE EXCEPTION 'This record is signed and locked. Add a new record to correct it.'; END IF;
    UPDATE commerce.ir_records SET customer_id = p_customer, item_id = p_item, title = nullif(btrim(p_title), ''), data = d,
      status = coalesce(p_status, 'open'), due_on = p_due, updated_at = now() WHERE id = r.id RETURNING * INTO r;
    PERFORM commerce.ir_log(p_tenant, r.id, 'changed', jsonb_build_object('data', d, 'status', r.status));
  END IF;
  RETURN to_jsonb(r);
END $$;

-- Sign a record (e-signature). The first signature locks it; later ones add approvals.
-- A person cannot sign the same record twice, so "made by" and "approved by" are two different people.
CREATE OR REPLACE FUNCTION commerce.ir_sign(p_tenant uuid, p_id uuid, p_meaning text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r commerce.ir_records; who text; m text := coalesce(nullif(btrim(p_meaning), ''), 'Signed');
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF length(m) > 80 THEN RAISE EXCEPTION 'Keep the meaning short'; END IF;
  SELECT * INTO r FROM commerce.ir_records WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(r.signatures) s WHERE s->>'user_id' = auth.uid()::text) THEN
    RAISE EXCEPTION 'You have already signed this record';
  END IF;
  SELECT coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email) INTO who FROM auth.users u WHERE u.id = auth.uid();
  UPDATE commerce.ir_records SET locked = true, updated_at = now(),
    signatures = signatures || jsonb_build_array(jsonb_build_object('user_id', auth.uid(), 'name', who, 'meaning', m, 'at', now()))
    WHERE id = r.id RETURNING * INTO r;
  PERFORM commerce.ir_log(p_tenant, r.id, 'signed', jsonb_build_object('meaning', m));
  RETURN to_jsonb(r);
END $$;

CREATE OR REPLACE FUNCTION commerce.ir_photo(p_tenant uuid, p_id uuid, p_path text, p_add boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r commerce.ir_records;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO r FROM commerce.ir_records WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;
  IF p_path IS NULL OR p_path NOT LIKE p_tenant::text || '/' || r.id::text || '/%' THEN RAISE EXCEPTION 'That picture does not belong to this record'; END IF;
  IF r.locked AND NOT p_add THEN RAISE EXCEPTION 'Pictures on a signed record cannot be removed'; END IF;
  IF p_add AND cardinality(r.photos) >= 20 THEN RAISE EXCEPTION 'A record holds up to 20 pictures'; END IF;
  UPDATE commerce.ir_records SET photos = CASE WHEN p_add THEN array_append(array_remove(photos, p_path), p_path) ELSE array_remove(photos, p_path) END,
    updated_at = now() WHERE id = r.id RETURNING * INTO r;
  PERFORM commerce.ir_log(p_tenant, r.id, CASE WHEN p_add THEN 'photo_added' ELSE 'photo_removed' END, jsonb_build_object('path', p_path));
  RETURN to_jsonb(r);
END $$;

-- Records of one type, newest first, with names and an optional search
CREATE OR REPLACE FUNCTION commerce.ir_list(p_tenant uuid, p_type text, p_search text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE q text := nullif(btrim(lower(p_search)), '');
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC) FROM (
    SELECT to_jsonb(r) || jsonb_build_object('customer', c.name, 'phone', c.phone, 'item', i.name, 'sku', i.sku) x
    FROM commerce.ir_records r
    LEFT JOIN accounting.customers c ON c.id = r.customer_id
    LEFT JOIN inventory.items i ON i.id = r.item_id
    WHERE r.tenant_id = p_tenant AND r.type_code = p_type
      AND (q IS NULL OR lower(coalesce(r.title, '') || ' ' || coalesce(c.name, '') || ' ' || coalesce(i.name, '') || ' ' || coalesce(i.sku, '') || ' ' || r.data::text) LIKE '%' || q || '%')
    ORDER BY r.created_at DESC LIMIT 500) s), '[]');
END $$;

CREATE OR REPLACE FUNCTION commerce.ir_history(p_tenant uuid, p_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('action', e.action, 'detail', e.detail, 'at', e.at,
      'by', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email)) ORDER BY e.at)
    FROM commerce.ir_events e LEFT JOIN auth.users u ON u.id = e.by_user
    WHERE e.tenant_id = p_tenant AND e.record_id = p_id), '[]');
END $$;

-- Running balance per customer for types with a balance (crates out minus crates back)
CREATE OR REPLACE FUNCTION commerce.ir_balances(p_tenant uuid, p_type text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t jsonb; fin text; fout text;
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  t := commerce.ir_type(p_tenant, p_type);
  IF t IS NULL OR NOT t ? 'balance' THEN RETURN '[]'; END IF;
  fin := t->'balance'->>'out'; fout := t->'balance'->>'in';
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('customer_id', c.id, 'customer', c.name, 'balance', b.bal) ORDER BY b.bal DESC)
    FROM (SELECT customer_id, sum(coalesce((data->>fin)::numeric, 0) - coalesce((data->>fout)::numeric, 0)) bal
          FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = p_type AND status <> 'cancelled' AND customer_id IS NOT NULL
          GROUP BY customer_id) b JOIN accounting.customers c ON c.id = b.customer_id WHERE b.bal <> 0), '[]');
END $$;

-- Import many records at once (CSV upload). Rows: { customer, phone, sku, title, status, due_on, ...fields }
-- Each row is saved on its own; the result lists what failed and why.
CREATE OR REPLACE FUNCTION commerce.ir_import(p_tenant uuid, p_type text, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t jsonb; rw jsonb; n int := 0; ok int := 0; bad jsonb := '[]'; cust uuid; itm uuid;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  t := commerce.ir_type(p_tenant, p_type);
  IF t IS NULL THEN RAISE EXCEPTION 'That record type is not part of your industry pack'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 2000 THEN RAISE EXCEPTION 'Send up to 2000 rows at a time'; END IF;
  FOR rw IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    n := n + 1; cust := NULL; itm := NULL;
    BEGIN
      IF nullif(btrim(rw->>'customer'), '') IS NOT NULL OR nullif(btrim(rw->>'phone'), '') IS NOT NULL THEN
        cust := commerce.ind3_customer(p_tenant, rw->>'customer', rw->>'phone');
      END IF;
      IF nullif(btrim(rw->>'sku'), '') IS NOT NULL THEN
        SELECT id INTO itm FROM inventory.items WHERE tenant_id = p_tenant AND lower(sku) = lower(btrim(rw->>'sku')) LIMIT 1;
        IF itm IS NULL THEN RAISE EXCEPTION 'No item with SKU %', rw->>'sku'; END IF;
      END IF;
      PERFORM commerce.ir_save(p_tenant, NULL, p_type, cust, itm, rw->>'title', rw, coalesce(nullif(rw->>'status', ''), 'open'), nullif(rw->>'due_on', '')::date);
      ok := ok + 1;
    EXCEPTION WHEN others THEN
      bad := bad || jsonb_build_object('row', n, 'error', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('rows', n, 'saved', ok, 'failed', bad);
END $$;

-- ---------------------------------------------------------------- photos bucket
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('industry-records', 'industry-records', false, 8388608, ARRAY['image/jpeg','image/png','image/webp','image/heic','application/pdf'])
ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION commerce.ir_can_file(p_name text, p_write boolean) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE f text[] := storage.foldername(p_name); v_tenant uuid; v_record uuid; r text;
BEGIN
  IF coalesce(array_length(f, 1), 0) <> 2 THEN RETURN false; END IF;
  BEGIN v_tenant := f[1]::uuid; v_record := f[2]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid();
  IF r IS NULL OR (p_write AND r = 'viewer') THEN RETURN false; END IF;
  RETURN EXISTS (SELECT 1 FROM commerce.ir_records WHERE id = v_record AND tenant_id = v_tenant);
END $$;

DO $$ BEGIN
  CREATE POLICY industry_records_read ON storage.objects FOR SELECT TO authenticated
    USING (bucket_id = 'industry-records' AND commerce.ir_can_file(name, false));
  CREATE POLICY industry_records_upload ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (bucket_id = 'industry-records' AND commerce.ir_can_file(name, true));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- ---------------------------------------------------------------- grants
DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'commerce' AND p.proname IN ('ir_types','ir_type','ir_log','ir_clean','ir_save','ir_sign','ir_photo','ir_list','ir_history','ir_balances','ir_import','ir_can_file')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname IN ('ir_type','ir_log','ir_clean') THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', f.sig);
    ELSE
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
