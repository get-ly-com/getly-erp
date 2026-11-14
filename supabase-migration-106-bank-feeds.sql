-- Run after supabase-migration-105 (source type 'bank_feed' is registered there).
-- Live bank feeds and learning auto-match.
--
-- * Feed connections: one per bank (cash) account and provider ('plaid', 'gocardless_bank_data', 'saltedge', 'file').
--   Provider app keys never live in the database; the accounting service reads them from its environment.
--   A connection's access token is kept encrypted in Supabase Vault (vault.secrets). Only its secret id is
--   stored, in accounting.feed_credentials, which has RLS on, no policies and no grants.
-- * Feed transactions: every line that arrives (from a provider or a CSV / OFX / QFX / CAMT.053 file) lands in
--   accounting.feed_transactions, deduplicated by the provider's transaction id or, failing that, by a hash of
--   date, amount and description. Each one is also written to accounting.bank_lines (fingerprint 'feed:<key>'),
--   so the existing banking page, reconciliation and matching keep working on the same lines.
-- * Learning rules: when someone categorises or matches a line they can save a rule (description contains /
--   regex, amount range, direction, counterparty -> account, customer or vendor, tax rate). Rules run on new
--   lines; rules marked auto-post are posted straight away, the rest are queued as suggestions.
-- * Suggested matches to open invoices and bills are scored on amount, reference and date proximity.
--   Accepting reuses accounting.record_payment + accounting.match_bank_line, or accounting.post_bank_line.
--   Lines posted with a tax rate go through accounting.insert_entry with source 'bank_feed'.

-- ---------------------------------------------------------------- tables

CREATE TABLE accounting.feed_connections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('plaid', 'gocardless_bank_data', 'saltedge', 'file')),
  status TEXT NOT NULL DEFAULT 'connected' CHECK (status IN ('pending', 'connected', 'reconnect', 'error', 'disconnected')),
  institution_name TEXT CHECK (length(institution_name) <= 120),
  external_item_id TEXT CHECK (length(external_item_id) <= 200),
  external_account_id TEXT CHECK (length(external_account_id) <= 200),
  account_mask TEXT CHECK (length(account_mask) <= 20),
  sync_cursor TEXT CHECK (length(sync_cursor) <= 2000),
  last_sync_at TIMESTAMPTZ,
  last_result JSONB,
  last_error TEXT CHECK (length(last_error) <= 300),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_feed_connections_tenant ON accounting.feed_connections (tenant_id);
CREATE INDEX idx_feed_connections_account ON accounting.feed_connections (account_id);
CREATE UNIQUE INDEX uq_feed_connections_live ON accounting.feed_connections (tenant_id, account_id, provider) WHERE status <> 'disconnected';

-- Server-only: the vault id of each connection's access token. No grants, no policies.
CREATE TABLE accounting.feed_credentials (
  connection_id UUID PRIMARY KEY REFERENCES accounting.feed_connections(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  secret_id UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_feed_credentials_tenant ON accounting.feed_credentials (tenant_id);

CREATE TABLE accounting.feed_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  bank_account_id UUID REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  description_contains TEXT CHECK (length(description_contains) <= 120),
  description_regex TEXT CHECK (length(description_regex) <= 200),
  counterparty TEXT CHECK (length(counterparty) <= 120),
  direction TEXT NOT NULL DEFAULT 'any' CHECK (direction IN ('any', 'in', 'out')),
  min_amount NUMERIC(14, 2) CHECK (min_amount >= 0),
  max_amount NUMERIC(14, 2) CHECK (max_amount >= 0),
  account_id UUID REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE CASCADE,
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE CASCADE,
  tax_rate_id UUID REFERENCES accounting.tax_rates(id) ON DELETE SET NULL,
  memo TEXT CHECK (length(memo) <= 200),
  auto_post BOOLEAN NOT NULL DEFAULT false,
  priority INT NOT NULL DEFAULT 100 CHECK (priority BETWEEN 0 AND 9999),
  is_active BOOLEAN NOT NULL DEFAULT true,
  times_applied INT NOT NULL DEFAULT 0,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (min_amount IS NULL OR max_amount IS NULL OR min_amount <= max_amount),
  CHECK (coalesce(description_contains, description_regex, counterparty) IS NOT NULL OR min_amount IS NOT NULL OR max_amount IS NOT NULL),
  CHECK (num_nonnulls(account_id, customer_id, vendor_id) = 1)
);
CREATE INDEX idx_feed_rules_tenant ON accounting.feed_rules (tenant_id, priority);
CREATE INDEX idx_feed_rules_bank_account ON accounting.feed_rules (bank_account_id);
CREATE INDEX idx_feed_rules_account ON accounting.feed_rules (account_id);
CREATE INDEX idx_feed_rules_customer ON accounting.feed_rules (customer_id);
CREATE INDEX idx_feed_rules_vendor ON accounting.feed_rules (vendor_id);
CREATE INDEX idx_feed_rules_tax ON accounting.feed_rules (tax_rate_id);

CREATE TABLE accounting.feed_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  connection_id UUID REFERENCES accounting.feed_connections(id) ON DELETE SET NULL,
  source TEXT NOT NULL CHECK (source IN ('plaid', 'gocardless_bank_data', 'saltedge', 'csv', 'ofx', 'camt053')),
  provider_txn_id TEXT CHECK (length(provider_txn_id) <= 200),
  dedupe_key TEXT NOT NULL CHECK (length(dedupe_key) BETWEEN 1 AND 300),
  txn_date DATE NOT NULL,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount <> 0),
  currency TEXT CHECK (length(currency) <= 3),
  description TEXT NOT NULL CHECK (length(description) BETWEEN 1 AND 500),
  counterparty TEXT CHECK (length(counterparty) <= 200),
  reference TEXT CHECK (length(reference) <= 200),
  status TEXT NOT NULL DEFAULT 'review' CHECK (status IN ('review', 'matched', 'posted', 'ignored')),
  rule_id UUID REFERENCES accounting.feed_rules(id) ON DELETE SET NULL,
  bank_line_id UUID REFERENCES accounting.bank_lines(id) ON DELETE SET NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  payment_id UUID,
  decided_by UUID,
  decided_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, account_id, dedupe_key)
);
CREATE INDEX idx_feed_transactions_queue ON accounting.feed_transactions (tenant_id, account_id, status, txn_date);
CREATE INDEX idx_feed_transactions_account ON accounting.feed_transactions (account_id);
CREATE INDEX idx_feed_transactions_connection ON accounting.feed_transactions (connection_id);
CREATE INDEX idx_feed_transactions_rule ON accounting.feed_transactions (rule_id);
CREATE INDEX idx_feed_transactions_bank_line ON accounting.feed_transactions (bank_line_id);
CREATE INDEX idx_feed_transactions_entry ON accounting.feed_transactions (entry_id);

ALTER TABLE accounting.feed_connections ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.feed_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.feed_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.feed_transactions ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.feed_connections FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.feed_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.feed_transactions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
REVOKE ALL ON accounting.feed_credentials FROM public, anon, authenticated;
GRANT SELECT ON accounting.feed_connections, accounting.feed_rules, accounting.feed_transactions TO authenticated;

-- Removing a credential row removes its vault secret
CREATE FUNCTION accounting.feed_credentials_cleanup()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  DELETE FROM vault.secrets WHERE id = OLD.secret_id;
  RETURN OLD;
END;
$function$;
CREATE TRIGGER feed_credentials_cleanup AFTER DELETE ON accounting.feed_credentials
  FOR EACH ROW EXECUTE FUNCTION accounting.feed_credentials_cleanup();
REVOKE ALL ON FUNCTION accounting.feed_credentials_cleanup() FROM public, anon, authenticated;

-- ---------------------------------------------------------------- connections

CREATE FUNCTION accounting.feed_hub_overview(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r TEXT; result JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = (select auth.uid());
  SELECT json_build_object(
    'role', r,
    'currency', accounting.base_currency(p_tenant),
    'cash_accounts', coalesce((SELECT json_agg(json_build_object('id', a.id, 'label', a.code || ' ' || a.name,
        'to_review', (SELECT count(*) FROM accounting.feed_transactions t WHERE t.account_id = a.id AND t.status = 'review'))
        ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'::json),
    'connections', coalesce((SELECT json_agg(json_build_object('id', c.id, 'account_id', c.account_id,
        'account_label', a.code || ' ' || a.name, 'provider', c.provider, 'status', c.status,
        'institution_name', c.institution_name, 'account_mask', c.account_mask, 'last_sync_at', c.last_sync_at,
        'last_result', c.last_result, 'last_error', c.last_error,
        'has_token', EXISTS (SELECT 1 FROM accounting.feed_credentials k WHERE k.connection_id = c.id)) ORDER BY a.code, c.provider)
      FROM accounting.feed_connections c JOIN accounting.accounts a ON a.id = c.account_id
      WHERE c.tenant_id = p_tenant AND c.status <> 'disconnected'), '[]'::json),
    'post_accounts', coalesce((SELECT json_agg(json_build_object('id', a.id, 'label', a.code || ' ' || a.name, 'type', a.type) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND NOT a.is_cash AND a.code NOT IN ('1200', '2000')), '[]'::json),
    'customers', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM accounting.customers c WHERE c.tenant_id = p_tenant), '[]'::json),
    'vendors', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name) ORDER BY v.name)
      FROM accounting.vendors v WHERE v.tenant_id = p_tenant), '[]'::json),
    'tax_rates', coalesce((SELECT json_agg(json_build_object('id', x.id, 'name', x.name, 'rate', x.rate) ORDER BY x.name)
      FROM accounting.tax_rates x WHERE x.tenant_id = p_tenant AND x.is_active), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$function$;

-- Creates (or reuses) a connection. For 'file' this is all there is; providers then attach a token.
CREATE FUNCTION accounting.save_feed_connection(p_tenant uuid, p_account uuid, p_provider text, p_institution text,
  p_item text, p_external_account text, p_mask text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  IF p_provider NOT IN ('plaid', 'gocardless_bank_data', 'saltedge', 'file') THEN
    RAISE EXCEPTION 'Choose how this bank account is fed';
  END IF;
  SELECT id INTO v_id FROM accounting.feed_connections
    WHERE tenant_id = p_tenant AND account_id = p_account AND provider = p_provider AND status <> 'disconnected' FOR UPDATE;
  IF v_id IS NULL THEN
    INSERT INTO accounting.feed_connections (tenant_id, account_id, provider, status, institution_name, external_item_id,
      external_account_id, account_mask, created_by)
    VALUES (p_tenant, p_account, p_provider, CASE WHEN p_provider = 'file' THEN 'connected' ELSE 'pending' END,
      left(nullif(btrim(p_institution), ''), 120), left(p_item, 200), left(p_external_account, 200), left(p_mask, 20), (select auth.uid()))
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.feed_connections SET
      institution_name = coalesce(left(nullif(btrim(p_institution), ''), 120), institution_name),
      external_item_id = coalesce(left(p_item, 200), external_item_id),
      external_account_id = coalesce(left(p_external_account, 200), external_account_id),
      account_mask = coalesce(left(p_mask, 20), account_mask)
    WHERE id = v_id;
  END IF;
  RETURN v_id;
END;
$function$;

-- The service stores a provider access token after the public token exchange. It goes to Vault.
CREATE FUNCTION accounting.store_feed_token(p_tenant uuid, p_connection uuid, p_token text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c accounting.feed_connections; old UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.feed_connections WHERE id = p_connection AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR c.provider = 'file' THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
  IF length(coalesce(p_token, '')) NOT BETWEEN 10 AND 4000 THEN RAISE EXCEPTION 'No access token came back from the bank'; END IF;
  SELECT secret_id INTO old FROM accounting.feed_credentials WHERE connection_id = c.id;
  IF old IS NOT NULL THEN
    PERFORM vault.update_secret(old, p_token);
  ELSE
    INSERT INTO accounting.feed_credentials (connection_id, tenant_id, secret_id)
    VALUES (c.id, p_tenant, vault.create_secret(p_token, 'bank_feed_' || c.id, 'Bank feed access token'));
  END IF;
  UPDATE accounting.feed_connections SET status = 'connected', last_error = NULL WHERE id = c.id;
END;
$function$;

-- For the sync route only (owners and admins): the token and cursor of one connection
CREATE FUNCTION accounting.feed_sync_context(p_tenant uuid, p_connection uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE c accounting.feed_connections; tok TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.feed_connections WHERE id = p_connection AND tenant_id = p_tenant AND status <> 'disconnected';
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
  SELECT s.decrypted_secret INTO tok FROM accounting.feed_credentials k
    JOIN vault.decrypted_secrets s ON s.id = k.secret_id WHERE k.connection_id = c.id;
  IF tok IS NULL THEN RAISE EXCEPTION 'Connect this bank first'; END IF;
  RETURN json_build_object('provider', c.provider, 'account_id', c.account_id, 'cursor', c.sync_cursor,
    'external_account_id', c.external_account_id, 'access_token', tok);
END;
$function$;

CREATE FUNCTION accounting.finish_feed_sync(p_tenant uuid, p_connection uuid, p_cursor text, p_result jsonb, p_error text, p_reconnect boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.feed_connections SET last_sync_at = now(),
    sync_cursor = CASE WHEN p_error IS NULL THEN coalesce(left(p_cursor, 2000), sync_cursor) ELSE sync_cursor END,
    last_result = CASE WHEN p_error IS NULL THEN p_result ELSE last_result END,
    last_error = left(p_error, 300),
    status = CASE WHEN p_reconnect THEN 'reconnect' WHEN p_error IS NULL THEN 'connected' ELSE status END
  WHERE id = p_connection AND tenant_id = p_tenant AND status <> 'disconnected';
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
END;
$function$;

CREATE FUNCTION accounting.disconnect_feed(p_tenant uuid, p_connection uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.feed_connections SET status = 'disconnected', sync_cursor = NULL
  WHERE id = p_connection AND tenant_id = p_tenant AND status <> 'disconnected';
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
  DELETE FROM accounting.feed_credentials WHERE connection_id = p_connection;
END;
$function$;

-- ---------------------------------------------------------------- rules

-- The first active rule, by priority, that fits a feed line
CREATE FUNCTION accounting.feed_rule_for(p_tenant uuid, p_txn uuid)
 RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT r.id FROM accounting.feed_transactions t
  JOIN accounting.feed_rules r ON r.tenant_id = t.tenant_id AND r.is_active
  WHERE t.id = p_txn AND t.tenant_id = p_tenant
    AND (r.bank_account_id IS NULL OR r.bank_account_id = t.account_id)
    AND (r.description_contains IS NULL OR strpos(lower(t.description), lower(btrim(r.description_contains))) > 0)
    AND (r.description_regex IS NULL OR t.description ~* r.description_regex)
    AND (r.counterparty IS NULL OR strpos(lower(coalesce(t.counterparty, t.description)), lower(btrim(r.counterparty))) > 0)
    AND (r.direction = 'any' OR (r.direction = 'in' AND t.amount > 0) OR (r.direction = 'out' AND t.amount < 0))
    AND (r.min_amount IS NULL OR abs(t.amount) >= r.min_amount)
    AND (r.max_amount IS NULL OR abs(t.amount) <= r.max_amount)
  ORDER BY r.priority, r.created_at
  LIMIT 1;
$function$;

CREATE FUNCTION accounting.save_feed_rule(p_tenant uuid, p_id uuid, p_rule jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id UUID; v_re TEXT := nullif(btrim(p_rule->>'description_regex'), '');
  v_bank UUID := nullif(p_rule->>'bank_account_id', '')::uuid;
  v_acc UUID := nullif(p_rule->>'account_id', '')::uuid;
  v_cust UUID := nullif(p_rule->>'customer_id', '')::uuid;
  v_vend UUID := nullif(p_rule->>'vendor_id', '')::uuid;
  v_tax UUID := nullif(p_rule->>'tax_rate_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_re IS NOT NULL THEN
    BEGIN PERFORM '' ~* v_re; EXCEPTION WHEN others THEN RAISE EXCEPTION 'That pattern is not a valid regular expression'; END;
  END IF;
  IF v_bank IS NOT NULL THEN PERFORM accounting.require_bank_account(p_tenant, v_bank); END IF;
  IF num_nonnulls(v_acc, v_cust, v_vend) <> 1 THEN RAISE EXCEPTION 'Choose one account, customer or vendor for the rule'; END IF;
  IF v_acc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_acc AND tenant_id = p_tenant AND is_active
      AND NOT is_cash AND code NOT IN ('1200', '2000')) THEN RAISE EXCEPTION 'Choose an account a bank line can post to'; END IF;
  IF v_cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = v_cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF v_vend IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vend AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Vendor not found'; END IF;
  IF v_tax IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = v_tax AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Tax rate not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.feed_rules (tenant_id, name, bank_account_id, description_contains, description_regex, counterparty, direction,
      min_amount, max_amount, account_id, customer_id, vendor_id, tax_rate_id, memo, auto_post, priority, created_by)
    VALUES (p_tenant, btrim(coalesce(p_rule->>'name', '')), v_bank, nullif(btrim(p_rule->>'description_contains'), ''), v_re,
      nullif(btrim(p_rule->>'counterparty'), ''), coalesce(nullif(p_rule->>'direction', ''), 'any'),
      nullif(p_rule->>'min_amount', '')::numeric, nullif(p_rule->>'max_amount', '')::numeric, v_acc, v_cust, v_vend, v_tax,
      nullif(btrim(p_rule->>'memo'), ''), coalesce((p_rule->>'auto_post')::boolean, false),
      coalesce(nullif(p_rule->>'priority', '')::int, 100), (select auth.uid()))
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.feed_rules SET name = btrim(coalesce(p_rule->>'name', '')), bank_account_id = v_bank,
      description_contains = nullif(btrim(p_rule->>'description_contains'), ''), description_regex = v_re,
      counterparty = nullif(btrim(p_rule->>'counterparty'), ''), direction = coalesce(nullif(p_rule->>'direction', ''), 'any'),
      min_amount = nullif(p_rule->>'min_amount', '')::numeric, max_amount = nullif(p_rule->>'max_amount', '')::numeric,
      account_id = v_acc, customer_id = v_cust, vendor_id = v_vend, tax_rate_id = v_tax, memo = nullif(btrim(p_rule->>'memo'), ''),
      auto_post = coalesce((p_rule->>'auto_post')::boolean, false), priority = coalesce(nullif(p_rule->>'priority', '')::int, 100),
      is_active = coalesce((p_rule->>'is_active')::boolean, true)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_feed_rule(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.feed_rules WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END;
$function$;

CREATE FUNCTION accounting.feed_rules_list(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE result JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT coalesce(json_agg(json_build_object('id', r.id, 'name', r.name, 'bank_account_id', r.bank_account_id,
      'description_contains', r.description_contains, 'description_regex', r.description_regex, 'counterparty', r.counterparty,
      'direction', r.direction, 'min_amount', r.min_amount, 'max_amount', r.max_amount, 'account_id', r.account_id,
      'customer_id', r.customer_id, 'vendor_id', r.vendor_id, 'tax_rate_id', r.tax_rate_id, 'memo', r.memo,
      'auto_post', r.auto_post, 'priority', r.priority, 'is_active', r.is_active, 'times_applied', r.times_applied,
      'target', coalesce(a.code || ' ' || a.name, 'Customer: ' || c.name, 'Vendor: ' || v.name)) ORDER BY r.priority, r.created_at), '[]'::json)
    INTO result
  FROM accounting.feed_rules r
  LEFT JOIN accounting.accounts a ON a.id = r.account_id
  LEFT JOIN accounting.customers c ON c.id = r.customer_id
  LEFT JOIN accounting.vendors v ON v.id = r.vendor_id
  WHERE r.tenant_id = p_tenant;
  RETURN result;
END;
$function$;

-- ---------------------------------------------------------------- matching

-- Open invoices (money in) or bills (money out) scored against one feed line, best first.
-- Amount: exact 60, within 2% 35, part payment 15. Reference / number in the text 25. Name in the text 10.
-- Date: within 7 days of due 5, within 30 days 3.
CREATE FUNCTION accounting.feed_candidates(p_tenant uuid, p_txn uuid)
 RETURNS TABLE (kind text, target_id uuid, label text, owed numeric, confidence int)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t accounting.feed_transactions; base TEXT; txt TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM accounting.feed_transactions WHERE id = p_txn AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank line not found'; END IF;
  base := accounting.base_currency(p_tenant);
  txt := lower(t.description || ' ' || coalesce(t.reference, '') || ' ' || coalesce(t.counterparty, ''));
  RETURN QUERY
  SELECT x.kind, x.id, x.label, x.owed, least(100, x.score)::int FROM (
    SELECT 'invoice'::text AS kind, i.id, 'Invoice ' || i.invoice_number || ' · ' || coalesce(c.name, i.customer_name, '') AS label,
      (i.amount - i.amount_paid - i.amount_credited) AS owed,
      (CASE WHEN abs(t.amount) = i.amount - i.amount_paid - i.amount_credited THEN 60
            WHEN abs(abs(t.amount) - (i.amount - i.amount_paid - i.amount_credited)) <= 0.02 * (i.amount - i.amount_paid - i.amount_credited) THEN 35
            WHEN abs(t.amount) < i.amount - i.amount_paid - i.amount_credited THEN 15 ELSE 0 END)
      + CASE WHEN length(i.invoice_number) >= 3 AND strpos(txt, lower(i.invoice_number)) > 0 THEN 25 ELSE 0 END
      + CASE WHEN length(coalesce(c.name, i.customer_name, '')) >= 3 AND strpos(txt, lower(coalesce(c.name, i.customer_name))) > 0 THEN 10 ELSE 0 END
      + CASE WHEN i.due_date IS NULL THEN 0 WHEN abs(t.txn_date - i.due_date) <= 7 THEN 5 WHEN abs(t.txn_date - i.due_date) <= 30 THEN 3 ELSE 0 END AS score
    FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE t.amount > 0 AND i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.currency = base
      AND i.amount - i.amount_paid - i.amount_credited >= abs(t.amount)
    UNION ALL
    SELECT 'bill', b.id, 'Bill ' || b.bill_number || ' · ' || v.name, (b.amount - b.amount_paid),
      (CASE WHEN abs(t.amount) = b.amount - b.amount_paid THEN 60
            WHEN abs(abs(t.amount) - (b.amount - b.amount_paid)) <= 0.02 * (b.amount - b.amount_paid) THEN 35
            WHEN abs(t.amount) < b.amount - b.amount_paid THEN 15 ELSE 0 END)
      + CASE WHEN (length(b.bill_number) >= 3 AND strpos(txt, lower(b.bill_number)) > 0)
               OR (length(coalesce(b.vendor_ref, '')) >= 3 AND strpos(txt, lower(b.vendor_ref)) > 0) THEN 25 ELSE 0 END
      + CASE WHEN length(v.name) >= 3 AND strpos(txt, lower(v.name)) > 0 THEN 10 ELSE 0 END
      + CASE WHEN b.due_date IS NULL THEN 0 WHEN abs(t.txn_date - b.due_date) <= 7 THEN 5 WHEN abs(t.txn_date - b.due_date) <= 30 THEN 3 ELSE 0 END
    FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
    WHERE t.amount < 0 AND b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.currency = base
      AND b.amount - b.amount_paid >= abs(t.amount)
  ) x
  WHERE x.score >= 25
  ORDER BY x.score DESC, x.owed
  LIMIT 5;
END;
$function$;

-- Posts one feed line. Exactly one of: an account (with optional tax), an invoice, a bill.
-- Reuses accounting.post_bank_line / accounting.record_payment + accounting.match_bank_line.
CREATE FUNCTION accounting.accept_feed_line(p_tenant uuid, p_txn uuid, p_account uuid, p_invoice uuid, p_bill uuid,
  p_tax_rate uuid, p_memo text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t accounting.feed_transactions; bank accounting.bank_lines; pay UUID; jl UUID; entry UUID; rate NUMERIC; tax NUMERIC;
  net NUMERIC; memo TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM accounting.feed_transactions WHERE id = p_txn AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank line not found'; END IF;
  IF t.status <> 'review' THEN RAISE EXCEPTION 'This line has already been dealt with'; END IF;
  IF num_nonnulls(p_account, p_invoice, p_bill) <> 1 THEN RAISE EXCEPTION 'Choose an account, an invoice or a bill'; END IF;
  SELECT * INTO bank FROM accounting.bank_lines WHERE id = t.bank_line_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'The statement line for this transaction is missing'; END IF;
  IF bank.status <> 'unmatched' THEN
    -- Someone matched it on the banking page already
    UPDATE accounting.feed_transactions SET status = 'matched', decided_by = (select auth.uid()), decided_at = now() WHERE id = t.id;
    RETURN;
  END IF;
  memo := coalesce(nullif(btrim(p_memo), ''), t.description);

  IF p_account IS NOT NULL THEN
    IF p_tax_rate IS NOT NULL THEN
      SELECT x.rate INTO rate FROM accounting.tax_rates x WHERE x.id = p_tax_rate AND x.tenant_id = p_tenant;
      IF rate IS NULL THEN RAISE EXCEPTION 'Tax rate not found'; END IF;
    END IF;
    IF coalesce(rate, 0) = 0 THEN
      entry := accounting.post_bank_line(p_tenant, bank.id, p_account, memo);
    ELSE
      IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_active
          AND NOT is_cash AND code NOT IN ('1200', '2000')) THEN
        RAISE EXCEPTION 'Choose an account a bank line can post to';
      END IF;
      -- Bank amounts include tax
      tax := round(abs(bank.amount) * rate / (100 + rate), 2);
      net := abs(bank.amount) - tax;
      entry := accounting.insert_entry(p_tenant, bank.line_date, memo, 'bank_feed', t.id, NULL, jsonb_build_array(
        jsonb_build_object('account_id', bank.account_id, 'debit', greatest(bank.amount, 0), 'credit', greatest(-bank.amount, 0)),
        jsonb_build_object('account_id', p_account, 'debit', CASE WHEN bank.amount < 0 THEN net ELSE 0 END, 'credit', CASE WHEN bank.amount > 0 THEN net ELSE 0 END),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2100'),
          'debit', CASE WHEN bank.amount < 0 THEN tax ELSE 0 END, 'credit', CASE WHEN bank.amount > 0 THEN tax ELSE 0 END)));
      SELECT id INTO jl FROM accounting.journal_lines WHERE entry_id = entry AND account_id = bank.account_id LIMIT 1;
      PERFORM accounting.match_bank_line(p_tenant, bank.id, jl);
    END IF;
    UPDATE accounting.feed_transactions SET status = 'posted', entry_id = entry, decided_by = (select auth.uid()), decided_at = now() WHERE id = t.id;
  ELSE
    IF (p_invoice IS NOT NULL AND bank.amount < 0) OR (p_bill IS NOT NULL AND bank.amount > 0) THEN
      RAISE EXCEPTION 'Money in pays invoices and money out pays bills';
    END IF;
    pay := accounting.record_payment(p_tenant, p_invoice, p_bill, bank.account_id, bank.line_date, abs(bank.amount), left('Bank: ' || t.description, 120), NULL);
    SELECT l.id, e.id INTO jl, entry FROM accounting.journal_entries e JOIN accounting.journal_lines l ON l.entry_id = e.id
      WHERE e.tenant_id = p_tenant AND e.source_type = 'payment' AND e.source_id = pay AND l.account_id = bank.account_id LIMIT 1;
    IF jl IS NULL THEN RAISE EXCEPTION 'The payment was recorded but its entry could not be found'; END IF;
    PERFORM accounting.match_bank_line(p_tenant, bank.id, jl);
    UPDATE accounting.feed_transactions SET status = 'matched', payment_id = pay, entry_id = entry,
      decided_by = (select auth.uid()), decided_at = now() WHERE id = t.id;
  END IF;
END;
$function$;

-- Runs rules on lines still waiting. Auto-post rules to an account are posted; customer / vendor rules
-- are posted when exactly one open document of that party fits the amount. Everything else stays in review.
CREATE FUNCTION accounting.apply_feed_rules(p_tenant uuid, p_account uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t RECORD; r accounting.feed_rules; rid UUID; doc UUID; n_doc INT; tagged INT := 0; posted INT := 0; base TEXT;
BEGIN
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  base := accounting.base_currency(p_tenant);
  FOR t IN SELECT id, amount FROM accounting.feed_transactions
    WHERE tenant_id = p_tenant AND account_id = p_account AND status = 'review' ORDER BY txn_date LIMIT 2000 LOOP
    rid := accounting.feed_rule_for(p_tenant, t.id);
    UPDATE accounting.feed_transactions SET rule_id = rid WHERE id = t.id AND rule_id IS DISTINCT FROM rid;
    CONTINUE WHEN rid IS NULL;
    tagged := tagged + 1;
    SELECT * INTO r FROM accounting.feed_rules WHERE id = rid;
    CONTINUE WHEN NOT r.auto_post;
    BEGIN
      IF r.account_id IS NOT NULL THEN
        PERFORM accounting.accept_feed_line(p_tenant, t.id, r.account_id, NULL, NULL, r.tax_rate_id, r.memo);
      ELSE
        SELECT count(*), min(x.id::text)::uuid INTO n_doc, doc FROM (
          SELECT i.id FROM accounting.invoices i WHERE r.customer_id IS NOT NULL AND t.amount > 0 AND i.tenant_id = p_tenant
            AND i.customer_id = r.customer_id AND i.status IN ('sent', 'partial') AND i.currency = base
            AND i.amount - i.amount_paid - i.amount_credited = t.amount
          UNION ALL
          SELECT b.id FROM accounting.bills b WHERE r.vendor_id IS NOT NULL AND t.amount < 0 AND b.tenant_id = p_tenant
            AND b.vendor_id = r.vendor_id AND b.status IN ('open', 'partial') AND b.currency = base
            AND b.amount - b.amount_paid = -t.amount) x;
        CONTINUE WHEN n_doc <> 1;
        PERFORM accounting.accept_feed_line(p_tenant, t.id, NULL,
          CASE WHEN r.customer_id IS NOT NULL THEN doc END, CASE WHEN r.vendor_id IS NOT NULL THEN doc END, NULL, NULL);
      END IF;
      UPDATE accounting.feed_rules SET times_applied = times_applied + 1 WHERE id = rid;
      posted := posted + 1;
    EXCEPTION WHEN others THEN
      -- A locked period or similar leaves the line for a person
      NULL;
    END;
  END LOOP;
  RETURN json_build_object('matched_rules', tagged, 'posted', posted);
END;
$function$;

-- Lines from a provider or a file: [{provider_txn_id?, date, amount, description, counterparty?, reference?, currency?}]
CREATE FUNCTION accounting.ingest_feed_transactions(p_tenant uuid, p_account uuid, p_connection uuid, p_source text, p_lines jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE l JSONB; v_key TEXT; v_date DATE; v_amt NUMERIC; v_desc TEXT; v_id UUID; v_line UUID; added INT := 0; skipped INT := 0; applied JSON;
BEGIN
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  IF p_source NOT IN ('plaid', 'gocardless_bank_data', 'saltedge', 'csv', 'ofx', 'camt053') THEN RAISE EXCEPTION 'Unknown source'; END IF;
  IF jsonb_typeof(p_lines) <> 'array' THEN RAISE EXCEPTION 'There are no lines to import'; END IF;
  IF jsonb_array_length(p_lines) > 5000 THEN RAISE EXCEPTION 'Import at most 5,000 lines at a time'; END IF;
  IF p_connection IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.feed_connections
      WHERE id = p_connection AND tenant_id = p_tenant AND account_id = p_account) THEN
    RAISE EXCEPTION 'Bank feed not found';
  END IF;
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF coalesce(l->>'date', '') !~ '^\d{4}-\d{2}-\d{2}$' OR coalesce(l->>'amount', '') !~ '^-?\d+(\.\d+)?$'
       OR length(btrim(coalesce(l->>'description', ''))) = 0 OR round((l->>'amount')::numeric, 2) = 0 THEN
      skipped := skipped + 1; CONTINUE;
    END IF;
    v_date := (l->>'date')::date; v_amt := round((l->>'amount')::numeric, 2); v_desc := left(btrim(l->>'description'), 500);
    v_key := CASE WHEN length(coalesce(l->>'provider_txn_id', '')) BETWEEN 1 AND 200 THEN 'id:' || (l->>'provider_txn_id')
      ELSE 'h:' || md5(v_date || '|' || v_amt || '|' || lower(v_desc) || '|' || coalesce(l->>'occurrence', '1')) END;
    INSERT INTO accounting.feed_transactions (tenant_id, account_id, connection_id, source, provider_txn_id, dedupe_key, txn_date, amount,
      currency, description, counterparty, reference)
    VALUES (p_tenant, p_account, p_connection, p_source, left(nullif(l->>'provider_txn_id', ''), 200), v_key, v_date, v_amt,
      left(upper(nullif(l->>'currency', '')), 3), v_desc, left(nullif(btrim(l->>'counterparty'), ''), 200), left(nullif(btrim(l->>'reference'), ''), 200))
    ON CONFLICT (tenant_id, account_id, dedupe_key) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN skipped := skipped + 1; CONTINUE; END IF;
    INSERT INTO accounting.bank_lines (tenant_id, account_id, line_date, description, amount, fingerprint)
    VALUES (p_tenant, p_account, v_date, v_desc, v_amt, 'feed:' || v_key)
    ON CONFLICT (tenant_id, account_id, fingerprint) DO NOTHING
    RETURNING id INTO v_line;
    IF v_line IS NULL THEN
      SELECT id INTO v_line FROM accounting.bank_lines WHERE tenant_id = p_tenant AND account_id = p_account AND fingerprint = 'feed:' || v_key;
    END IF;
    UPDATE accounting.feed_transactions SET bank_line_id = v_line WHERE id = v_id;
    added := added + 1;
    v_id := NULL; v_line := NULL;
  END LOOP;
  applied := accounting.apply_feed_rules(p_tenant, p_account);
  RETURN json_build_object('added', added, 'skipped', skipped, 'auto_posted', applied->'posted', 'matched_rules', applied->'matched_rules');
END;
$function$;

CREATE FUNCTION accounting.ignore_feed_line(p_tenant uuid, p_txn uuid, p_ignored boolean)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE t accounting.feed_transactions;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM accounting.feed_transactions WHERE id = p_txn AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank line not found'; END IF;
  IF t.status NOT IN ('review', 'ignored') THEN RAISE EXCEPTION 'This line is already in the books'; END IF;
  IF t.bank_line_id IS NOT NULL THEN PERFORM accounting.set_bank_line_ignored(p_tenant, t.bank_line_id, p_ignored); END IF;
  UPDATE accounting.feed_transactions SET status = CASE WHEN p_ignored THEN 'ignored' ELSE 'review' END,
    decided_by = (select auth.uid()), decided_at = now() WHERE id = t.id;
END;
$function$;

-- The review queue: lines waiting, with the rule that fits and the best matches
CREATE FUNCTION accounting.feed_review_queue(p_tenant uuid, p_account uuid, p_status text DEFAULT 'review')
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE result JSON;
BEGIN
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  SELECT coalesce(json_agg(json_build_object('id', t.id, 'date', t.txn_date, 'amount', t.amount, 'description', t.description,
      'counterparty', t.counterparty, 'reference', t.reference, 'source', t.source, 'status', t.status,
      'rule', CASE WHEN r.id IS NOT NULL THEN json_build_object('id', r.id, 'name', r.name, 'account_id', r.account_id,
        'customer_id', r.customer_id, 'vendor_id', r.vendor_id, 'tax_rate_id', r.tax_rate_id, 'memo', r.memo) END,
      'candidates', CASE WHEN t.status = 'review' THEN (SELECT coalesce(json_agg(c), '[]'::json) FROM accounting.feed_candidates(p_tenant, t.id) c) END
    ) ORDER BY t.txn_date DESC, t.created_at DESC), '[]'::json) INTO result
  FROM (SELECT * FROM accounting.feed_transactions
        WHERE tenant_id = p_tenant AND account_id = p_account AND status = coalesce(p_status, 'review')
        ORDER BY txn_date DESC, created_at DESC LIMIT 300) t
  LEFT JOIN accounting.feed_rules r ON r.id = t.rule_id;
  RETURN result;
END;
$function$;

DO $do$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['feed_hub_overview(uuid)', 'save_feed_connection(uuid, uuid, text, text, text, text, text)',
    'store_feed_token(uuid, uuid, text)', 'feed_sync_context(uuid, uuid)', 'finish_feed_sync(uuid, uuid, text, jsonb, text, boolean)',
    'disconnect_feed(uuid, uuid)', 'feed_rule_for(uuid, uuid)', 'save_feed_rule(uuid, uuid, jsonb)', 'delete_feed_rule(uuid, uuid)',
    'feed_rules_list(uuid)', 'feed_candidates(uuid, uuid)', 'accept_feed_line(uuid, uuid, uuid, uuid, uuid, uuid, text)',
    'apply_feed_rules(uuid, uuid)', 'ingest_feed_transactions(uuid, uuid, uuid, text, jsonb)', 'ignore_feed_line(uuid, uuid, boolean)',
    'feed_review_queue(uuid, uuid, text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM public, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $do$;

NOTIFY pgrst, 'reload schema';
