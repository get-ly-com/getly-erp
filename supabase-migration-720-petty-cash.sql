-- 720: Petty cash book. Each cash box has a float (imprest). Top-ups refill it from a bank or cash
-- account, vouchers pay small expenses out of it with a receipt, and a cash count reconciles the
-- box: any shortage or overage is posted to Cash Over and Short. Every movement posts to the ledger.

CREATE TABLE IF NOT EXISTS accounting.petty_cash_boxes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  location text,
  custodian_id uuid REFERENCES hr.employees(id) ON DELETE SET NULL,
  float_amount numeric(14,2) NOT NULL CHECK (float_amount > 0),
  voucher_limit numeric(14,2),
  account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  funding_account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS accounting.petty_cash_txns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  box_id uuid NOT NULL REFERENCES accounting.petty_cash_boxes(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('opening', 'topup', 'voucher', 'over_short')),
  number text NOT NULL,
  txn_date date NOT NULL,
  amount numeric(14,2) NOT NULL,           -- signed: money in is positive, money out negative
  payee text,
  description text NOT NULL,
  expense_account_id uuid REFERENCES accounting.accounts(id),
  receipt_ref text,
  receipt_path text,
  no_receipt_reason text,
  count_id uuid,
  entry_id uuid REFERENCES accounting.journal_entries(id),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (box_id, number)
);
CREATE INDEX IF NOT EXISTS petty_cash_txns_box_idx ON accounting.petty_cash_txns (box_id, txn_date);

CREATE TABLE IF NOT EXISTS accounting.petty_cash_counts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  box_id uuid NOT NULL REFERENCES accounting.petty_cash_boxes(id) ON DELETE CASCADE,
  counted_on date NOT NULL,
  book_balance numeric(14,2) NOT NULL,
  counted_amount numeric(14,2) NOT NULL,
  difference numeric(14,2) NOT NULL,
  denominations jsonb NOT NULL DEFAULT '{}'::jsonb,
  note text,
  entry_id uuid REFERENCES accounting.journal_entries(id),
  counted_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE accounting.petty_cash_boxes ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.petty_cash_txns ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.petty_cash_counts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.petty_cash_boxes, accounting.petty_cash_txns, accounting.petty_cash_counts FROM anon, authenticated;

-- Receipt images: petty-cash/<tenant>/<file>, readable and writable by members of that company
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('petty-cash', 'petty-cash', false, 10485760, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.can_use_petty_cash_file(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE folders text[] := storage.foldername(p_name); v_tenant uuid;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 1 THEN RETURN false; END IF;
  BEGIN v_tenant := folders[1]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid() AND role <> 'viewer');
END $$;
REVOKE ALL ON FUNCTION accounting.can_use_petty_cash_file(text) FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.can_use_petty_cash_file(text) TO authenticated;

DROP POLICY IF EXISTS petty_cash_read ON storage.objects;
CREATE POLICY petty_cash_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'petty-cash' AND accounting.can_use_petty_cash_file(name));
DROP POLICY IF EXISTS petty_cash_upload ON storage.objects;
CREATE POLICY petty_cash_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'petty-cash' AND accounting.can_use_petty_cash_file(name));

CREATE OR REPLACE FUNCTION accounting.petty_cash_balance(p_box uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(amount), 0) FROM accounting.petty_cash_txns WHERE box_id = p_box;
$$;
REVOKE ALL ON FUNCTION accounting.petty_cash_balance(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION accounting.petty_cash_next_number(p_box uuid, p_prefix text)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p_prefix || '-' || lpad((count(*) + 1)::text, 4, '0') FROM accounting.petty_cash_txns
  WHERE box_id = p_box AND number LIKE p_prefix || '-%';
$$;
REVOKE ALL ON FUNCTION accounting.petty_cash_next_number(uuid, text) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION accounting.petty_cash_box(p_tenant uuid, p_box uuid)
RETURNS accounting.petty_cash_boxes LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE b accounting.petty_cash_boxes;
BEGIN
  SELECT * INTO b FROM accounting.petty_cash_boxes WHERE id = p_box AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That cash box was not found'; END IF;
  IF b.status <> 'open' THEN RAISE EXCEPTION 'That cash box is closed'; END IF;
  RETURN b;
END $$;
REVOKE ALL ON FUNCTION accounting.petty_cash_box(uuid, uuid) FROM public, anon, authenticated;

-- Everything the Petty cash page shows
CREATE OR REPLACE FUNCTION accounting.petty_cash_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'is_manager', v_role IN ('owner', 'admin'),
    'can_edit', v_role <> 'viewer',
    'boxes', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', b.id, 'name', b.name, 'location', b.location, 'float_amount', b.float_amount, 'voucher_limit', b.voucher_limit,
        'status', b.status, 'custodian_id', b.custodian_id,
        'custodian', (SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = b.custodian_id),
        'account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = b.account_id),
        'funding_account_id', b.funding_account_id,
        'funding_account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = b.funding_account_id),
        'balance', accounting.petty_cash_balance(b.id),
        'spent_since_topup', coalesce((SELECT -sum(t.amount) FROM accounting.petty_cash_txns t WHERE t.box_id = b.id AND t.kind = 'voucher'
            AND t.created_at > coalesce((SELECT max(t2.created_at) FROM accounting.petty_cash_txns t2 WHERE t2.box_id = b.id AND t2.kind IN ('opening', 'topup')), '-infinity')), 0),
        'missing_receipts', (SELECT count(*) FROM accounting.petty_cash_txns t WHERE t.box_id = b.id AND t.kind = 'voucher' AND t.receipt_ref IS NULL AND t.receipt_path IS NULL),
        'last_count', (SELECT jsonb_build_object('counted_on', c.counted_on, 'difference', c.difference) FROM accounting.petty_cash_counts c WHERE c.box_id = b.id ORDER BY c.created_at DESC LIMIT 1)
      ) ORDER BY b.status, b.name) FROM accounting.petty_cash_boxes b WHERE b.tenant_id = p_tenant), '[]'::jsonb),
    'txns', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', t.id, 'box_id', t.box_id, 'kind', t.kind, 'number', t.number, 'txn_date', t.txn_date, 'amount', t.amount,
        'payee', t.payee, 'description', t.description, 'receipt_ref', t.receipt_ref, 'receipt_path', t.receipt_path,
        'no_receipt_reason', t.no_receipt_reason, 'entry_id', t.entry_id,
        'expense_account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = t.expense_account_id)
      ) ORDER BY t.txn_date DESC, t.created_at DESC) FROM (SELECT * FROM accounting.petty_cash_txns WHERE tenant_id = p_tenant ORDER BY txn_date DESC, created_at DESC LIMIT 500) t), '[]'::jsonb),
    'counts', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', c.id, 'box_id', c.box_id, 'counted_on', c.counted_on, 'book_balance', c.book_balance, 'counted_amount', c.counted_amount,
        'difference', c.difference, 'note', c.note, 'entry_id', c.entry_id, 'counted_by', hr.member_name(c.counted_by)
      ) ORDER BY c.created_at DESC) FROM accounting.petty_cash_counts c WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'funding_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'label', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND a.type = 'asset' AND (a.is_cash OR a.code LIKE '10%' OR a.name ILIKE '%bank%')), '[]'::jsonb),
    'expense_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'label', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND a.type = 'expense'), '[]'::jsonb),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, ''))) ORDER BY e.first_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'::jsonb)
  );
END $$;

-- Open a cash box: owners and admins. The opening float is drawn from the funding account.
CREATE OR REPLACE FUNCTION accounting.petty_cash_box_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_name text := btrim(left(coalesce(p_data->>'name', ''), 120));
  v_float numeric := round(nullif(p_data->>'float_amount', '')::numeric, 2); v_limit numeric := round(nullif(p_data->>'voucher_limit', '')::numeric, 2);
  v_fund uuid := nullif(p_data->>'funding_account_id', '')::uuid; v_cust uuid := nullif(p_data->>'custodian_id', '')::uuid;
  v_date date := coalesce(nullif(p_data->>'opened_on', '')::date, current_date); v_acct uuid; v_entry uuid; v_code text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_name = '' THEN RAISE EXCEPTION 'Name the cash box'; END IF;
  IF v_float IS NULL OR v_float <= 0 THEN RAISE EXCEPTION 'Enter the float the box holds'; END IF;
  IF v_limit IS NOT NULL AND (v_limit <= 0 OR v_limit > v_float) THEN RAISE EXCEPTION 'The voucher limit must be above zero and no more than the float'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_fund AND tenant_id = p_tenant AND type = 'asset' AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank or cash account that funds the box'; END IF;
  IF v_cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_cust AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the custodian from your people'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;

  IF v_id IS NOT NULL THEN
    UPDATE accounting.petty_cash_boxes SET name = v_name, location = nullif(btrim(left(p_data->>'location', 160)), ''),
      custodian_id = v_cust, float_amount = v_float, voucher_limit = v_limit, funding_account_id = v_fund,
      status = CASE WHEN p_data->>'status' IN ('open', 'closed') THEN p_data->>'status' ELSE status END
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That cash box was not found'; END IF;
    IF p_data->>'status' = 'closed' AND accounting.petty_cash_balance(v_id) <> 0 THEN
      RAISE EXCEPTION 'Bank the cash and count the box to zero before closing it'; END IF;
    RETURN v_id;
  END IF;

  IF EXISTS (SELECT 1 FROM accounting.petty_cash_boxes WHERE tenant_id = p_tenant AND lower(name) = lower(v_name)) THEN
    RAISE EXCEPTION 'A cash box with that name already exists'; END IF;
  -- Each box gets its own ledger account, 1010, 1011, ... "Petty Cash - <name>"
  SELECT (1010 + count(*))::text INTO v_code FROM accounting.petty_cash_boxes WHERE tenant_id = p_tenant;
  WHILE EXISTS (SELECT 1 FROM accounting.accounts WHERE tenant_id = p_tenant AND code = v_code) LOOP v_code := (v_code::int + 1)::text; END LOOP;
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
    VALUES (p_tenant, v_code, left('Petty Cash - ' || v_name, 120), 'asset', false, true, true) RETURNING id INTO v_acct;
  INSERT INTO accounting.petty_cash_boxes (tenant_id, name, location, custodian_id, float_amount, voucher_limit, account_id, funding_account_id)
    VALUES (p_tenant, v_name, nullif(btrim(left(p_data->>'location', 160)), ''), v_cust, v_float, v_limit, v_acct, v_fund) RETURNING id INTO v_id;
  v_entry := accounting.insert_entry(p_tenant, v_date, left('Petty cash float opened: ' || v_name, 300), 'manual', NULL, NULL, jsonb_build_array(
    jsonb_build_object('account_id', v_acct, 'debit', v_float), jsonb_build_object('account_id', v_fund, 'credit', v_float)));
  INSERT INTO accounting.petty_cash_txns (tenant_id, box_id, kind, number, txn_date, amount, description, entry_id)
    VALUES (p_tenant, v_id, 'opening', 'TU-0001', v_date, v_float, 'Opening float', v_entry);
  RETURN v_id;
END $$;

-- Refill the box from the funding account. Leave the amount empty to top back up to the float.
CREATE OR REPLACE FUNCTION accounting.petty_cash_topup(p_tenant uuid, p_box uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b accounting.petty_cash_boxes; v_bal numeric; v_amt numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_date date := coalesce(nullif(p_data->>'txn_date', '')::date, current_date); v_entry uuid; v_id uuid; v_no text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  b := accounting.petty_cash_box(p_tenant, p_box);
  v_bal := accounting.petty_cash_balance(b.id);
  v_amt := coalesce(v_amt, b.float_amount - v_bal);
  IF v_amt <= 0 THEN RAISE EXCEPTION 'The box already holds its full float'; END IF;
  IF v_bal + v_amt > b.float_amount * 2 THEN RAISE EXCEPTION 'That would put more than twice the float in the box. Raise the float first.'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  v_no := accounting.petty_cash_next_number(b.id, 'TU');
  v_entry := accounting.insert_entry(p_tenant, v_date, left('Petty cash top-up ' || v_no || ': ' || b.name, 300), 'manual', NULL, NULL, jsonb_build_array(
    jsonb_build_object('account_id', b.account_id, 'debit', v_amt), jsonb_build_object('account_id', b.funding_account_id, 'credit', v_amt)));
  INSERT INTO accounting.petty_cash_txns (tenant_id, box_id, kind, number, txn_date, amount, description, receipt_ref, entry_id)
    VALUES (p_tenant, b.id, 'topup', v_no, v_date, v_amt, coalesce(nullif(btrim(left(p_data->>'description', 300)), ''), 'Top-up to float'),
      nullif(btrim(left(p_data->>'reference', 80)), ''), v_entry) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Pay a small expense out of the box. Needs a receipt (number or scan) or a reason there is none.
CREATE OR REPLACE FUNCTION accounting.petty_cash_voucher(p_tenant uuid, p_box uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b accounting.petty_cash_boxes; v_amt numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_date date := coalesce(nullif(p_data->>'txn_date', '')::date, current_date); v_exp uuid := nullif(p_data->>'expense_account_id', '')::uuid;
  v_desc text := btrim(left(coalesce(p_data->>'description', ''), 300)); v_ref text := nullif(btrim(left(p_data->>'receipt_ref', 80)), '');
  v_path text := nullif(btrim(left(p_data->>'receipt_path', 300)), ''); v_why text := nullif(btrim(left(p_data->>'no_receipt_reason', 300)), '');
  v_entry uuid; v_id uuid; v_no text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  b := accounting.petty_cash_box(p_tenant, p_box);
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter the amount paid'; END IF;
  IF b.voucher_limit IS NOT NULL AND v_amt > b.voucher_limit THEN
    RAISE EXCEPTION 'This box pays up to % per voucher. Pay larger amounts as a bill.', b.voucher_limit; END IF;
  IF v_amt > accounting.petty_cash_balance(b.id) THEN RAISE EXCEPTION 'There is not enough cash in the box. Top it up first.'; END IF;
  IF v_desc = '' THEN RAISE EXCEPTION 'Say what the cash was spent on'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_exp AND tenant_id = p_tenant AND type = 'expense' AND is_active) THEN
    RAISE EXCEPTION 'Choose the expense account'; END IF;
  IF v_ref IS NULL AND v_path IS NULL AND v_why IS NULL THEN RAISE EXCEPTION 'Add the receipt, or say why there is none'; END IF;
  IF v_path IS NOT NULL AND v_path NOT LIKE p_tenant::text || '/%' THEN RAISE EXCEPTION 'Upload the receipt again'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  v_no := accounting.petty_cash_next_number(b.id, 'PCV');
  v_entry := accounting.insert_entry(p_tenant, v_date, left('Petty cash ' || v_no || ': ' || v_desc, 300), 'manual', NULL, NULL, jsonb_build_array(
    jsonb_build_object('account_id', v_exp, 'debit', v_amt), jsonb_build_object('account_id', b.account_id, 'credit', v_amt)));
  INSERT INTO accounting.petty_cash_txns (tenant_id, box_id, kind, number, txn_date, amount, payee, description, expense_account_id,
      receipt_ref, receipt_path, no_receipt_reason, entry_id)
    VALUES (p_tenant, b.id, 'voucher', v_no, v_date, -v_amt, nullif(btrim(left(p_data->>'payee', 160)), ''), v_desc, v_exp,
      v_ref, v_path, CASE WHEN v_ref IS NULL AND v_path IS NULL THEN v_why END, v_entry) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Count the cash: owners and admins. A difference posts to Cash Over and Short so books match the box.
CREATE OR REPLACE FUNCTION accounting.petty_cash_reconcile(p_tenant uuid, p_box uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b accounting.petty_cash_boxes; v_book numeric; v_counted numeric := round(nullif(p_data->>'counted_amount', '')::numeric, 2);
  v_date date := coalesce(nullif(p_data->>'counted_on', '')::date, current_date); v_diff numeric; v_entry uuid; v_id uuid; v_os uuid;
  v_note text := nullif(btrim(left(p_data->>'note', 500)), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  b := accounting.petty_cash_box(p_tenant, p_box);
  IF v_counted IS NULL OR v_counted < 0 THEN RAISE EXCEPTION 'Enter the cash you counted'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  v_book := accounting.petty_cash_balance(b.id);
  v_diff := v_counted - v_book;
  IF v_diff <> 0 AND v_note IS NULL THEN RAISE EXCEPTION 'Explain the difference of % before posting it', v_diff; END IF;
  v_id := gen_random_uuid();
  IF v_diff <> 0 THEN
    v_os := accounting.ind_account(p_tenant, '6890', 'Cash Over and Short', 'expense');
    v_entry := accounting.insert_entry(p_tenant, v_date, left('Petty cash count ' || b.name || ': ' || CASE WHEN v_diff < 0 THEN 'short' ELSE 'over' END, 300), 'manual', NULL, NULL,
      CASE WHEN v_diff < 0 THEN jsonb_build_array(jsonb_build_object('account_id', v_os, 'debit', -v_diff), jsonb_build_object('account_id', b.account_id, 'credit', -v_diff))
      ELSE jsonb_build_array(jsonb_build_object('account_id', b.account_id, 'debit', v_diff), jsonb_build_object('account_id', v_os, 'credit', v_diff)) END);
    INSERT INTO accounting.petty_cash_txns (tenant_id, box_id, kind, number, txn_date, amount, description, count_id, entry_id)
      VALUES (p_tenant, b.id, 'over_short', accounting.petty_cash_next_number(b.id, 'CNT'), v_date, v_diff, left('Cash count: ' || v_note, 300), v_id, v_entry);
  END IF;
  INSERT INTO accounting.petty_cash_counts (id, tenant_id, box_id, counted_on, book_balance, counted_amount, difference, denominations, note, entry_id)
    VALUES (v_id, p_tenant, b.id, v_date, v_book, v_counted, v_diff,
      CASE WHEN jsonb_typeof(p_data->'denominations') = 'object' THEN p_data->'denominations' ELSE '{}'::jsonb END, v_note, v_entry);
  RETURN jsonb_build_object('id', v_id, 'book_balance', v_book, 'counted_amount', v_counted, 'difference', v_diff);
END $$;

REVOKE ALL ON FUNCTION accounting.petty_cash_overview(uuid), accounting.petty_cash_box_save(uuid, jsonb),
  accounting.petty_cash_topup(uuid, uuid, jsonb), accounting.petty_cash_voucher(uuid, uuid, jsonb),
  accounting.petty_cash_reconcile(uuid, uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.petty_cash_overview(uuid), accounting.petty_cash_box_save(uuid, jsonb),
  accounting.petty_cash_topup(uuid, uuid, jsonb), accounting.petty_cash_voucher(uuid, uuid, jsonb),
  accounting.petty_cash_reconcile(uuid, uuid, jsonb) TO authenticated;
