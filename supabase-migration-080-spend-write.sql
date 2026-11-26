-- Run after supabase-migration-079.
-- Spend management: the write side for company cards, card statements, card payments and
-- employee advances. The spend tables and their helper functions already exist in the database.
-- Every ledger posting goes through accounting.sync_entry / insert_entry, so it stays balanced,
-- respects the lock date (spend.open_date moves it to the first open day) and is corrected by
-- reversal, never by editing.
-- Only people who handle expenses (owner, admin, accountant) can write.

CREATE FUNCTION spend.require_handler(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT hr.handles_expenses(p_tenant) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can manage company spend';
  END IF;
END;
$function$;

CREATE FUNCTION spend.require_cash_account(p_tenant uuid, p_account uuid)
 RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose a bank or cash account';
  END IF;
END;
$function$;

-- 1. Cards
CREATE FUNCTION spend.save_card(p_tenant uuid, p_card uuid, p_employee uuid, p_name text, p_last4 text,
  p_network text, p_limit numeric, p_active boolean)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := p_card;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  IF p_employee IS NULL OR NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the employee who holds this card';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO spend.cards (tenant_id, employee_id, name, last4, network, card_limit, is_active)
      VALUES (p_tenant, p_employee, trim(p_name), p_last4, coalesce(p_network, 'other'), p_limit, coalesce(p_active, true))
      RETURNING id INTO v_id;
  ELSE
    UPDATE spend.cards SET employee_id = p_employee, name = trim(p_name), last4 = p_last4,
        network = coalesce(p_network, network), card_limit = p_limit, is_active = coalesce(p_active, is_active)
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Card not found';
    END IF;
  END IF;
  RETURN v_id;
END;
$function$;

-- 2. Statement import. p_lines: [{date, merchant, amount, external_id?}], amount > 0 = charge, < 0 = refund.
--    Lines already imported (same external id, or same date, merchant and amount) are skipped.
CREATE FUNCTION spend.import_card_lines(p_tenant uuid, p_card uuid, p_file text, p_format text, p_lines jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_import UUID;
  l JSONB;
  v_ext TEXT;
  v_added INT := 0;
  v_skipped INT := 0;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM spend.cards WHERE id = p_card AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Card not found';
  END IF;
  IF jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'The file has no transactions';
  END IF;
  IF jsonb_array_length(p_lines) > 5000 THEN
    RAISE EXCEPTION 'Import up to 5,000 lines at a time';
  END IF;

  INSERT INTO spend.card_imports (tenant_id, card_id, file_name, format, added, skipped, matched, created_by)
    VALUES (p_tenant, p_card, left(coalesce(p_file, 'statement'), 200), coalesce(p_format, 'csv'), 0, 0, 0, auth.uid())
    RETURNING id INTO v_import;

  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF (l->>'date') IS NULL OR nullif(trim(l->>'merchant'), '') IS NULL OR coalesce((l->>'amount')::numeric, 0) = 0 THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    v_ext := left(coalesce(nullif(trim(l->>'external_id'), ''),
      (l->>'date') || '|' || lower(trim(l->>'merchant')) || '|' || round((l->>'amount')::numeric, 2)), 120);
    INSERT INTO spend.card_transactions (tenant_id, card_id, import_id, txn_date, merchant, amount, external_id, status)
      VALUES (p_tenant, p_card, v_import, (l->>'date')::date, left(trim(l->>'merchant'), 200),
        round((l->>'amount')::numeric, 2), v_ext, 'open')
      ON CONFLICT (card_id, external_id) DO NOTHING;
    IF FOUND THEN v_added := v_added + 1; ELSE v_skipped := v_skipped + 1; END IF;
  END LOOP;

  UPDATE spend.card_imports SET added = v_added, skipped = v_skipped WHERE id = v_import;
  RETURN jsonb_build_object('import_id', v_import, 'added', v_added, 'skipped', v_skipped);
END;
$function$;

-- 3. Review a transaction. 'posted' books it (Dr category's expense account / Cr card liability,
--    reversed for refunds). 'personal' and 'ignored' keep it off the books; 'open' undoes a posting.
CREATE FUNCTION spend.review_card_txn(p_tenant uuid, p_txn uuid, p_status text, p_category uuid, p_note text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  t spend.card_transactions;
  v_expense UUID;
  v_card_acct UUID;
  v_amt NUMERIC;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  IF p_status NOT IN ('open', 'posted', 'personal', 'ignored') THEN
    RAISE EXCEPTION 'Unknown status';
  END IF;
  SELECT * INTO t FROM spend.card_transactions WHERE id = p_txn AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Transaction not found';
  END IF;
  IF t.claim_id IS NOT NULL THEN
    RAISE EXCEPTION 'This transaction is linked to an expense claim. Change the claim instead.';
  END IF;

  IF p_status = 'posted' THEN
    IF p_category IS NULL THEN
      RAISE EXCEPTION 'Choose a category';
    END IF;
    SELECT coalesce(c.account_id, accounting.account_by_code(p_tenant, '6000')) INTO v_expense
      FROM hr.expense_categories c WHERE c.id = p_category AND c.tenant_id = p_tenant;
    IF v_expense IS NULL THEN
      RAISE EXCEPTION 'Category not found';
    END IF;
    v_card_acct := spend.card_account(p_tenant, t.card_id);
    v_amt := t.amount;
    PERFORM accounting.sync_entry(p_tenant, 'spend_card_txn', t.id, spend.open_date(p_tenant, t.txn_date),
      'Card: ' || t.merchant,
      jsonb_build_array(
        jsonb_build_object('account_id', v_expense, 'debit', greatest(v_amt, 0), 'credit', greatest(-v_amt, 0)),
        jsonb_build_object('account_id', v_card_acct, 'debit', greatest(-v_amt, 0), 'credit', greatest(v_amt, 0))
      ));
  ELSE
    PERFORM accounting.sync_entry(p_tenant, 'spend_card_txn', t.id, spend.open_date(p_tenant, current_date), NULL, NULL);
  END IF;

  UPDATE spend.card_transactions
    SET status = p_status, category_id = CASE WHEN p_status = 'posted' THEN p_category ELSE category_id END,
        note = coalesce(nullif(trim(p_note), ''), note)
    WHERE id = p_txn;
END;
$function$;

-- 4. Paying the card bill: Dr card liability / Cr bank
CREATE FUNCTION spend.pay_card(p_tenant uuid, p_card uuid, p_amount numeric, p_date date, p_from uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  PERFORM spend.require_cash_account(p_tenant, p_from);
  IF NOT EXISTS (SELECT 1 FROM spend.cards WHERE id = p_card AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Card not found';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a payment date that is not in the future';
  END IF;
  INSERT INTO spend.card_payments (tenant_id, card_id, amount, paid_on, paid_from, note, created_by)
    VALUES (p_tenant, p_card, round(p_amount, 2), p_date, p_from, nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  PERFORM accounting.insert_entry(p_tenant, p_date, 'Card payment', 'spend_card_payment', v_id, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', spend.card_account(p_tenant, p_card), 'debit', round(p_amount, 2)),
      jsonb_build_object('account_id', p_from, 'credit', round(p_amount, 2))
    ));
  RETURN v_id;
END;
$function$;

-- 5. Advances: Dr Employee Advances / Cr bank. Returns: Dr bank / Cr Employee Advances.
CREATE FUNCTION spend.issue_advance(p_tenant uuid, p_employee uuid, p_amount numeric, p_date date, p_from uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  PERFORM spend.require_cash_account(p_tenant, p_from);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  INSERT INTO spend.advances (tenant_id, kind, employee_id, amount, issued_on, paid_from, note, status, created_by)
    VALUES (p_tenant, 'cash', p_employee, round(p_amount, 2), p_date, p_from, nullif(trim(p_note), ''), 'open', auth.uid())
    RETURNING id INTO v_id;
  PERFORM accounting.insert_entry(p_tenant, p_date, 'Advance to ' || spend.person_name(p_employee), 'spend_advance', v_id, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', spend.advances_account(p_tenant), 'debit', round(p_amount, 2)),
      jsonb_build_object('account_id', p_from, 'credit', round(p_amount, 2))
    ));
  RETURN v_id;
END;
$function$;

CREATE FUNCTION spend.advance_outstanding(p_advance uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT a.amount - coalesce((SELECT sum(s.amount) FROM spend.advance_settlements s
    WHERE s.advance_id = a.id AND NOT s.is_void), 0)
  FROM spend.advances a WHERE a.id = p_advance;
$function$;

CREATE FUNCTION spend.return_advance(p_tenant uuid, p_advance uuid, p_amount numeric, p_date date, p_to uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a spend.advances;
  v_left NUMERIC;
  v_id UUID;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  PERFORM spend.require_cash_account(p_tenant, p_to);
  SELECT * INTO a FROM spend.advances WHERE id = p_advance AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR a.status <> 'open' THEN
    RAISE EXCEPTION 'Only open advances can be settled';
  END IF;
  v_left := spend.advance_outstanding(p_advance);
  IF round(p_amount, 2) <= 0 OR round(p_amount, 2) > v_left THEN
    RAISE EXCEPTION 'Enter an amount up to the % still outstanding', v_left;
  END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < a.issued_on THEN
    RAISE EXCEPTION 'Choose a date between the advance date and today';
  END IF;
  INSERT INTO spend.advance_settlements (tenant_id, advance_id, kind, amount, settled_on, account_id, created_by)
    VALUES (p_tenant, p_advance, 'return', round(p_amount, 2), p_date, p_to, auth.uid())
    RETURNING id INTO v_id;
  PERFORM accounting.insert_entry(p_tenant, p_date, 'Advance returned by ' || spend.person_name(a.employee_id),
    'spend_advance_return', v_id, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', p_to, 'debit', round(p_amount, 2)),
      jsonb_build_object('account_id', spend.advances_account(p_tenant), 'credit', round(p_amount, 2))
    ));
  IF spend.advance_outstanding(p_advance) = 0 THEN
    UPDATE spend.advances SET status = 'settled' WHERE id = p_advance;
  END IF;
  RETURN v_id;
END;
$function$;

-- Voiding reverses the advance and any returns, as long as nothing was settled through a claim.
CREATE FUNCTION spend.void_advance(p_tenant uuid, p_advance uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a spend.advances;
  s RECORD;
BEGIN
  PERFORM spend.require_handler(p_tenant);
  SELECT * INTO a FROM spend.advances WHERE id = p_advance AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR a.status = 'void' THEN
    RAISE EXCEPTION 'Advance not found';
  END IF;
  IF EXISTS (SELECT 1 FROM spend.advance_settlements WHERE advance_id = p_advance AND kind = 'claim' AND NOT is_void) THEN
    RAISE EXCEPTION 'Part of this advance was settled by an expense claim, so it can''t be voided';
  END IF;
  FOR s IN SELECT id FROM spend.advance_settlements WHERE advance_id = p_advance AND NOT is_void LOOP
    PERFORM accounting.sync_entry(p_tenant, 'spend_advance_return', s.id, spend.open_date(p_tenant, current_date), NULL, NULL);
    UPDATE spend.advance_settlements SET is_void = true WHERE id = s.id;
  END LOOP;
  PERFORM accounting.sync_entry(p_tenant, 'spend_advance', p_advance, spend.open_date(p_tenant, current_date), NULL, NULL);
  UPDATE spend.advances SET status = 'void' WHERE id = p_advance;
END;
$function$;

-- 6. One read for the Spend screens
CREATE FUNCTION spend.overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  RETURN jsonb_build_object(
    'cards', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name, 'last4', c.last4, 'network', c.network, 'card_limit', c.card_limit,
        'is_active', c.is_active, 'employee_id', c.employee_id, 'holder', spend.person_name(c.employee_id),
        'to_review', (SELECT count(*) FROM spend.card_transactions t WHERE t.card_id = c.id AND t.status = 'open'),
        'posted', coalesce((SELECT sum(t.amount) FROM spend.card_transactions t WHERE t.card_id = c.id AND t.status = 'posted'), 0),
        'paid', coalesce((SELECT sum(p.amount) FROM spend.card_payments p WHERE p.card_id = c.id), 0)
      ) ORDER BY c.is_active DESC, c.name) FROM spend.cards c WHERE c.tenant_id = p_tenant), '[]'),
    'transactions', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', t.id, 'card_id', t.card_id, 'txn_date', t.txn_date, 'merchant', t.merchant, 'amount', t.amount,
        'status', t.status, 'category_id', t.category_id, 'note', t.note, 'claim_id', t.claim_id
      ) ORDER BY t.txn_date DESC, t.created_at DESC) FROM (
        SELECT * FROM spend.card_transactions WHERE tenant_id = p_tenant ORDER BY txn_date DESC LIMIT 500) t), '[]'),
    'advances', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', a.id, 'employee_id', a.employee_id, 'person', spend.person_name(a.employee_id), 'amount', a.amount,
        'issued_on', a.issued_on, 'status', a.status, 'note', a.note,
        'outstanding', CASE WHEN a.status = 'open' THEN spend.advance_outstanding(a.id) ELSE 0 END
      ) ORDER BY a.issued_on DESC) FROM spend.advances a WHERE a.tenant_id = p_tenant), '[]'),
    'categories', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM hr.expense_categories c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', trim(e.first_name || ' ' || coalesce(e.last_name, '')))
      ORDER BY e.first_name) FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]')
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION spend.require_handler(uuid), spend.require_cash_account(uuid, uuid),
  spend.advance_outstanding(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION spend.save_card(uuid, uuid, uuid, text, text, text, numeric, boolean),
  spend.import_card_lines(uuid, uuid, text, text, jsonb), spend.review_card_txn(uuid, uuid, text, uuid, text),
  spend.pay_card(uuid, uuid, numeric, date, uuid, text), spend.issue_advance(uuid, uuid, numeric, date, uuid, text),
  spend.return_advance(uuid, uuid, numeric, date, uuid), spend.void_advance(uuid, uuid), spend.overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION spend.save_card(uuid, uuid, uuid, text, text, text, numeric, boolean),
  spend.import_card_lines(uuid, uuid, text, text, jsonb), spend.review_card_txn(uuid, uuid, text, uuid, text),
  spend.pay_card(uuid, uuid, numeric, date, uuid, text), spend.issue_advance(uuid, uuid, numeric, date, uuid, text),
  spend.return_advance(uuid, uuid, numeric, date, uuid), spend.void_advance(uuid, uuid), spend.overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
