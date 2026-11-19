-- 435: Industry records, part 2
--   Tiered tariff billing: for record types with a usage delta (meter readings), set a fixed charge and
--     price bands (e.g. first 10 units at 1.00, next 20 at 1.50, the rest at 2.25). Billing previews first,
--     then raises one invoice per customer from the unbilled readings and marks them billed.
--   Sharing: a record with photos can be shared with its customer by an expiring link (client galleries).
--     /gallery/<token> shows only that record's title, date and photos.
-- Additive only.

ALTER TABLE commerce.ir_records ADD COLUMN IF NOT EXISTS billed_invoice_id uuid REFERENCES accounting.invoices(id);
ALTER TABLE commerce.ir_records ADD COLUMN IF NOT EXISTS share_token text;
ALTER TABLE commerce.ir_records ADD COLUMN IF NOT EXISTS share_expires timestamptz;
CREATE UNIQUE INDEX IF NOT EXISTS ir_records_share_idx ON commerce.ir_records (share_token) WHERE share_token IS NOT NULL;

CREATE TABLE IF NOT EXISTS commerce.ir_tariffs (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  type_code text NOT NULL,
  unit text NOT NULL DEFAULT 'units',
  fixed_charge numeric(14,2) NOT NULL DEFAULT 0 CHECK (fixed_charge >= 0),
  tiers jsonb NOT NULL DEFAULT '[]',
  due_days int NOT NULL DEFAULT 14 CHECK (due_days BETWEEN 0 AND 120),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, type_code)
);
ALTER TABLE commerce.ir_tariffs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.ir_tariffs FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION commerce.ir_tariff_get(p_tenant uuid, p_type text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN (SELECT to_jsonb(t) FROM commerce.ir_tariffs t WHERE tenant_id = p_tenant AND type_code = p_type);
END $$;

-- p_tiers: [{ "upto": 10, "rate": 1.0 }, { "upto": 30, "rate": 1.5 }, { "upto": null, "rate": 2.25 }]
-- "upto" is the top of the band in total units; the last band has no top.
CREATE OR REPLACE FUNCTION commerce.ir_tariff_save(p_tenant uuid, p_type text, p_unit text, p_fixed numeric, p_tiers jsonb, p_due_days int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t jsonb; b jsonb; prev numeric := 0; n int := 0; cnt int;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  t := commerce.ir_type(p_tenant, p_type);
  IF t IS NULL OR NOT t ? 'delta' THEN RAISE EXCEPTION 'Tariffs apply to readings that measure usage'; END IF;
  IF jsonb_typeof(p_tiers) <> 'array' OR jsonb_array_length(p_tiers) = 0 OR jsonb_array_length(p_tiers) > 12 THEN RAISE EXCEPTION 'Add between 1 and 12 price bands'; END IF;
  cnt := jsonb_array_length(p_tiers);
  FOR b IN SELECT * FROM jsonb_array_elements(p_tiers) LOOP
    n := n + 1;
    IF (b->>'rate') IS NULL OR (b->>'rate')::numeric < 0 THEN RAISE EXCEPTION 'Band % needs a price of 0 or more', n; END IF;
    IF n < cnt THEN
      IF (b->>'upto') IS NULL OR (b->>'upto')::numeric <= prev THEN RAISE EXCEPTION 'Band % must end above %', n, prev; END IF;
      prev := (b->>'upto')::numeric;
    ELSIF (b->>'upto') IS NOT NULL THEN RAISE EXCEPTION 'The last band has no upper limit';
    END IF;
  END LOOP;
  INSERT INTO commerce.ir_tariffs (tenant_id, type_code, unit, fixed_charge, tiers, due_days, updated_at)
  VALUES (p_tenant, p_type, coalesce(nullif(btrim(p_unit), ''), 'units'), coalesce(p_fixed, 0), p_tiers, coalesce(p_due_days, 14), now())
  ON CONFLICT (tenant_id, type_code) DO UPDATE SET unit = excluded.unit, fixed_charge = excluded.fixed_charge, tiers = excluded.tiers,
    due_days = excluded.due_days, updated_at = now();
  RETURN commerce.ir_tariff_get(p_tenant, p_type);
END $$;

-- Invoice lines for a usage amount under a tariff
CREATE OR REPLACE FUNCTION commerce.ir_tariff_lines(p_tariff commerce.ir_tariffs, p_usage numeric) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE b jsonb; lo numeric := 0; hi numeric; q numeric; lines jsonb := '[]';
BEGIN
  IF p_tariff.fixed_charge > 0 THEN
    lines := lines || jsonb_build_object('description', 'Fixed charge', 'quantity', 1, 'unit_price', p_tariff.fixed_charge);
  END IF;
  FOR b IN SELECT * FROM jsonb_array_elements(p_tariff.tiers) LOOP
    EXIT WHEN p_usage <= lo;
    hi := (b->>'upto')::numeric;
    q := CASE WHEN hi IS NULL THEN p_usage - lo ELSE least(p_usage, hi) - lo END;
    IF q > 0 THEN
      lines := lines || jsonb_build_object('description',
        'Usage ' || trim(to_char(lo, 'FM999999990.###')) || CASE WHEN hi IS NULL THEN '+' ELSE '-' || trim(to_char(hi, 'FM999999990.###')) END || ' ' || p_tariff.unit,
        'quantity', q, 'unit_price', (b->>'rate')::numeric);
    END IF;
    lo := coalesce(hi, lo);
    EXIT WHEN hi IS NULL;
  END LOOP;
  RETURN lines;
END $$;

-- Bill unbilled usage. p_confirm false = preview only.
CREATE OR REPLACE FUNCTION commerce.ir_bill(p_tenant uuid, p_type text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tf commerce.ir_tariffs; t jsonb; c record; lines jsonb; inv uuid; total numeric; out jsonb := '[]'; n int := 0;
BEGIN
  IF coalesce(p_confirm, false) THEN PERFORM commerce.ind3_manager(p_tenant); ELSE PERFORM commerce.ind3_staff(p_tenant); END IF;
  t := commerce.ir_type(p_tenant, p_type);
  SELECT * INTO tf FROM commerce.ir_tariffs WHERE tenant_id = p_tenant AND type_code = p_type;
  IF t IS NULL OR tf.type_code IS NULL THEN RAISE EXCEPTION 'Set the tariff first'; END IF;
  IF p_confirm THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('ir_bill' || p_tenant::text || p_type, 0));
  END IF;
  FOR c IN
    SELECT r.customer_id, cu.name, sum((r.data->>'_usage')::numeric) usage, array_agg(r.id) ids, count(*) readings
    FROM commerce.ir_records r JOIN accounting.customers cu ON cu.id = r.customer_id
    WHERE r.tenant_id = p_tenant AND r.type_code = p_type AND r.billed_invoice_id IS NULL AND r.status <> 'cancelled'
      AND (r.data->>'_usage') IS NOT NULL
    GROUP BY r.customer_id, cu.name ORDER BY cu.name
  LOOP
    lines := commerce.ir_tariff_lines(tf, c.usage);
    SELECT coalesce(sum(round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2)), 0) INTO total FROM jsonb_array_elements(lines) l;
    inv := NULL;
    IF p_confirm AND total > 0 THEN
      inv := accounting.issue_invoice_from_lines(p_tenant, c.customer_id, current_date, current_date + tf.due_days, NULL, NULL, NULL, lines,
        left((t->>'name') || ': ' || trim(to_char(c.usage, 'FM999999990.###')) || ' ' || tf.unit || ' used', 500), true);
      UPDATE commerce.ir_records SET billed_invoice_id = inv, updated_at = now() WHERE id = ANY (c.ids);
      n := n + 1;
    END IF;
    out := out || jsonb_build_object('customer_id', c.customer_id, 'customer', c.name, 'usage', c.usage, 'readings', c.readings,
      'lines', lines, 'total', total, 'invoice_id', inv);
  END LOOP;
  RETURN jsonb_build_object('customers', out, 'invoices', n, 'tariff', to_jsonb(tf));
END $$;

-- ---------------------------------------------------------------- sharing
CREATE OR REPLACE FUNCTION commerce.ir_share(p_tenant uuid, p_id uuid, p_days int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r commerce.ir_records; t jsonb;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO r FROM commerce.ir_records WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;
  t := commerce.ir_type(p_tenant, r.type_code);
  IF NOT coalesce((t->>'photos')::boolean, false) THEN RAISE EXCEPTION 'Only records with photos can be shared'; END IF;
  IF p_days IS NULL THEN
    UPDATE commerce.ir_records SET share_token = NULL, share_expires = NULL WHERE id = r.id RETURNING * INTO r;
    PERFORM commerce.ir_log(p_tenant, r.id, 'unshared', NULL);
  ELSE
    IF p_days NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'Share for 1 to 365 days'; END IF;
    UPDATE commerce.ir_records SET share_token = coalesce(share_token, encode(extensions.gen_random_bytes(18), 'hex')),
      share_expires = now() + make_interval(days => p_days) WHERE id = r.id RETURNING * INTO r;
    PERFORM commerce.ir_log(p_tenant, r.id, 'shared', jsonb_build_object('days', p_days));
  END IF;
  RETURN jsonb_build_object('token', r.share_token, 'expires', r.share_expires);
END $$;

-- Public: what a shared link shows. No customer details beyond first name.
CREATE OR REPLACE FUNCTION public.ir_gallery(p_token text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r commerce.ir_records; who text; company text;
BEGIN
  IF p_token IS NULL OR length(p_token) <> 36 THEN RAISE EXCEPTION 'This link is not valid'; END IF;
  SELECT * INTO r FROM commerce.ir_records WHERE share_token = p_token AND share_expires > now();
  IF r.id IS NULL THEN RAISE EXCEPTION 'This link has expired or is not valid'; END IF;
  SELECT split_part(name, ' ', 1) INTO who FROM accounting.customers WHERE id = r.customer_id;
  SELECT name INTO company FROM public.tenants WHERE id = r.tenant_id;
  RETURN jsonb_build_object('company', company, 'for', who, 'title', coalesce(r.title, r.data->>'title', r.data->>'shoot'),
    'date', coalesce(r.data->>'shot_on', r.created_at::date::text), 'note', r.data->>'note', 'photos', to_jsonb(r.photos), 'expires', r.share_expires);
END $$;

CREATE OR REPLACE FUNCTION public.ir_shared_file(p_name text) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE f text[] := storage.foldername(p_name); v_record uuid;
BEGIN
  IF coalesce(array_length(f, 1), 0) <> 2 THEN RETURN false; END IF;
  BEGIN v_record := f[2]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM commerce.ir_records WHERE id = v_record AND tenant_id::text = f[1]
    AND share_token IS NOT NULL AND share_expires > now() AND p_name = ANY (photos));
END $$;

DO $$ BEGIN
  CREATE POLICY industry_records_shared_read ON storage.objects FOR SELECT TO anon, authenticated
    USING (bucket_id = 'industry-records' AND public.ir_shared_file(name));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- ---------------------------------------------------------------- grants
DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, n.nspname, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'commerce' AND p.proname IN ('ir_tariff_get','ir_tariff_save','ir_tariff_lines','ir_bill','ir_share'))
       OR (n.nspname = 'public' AND p.proname IN ('ir_gallery','ir_shared_file'))
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    IF f.proname IN ('ir_gallery','ir_shared_file') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon, authenticated', f.sig);
    ELSIF f.proname <> 'ir_tariff_lines' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------- packs
UPDATE accounting.industry_packs SET version = version + 1, updated_at = now(), pack = pack || jsonb_build_object(
  'record_types', jsonb_build_array(jsonb_build_object('code', 'gallery', 'name', 'Client gallery', 'link', 'customer', 'sign', false, 'photos', true,
    'fields', jsonb_build_array(
      jsonb_build_object('key', 'shoot', 'label', 'Shoot', 'type', 'text', 'required', true),
      jsonb_build_object('key', 'shot_on', 'label', 'Shot on', 'type', 'date'),
      jsonb_build_object('key', 'note', 'label', 'Note to the client', 'type', 'longtext')))),
  'workflows', (pack->'workflows') || to_jsonb('Keep records: Client gallery'::text),
  'workflow_links', (pack->'workflow_links') || jsonb_build_object('title', 'Keep records: Client gallery', 'href', '/saas/accounting/records'),
  'coming', '[]'::jsonb, 'readiness', 'ready')
WHERE code = 'photography_studio' AND jsonb_array_length(coalesce(pack->'record_types', '[]')) = 0;

UPDATE accounting.industry_packs SET version = version + 1, updated_at = now(),
  pack = pack || jsonb_build_object('coming', '[]'::jsonb, 'readiness', 'ready')
WHERE code IN ('water_utility', 'steel_fabrication');

NOTIFY pgrst, 'reload schema';
