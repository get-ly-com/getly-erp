-- 321: Cheque clearing for banks and co-ops (pack bank_coop). Run after 192b.
-- Inward cheque: a member pays a cheque into their account. The money is held until it clears:
--     lodged    Dr 1105 Cheques in Clearing / Cr 2363 Uncleared Cheque Deposits   (member balance unchanged)
--     cleared   hold reversed, then an ordinary deposit: Dr bank / Cr 2361 Member Deposits (member balance goes up)
--     returned  hold reversed, nothing reaches the member
-- Outward cheque: a cheque a member wrote on their account comes in through the clearing house.
--     cleared   ordinary withdrawal: Dr 2361 / Cr bank. If the account does not have enough money it is returned instead.
-- Cheques are presented in batches. Results come back one by one or as a list (CSV from the clearing house).

CREATE TABLE accounting.fin_cheque_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  batch_date date NOT NULL,
  bank_account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  reference text CHECK (length(reference) <= 120),
  status text NOT NULL DEFAULT 'presented' CHECK (status IN ('presented', 'settled')),
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.fin_cheques (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  direction text NOT NULL CHECK (direction IN ('inward', 'outward')),
  account_id uuid NOT NULL REFERENCES accounting.deposit_accounts(id),
  cheque_number text NOT NULL CHECK (length(btrim(cheque_number)) BETWEEN 1 AND 40),
  drawer_bank text CHECK (length(drawer_bank) <= 120),
  party text CHECK (length(party) <= 160),
  amount numeric NOT NULL CHECK (amount > 0),
  lodged_on date NOT NULL,
  status text NOT NULL DEFAULT 'lodged' CHECK (status IN ('lodged', 'presented', 'cleared', 'returned')),
  batch_id uuid REFERENCES accounting.fin_cheque_batches(id),
  return_reason text CHECK (length(return_reason) <= 300),
  hold_entry_id uuid REFERENCES accounting.journal_entries(id),
  txn_id uuid REFERENCES accounting.deposit_txns(id),
  decided_on date,
  made_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.fin_cheques (tenant_id, status);
CREATE INDEX ON accounting.fin_cheques (batch_id);
CREATE UNIQUE INDEX fin_cheques_once ON accounting.fin_cheques (tenant_id, direction, account_id, cheque_number) WHERE status <> 'returned';

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['fin_cheque_batches', 'fin_cheques'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION accounting.lodge_cheque(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE a accounting.deposit_accounts; v_id uuid; v_dir text := p_data->>'direction'; v_amt numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_date date := coalesce(nullif(p_data->>'lodged_on', '')::date, current_date); v_entry uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(v_dir, '') NOT IN ('inward', 'outward') THEN RAISE EXCEPTION 'Choose whether the cheque is paid in or drawn on the account'; END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter the cheque amount'; END IF;
  IF btrim(coalesce(p_data->>'cheque_number', '')) = '' THEN RAISE EXCEPTION 'Enter the cheque number'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  SELECT * INTO a FROM accounting.deposit_accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND OR a.status <> 'open' THEN RAISE EXCEPTION 'Choose an open member account'; END IF;
  IF a.kind = 'fixed' THEN RAISE EXCEPTION 'Cheques go through savings accounts, not fixed deposits'; END IF;
  INSERT INTO accounting.fin_cheques (tenant_id, direction, account_id, cheque_number, drawer_bank, party, amount, lodged_on)
    VALUES (p_tenant, v_dir, a.id, btrim(left(p_data->>'cheque_number', 40)), nullif(btrim(left(p_data->>'drawer_bank', 120)), ''),
      nullif(btrim(left(p_data->>'party', 160)), ''), v_amt, v_date) RETURNING id INTO v_id;
  IF v_dir = 'inward' THEN
    v_entry := accounting.insert_entry(p_tenant, v_date, left('Cheque ' || btrim(p_data->>'cheque_number') || ' paid into account ' || a.number || ', waiting to clear', 300),
      'manual', NULL, NULL, jsonb_build_array(
        jsonb_build_object('account_id', accounting.ind_account(p_tenant, '1105', 'Cheques in Clearing', 'asset'), 'debit', v_amt),
        jsonb_build_object('account_id', accounting.ind_account(p_tenant, '2363', 'Uncleared Cheque Deposits', 'liability'), 'credit', v_amt)));
    UPDATE accounting.fin_cheques SET hold_entry_id = v_entry WHERE id = v_id;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.present_cheques(p_tenant uuid, p_bank uuid, p_date date, p_reference text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid; n int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.check_cash_account(p_tenant, p_bank);
  IF NOT EXISTS (SELECT 1 FROM accounting.fin_cheques WHERE tenant_id = p_tenant AND status = 'lodged') THEN RAISE EXCEPTION 'No cheques are waiting to be presented'; END IF;
  INSERT INTO accounting.fin_cheque_batches (tenant_id, batch_date, bank_account_id, reference)
    VALUES (p_tenant, coalesce(p_date, current_date), p_bank, nullif(btrim(left(p_reference, 120)), '')) RETURNING id INTO v_id;
  UPDATE accounting.fin_cheques SET status = 'presented', batch_id = v_id WHERE tenant_id = p_tenant AND status = 'lodged';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('batch_id', v_id, 'cheques', n);
END;
$$;

-- Internal: applies one result
CREATE OR REPLACE FUNCTION accounting.cheque_apply_result(p_cheque uuid, p_result text, p_reason text, p_date date)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE c accounting.fin_cheques; b accounting.fin_cheque_batches; v_txn uuid; v_date date := coalesce(p_date, current_date); v_err text;
BEGIN
  SELECT * INTO c FROM accounting.fin_cheques WHERE id = p_cheque FOR UPDATE;
  IF c.status <> 'presented' THEN RAISE EXCEPTION 'Cheque % is not waiting for a clearing result', c.cheque_number; END IF;
  SELECT * INTO b FROM accounting.fin_cheque_batches WHERE id = c.batch_id;
  IF p_result NOT IN ('cleared', 'returned') THEN RAISE EXCEPTION 'The result must be cleared or returned'; END IF;
  IF c.direction = 'inward' THEN
    PERFORM accounting.insert_entry(c.tenant_id, v_date, left('Cheque ' || c.cheque_number || ' ' || p_result || ', hold released', 300), 'manual', NULL, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.ind_account(c.tenant_id, '2363', 'Uncleared Cheque Deposits', 'liability'), 'debit', c.amount),
      jsonb_build_object('account_id', accounting.ind_account(c.tenant_id, '1105', 'Cheques in Clearing', 'asset'), 'credit', c.amount)));
    IF p_result = 'cleared' THEN
      INSERT INTO accounting.deposit_txns (tenant_id, account_id, kind, amount, txn_date, cash_account_id, reference, status, made_by)
        VALUES (c.tenant_id, c.account_id, 'deposit', c.amount, v_date, b.bank_account_id, 'Cheque ' || c.cheque_number, 'pending', auth.uid()) RETURNING id INTO v_txn;
      PERFORM accounting.post_deposit_txn(v_txn);
    END IF;
  ELSIF p_result = 'cleared' THEN
    BEGIN
      INSERT INTO accounting.deposit_txns (tenant_id, account_id, kind, amount, txn_date, cash_account_id, reference, status, made_by)
        VALUES (c.tenant_id, c.account_id, 'withdrawal', c.amount, v_date, b.bank_account_id, 'Cheque ' || c.cheque_number, 'pending', auth.uid()) RETURNING id INTO v_txn;
      PERFORM accounting.post_deposit_txn(v_txn);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_err = MESSAGE_TEXT;
      p_result := 'returned'; p_reason := 'Refer to drawer: ' || v_err; v_txn := NULL;
    END;
  END IF;
  UPDATE accounting.fin_cheques SET status = p_result, txn_id = v_txn, decided_on = v_date,
    return_reason = CASE WHEN p_result = 'returned' THEN coalesce(nullif(btrim(left(p_reason, 300)), ''), 'Returned unpaid') END WHERE id = c.id;
  IF NOT EXISTS (SELECT 1 FROM accounting.fin_cheques WHERE batch_id = c.batch_id AND status = 'presented') THEN
    UPDATE accounting.fin_cheque_batches SET status = 'settled' WHERE id = c.batch_id;
  END IF;
  RETURN p_result;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.cheque_result(p_tenant uuid, p_cheque uuid, p_result text, p_reason text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.fin_cheques WHERE id = p_cheque AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Cheque not found'; END IF;
  RETURN accounting.cheque_apply_result(p_cheque, p_result, p_reason, current_date);
END;
$$;

-- p_rows: [{cheque_number, result, reason}] from the clearing house file for one batch
CREATE OR REPLACE FUNCTION accounting.cheque_import_results(p_tenant uuid, p_batch uuid, p_rows jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r jsonb; v_id uuid; v_res text; done int := 0; missing jsonb := '[]'; cleared int := 0; returned int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.fin_cheque_batches WHERE id = p_batch AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Batch not found'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_rows, '[]')) LOOP
    SELECT id INTO v_id FROM accounting.fin_cheques WHERE batch_id = p_batch AND status = 'presented' AND cheque_number = btrim(r->>'cheque_number') LIMIT 1;
    IF v_id IS NULL THEN missing := missing || to_jsonb(r->>'cheque_number'); CONTINUE; END IF;
    v_res := accounting.cheque_apply_result(v_id, CASE WHEN lower(coalesce(r->>'result', '')) IN ('cleared', 'paid', 'ok') THEN 'cleared' ELSE 'returned' END, r->>'reason', current_date);
    done := done + 1;
    IF v_res = 'cleared' THEN cleared := cleared + 1; ELSE returned := returned + 1; END IF;
  END LOOP;
  RETURN jsonb_build_object('applied', done, 'cleared', cleared, 'returned', returned, 'not_found', missing);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.cheques_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'is_manager', accounting.fin_is_manager(p_tenant),
    'in_clearing', accounting.fin_balance(p_tenant, '1105'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'number', d.number, 'member', c.name, 'balance', d.balance) ORDER BY d.number)
      FROM accounting.deposit_accounts d JOIN crm.contacts c ON c.id = d.contact_id WHERE d.tenant_id = p_tenant AND d.status = 'open' AND d.kind = 'savings'), '[]'),
    'banks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code) FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'batches', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'batch_date', b.batch_date, 'reference', b.reference, 'status', b.status,
        'count', (SELECT count(*) FROM accounting.fin_cheques x WHERE x.batch_id = b.id), 'total', (SELECT coalesce(sum(amount), 0) FROM accounting.fin_cheques x WHERE x.batch_id = b.id)) ORDER BY b.created_at DESC)
      FROM (SELECT * FROM accounting.fin_cheque_batches WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 30) b), '[]'),
    'cheques', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'direction', q.direction, 'cheque_number', q.cheque_number, 'account', d.number, 'member', c.name,
        'drawer_bank', q.drawer_bank, 'party', q.party, 'amount', q.amount, 'lodged_on', q.lodged_on, 'status', q.status, 'batch_id', q.batch_id,
        'return_reason', q.return_reason, 'decided_on', q.decided_on) ORDER BY q.created_at DESC)
      FROM (SELECT * FROM accounting.fin_cheques WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 300) q
      JOIN accounting.deposit_accounts d ON d.id = q.account_id JOIN crm.contacts c ON c.id = d.contact_id), '[]'));
END;
$$;

REVOKE ALL ON FUNCTION accounting.cheque_apply_result(uuid, text, text, date) FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['lodge_cheque(uuid,jsonb)', 'present_cheques(uuid,uuid,date,text)', 'cheque_result(uuid,uuid,text,text)',
    'cheque_import_results(uuid,uuid,jsonb)', 'cheques_overview(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
