-- 1046: Move to Get-ly: the switch importer (migration 240) made re-runnable.
--
-- A company often imports, finds a mistake in the old system, fixes it there and imports again.
-- Before this, a second run made a second copy of every open invoice and bill ("INV-1001-2") and a
-- second opening journal. Now every row the importer touches is remembered against the old
-- system's own id (or its name or number when the export has no id), per source:
--   * customers, vendors, items, accounts found again are matched, not added (blank fields are
--     filled in; items brought over before take the new price);
--   * open invoices and bills already brought over (and not voided) are kept as they are;
--   * a new trial balance replaces the earlier opening journal from the same source: the old one
--     is reversed on its own date, so the trial balance as at the switch date stays right.
-- switch_import_preview tells the page, before anything is saved, what is new and what matches.
-- Undo also puts back an opening journal that the undone import had replaced.

CREATE TABLE IF NOT EXISTS public.switch_import_keys (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('account', 'customer', 'vendor', 'item', 'invoice', 'bill')),
  source_key TEXT NOT NULL,
  row_id UUID NOT NULL,
  import_id UUID REFERENCES public.switch_imports(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, source, kind, source_key)
);
ALTER TABLE public.switch_import_keys ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.switch_import_keys FROM PUBLIC, anon, authenticated;
CREATE INDEX IF NOT EXISTS switch_import_keys_import ON public.switch_import_keys (import_id);

ALTER TABLE public.switch_imports ADD COLUMN IF NOT EXISTS source_id TEXT;

-- One spelling of a name for matching: trimmed, single spaces, lower case
CREATE OR REPLACE FUNCTION public.switch_norm(p TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT lower(regexp_replace(btrim(coalesce(p, '')), '\s+', ' ', 'g'))
$$;

CREATE OR REPLACE FUNCTION public.switch_key_put(p_tenant UUID, p_source TEXT, p_kind TEXT, p_key TEXT, p_row UUID, p_import UUID)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $$
  INSERT INTO public.switch_import_keys (tenant_id, source, kind, source_key, row_id, import_id)
  SELECT p_tenant, p_source, p_kind, p_key, p_row, p_import WHERE coalesce(p_key, '') <> ''
  ON CONFLICT (tenant_id, source, kind, source_key)
  DO UPDATE SET row_id = EXCLUDED.row_id, import_id = EXCLUDED.import_id, updated_at = now()
$$;

CREATE OR REPLACE FUNCTION public.switch_key_get(p_tenant UUID, p_source TEXT, p_kind TEXT, p_key TEXT)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT row_id FROM public.switch_import_keys
   WHERE tenant_id = p_tenant AND source = p_source AND kind = p_kind AND source_key = p_key
$$;

-- The keys a payload row is known by: the old system's id when the export has one, and its name
CREATE OR REPLACE FUNCTION public.switch_party_keys(r JSONB) RETURNS TEXT[]
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT array_remove(ARRAY[
    CASE WHEN coalesce(btrim(r->>'ref'), '') <> '' THEN 'id:' || public.switch_norm(r->>'ref') END,
    CASE WHEN coalesce(btrim(r->>'name'), '') <> '' THEN 'name:' || public.switch_norm(r->>'name') END
  ], NULL)
$$;

-- Finds the customer or vendor a payload row is: by an earlier import's key, then by name
CREATE OR REPLACE FUNCTION public.switch_find_party(p_tenant UUID, p_source TEXT, p_kind TEXT, p_keys TEXT[], p_name TEXT)
RETURNS UUID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE k TEXT; found UUID;
BEGIN
  FOREACH k IN ARRAY coalesce(p_keys, '{}') LOOP
    found := public.switch_key_get(p_tenant, p_source, p_kind, k);
    IF found IS NOT NULL THEN
      IF p_kind = 'customer' AND EXISTS (SELECT 1 FROM accounting.customers WHERE id = found AND tenant_id = p_tenant) THEN RETURN found; END IF;
      IF p_kind = 'vendor' AND EXISTS (SELECT 1 FROM accounting.vendors WHERE id = found AND tenant_id = p_tenant) THEN RETURN found; END IF;
    END IF;
  END LOOP;
  IF coalesce(btrim(p_name), '') = '' THEN RETURN NULL; END IF;
  IF p_kind = 'customer' THEN
    SELECT id INTO found FROM accounting.customers WHERE tenant_id = p_tenant AND public.switch_norm(name) = public.switch_norm(p_name) ORDER BY is_active DESC, created_at LIMIT 1;
  ELSE
    SELECT id INTO found FROM accounting.vendors WHERE tenant_id = p_tenant AND public.switch_norm(name) = public.switch_norm(p_name) ORDER BY is_active DESC, created_at LIMIT 1;
  END IF;
  RETURN found;
END;
$$;

CREATE OR REPLACE FUNCTION public.switch_find_item(p_tenant UUID, p_source TEXT, r JSONB, OUT item_id UUID, OUT ours BOOLEAN)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE k TEXT;
BEGIN
  ours := false;
  FOREACH k IN ARRAY array_remove(ARRAY[
      CASE WHEN coalesce(btrim(r->>'ref'), '') <> '' THEN 'id:' || public.switch_norm(r->>'ref') END,
      'sku:' || public.switch_norm(r->>'sku')], NULL) LOOP
    item_id := public.switch_key_get(p_tenant, p_source, 'item', k);
    IF item_id IS NOT NULL AND EXISTS (SELECT 1 FROM inventory.items WHERE id = item_id AND tenant_id = p_tenant) THEN ours := true; RETURN; END IF;
  END LOOP;
  SELECT id INTO item_id FROM inventory.items WHERE tenant_id = p_tenant AND lower(sku) = lower(btrim(r->>'sku')) LIMIT 1;
END;
$$;

-- The open invoice or bill an earlier run brought over, when it is still live
CREATE OR REPLACE FUNCTION public.switch_doc_key(p_party TEXT, p_number TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT public.switch_norm(p_party) || '|' || public.switch_norm(p_number)
$$;

CREATE OR REPLACE FUNCTION public.switch_find_doc(p_tenant UUID, p_source TEXT, p_kind TEXT, p_key TEXT, OUT doc_id UUID, OUT doc_amount NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE found UUID;
BEGIN
  found := public.switch_key_get(p_tenant, p_source, p_kind, p_key);
  IF found IS NULL THEN RETURN; END IF;
  IF p_kind = 'invoice' THEN
    SELECT id, amount INTO doc_id, doc_amount FROM accounting.invoices WHERE id = found AND tenant_id = p_tenant AND status <> 'void';
  ELSE
    SELECT id, amount INTO doc_id, doc_amount FROM accounting.bills WHERE id = found AND tenant_id = p_tenant AND status <> 'void';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.switch_source_id(p_source TEXT, p_payload JSONB) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT coalesce(nullif(public.switch_norm(p_payload->>'source_id'), ''), nullif(public.switch_norm(p_source), ''), 'other')
$$;

-- What an import would do, without saving anything
CREATE OR REPLACE FUNCTION public.switch_import_preview(p_tenant UUID, p_source TEXT, p_payload JSONB)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  src TEXT := public.switch_source_id(p_source, p_payload);
  r JSONB; f RECORD; d RECORD;
  c_new INT := 0; c_match INT := 0; v_new INT := 0; v_match INT := 0;
  i_new INT := 0; i_match INT := 0; inv_new INT := 0; inv_kept INT := 0; bill_new INT := 0; bill_kept INT := 0;
  links JSONB;
  prior JSONB;
BEGIN
  PERFORM public.switch_require_admin(p_tenant);
  IF jsonb_typeof(p_payload) <> 'object' THEN p_payload := '{}'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'customers', '[]')) LOOP
    IF public.switch_find_party(p_tenant, src, 'customer', public.switch_party_keys(r), r->>'name') IS NULL THEN c_new := c_new + 1; ELSE c_match := c_match + 1; END IF;
  END LOOP;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'vendors', '[]')) LOOP
    IF public.switch_find_party(p_tenant, src, 'vendor', public.switch_party_keys(r), r->>'name') IS NULL THEN v_new := v_new + 1; ELSE v_match := v_match + 1; END IF;
  END LOOP;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'items', '[]')) LOOP
    SELECT * INTO f FROM public.switch_find_item(p_tenant, src, r);
    IF f.item_id IS NULL THEN i_new := i_new + 1; ELSE i_match := i_match + 1; END IF;
  END LOOP;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'invoices', '[]')) LOOP
    SELECT * INTO d FROM public.switch_find_doc(p_tenant, src, 'invoice', public.switch_doc_key(r->>'customer', r->>'number'));
    IF d.doc_id IS NULL THEN inv_new := inv_new + 1; ELSE inv_kept := inv_kept + 1; END IF;
  END LOOP;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'bills', '[]')) LOOP
    SELECT * INTO d FROM public.switch_find_doc(p_tenant, src, 'bill', public.switch_doc_key(r->>'vendor', r->>'number'));
    IF d.doc_id IS NULL THEN bill_new := bill_new + 1; ELSE bill_kept := bill_kept + 1; END IF;
  END LOOP;
  -- Where each old account went last time, so the same mapping is offered again
  SELECT coalesce(jsonb_object_agg(k.source_key, a.code), '{}') INTO links
    FROM public.switch_import_keys k JOIN accounting.accounts a ON a.id = k.row_id
   WHERE k.tenant_id = p_tenant AND k.source = src AND k.kind = 'account';
  SELECT jsonb_build_object('id', si.id, 'cutover_date', si.cutover_date, 'created_at', si.created_at) INTO prior
    FROM public.switch_imports si
   WHERE si.tenant_id = p_tenant AND si.undone_at IS NULL AND coalesce(si.source_id, public.switch_norm(si.source)) = src
     AND si.opening_entry_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries je WHERE je.reversal_of = si.opening_entry_id)
   ORDER BY si.created_at DESC LIMIT 1;
  RETURN jsonb_build_object(
    'source', src,
    'customers', jsonb_build_object('new', c_new, 'matched', c_match),
    'vendors', jsonb_build_object('new', v_new, 'matched', v_match),
    'items', jsonb_build_object('new', i_new, 'matched', i_match),
    'invoices', jsonb_build_object('new', inv_new, 'kept', inv_kept),
    'bills', jsonb_build_object('new', bill_new, 'kept', bill_kept),
    'account_links', links,
    'replaces_opening', prior);
END;
$$;

CREATE OR REPLACE FUNCTION public.switch_import_run(p_tenant uuid, p_source text, p_cutover date, p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  imp UUID;
  src TEXT;
  r JSONB; k TEXT; f RECORD; d RECORD; p RECORD;
  new_id UUID;
  found_id UUID;
  n_accounts INT := 0; n_customers INT := 0; n_vendors INT := 0; n_items INT := 0;
  n_invoices INT := 0; n_bills INT := 0;
  kept_customers INT := 0; kept_vendors INT := 0; kept_items INT := 0; kept_accounts INT := 0;
  kept_invoices INT := 0; kept_bills INT := 0; repriced INT := 0;
  inv_total NUMERIC := 0; bill_total NUMERIC := 0; kept_inv_total NUMERIC := 0; kept_bill_total NUMERIC := 0;
  clearing UUID; ar UUID; ap UUID; sales UUID;
  num TEXT; attempt INT;
  label TEXT := coalesce(nullif(btrim(p_source), ''), 'your old system');
  lines JSONB := '[]'::jsonb;
  total_dr NUMERIC; total_cr NUMERIC;
  entry UUID;
  bad TEXT;
  replacing BOOLEAN;
  replaced JSONB := '[]'::jsonb;
  swapped JSONB;
  locked_through DATE;
  rev UUID;
BEGIN
  PERFORM public.switch_require_admin(p_tenant);
  IF p_cutover IS NULL THEN RAISE EXCEPTION 'Choose the date you are switching on'; END IF;
  IF jsonb_typeof(p_payload) <> 'object' THEN RAISE EXCEPTION 'Nothing to import'; END IF;
  src := public.switch_source_id(p_source, p_payload);

  INSERT INTO public.switch_imports (tenant_id, source, source_id, cutover_date, created_by)
    VALUES (p_tenant, label, src, p_cutover, auth.uid()) RETURNING id INTO imp;

  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'accounts', '[]')) LOOP
    IF coalesce(btrim(r->>'code'), '') = '' OR coalesce(btrim(r->>'name'), '') = '' THEN
      RAISE EXCEPTION 'Every account needs a code and a name';
    END IF;
    IF r->>'type' NOT IN ('asset', 'liability', 'equity', 'revenue', 'expense') THEN
      RAISE EXCEPTION 'Account % has a type we can''t use: %', r->>'code', coalesce(r->>'type', 'none');
    END IF;
    found_id := accounting.account_by_code(p_tenant, btrim(r->>'code'));
    IF found_id IS NOT NULL THEN
      UPDATE accounting.accounts SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'account', found_id) ON CONFLICT DO NOTHING; END IF;
      kept_accounts := kept_accounts + 1;
      CONTINUE;
    END IF;
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
      VALUES (p_tenant, btrim(r->>'code'), btrim(r->>'name'), r->>'type', false, true,
              coalesce((r->>'is_cash')::boolean, false) AND r->>'type' = 'asset')
      RETURNING id INTO new_id;
    INSERT INTO public.switch_import_rows VALUES (imp, 'account', new_id);
    n_accounts := n_accounts + 1;
  END LOOP;
  -- Every old account and the Get-ly account it went to, for the next run
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'account_links', '[]')) LOOP
    found_id := accounting.account_by_code(p_tenant, btrim(r->>'code'));
    IF found_id IS NOT NULL THEN PERFORM public.switch_key_put(p_tenant, src, 'account', r->>'key', found_id, imp); END IF;
  END LOOP;

  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'customers', '[]')) LOOP
    IF coalesce(btrim(r->>'name'), '') = '' THEN RAISE EXCEPTION 'A customer has no name'; END IF;
    found_id := public.switch_find_party(p_tenant, src, 'customer', public.switch_party_keys(r), r->>'name');
    IF found_id IS NOT NULL THEN
      UPDATE accounting.customers SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'customer', found_id) ON CONFLICT DO NOTHING; END IF;
      -- Fill in what is blank; never overwrite what someone typed in Get-ly
      UPDATE accounting.customers SET
          email = coalesce(email, nullif(lower(btrim(r->>'email')), '')),
          phone = coalesce(phone, nullif(btrim(r->>'phone'), '')),
          address = coalesce(address, nullif(btrim(r->>'address'), '')),
          tax_number = coalesce(tax_number, nullif(btrim(r->>'tax_number'), ''))
        WHERE id = found_id;
      kept_customers := kept_customers + 1;
    ELSE
      INSERT INTO accounting.customers (tenant_id, name, email, phone, address, tax_number, is_active)
        VALUES (p_tenant, btrim(r->>'name'), nullif(lower(btrim(r->>'email')), ''), nullif(btrim(r->>'phone'), ''),
                nullif(btrim(r->>'address'), ''), nullif(btrim(r->>'tax_number'), ''), true)
        RETURNING id INTO found_id;
      INSERT INTO public.switch_import_rows VALUES (imp, 'customer', found_id);
      n_customers := n_customers + 1;
    END IF;
    FOREACH k IN ARRAY public.switch_party_keys(r) LOOP PERFORM public.switch_key_put(p_tenant, src, 'customer', k, found_id, imp); END LOOP;
  END LOOP;

  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'vendors', '[]')) LOOP
    IF coalesce(btrim(r->>'name'), '') = '' THEN RAISE EXCEPTION 'A vendor has no name'; END IF;
    found_id := public.switch_find_party(p_tenant, src, 'vendor', public.switch_party_keys(r), r->>'name');
    IF found_id IS NOT NULL THEN
      UPDATE accounting.vendors SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', found_id) ON CONFLICT DO NOTHING; END IF;
      UPDATE accounting.vendors SET
          email = coalesce(email, nullif(lower(btrim(r->>'email')), '')),
          phone = coalesce(phone, nullif(btrim(r->>'phone'), '')),
          address = coalesce(address, nullif(btrim(r->>'address'), '')),
          tax_number = coalesce(tax_number, nullif(btrim(r->>'tax_number'), ''))
        WHERE id = found_id;
      kept_vendors := kept_vendors + 1;
    ELSE
      INSERT INTO accounting.vendors (tenant_id, name, email, phone, address, tax_number, is_active)
        VALUES (p_tenant, btrim(r->>'name'), nullif(lower(btrim(r->>'email')), ''), nullif(btrim(r->>'phone'), ''),
                nullif(btrim(r->>'address'), ''), nullif(btrim(r->>'tax_number'), ''), true)
        RETURNING id INTO found_id;
      INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', found_id);
      n_vendors := n_vendors + 1;
    END IF;
    FOREACH k IN ARRAY public.switch_party_keys(r) LOOP PERFORM public.switch_key_put(p_tenant, src, 'vendor', k, found_id, imp); END LOOP;
  END LOOP;

  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'items', '[]')) LOOP
    IF coalesce(btrim(r->>'sku'), '') = '' OR coalesce(btrim(r->>'name'), '') = '' THEN
      RAISE EXCEPTION 'Every item needs a name and a SKU';
    END IF;
    SELECT * INTO f FROM public.switch_find_item(p_tenant, src, r);
    IF f.item_id IS NOT NULL THEN
      IF f.ours THEN
        -- Brought over by an earlier run: the old system's price is the one to keep
        UPDATE inventory.items SET price = (r->>'price')::numeric, updated_at = now()
          WHERE id = f.item_id AND nullif(r->>'price', '') IS NOT NULL AND price IS DISTINCT FROM (r->>'price')::numeric;
        IF FOUND THEN repriced := repriced + 1; END IF;
      ELSE
        UPDATE inventory.items SET price = (r->>'price')::numeric WHERE id = f.item_id AND price IS NULL AND nullif(r->>'price', '') IS NOT NULL;
      END IF;
      found_id := f.item_id;
      kept_items := kept_items + 1;
    ELSE
      INSERT INTO inventory.items (tenant_id, sku, name, price, unit, barcode)
        VALUES (p_tenant, btrim(r->>'sku'), btrim(r->>'name'), nullif(r->>'price', '')::numeric, nullif(btrim(r->>'unit'), ''), nullif(btrim(r->>'barcode'), ''))
        RETURNING id INTO found_id;
      INSERT INTO public.switch_import_rows VALUES (imp, 'item', found_id);
      n_items := n_items + 1;
    END IF;
    PERFORM public.switch_key_put(p_tenant, src, 'item', 'sku:' || public.switch_norm(r->>'sku'), found_id, imp);
    IF coalesce(btrim(r->>'ref'), '') <> '' THEN PERFORM public.switch_key_put(p_tenant, src, 'item', 'id:' || public.switch_norm(r->>'ref'), found_id, imp); END IF;
  END LOOP;

  ar := accounting.account_by_code(p_tenant, '1200');
  ap := accounting.account_by_code(p_tenant, '2000');
  sales := accounting.account_by_code(p_tenant, '4000');
  IF ar IS NULL OR ap IS NULL OR sales IS NULL THEN
    RAISE EXCEPTION 'This company is missing its standard accounts (1200, 2000, 4000)';
  END IF;

  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'invoices', '[]')) LOOP
    IF coalesce((r->>'balance')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Invoice % has no amount still owed', r->>'number'; END IF;
    k := public.switch_doc_key(r->>'customer', r->>'number');
    SELECT * INTO d FROM public.switch_find_doc(p_tenant, src, 'invoice', k);
    IF d.doc_id IS NOT NULL THEN
      kept_invoices := kept_invoices + 1;
      kept_inv_total := kept_inv_total + coalesce(d.doc_amount, 0);
      CONTINUE;
    END IF;
    found_id := public.switch_find_party(p_tenant, src, 'customer', ARRAY['name:' || public.switch_norm(r->>'customer')], r->>'customer');
    IF found_id IS NOT NULL THEN
      UPDATE accounting.customers SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'customer', found_id) ON CONFLICT DO NOTHING; END IF;
    ELSE
      INSERT INTO accounting.customers (tenant_id, name, is_active) VALUES (p_tenant, btrim(r->>'customer'), true) RETURNING id INTO found_id;
      INSERT INTO public.switch_import_rows VALUES (imp, 'customer', found_id);
      PERFORM public.switch_key_put(p_tenant, src, 'customer', 'name:' || public.switch_norm(r->>'customer'), found_id, imp);
      n_customers := n_customers + 1;
    END IF;
    num := nullif(btrim(r->>'number'), '');
    attempt := 1;
    WHILE num IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE tenant_id = p_tenant AND invoice_number = num) LOOP
      attempt := attempt + 1;
      num := btrim(r->>'number') || '-' || attempt;
    END LOOP;
    INSERT INTO accounting.invoices (tenant_id, invoice_number, customer_id, customer_name, amount, invoice_date, due_date, description, line_items)
      VALUES (p_tenant, num, found_id, '', 0, p_cutover, nullif(r->>'due_date', '')::date,
        'Brought over from ' || label,
        jsonb_build_array(jsonb_build_object(
          'description', 'Open balance of ' || label || ' invoice ' || coalesce(r->>'number', '') ||
            coalesce(' dated ' || nullif(r->>'date', ''), ''),
          'quantity', 1, 'unit_price', round((r->>'balance')::numeric, 2))))
      RETURNING id INTO new_id;
    UPDATE accounting.invoices SET status = 'sent' WHERE id = new_id;
    INSERT INTO public.switch_import_rows VALUES (imp, 'invoice', new_id);
    PERFORM public.switch_key_put(p_tenant, src, 'invoice', k, new_id, imp);
    inv_total := inv_total + round((r->>'balance')::numeric, 2);
    n_invoices := n_invoices + 1;
  END LOOP;

  replacing := jsonb_array_length(coalesce(p_payload->'opening', '[]')) > 0;

  IF jsonb_array_length(coalesce(p_payload->'bills', '[]')) > 0 OR replacing THEN
    clearing := accounting.account_by_code(p_tenant, '1999');
    IF clearing IS NULL AND jsonb_array_length(coalesce(p_payload->'bills', '[]')) > 0 THEN
      INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
        VALUES (p_tenant, '1999', 'Opening Balance Clearing', 'asset', false, true, false) RETURNING id INTO clearing;
      INSERT INTO public.switch_import_rows VALUES (imp, 'account', clearing);
    ELSIF clearing IS NOT NULL THEN
      UPDATE accounting.accounts SET is_active = true WHERE id = clearing AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'account', clearing) ON CONFLICT DO NOTHING; END IF;
    END IF;
  END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'bills', '[]')) LOOP
    IF coalesce((r->>'balance')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Bill % has no amount still owed', r->>'number'; END IF;
    k := public.switch_doc_key(r->>'vendor', r->>'number');
    SELECT * INTO d FROM public.switch_find_doc(p_tenant, src, 'bill', k);
    IF d.doc_id IS NOT NULL THEN
      kept_bills := kept_bills + 1;
      kept_bill_total := kept_bill_total + coalesce(d.doc_amount, 0);
      CONTINUE;
    END IF;
    found_id := public.switch_find_party(p_tenant, src, 'vendor', ARRAY['name:' || public.switch_norm(r->>'vendor')], r->>'vendor');
    IF found_id IS NOT NULL THEN
      UPDATE accounting.vendors SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', found_id) ON CONFLICT DO NOTHING; END IF;
    ELSE
      INSERT INTO accounting.vendors (tenant_id, name, is_active) VALUES (p_tenant, btrim(r->>'vendor'), true) RETURNING id INTO found_id;
      INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', found_id);
      PERFORM public.switch_key_put(p_tenant, src, 'vendor', 'name:' || public.switch_norm(r->>'vendor'), found_id, imp);
      n_vendors := n_vendors + 1;
    END IF;
    INSERT INTO accounting.bills (tenant_id, vendor_id, bill_number, vendor_ref, bill_date, due_date, status, line_items, amount, amount_paid, subtotal, tax_amount, notes)
      VALUES (p_tenant, found_id, '', nullif(btrim(r->>'number'), ''), p_cutover, nullif(r->>'due_date', '')::date, 'draft',
        jsonb_build_array(jsonb_build_object(
          'description', 'Open balance of ' || label || ' bill ' || coalesce(r->>'number', '') ||
            coalesce(' dated ' || nullif(r->>'date', ''), ''),
          'account_id', clearing, 'amount', round((r->>'balance')::numeric, 2))),
        0, 0, 0, 0, 'Brought over from ' || label)
      RETURNING id INTO new_id;
    UPDATE accounting.bills SET status = 'open' WHERE id = new_id;
    INSERT INTO public.switch_import_rows VALUES (imp, 'bill', new_id);
    PERFORM public.switch_key_put(p_tenant, src, 'bill', k, new_id, imp);
    bill_total := bill_total + round((r->>'balance')::numeric, 2);
    n_bills := n_bills + 1;
  END LOOP;

  SELECT string_agg(DISTINCT o->>'code', ', ') INTO bad
    FROM jsonb_array_elements(coalesce(p_payload->'opening', '[]')) o
    WHERE accounting.account_by_code(p_tenant, btrim(o->>'code')) IS NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'Opening balances use accounts that don''t exist: %', bad; END IF;

  -- A new trial balance replaces the opening journal of earlier runs from the same source. Each
  -- is reversed on its own date (not today), so the books as at the switch date show one opening.
  IF replacing THEN
    SELECT lock_date INTO locked_through FROM accounting.settings WHERE tenant_id = p_tenant;
    FOR p IN SELECT si.id, si.opening_entry_id, je.entry_date, je.entry_number
               FROM public.switch_imports si JOIN accounting.journal_entries je ON je.id = si.opening_entry_id
              WHERE si.tenant_id = p_tenant AND si.id <> imp AND si.undone_at IS NULL
                AND coalesce(si.source_id, public.switch_norm(si.source)) = src
                AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries x WHERE x.reversal_of = si.opening_entry_id)
              ORDER BY si.created_at LOOP
      IF locked_through IS NOT NULL AND p.entry_date <= locked_through THEN
        RAISE EXCEPTION 'The earlier opening balances from % are in a locked period (through %). Unlock it to replace them, or undo that import first.', label, locked_through;
      END IF;
      SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'debit', credit, 'credit', debit))
        INTO swapped FROM accounting.journal_lines WHERE entry_id = p.opening_entry_id;
      rev := accounting.insert_entry(p_tenant, p.entry_date,
        'Replaced by a new import from ' || label || ' (reversal of #' || p.entry_number || ')', 'manual', imp, p.opening_entry_id, swapped);
      replaced := replaced || jsonb_build_object('import', p.id, 'entry', p.opening_entry_id, 'reversal', rev);
    END LOOP;
  END IF;

  -- Documents an earlier run brought over had their offset in the journal just reversed, so it
  -- moves into this one. Without a new trial balance nothing is replaced and they stay as they are.
  IF NOT replacing OR jsonb_array_length(replaced) = 0 THEN
    kept_inv_total := 0; kept_bill_total := 0;
  END IF;

  WITH raw AS (
    SELECT accounting.account_by_code(p_tenant, btrim(o->>'code')) AS account_id,
           round(coalesce(nullif(o->>'debit', '')::numeric, 0), 2) - round(coalesce(nullif(o->>'credit', '')::numeric, 0), 2) AS net
      FROM jsonb_array_elements(coalesce(p_payload->'opening', '[]')) o
    UNION ALL SELECT ar, -(inv_total + kept_inv_total)
    UNION ALL SELECT sales, inv_total + kept_inv_total
    UNION ALL SELECT ap, bill_total + kept_bill_total
    UNION ALL SELECT clearing, -(bill_total + kept_bill_total) WHERE clearing IS NOT NULL
  ), netted AS (
    SELECT account_id, sum(net) AS net FROM raw WHERE account_id IS NOT NULL GROUP BY account_id HAVING sum(net) <> 0
  )
  SELECT coalesce(jsonb_agg(CASE WHEN net > 0
           THEN jsonb_build_object('account_id', account_id, 'debit', net)
           ELSE jsonb_build_object('account_id', account_id, 'credit', -net) END), '[]'::jsonb),
         coalesce(sum(greatest(net, 0)), 0), coalesce(sum(greatest(-net, 0)), 0)
    INTO lines, total_dr, total_cr
    FROM netted;

  IF total_dr <> total_cr THEN
    RAISE EXCEPTION 'The opening balances don''t balance: debits % and credits %. Check the trial balance file.', total_dr, total_cr;
  END IF;
  IF jsonb_array_length(lines) >= 2 THEN
    entry := accounting.insert_entry(p_tenant, p_cutover, 'Opening balances brought over from ' || label, 'manual', imp, NULL, lines);
  END IF;

  UPDATE public.switch_imports SET opening_entry_id = entry, summary = jsonb_build_object(
      'accounts', n_accounts, 'accounts_kept', kept_accounts,
      'customers', n_customers, 'customers_kept', kept_customers,
      'vendors', n_vendors, 'vendors_kept', kept_vendors,
      'items', n_items, 'items_kept', kept_items, 'items_repriced', repriced,
      'invoices', n_invoices, 'invoices_total', inv_total, 'invoices_kept', kept_invoices,
      'bills', n_bills, 'bills_total', bill_total, 'bills_kept', kept_bills,
      'opening_total', total_dr,
      'replaced', replaced)
    WHERE id = imp;

  RETURN (SELECT jsonb_build_object('id', id, 'summary', summary) FROM public.switch_imports WHERE id = imp);
END;
$function$;

CREATE OR REPLACE FUNCTION public.switch_import_undo(p_tenant uuid, p_import uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  imp public.switch_imports;
  r RECORD;
  x JSONB;
  copy_lines JSONB;
  copy_id UUID;
  orig accounting.journal_entries;
  deleted INT := 0; switched_off INT := 0; voided INT := 0; restored INT := 0;
BEGIN
  PERFORM public.switch_require_admin(p_tenant);
  SELECT * INTO imp FROM public.switch_imports WHERE id = p_import AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import not found'; END IF;
  IF imp.undone_at IS NOT NULL THEN RAISE EXCEPTION 'This import was already undone'; END IF;

  FOR r IN SELECT row_id FROM public.switch_import_rows WHERE import_id = p_import AND kind = 'invoice' LOOP
    IF EXISTS (SELECT 1 FROM accounting.invoices WHERE id = r.row_id AND (amount_paid > 0 OR amount_credited > 0)) THEN
      RAISE EXCEPTION 'An imported invoice has a payment or credit against it now. Void that first, then undo.';
    END IF;
    UPDATE accounting.invoices SET status = 'void' WHERE id = r.row_id AND status <> 'void';
    voided := voided + 1;
  END LOOP;
  FOR r IN SELECT row_id FROM public.switch_import_rows WHERE import_id = p_import AND kind = 'bill' LOOP
    IF EXISTS (SELECT 1 FROM accounting.bills WHERE id = r.row_id AND amount_paid > 0) THEN
      RAISE EXCEPTION 'An imported bill has a payment against it now. Void that first, then undo.';
    END IF;
    UPDATE accounting.bills SET status = 'void' WHERE id = r.row_id AND status <> 'void';
    voided := voided + 1;
  END LOOP;

  IF imp.opening_entry_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM accounting.journal_entries WHERE reversal_of = imp.opening_entry_id
  ) THEN
    PERFORM accounting.reverse_entry(imp.opening_entry_id);
  END IF;

  -- Opening journals this import had replaced come back, as a fresh copy on their own date
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(imp.summary->'replaced', '[]')) LOOP
    IF EXISTS (SELECT 1 FROM public.switch_imports WHERE id = (x->>'import')::uuid AND undone_at IS NULL) THEN
      SELECT * INTO orig FROM accounting.journal_entries WHERE id = (x->>'entry')::uuid;
      SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'debit', debit, 'credit', credit))
        INTO copy_lines FROM accounting.journal_lines WHERE entry_id = orig.id;
      copy_id := accounting.insert_entry(p_tenant, orig.entry_date, orig.memo, 'manual', (x->>'import')::uuid, NULL, copy_lines);
      UPDATE public.switch_imports SET opening_entry_id = copy_id WHERE id = (x->>'import')::uuid;
      restored := restored + 1;
    END IF;
  END LOOP;

  FOR r IN SELECT kind, row_id FROM public.switch_import_rows
           WHERE import_id = p_import AND kind IN ('item', 'customer', 'vendor', 'account')
           ORDER BY CASE kind WHEN 'item' THEN 1 WHEN 'customer' THEN 2 WHEN 'vendor' THEN 3 ELSE 4 END LOOP
    BEGIN
      IF r.kind = 'item' THEN DELETE FROM inventory.items WHERE id = r.row_id;
      ELSIF r.kind = 'customer' THEN DELETE FROM accounting.customers WHERE id = r.row_id;
      ELSIF r.kind = 'vendor' THEN DELETE FROM accounting.vendors WHERE id = r.row_id;
      ELSE DELETE FROM accounting.accounts WHERE id = r.row_id;
      END IF;
      deleted := deleted + 1;
    EXCEPTION WHEN OTHERS THEN
      IF r.kind = 'customer' THEN UPDATE accounting.customers SET is_active = false WHERE id = r.row_id;
      ELSIF r.kind = 'vendor' THEN UPDATE accounting.vendors SET is_active = false WHERE id = r.row_id;
      ELSIF r.kind = 'account' THEN UPDATE accounting.accounts SET is_active = false WHERE id = r.row_id;
      END IF;
      switched_off := switched_off + 1;
    END;
  END LOOP;

  -- Keys this import wrote that point at rows it added; those rows are gone or voided now
  DELETE FROM public.switch_import_keys k
   WHERE k.tenant_id = p_tenant AND k.import_id = p_import
     AND EXISTS (SELECT 1 FROM public.switch_import_rows ir WHERE ir.import_id = p_import AND ir.row_id = k.row_id);

  UPDATE public.switch_imports
     SET undone_at = now(), undone_by = auth.uid(),
         undo_summary = jsonb_build_object('voided', voided, 'deleted', deleted, 'switched_off', switched_off, 'restored_openings', restored)
   WHERE id = p_import;
  RETURN jsonb_build_object('voided', voided, 'deleted', deleted, 'switched_off', switched_off, 'restored_openings', restored);
END;
$function$;

REVOKE ALL ON FUNCTION public.switch_norm(TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.switch_key_put(UUID, TEXT, TEXT, TEXT, UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_key_get(UUID, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_party_keys(JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_find_party(UUID, TEXT, TEXT, TEXT[], TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_find_item(UUID, TEXT, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_doc_key(TEXT, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_find_doc(UUID, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_source_id(TEXT, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.switch_import_preview(UUID, TEXT, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.switch_import_run(UUID, TEXT, DATE, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.switch_import_undo(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.switch_import_preview(UUID, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.switch_import_run(UUID, TEXT, DATE, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.switch_import_undo(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
