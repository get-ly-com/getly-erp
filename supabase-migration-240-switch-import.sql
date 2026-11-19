-- Migration 240: switching from another system in one go.
--
-- The import page reads QuickBooks, Xero, Sage, Tally, Odoo or any spreadsheet export, maps it to
-- Get-ly's shape in the browser and sends one payload here. public.switch_import_run saves all of it
-- in a single transaction: chart of accounts, customers, vendors, items, open invoices and bills,
-- and one opening balance journal. Every row it adds is logged, so public.switch_import_undo can take
-- the whole import back out.
--
-- Open invoices and bills go through the normal posting triggers (Dr 1200 / Cr 4000 and
-- Dr clearing / Cr 2000), dated on the switch date. The opening journal then posts the trial
-- balance with the receivables and payables already carried by those documents taken out, and
-- offsets the sales and clearing lines the documents posted, so 4000 and 1999 net to nothing and
-- the trial balance on the switch date is the one from the old system.
--
-- Additive only: two new tables and three new functions.

CREATE TABLE IF NOT EXISTS public.switch_imports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source TEXT NOT NULL,
  cutover_date DATE NOT NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  summary JSONB NOT NULL DEFAULT '{}'::jsonb,
  opening_entry_id UUID,
  undone_at TIMESTAMPTZ,
  undone_by UUID,
  undo_summary JSONB
);
CREATE INDEX IF NOT EXISTS switch_imports_tenant ON public.switch_imports (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.switch_import_rows (
  import_id UUID NOT NULL REFERENCES public.switch_imports(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('account', 'customer', 'vendor', 'item', 'invoice', 'bill')),
  row_id UUID NOT NULL,
  PRIMARY KEY (import_id, kind, row_id)
);

ALTER TABLE public.switch_imports ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.switch_import_rows ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS switch_imports_read ON public.switch_imports;
CREATE POLICY switch_imports_read ON public.switch_imports FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = switch_imports.tenant_id AND m.user_id = auth.uid()));
-- Rows are only reached through the functions below
REVOKE ALL ON public.switch_import_rows FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.switch_imports FROM anon, authenticated;

-- Only an owner or admin may move a whole set of books in or out
CREATE OR REPLACE FUNCTION public.switch_require_admin(p_tenant UUID)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE member_role TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT role INTO member_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF member_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only an owner or admin can import or undo a switch from another system';
  END IF;
END;
$$;

-- p_payload:
-- { accounts:  [{code, name, type, is_cash}]                      new accounts (existing codes are kept)
--   customers: [{name, email, phone, address}]                    matched on name, added when new
--   vendors:   [{name, email, phone, address}]
--   items:     [{sku, name, price, unit, barcode}]                 matched on SKU
--   invoices:  [{number, customer, date, due_date, balance}]      open amount still owed to you
--   bills:     [{number, vendor, date, due_date, balance}]        open amount you still owe
--   opening:   [{code, debit, credit}]                             trial balance on the switch date, Get-ly codes
-- }
CREATE OR REPLACE FUNCTION public.switch_import_run(p_tenant UUID, p_source TEXT, p_cutover DATE, p_payload JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  imp UUID;
  r JSONB;
  new_id UUID;
  found_id UUID;
  n_accounts INT := 0; n_customers INT := 0; n_vendors INT := 0; n_items INT := 0;
  n_invoices INT := 0; n_bills INT := 0;
  kept_customers INT := 0; kept_vendors INT := 0; kept_items INT := 0; kept_accounts INT := 0;
  inv_total NUMERIC := 0; bill_total NUMERIC := 0;
  clearing UUID; ar UUID; ap UUID; sales UUID;
  num TEXT; attempt INT;
  label TEXT := coalesce(nullif(btrim(p_source), ''), 'your old system');
  lines JSONB := '[]'::jsonb;
  total_dr NUMERIC; total_cr NUMERIC;
  entry UUID;
  bad TEXT;
BEGIN
  PERFORM public.switch_require_admin(p_tenant);
  IF p_cutover IS NULL THEN RAISE EXCEPTION 'Choose the date you are switching on'; END IF;
  IF jsonb_typeof(p_payload) <> 'object' THEN RAISE EXCEPTION 'Nothing to import'; END IF;

  INSERT INTO public.switch_imports (tenant_id, source, cutover_date, created_by)
    VALUES (p_tenant, label, p_cutover, auth.uid()) RETURNING id INTO imp;

  -- Chart of accounts
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'accounts', '[]')) LOOP
    IF coalesce(btrim(r->>'code'), '') = '' OR coalesce(btrim(r->>'name'), '') = '' THEN
      RAISE EXCEPTION 'Every account needs a code and a name';
    END IF;
    IF r->>'type' NOT IN ('asset', 'liability', 'equity', 'revenue', 'expense') THEN
      RAISE EXCEPTION 'Account % has a type we can''t use: %', r->>'code', coalesce(r->>'type', 'none');
    END IF;
    found_id := accounting.account_by_code(p_tenant, btrim(r->>'code'));
    IF found_id IS NOT NULL THEN
      -- Switched off by an earlier undo: back on, and this import's to take out again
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

  -- Customers and vendors, matched on name so a second file never doubles them
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'customers', '[]')) LOOP
    IF coalesce(btrim(r->>'name'), '') = '' THEN RAISE EXCEPTION 'A customer has no name'; END IF;
    SELECT id INTO found_id FROM accounting.customers WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(btrim(r->>'name')) ORDER BY is_active DESC LIMIT 1;
    IF found_id IS NOT NULL THEN
      UPDATE accounting.customers SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'customer', found_id) ON CONFLICT DO NOTHING; END IF;
      kept_customers := kept_customers + 1; CONTINUE;
    END IF;
    INSERT INTO accounting.customers (tenant_id, name, email, phone, address, is_active)
      VALUES (p_tenant, btrim(r->>'name'), nullif(lower(btrim(r->>'email')), ''), nullif(btrim(r->>'phone'), ''), nullif(btrim(r->>'address'), ''), true)
      RETURNING id INTO new_id;
    INSERT INTO public.switch_import_rows VALUES (imp, 'customer', new_id);
    n_customers := n_customers + 1;
  END LOOP;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'vendors', '[]')) LOOP
    IF coalesce(btrim(r->>'name'), '') = '' THEN RAISE EXCEPTION 'A vendor has no name'; END IF;
    SELECT id INTO found_id FROM accounting.vendors WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(btrim(r->>'name')) ORDER BY is_active DESC LIMIT 1;
    IF found_id IS NOT NULL THEN
      UPDATE accounting.vendors SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', found_id) ON CONFLICT DO NOTHING; END IF;
      kept_vendors := kept_vendors + 1; CONTINUE;
    END IF;
    INSERT INTO accounting.vendors (tenant_id, name, email, phone, address, is_active)
      VALUES (p_tenant, btrim(r->>'name'), nullif(lower(btrim(r->>'email')), ''), nullif(btrim(r->>'phone'), ''), nullif(btrim(r->>'address'), ''), true)
      RETURNING id INTO new_id;
    INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', new_id);
    n_vendors := n_vendors + 1;
  END LOOP;

  -- Items, matched on SKU
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'items', '[]')) LOOP
    IF coalesce(btrim(r->>'sku'), '') = '' OR coalesce(btrim(r->>'name'), '') = '' THEN
      RAISE EXCEPTION 'Every item needs a name and a SKU';
    END IF;
    SELECT id INTO found_id FROM inventory.items WHERE tenant_id = p_tenant AND lower(sku) = lower(btrim(r->>'sku')) LIMIT 1;
    IF found_id IS NOT NULL THEN kept_items := kept_items + 1; CONTINUE; END IF;
    INSERT INTO inventory.items (tenant_id, sku, name, price, unit, barcode)
      VALUES (p_tenant, btrim(r->>'sku'), btrim(r->>'name'), nullif(r->>'price', '')::numeric, nullif(btrim(r->>'unit'), ''), nullif(btrim(r->>'barcode'), ''))
      RETURNING id INTO new_id;
    INSERT INTO public.switch_import_rows VALUES (imp, 'item', new_id);
    n_items := n_items + 1;
  END LOOP;

  ar := accounting.account_by_code(p_tenant, '1200');
  ap := accounting.account_by_code(p_tenant, '2000');
  sales := accounting.account_by_code(p_tenant, '4000');
  IF ar IS NULL OR ap IS NULL OR sales IS NULL THEN
    RAISE EXCEPTION 'This company is missing its standard accounts (1200, 2000, 4000)';
  END IF;

  -- Open invoices: one line for the amount still owed, so aging and reminders work from day one
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'invoices', '[]')) LOOP
    IF coalesce((r->>'balance')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Invoice % has no amount still owed', r->>'number'; END IF;
    SELECT id INTO found_id FROM accounting.customers WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(btrim(r->>'customer')) ORDER BY is_active DESC LIMIT 1;
    IF found_id IS NOT NULL THEN
      UPDATE accounting.customers SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'customer', found_id) ON CONFLICT DO NOTHING; END IF;
    END IF;
    IF found_id IS NULL THEN
      INSERT INTO accounting.customers (tenant_id, name, is_active) VALUES (p_tenant, btrim(r->>'customer'), true) RETURNING id INTO found_id;
      INSERT INTO public.switch_import_rows VALUES (imp, 'customer', found_id);
      n_customers := n_customers + 1;
    END IF;
    num := nullif(btrim(r->>'number'), '');
    attempt := 1;
    -- A number already used (by an earlier, undone import, say) gets a suffix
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
    inv_total := inv_total + round((r->>'balance')::numeric, 2);
    n_invoices := n_invoices + 1;
  END LOOP;

  -- Open bills post against a clearing account the opening journal empties again
  IF jsonb_array_length(coalesce(p_payload->'bills', '[]')) > 0 THEN
    clearing := accounting.account_by_code(p_tenant, '1999');
    UPDATE accounting.accounts SET is_active = true WHERE id = clearing AND NOT is_active;
    IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'account', clearing) ON CONFLICT DO NOTHING; END IF;
    IF clearing IS NULL THEN
      INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
        VALUES (p_tenant, '1999', 'Opening Balance Clearing', 'asset', false, true, false) RETURNING id INTO clearing;
      INSERT INTO public.switch_import_rows VALUES (imp, 'account', clearing);
    END IF;
  END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'bills', '[]')) LOOP
    IF coalesce((r->>'balance')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Bill % has no amount still owed', r->>'number'; END IF;
    SELECT id INTO found_id FROM accounting.vendors WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(btrim(r->>'vendor')) ORDER BY is_active DESC LIMIT 1;
    IF found_id IS NOT NULL THEN
      UPDATE accounting.vendors SET is_active = true WHERE id = found_id AND NOT is_active;
      IF FOUND THEN INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', found_id) ON CONFLICT DO NOTHING; END IF;
    END IF;
    IF found_id IS NULL THEN
      INSERT INTO accounting.vendors (tenant_id, name, is_active) VALUES (p_tenant, btrim(r->>'vendor'), true) RETURNING id INTO found_id;
      INSERT INTO public.switch_import_rows VALUES (imp, 'vendor', found_id);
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
    bill_total := bill_total + round((r->>'balance')::numeric, 2);
    n_bills := n_bills + 1;
  END LOOP;

  -- Opening balances
  SELECT string_agg(DISTINCT o->>'code', ', ') INTO bad
    FROM jsonb_array_elements(coalesce(p_payload->'opening', '[]')) o
    WHERE accounting.account_by_code(p_tenant, btrim(o->>'code')) IS NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'Opening balances use accounts that don''t exist: %', bad; END IF;

  WITH raw AS (
    SELECT accounting.account_by_code(p_tenant, btrim(o->>'code')) AS account_id,
           round(coalesce(nullif(o->>'debit', '')::numeric, 0), 2) - round(coalesce(nullif(o->>'credit', '')::numeric, 0), 2) AS net
      FROM jsonb_array_elements(coalesce(p_payload->'opening', '[]')) o
    UNION ALL SELECT ar, -inv_total
    UNION ALL SELECT sales, inv_total
    UNION ALL SELECT ap, bill_total
    UNION ALL SELECT clearing, -bill_total WHERE clearing IS NOT NULL
  ), netted AS (
    SELECT account_id, sum(net) AS net FROM raw GROUP BY account_id HAVING sum(net) <> 0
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
      'items', n_items, 'items_kept', kept_items,
      'invoices', n_invoices, 'invoices_total', inv_total,
      'bills', n_bills, 'bills_total', bill_total,
      'opening_total', total_dr)
    WHERE id = imp;

  RETURN (SELECT jsonb_build_object('id', id, 'summary', summary) FROM public.switch_imports WHERE id = imp);
END;
$$;

-- Takes a whole import back out, in one transaction. Posted documents and the opening journal are
-- voided and reversed (the ledger never loses history); records nothing else uses are deleted, and
-- the rest are switched off. Refused once anything has been paid against an imported document.
CREATE OR REPLACE FUNCTION public.switch_import_undo(p_tenant UUID, p_import UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  imp public.switch_imports;
  r RECORD;
  deleted INT := 0; switched_off INT := 0; voided INT := 0;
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

  -- Delete what nothing points at; anything still referenced (a voided invoice, a journal line) is switched off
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

  UPDATE public.switch_imports
     SET undone_at = now(), undone_by = auth.uid(),
         undo_summary = jsonb_build_object('voided', voided, 'deleted', deleted, 'switched_off', switched_off)
   WHERE id = p_import;
  RETURN jsonb_build_object('voided', voided, 'deleted', deleted, 'switched_off', switched_off);
END;
$$;

CREATE OR REPLACE FUNCTION public.switch_imports_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id', id, 'source', source, 'cutover_date', cutover_date, 'created_at', created_at,
      'summary', summary, 'undone_at', undone_at, 'undo_summary', undo_summary) ORDER BY created_at DESC)
    FROM public.switch_imports WHERE tenant_id = p_tenant), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION public.switch_require_admin(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.switch_import_run(UUID, TEXT, DATE, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.switch_import_undo(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.switch_imports_list(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.switch_import_run(UUID, TEXT, DATE, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.switch_import_undo(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.switch_imports_list(UUID) TO authenticated;
