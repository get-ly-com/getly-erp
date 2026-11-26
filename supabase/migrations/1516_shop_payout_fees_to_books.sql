-- 1516: Post matched gateway payouts to the books (disruption round 4)
--
-- Online card orders are paid through invoice payment links, which record the payment into the account set in
-- accounting.settings.online_payment_account_id (the online payment clearing account). When the gateway pays out,
-- the money reaching the bank is the gross less its fees. commerce.post_payout posts ONE journal entry per payout
-- batch, from matched lines only:
--   debit  the bank account the payout landed in   net   (gross less fees)
--   debit  Payment Gateway Fees (6420, expense)     fees
--   credit the online payment clearing account      gross
-- commerce.payout_postings keeps the entry per batch, so a batch posts once. commerce.unpost_payout reverses the
-- entry (accounting.reverse_entry) and frees the batch. A posted batch can't be re-imported until it is undone.
-- Owner or admin only. Rules only.

CREATE TABLE IF NOT EXISTS commerce.payout_postings (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  batch text NOT NULL,
  entry_id uuid NOT NULL REFERENCES accounting.journal_entries(id),
  bank_account_id uuid REFERENCES accounting.accounts(id),
  gross numeric NOT NULL DEFAULT 0,
  fee numeric NOT NULL DEFAULT 0,
  net numeric NOT NULL DEFAULT 0,
  lines int NOT NULL DEFAULT 0,
  posted_at timestamptz NOT NULL DEFAULT now(),
  posted_by uuid,
  PRIMARY KEY (tenant_id, batch)
);
ALTER TABLE commerce.payout_postings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.payout_postings FROM PUBLIC, anon, authenticated;

-- A posting is live while its entry has not been reversed (the entry may also be reversed from the journal)
CREATE OR REPLACE FUNCTION commerce.payout_posting_live(p_tenant uuid, p_batch text)
  RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT pp.entry_id FROM commerce.payout_postings pp
  WHERE pp.tenant_id = p_tenant AND pp.batch = p_batch
    AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries r WHERE r.tenant_id = p_tenant AND r.reversal_of = pp.entry_id);
$$;

-- Re-importing a batch deletes its lines first; stop that while the batch is posted
CREATE OR REPLACE FUNCTION commerce.payout_lines_guard()
  RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = OLD.tenant_id) THEN RETURN OLD; END IF;
  IF commerce.payout_posting_live(OLD.tenant_id, OLD.batch) IS NOT NULL THEN
    RAISE EXCEPTION 'The payout "%" is posted to the books. Undo the posting before you import it again.', OLD.batch;
  END IF;
  RETURN OLD;
END $$;
DROP TRIGGER IF EXISTS payout_lines_guard ON commerce.payout_lines;
CREATE TRIGGER payout_lines_guard BEFORE DELETE ON commerce.payout_lines
  FOR EACH ROW EXECUTE FUNCTION commerce.payout_lines_guard();

-- The fees expense account: 6420 Payment Gateway Fees, created on first use
CREATE OR REPLACE FUNCTION commerce.payout_fee_account(p_tenant uuid)
  RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE a accounting.accounts;
BEGIN
  SELECT * INTO a FROM accounting.accounts WHERE tenant_id = p_tenant AND code = '6420';
  IF NOT FOUND THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_cash) VALUES (p_tenant, '6420', 'Payment Gateway Fees', 'expense', false)
      ON CONFLICT (tenant_id, code) DO NOTHING;
    SELECT * INTO a FROM accounting.accounts WHERE tenant_id = p_tenant AND code = '6420';
  END IF;
  IF a.type <> 'expense' OR NOT a.is_active THEN
    RAISE EXCEPTION 'Account 6420 is used for "%". Make 6420 an active expense account for payment fees, or free the code.', a.name;
  END IF;
  RETURN a.id;
END $$;

-- What the page needs: posting per batch, the three lines per batch, bank accounts to choose and the default
CREATE OR REPLACE FUNCTION commerce.payout_postings_report(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_online uuid; v_default uuid;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT s.online_payment_account_id INTO v_online FROM accounting.settings s
    JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id AND a.is_active
    WHERE s.tenant_id = p_tenant;
  -- Default bank: the shop's bank account, else the first active cash account that is not the online clearing account
  SELECT a.id INTO v_default FROM commerce.settings cs JOIN accounting.accounts a ON a.id = cs.bank_account_id AND a.tenant_id = cs.tenant_id
    WHERE cs.tenant_id = p_tenant AND a.is_cash AND a.is_active AND a.id IS DISTINCT FROM v_online;
  IF v_default IS NULL THEN
    SELECT id INTO v_default FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active
      AND id IS DISTINCT FROM v_online AND code NOT IN ('1270', '1280') ORDER BY code LIMIT 1;
  END IF;
  RETURN jsonb_build_object(
    'online_account', (SELECT jsonb_build_object('id', id, 'code', code, 'name', name) FROM accounting.accounts WHERE id = v_online),
    'fee_account', coalesce((SELECT jsonb_build_object('id', id, 'code', code, 'name', name) FROM accounting.accounts
      WHERE tenant_id = p_tenant AND code = '6420'), jsonb_build_object('id', NULL, 'code', '6420', 'name', 'Payment Gateway Fees')),
    'default_bank', v_default,
    'banks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) ORDER BY code) FROM accounting.accounts
      WHERE tenant_id = p_tenant AND is_cash AND is_active AND code NOT IN ('1270', '1280')), '[]'::jsonb),
    'batches', coalesce((SELECT jsonb_agg(jsonb_build_object('batch', b.batch, 'matched', b.matched, 'gross', b.gross, 'fee', b.fee, 'net', b.net,
        'paid_on', b.paid_on,
        'entry_id', pp.entry_id, 'entry_number', je.entry_number, 'posted_at', pp.posted_at, 'bank_account_id', pp.bank_account_id,
        'live', pp.entry_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries r WHERE r.tenant_id = p_tenant AND r.reversal_of = pp.entry_id))
      ORDER BY b.batch)
      FROM (SELECT batch, count(*) FILTER (WHERE order_id IS NOT NULL) matched,
          coalesce(sum(gross) FILTER (WHERE order_id IS NOT NULL), 0) gross, coalesce(sum(fee) FILTER (WHERE order_id IS NOT NULL), 0) fee,
          coalesce(sum(net) FILTER (WHERE order_id IS NOT NULL), 0) net, max(paid_on) paid_on
        FROM commerce.payout_lines WHERE tenant_id = p_tenant GROUP BY batch) b
      LEFT JOIN commerce.payout_postings pp ON pp.tenant_id = p_tenant AND pp.batch = b.batch
      LEFT JOIN accounting.journal_entries je ON je.id = pp.entry_id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION commerce.post_payout(p_tenant uuid, p_batch text, p_account uuid DEFAULT NULL)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_batch text := nullif(btrim(coalesce(p_batch, '')), ''); v_online uuid; v_bank uuid := p_account; v_fee_acct uuid;
  v_gross numeric; v_fee numeric; v_net numeric; v_n int; v_date date; v_lines jsonb; v_entry uuid;
BEGIN
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'Only an owner or admin can post payouts to the books');
  IF v_batch IS NULL THEN RAISE EXCEPTION 'Choose a payout'; END IF;
  -- One posting at a time per tenant and batch
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':payout:' || v_batch, 0));
  IF commerce.payout_posting_live(p_tenant, v_batch) IS NOT NULL THEN RAISE EXCEPTION 'This payout is already posted to the books'; END IF;
  -- A stale posting whose entry was reversed from the journal: clear it so the batch can post again
  DELETE FROM commerce.payout_postings WHERE tenant_id = p_tenant AND batch = v_batch;

  SELECT s.online_payment_account_id INTO v_online FROM accounting.settings s
    JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id AND a.is_active
    WHERE s.tenant_id = p_tenant;
  IF v_online IS NULL THEN RAISE EXCEPTION 'Choose the account online card payments go into, in Accounting settings, before you post payouts'; END IF;

  IF v_bank IS NULL THEN v_bank := (commerce.payout_postings_report(p_tenant)->>'default_bank')::uuid; END IF;
  IF v_bank IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_bank AND tenant_id = p_tenant AND is_cash AND is_active AND code NOT IN ('1270', '1280')) THEN
    RAISE EXCEPTION 'Choose the bank account the payout arrived in';
  END IF;

  SELECT count(*), coalesce(sum(round(gross, 2)), 0), coalesce(sum(round(fee, 2)), 0), coalesce(sum(round(net, 2)), 0), coalesce(max(paid_on), current_date)
    INTO v_n, v_gross, v_fee, v_net, v_date
    FROM commerce.payout_lines WHERE tenant_id = p_tenant AND batch = v_batch AND order_id IS NOT NULL;
  IF NOT EXISTS (SELECT 1 FROM commerce.payout_lines WHERE tenant_id = p_tenant AND batch = v_batch) THEN RAISE EXCEPTION 'Payout not found'; END IF;
  IF v_n = 0 THEN RAISE EXCEPTION 'No lines in this payout are matched to orders yet'; END IF;
  IF v_gross <= 0 THEN RAISE EXCEPTION 'The matched lines add up to nothing to post'; END IF;
  IF abs(v_gross - v_fee - v_net) > 0.01 THEN
    RAISE EXCEPTION 'The matched lines don''t add up: amount % less fees % is not the net %. Check the file for refunds or adjustments.', v_gross, v_fee, v_net;
  END IF;
  v_net := v_gross - v_fee;

  v_lines := jsonb_build_array(jsonb_build_object('account_id', v_online, 'credit', v_gross));
  IF v_net <> 0 THEN
    v_lines := v_lines || jsonb_build_object('account_id', v_bank, 'debit', greatest(v_net, 0), 'credit', greatest(-v_net, 0));
  END IF;
  IF v_fee > 0 THEN
    v_fee_acct := commerce.payout_fee_account(p_tenant);
    v_lines := v_lines || jsonb_build_object('account_id', v_fee_acct, 'debit', v_fee);
  END IF;
  v_entry := accounting.insert_entry(p_tenant, v_date, left('Card payout ' || v_batch || ' (' || v_n || ' orders)', 300), 'manual', NULL, NULL, v_lines);

  INSERT INTO commerce.payout_postings (tenant_id, batch, entry_id, bank_account_id, gross, fee, net, lines, posted_by)
    VALUES (p_tenant, v_batch, v_entry, v_bank, v_gross, v_fee, v_net, v_n, auth.uid());
  RETURN jsonb_build_object('entry_id', v_entry, 'entry_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = v_entry),
    'gross', v_gross, 'fee', v_fee, 'net', v_net, 'lines', v_n);
END $$;

CREATE OR REPLACE FUNCTION commerce.unpost_payout(p_tenant uuid, p_batch text)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_batch text := nullif(btrim(coalesce(p_batch, '')), ''); v_entry uuid; v_rev uuid;
BEGIN
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'Only an owner or admin can undo a payout posting');
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':payout:' || coalesce(v_batch, ''), 0));
  IF NOT EXISTS (SELECT 1 FROM commerce.payout_postings WHERE tenant_id = p_tenant AND batch = v_batch) THEN
    RAISE EXCEPTION 'This payout isn''t posted to the books';
  END IF;
  v_entry := commerce.payout_posting_live(p_tenant, v_batch);
  IF v_entry IS NOT NULL THEN v_rev := accounting.reverse_entry(v_entry); END IF;
  DELETE FROM commerce.payout_postings WHERE tenant_id = p_tenant AND batch = v_batch;
  RETURN jsonb_build_object('reversal_id', v_rev, 'entry_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = v_rev));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.payout_postings_report(uuid)', 'commerce.post_payout(uuid,text,uuid)', 'commerce.unpost_payout(uuid,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.payout_posting_live(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.payout_fee_account(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.payout_lines_guard() FROM PUBLIC, anon, authenticated;
