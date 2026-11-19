-- Run after supabase-migration-074.
-- AI reconciliation: for bank lines that have no exact match and no rule, the model suggests what
-- each one is: a payment of an open invoice, a payment of an open bill, or a line to post to an
-- account. Suggestions wait for a person. Accepting one goes through the same functions people use
-- by hand (accounting.record_payment + accounting.match_bank_line, or accounting.post_bank_line),
-- so every check, lock date and audit trail still applies.
--
-- * The /api/banking/suggest route reads accounting.bank_ai_context, asks the model, and hands the
--   answers to accounting.save_bank_suggestions, which re-checks each one against the books.
-- * Only documents in the company's base currency are offered, because a foreign-currency payment
--   needs the rate on the day, which a person should type.

CREATE TABLE accounting.bank_suggestions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  line_id UUID NOT NULL REFERENCES accounting.bank_lines(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('invoice', 'bill', 'account')),
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  bill_id UUID REFERENCES accounting.bills(id) ON DELETE CASCADE,
  account_id UUID REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  memo TEXT CHECK (length(memo) <= 200),
  confidence INT NOT NULL CHECK (confidence BETWEEN 0 AND 100),
  reason TEXT CHECK (length(reason) <= 300),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'rejected')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by UUID,
  decided_at TIMESTAMPTZ,
  CHECK ((kind = 'invoice') = (invoice_id IS NOT NULL)),
  CHECK ((kind = 'bill') = (bill_id IS NOT NULL)),
  CHECK ((kind = 'account') = (account_id IS NOT NULL))
);
CREATE UNIQUE INDEX uq_bank_suggestions_pending ON accounting.bank_suggestions (line_id) WHERE status = 'pending';
CREATE INDEX idx_bank_suggestions_tenant ON accounting.bank_suggestions (tenant_id, status);

ALTER TABLE accounting.bank_suggestions ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.bank_suggestions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.bank_suggestions TO authenticated;

-- What the model sees: the hard lines, what is still owed, where money usually goes, and how this
-- company has posted similar lines before.
CREATE FUNCTION accounting.bank_ai_context(p_tenant UUID, p_account UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON; base TEXT;
BEGIN
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  base := accounting.base_currency(p_tenant);
  SELECT json_build_object(
    'currency', base,
    'lines', coalesce((SELECT json_agg(json_build_object('id', b.id, 'date', b.line_date, 'description', b.description, 'amount', b.amount)) FROM (
      SELECT b.* FROM accounting.bank_lines b
      WHERE b.tenant_id = p_tenant AND b.account_id = p_account AND b.status = 'unmatched'
        AND b.fingerprint NOT LIKE 'manual:%'
        AND NOT EXISTS (SELECT 1 FROM accounting.bank_suggestions s WHERE s.line_id = b.id AND s.status = 'pending')
        AND NOT EXISTS (SELECT 1 FROM accounting.bank_rule_matches(p_tenant, p_account) r WHERE r.line_id = b.id)
        AND NOT EXISTS (
          SELECT 1 FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
          WHERE l.tenant_id = p_tenant AND l.account_id = b.account_id AND l.debit - l.credit = b.amount
            AND abs(e.entry_date - b.line_date) <= 7
            AND NOT EXISTS (SELECT 1 FROM accounting.bank_lines used WHERE used.journal_line_id = l.id))
      ORDER BY b.line_date DESC LIMIT 40) b), '[]'::json),
    'open_invoices', coalesce((SELECT json_agg(json_build_object('id', i.id, 'number', i.invoice_number,
        'customer', coalesce(c.name, i.customer_name), 'due', i.due_date,
        'owed', i.amount - i.amount_paid - i.amount_credited))
      FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.currency = base
        AND i.amount - i.amount_paid - i.amount_credited > 0), '[]'::json),
    'open_bills', coalesce((SELECT json_agg(json_build_object('id', bl.id, 'number', bl.bill_number, 'vendor_ref', bl.vendor_ref,
        'vendor', v.name, 'due', bl.due_date, 'owed', bl.amount - bl.amount_paid))
      FROM accounting.bills bl JOIN accounting.vendors v ON v.id = bl.vendor_id
      WHERE bl.tenant_id = p_tenant AND bl.status IN ('open', 'partial') AND bl.currency = base
        AND bl.amount - bl.amount_paid > 0), '[]'::json),
    'accounts', coalesce((SELECT json_agg(json_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type) ORDER BY a.code)
      FROM accounting.accounts a
      WHERE a.tenant_id = p_tenant AND a.is_active AND NOT a.is_cash AND a.code NOT IN ('1200', '2000')), '[]'::json),
    'history', coalesce((SELECT json_agg(x) FROM (
      SELECT b.description, b.amount, a.code || ' ' || a.name AS posted_to
      FROM accounting.bank_lines b
      JOIN accounting.journal_lines ml ON ml.id = b.journal_line_id
      JOIN accounting.journal_lines other ON other.entry_id = ml.entry_id AND other.id <> ml.id
      JOIN accounting.accounts a ON a.id = other.account_id
      WHERE b.tenant_id = p_tenant AND b.status = 'matched'
      ORDER BY b.line_date DESC LIMIT 30) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- Answers from the model: [{line_id, kind, target_id, memo, confidence, reason}]. Anything that
-- doesn't fit the books (wrong sign, more than is owed, an account a bank line can't post to) is dropped.
CREATE FUNCTION accounting.save_bank_suggestions(p_tenant UUID, p_account UUID, p_items JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  item JSONB; bank accounting.bank_lines; target UUID; owed NUMERIC; base TEXT; saved INT := 0;
BEGIN
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  PERFORM accounting.require_member(p_tenant);
  base := accounting.base_currency(p_tenant);
  FOR item IN SELECT * FROM jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) LOOP
    CONTINUE WHEN coalesce(item->>'line_id', '') !~ '^[0-9a-f-]{36}$' OR coalesce(item->>'target_id', '') !~ '^[0-9a-f-]{36}$';
    CONTINUE WHEN coalesce(item->>'confidence', '') !~ '^\d{1,3}$';
    SELECT * INTO bank FROM accounting.bank_lines
      WHERE id = (item->>'line_id')::uuid AND tenant_id = p_tenant AND account_id = p_account AND status = 'unmatched';
    CONTINUE WHEN NOT FOUND;
    CONTINUE WHEN EXISTS (SELECT 1 FROM accounting.bank_suggestions WHERE line_id = bank.id AND status = 'pending');
    target := (item->>'target_id')::uuid;
    owed := NULL;
    IF item->>'kind' = 'invoice' THEN
      SELECT amount - amount_paid - amount_credited INTO owed FROM accounting.invoices
        WHERE id = target AND tenant_id = p_tenant AND status IN ('sent', 'partial') AND currency = base;
      CONTINUE WHEN owed IS NULL OR bank.amount <= 0 OR bank.amount > owed;
    ELSIF item->>'kind' = 'bill' THEN
      SELECT amount - amount_paid INTO owed FROM accounting.bills
        WHERE id = target AND tenant_id = p_tenant AND status IN ('open', 'partial') AND currency = base;
      CONTINUE WHEN owed IS NULL OR bank.amount >= 0 OR -bank.amount > owed;
    ELSIF item->>'kind' = 'account' THEN
      -- Money out never lands in revenue, and money in never lands in an expense
      CONTINUE WHEN NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = target AND tenant_id = p_tenant
        AND is_active AND NOT is_cash AND code NOT IN ('1200', '2000')
        AND NOT (bank.amount < 0 AND type = 'revenue') AND NOT (bank.amount > 0 AND type = 'expense'));
    ELSE
      CONTINUE;
    END IF;
    INSERT INTO accounting.bank_suggestions (tenant_id, line_id, kind, invoice_id, bill_id, account_id, memo, confidence, reason)
    VALUES (p_tenant, bank.id, item->>'kind',
      CASE WHEN item->>'kind' = 'invoice' THEN target END,
      CASE WHEN item->>'kind' = 'bill' THEN target END,
      CASE WHEN item->>'kind' = 'account' THEN target END,
      left(nullif(btrim(item->>'memo'), ''), 200), least((item->>'confidence')::int, 100), left(item->>'reason', 300));
    saved := saved + 1;
  END LOOP;
  RETURN saved;
END;
$$;

CREATE FUNCTION accounting.bank_suggestions_for(p_tenant UUID, p_account UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  SELECT coalesce(json_agg(json_build_object(
      'id', s.id, 'line_id', s.line_id, 'kind', s.kind, 'confidence', s.confidence, 'reason', s.reason, 'memo', s.memo,
      'line_date', b.line_date, 'description', b.description, 'amount', b.amount,
      'target', CASE s.kind
        WHEN 'invoice' THEN 'Invoice ' || i.invoice_number || ' · ' || coalesce(c.name, i.customer_name, '')
        WHEN 'bill' THEN 'Bill ' || bl.bill_number || ' · ' || v.name
        ELSE a.code || ' ' || a.name END
    ) ORDER BY s.confidence DESC, b.line_date DESC), '[]'::json) INTO result
  FROM accounting.bank_suggestions s
  JOIN accounting.bank_lines b ON b.id = s.line_id
  LEFT JOIN accounting.invoices i ON i.id = s.invoice_id
  LEFT JOIN accounting.customers c ON c.id = i.customer_id
  LEFT JOIN accounting.bills bl ON bl.id = s.bill_id
  LEFT JOIN accounting.vendors v ON v.id = bl.vendor_id
  LEFT JOIN accounting.accounts a ON a.id = s.account_id
  WHERE s.tenant_id = p_tenant AND b.account_id = p_account AND s.status = 'pending' AND b.status = 'unmatched';
  RETURN result;
END;
$$;

-- Accepting runs the normal hand-made path as this person
CREATE FUNCTION accounting.accept_bank_suggestion(p_tenant UUID, p_suggestion UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s accounting.bank_suggestions; bank accounting.bank_lines; pay UUID; jl UUID; ref TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM accounting.bank_suggestions WHERE id = p_suggestion AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Suggestion not found'; END IF;
  IF s.status <> 'pending' THEN RAISE EXCEPTION 'This suggestion was already %', s.status; END IF;
  SELECT * INTO bank FROM accounting.bank_lines WHERE id = s.line_id;
  IF bank.status <> 'unmatched' THEN RAISE EXCEPTION 'This line has already been dealt with'; END IF;
  ref := left('Bank: ' || bank.description, 120);
  IF s.kind = 'account' THEN
    PERFORM accounting.post_bank_line(p_tenant, bank.id, s.account_id, coalesce(s.memo, bank.description));
  ELSE
    pay := accounting.record_payment(p_tenant, s.invoice_id, s.bill_id, bank.account_id, bank.line_date, abs(bank.amount), ref, NULL);
    SELECT l.id INTO jl FROM accounting.journal_entries e JOIN accounting.journal_lines l ON l.entry_id = e.id
      WHERE e.tenant_id = p_tenant AND e.source_type = 'payment' AND e.source_id = pay AND l.account_id = bank.account_id
      LIMIT 1;
    IF jl IS NULL THEN RAISE EXCEPTION 'The payment was recorded but its entry could not be found'; END IF;
    PERFORM accounting.match_bank_line(p_tenant, bank.id, jl);
  END IF;
  UPDATE accounting.bank_suggestions SET status = 'accepted', decided_by = auth.uid(), decided_at = now() WHERE id = s.id;
END;
$$;

CREATE FUNCTION accounting.reject_bank_suggestion(p_tenant UUID, p_suggestion UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.bank_suggestions SET status = 'rejected', decided_by = auth.uid(), decided_at = now()
  WHERE id = p_suggestion AND tenant_id = p_tenant AND status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Suggestion not found'; END IF;
END;
$$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['bank_ai_context(UUID, UUID)', 'save_bank_suggestions(UUID, UUID, JSONB)', 'bank_suggestions_for(UUID, UUID)',
    'accept_bank_suggestion(UUID, UUID)', 'reject_bank_suggestion(UUID, UUID)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM public, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
