-- 1095: Mobile money live feed. Payments customers send to a company's M-Pesa paybill or till
-- (Safaricom Daraja C2B confirmation callbacks) and MTN MoMo collections (request to pay) land as
-- bank feed lines in real time, and are matched to the invoice they pay when the customer typed the
-- invoice number (or their phone number / name) as the account number.
--
-- Each company connects its own Daraja app or MoMo subscription; no Get-ly platform account.
-- Keys sit in Vault and come back only to server code holding the server key (einvoice.require_server).
-- Callbacks reach the server through an unguessable per-connection URL token (Daraja callbacks are
-- unsigned). Lines go through accounting.ingest_feed_transactions, so the bank feed rules still run first.

-- ---------------------------------------------------------------- sources
ALTER TABLE accounting.feed_transactions DROP CONSTRAINT IF EXISTS feed_transactions_source_check;
ALTER TABLE accounting.feed_transactions ADD CONSTRAINT feed_transactions_source_check
  CHECK (source = ANY (ARRAY['plaid', 'gocardless_bank_data', 'saltedge', 'csv', 'ofx', 'camt053', 'mt940', 'mobile_money', 'mpesa', 'momo']));

ALTER TABLE accounting.feed_connections DROP CONSTRAINT IF EXISTS feed_connections_provider_check;
ALTER TABLE accounting.feed_connections ADD CONSTRAINT feed_connections_provider_check
  CHECK (provider = ANY (ARRAY['plaid', 'gocardless_bank_data', 'saltedge', 'file', 'mpesa', 'momo']));

DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('accounting.ingest_feed_transactions(uuid,uuid,uuid,text,jsonb)'::regprocedure);
BEGIN
  IF position('''momo''' IN def) = 0 THEN
    def := replace(def, E'''mt940'', ''mobile_money'')', E'''mt940'', ''mobile_money'', ''mpesa'', ''momo'')');
    IF position('''momo''' IN def) = 0 THEN RAISE EXCEPTION '1095: could not patch accounting.ingest_feed_transactions'; END IF;
    EXECUTE def;
  END IF;
END;
$migration$;

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS accounting.mobile_money_connections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('mpesa', 'momo')),
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  feed_connection_id UUID REFERENCES accounting.feed_connections(id) ON DELETE SET NULL,
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode IN ('test', 'live')),
  label TEXT CHECK (length(label) <= 80),
  shortcode TEXT CHECK (shortcode ~ '^[0-9]{5,10}$'),
  shortcode_kind TEXT CHECK (shortcode_kind IN ('paybill', 'till')),
  -- mpesa: consumer_key; momo: api_user, currency, target_environment, base_url
  config JSONB NOT NULL DEFAULT '{}'::jsonb,
  -- Vault JSON. mpesa: {consumer_secret}; momo: {subscription_key, api_key}
  secret_id UUID,
  use_shop_keys BOOLEAN NOT NULL DEFAULT false,
  url_token TEXT NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(32), 'hex'),
  auto_match BOOLEAN NOT NULL DEFAULT true,
  reject_unknown BOOLEAN NOT NULL DEFAULT false,
  registered_at TIMESTAMPTZ,
  last_payment_at TIMESTAMPTZ,
  last_error TEXT CHECK (length(last_error) <= 300),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS mobile_money_connections_one ON accounting.mobile_money_connections (tenant_id, provider, coalesce(shortcode, ''));

CREATE TABLE IF NOT EXISTS accounting.mobile_money_events (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  connection_id UUID REFERENCES accounting.mobile_money_connections(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('payment', 'validation', 'test')),
  external_id TEXT CHECK (length(external_id) <= 100),
  amount NUMERIC,
  account_ref TEXT CHECK (length(account_ref) <= 100),
  payer TEXT CHECK (length(payer) <= 200),
  outcome TEXT NOT NULL CHECK (outcome IN ('matched', 'review', 'duplicate', 'accepted', 'rejected', 'error')),
  detail TEXT CHECK (length(detail) <= 500),
  invoice_id UUID,
  feed_txn_id UUID REFERENCES accounting.feed_transactions(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS mobile_money_events_recent ON accounting.mobile_money_events (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS accounting.momo_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  connection_id UUID NOT NULL REFERENCES accounting.mobile_money_connections(id) ON DELETE CASCADE,
  reference_id UUID NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  external_id TEXT NOT NULL CHECK (length(external_id) BETWEEN 1 AND 60),
  phone TEXT NOT NULL CHECK (phone ~ '^[0-9]{8,15}$'),
  amount NUMERIC NOT NULL CHECK (amount > 0),
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'successful', 'failed')),
  financial_txn_id TEXT CHECK (length(financial_txn_id) <= 100),
  reason TEXT CHECK (length(reason) <= 300),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS momo_requests_open ON accounting.momo_requests (tenant_id, status, created_at DESC);

ALTER TABLE accounting.mobile_money_connections ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.mobile_money_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.momo_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.mobile_money_connections, accounting.mobile_money_events, accounting.momo_requests FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- helpers (internal, not callable from the API)

-- Letters and digits only, upper case: "inv-0012 " and "INV0012" are the same account number
CREATE OR REPLACE FUNCTION accounting.mm_norm(p TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g'))
$$;

-- The person a callback acts as: whoever connected it (if still able to record), else an owner/admin
CREATE OR REPLACE FUNCTION accounting.mm_acting_user(p_tenant UUID, p_created_by UUID) RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT coalesce(
    (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = p_created_by AND m.role <> 'viewer'),
    (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin')
      ORDER BY (m.role = 'owner') DESC, m.created_at LIMIT 1))
$$;

-- Keys for server code: own keys, or the M-Pesa keys already saved in Shop settings
CREATE OR REPLACE FUNCTION accounting.mm_secrets(c accounting.mobile_money_connections) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE shop commerce.card_connectors; raw TEXT; j JSONB;
BEGIN
  IF c.provider = 'mpesa' AND c.use_shop_keys THEN
    SELECT * INTO shop FROM commerce.card_connectors WHERE tenant_id = c.tenant_id AND provider = 'mpesa';
    IF NOT FOUND OR shop.secret_id IS NULL THEN RETURN NULL; END IF;
    SELECT decrypted_secret INTO raw FROM vault.decrypted_secrets WHERE id = shop.secret_id;
    BEGIN j := raw::jsonb; EXCEPTION WHEN others THEN j := '{}'::jsonb; END;
    RETURN jsonb_build_object('consumer_key', shop.config->>'consumer_key', 'consumer_secret', j->>'consumer_secret',
      'shortcode', shop.config->>'shortcode', 'mode', shop.mode);
  END IF;
  IF c.secret_id IS NULL THEN RETURN NULL; END IF;
  SELECT decrypted_secret INTO raw FROM vault.decrypted_secrets WHERE id = c.secret_id;
  BEGIN j := raw::jsonb; EXCEPTION WHEN others THEN j := NULL; END;
  IF c.provider = 'mpesa' THEN j := coalesce(j, '{}'::jsonb) || jsonb_build_object('consumer_key', c.config->>'consumer_key'); END IF;
  RETURN j;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.mm_public(c accounting.mobile_money_connections, p_manager BOOLEAN) RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT jsonb_build_object(
    'id', c.id, 'provider', c.provider, 'mode', c.mode, 'label', c.label, 'shortcode', c.shortcode, 'shortcode_kind', c.shortcode_kind,
    'account_id', c.account_id, 'account_label', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = c.account_id),
    'use_shop_keys', c.use_shop_keys, 'auto_match', c.auto_match, 'reject_unknown', c.reject_unknown,
    'has_keys', CASE WHEN c.use_shop_keys THEN EXISTS (SELECT 1 FROM commerce.card_connectors s WHERE s.tenant_id = c.tenant_id AND s.provider = 'mpesa' AND s.secret_id IS NOT NULL)
                     ELSE c.secret_id IS NOT NULL END,
    'consumer_key_hint', CASE WHEN c.config ? 'consumer_key' THEN left(c.config->>'consumer_key', 4) || '…' END,
    'api_user', c.config->>'api_user', 'currency', c.config->>'currency', 'target_environment', c.config->>'target_environment',
    'registered_at', c.registered_at, 'last_payment_at', c.last_payment_at, 'last_error', c.last_error,
    'url_token', CASE WHEN p_manager THEN c.url_token END)
$$;

-- Records one payment as a bank feed line and, where it can, pays the invoice. Runs as the acting
-- user (set by the caller). Returns {outcome, detail, invoice_id, invoice_number, feed_txn_id}.
CREATE OR REPLACE FUNCTION accounting.mm_record_core(c accounting.mobile_money_connections, p JSONB, p_invoice UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_ext TEXT := left(btrim(coalesce(p->>'external_id', '')), 100);
  v_amt NUMERIC := round(coalesce(nullif(p->>'amount', '')::numeric, 0), 2);
  v_ref TEXT := left(btrim(coalesce(p->>'account_ref', '')), 100);
  v_payer TEXT := left(nullif(btrim(coalesce(p->>'payer', '')), ''), 200);
  v_date DATE := coalesce(nullif(p->>'date', '')::date, current_date);
  v_key TEXT;
  v_label TEXT := CASE c.provider WHEN 'mpesa' THEN 'M-Pesa' ELSE 'MTN MoMo' END;
  t accounting.feed_transactions;
  inv accounting.invoices;
  base TEXT := accounting.base_currency(c.tenant_id);
  n TEXT := accounting.mm_norm(v_ref);
  digits TEXT := regexp_replace(v_ref, '[^0-9]', '', 'g');
  cust UUID;
  hits INT;
  open_total NUMERIC;
  outcome TEXT := 'review';
  detail TEXT;
BEGIN
  IF v_ext !~ '^[A-Za-z0-9._:-]{4,100}$' THEN RAISE EXCEPTION 'The payment has no transaction id'; END IF;
  IF v_amt <= 0 THEN RAISE EXCEPTION 'The payment has no amount'; END IF;
  v_key := c.provider || ':' || v_ext;

  PERFORM accounting.ingest_feed_transactions(c.tenant_id, c.account_id, c.feed_connection_id, c.provider, jsonb_build_array(jsonb_build_object(
    'provider_txn_id', v_key, 'date', to_char(v_date, 'YYYY-MM-DD'), 'amount', v_amt, 'currency', upper(nullif(p->>'currency', '')),
    'description', left(v_label || ' payment' || coalesce(' from ' || v_payer, '') || CASE WHEN v_ref <> '' THEN ' · Account ' || v_ref ELSE '' END || ' · ' || v_ext, 500),
    'counterparty', v_payer, 'reference', nullif(v_ref, ''))));

  SELECT * INTO t FROM accounting.feed_transactions WHERE tenant_id = c.tenant_id AND account_id = c.account_id AND dedupe_key = 'id:' || v_key;
  IF NOT FOUND THEN RAISE EXCEPTION 'The payment could not be added to the bank feed'; END IF;
  UPDATE accounting.mobile_money_connections SET last_payment_at = now() WHERE id = c.id;

  IF t.created_at < now() - interval '2 seconds' OR EXISTS (SELECT 1 FROM accounting.mobile_money_events e WHERE e.feed_txn_id = t.id AND e.kind <> 'validation') THEN
    RETURN jsonb_build_object('outcome', 'duplicate', 'detail', 'Already received', 'feed_txn_id', t.id, 'status', t.status);
  END IF;
  IF t.status <> 'review' THEN
    RETURN jsonb_build_object('outcome', 'matched', 'detail', 'Handled by a bank feed rule', 'feed_txn_id', t.id);
  END IF;
  IF NOT c.auto_match THEN
    RETURN jsonb_build_object('outcome', 'review', 'detail', 'Automatic matching is off', 'feed_txn_id', t.id);
  END IF;

  -- 1. The invoice: told by our own request (MoMo), or typed as the account number
  IF p_invoice IS NOT NULL THEN
    SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = c.tenant_id;
  ELSIF length(n) >= 3 THEN
    SELECT * INTO inv FROM accounting.invoices i WHERE i.tenant_id = c.tenant_id AND accounting.mm_norm(i.invoice_number) = n
      AND i.status <> 'void' ORDER BY (i.status IN ('sent', 'partial')) DESC, i.invoice_date DESC LIMIT 1;
    IF NOT FOUND AND length(digits) >= 3 AND digits = n THEN
      -- "1023" for INV-1023, only when exactly one open invoice ends that way
      SELECT count(*) INTO hits FROM accounting.invoices i WHERE i.tenant_id = c.tenant_id AND i.status IN ('sent', 'partial')
        AND regexp_replace(i.invoice_number, '^.*?0*([1-9][0-9]*)$', '\1') = ltrim(digits, '0');
      IF hits = 1 THEN
        SELECT * INTO inv FROM accounting.invoices i WHERE i.tenant_id = c.tenant_id AND i.status IN ('sent', 'partial')
          AND regexp_replace(i.invoice_number, '^.*?0*([1-9][0-9]*)$', '\1') = ltrim(digits, '0');
      END IF;
    END IF;
  END IF;

  IF inv.id IS NOT NULL THEN
    IF inv.status NOT IN ('sent', 'partial') THEN
      detail := format('Invoice %s is %s, so it was left for you to check', inv.invoice_number, CASE WHEN inv.status = 'paid' THEN 'already paid' ELSE 'not open' END);
    ELSIF inv.currency <> base THEN
      detail := format('Invoice %s is in %s, so it was left for you to match', inv.invoice_number, inv.currency);
    ELSIF v_amt > inv.amount - inv.amount_paid - inv.amount_credited THEN
      detail := format('%s is more than the %s still owed on invoice %s', v_amt, inv.amount - inv.amount_paid - inv.amount_credited, inv.invoice_number);
    ELSE
      BEGIN
        PERFORM accounting.accept_feed_line(c.tenant_id, t.id, NULL, inv.id, NULL, NULL, left(v_label || ' ' || v_ext || coalesce(' · ' || v_payer, ''), 120));
        outcome := 'matched';
        detail := format('Paid invoice %s', inv.invoice_number);
      EXCEPTION WHEN raise_exception THEN
        detail := left(format('Invoice %s could not be paid automatically: %s', inv.invoice_number, SQLERRM), 500);
      END;
    END IF;
    RETURN jsonb_build_object('outcome', outcome, 'detail', detail, 'invoice_id', inv.id, 'invoice_number', inv.invoice_number, 'feed_txn_id', t.id);
  END IF;

  -- 2. The customer: account number is their phone number (last 9 digits) or their name
  IF length(n) >= 3 THEN
    SELECT count(*), min(x.id::text)::uuid INTO hits, cust FROM accounting.customers x
      WHERE x.tenant_id = c.tenant_id AND coalesce(x.is_active, true)
        AND ((length(digits) >= 9 AND digits = n AND right(regexp_replace(coalesce(x.phone, ''), '[^0-9]', '', 'g'), 9) = right(digits, 9))
          OR accounting.mm_norm(x.name) = n);
    IF hits = 1 THEN
      SELECT coalesce(sum(i.amount - i.amount_paid - i.amount_credited), 0) INTO open_total FROM accounting.invoices i
        WHERE i.tenant_id = c.tenant_id AND i.customer_id = cust AND i.status IN ('sent', 'partial') AND i.currency = base;
      IF open_total >= v_amt THEN
        BEGIN
          PERFORM accounting.ar_match_feed_line(c.tenant_id, t.id, jsonb_build_object('customer_id', cust));
          RETURN jsonb_build_object('outcome', 'matched', 'detail', format('Paid the oldest open invoices of %s', (SELECT name FROM accounting.customers WHERE id = cust)),
            'feed_txn_id', t.id, 'invoice_id', (SELECT ft.payment_id FROM accounting.feed_transactions ft WHERE ft.id = t.id));
        EXCEPTION WHEN raise_exception THEN
          detail := left('Could not pay the customer''s invoices automatically: ' || SQLERRM, 500);
        END;
      ELSE
        detail := format('%s owes less than this payment, so it was left for you to check', (SELECT name FROM accounting.customers WHERE id = cust));
      END IF;
    ELSIF hits > 1 THEN
      detail := 'More than one customer fits the account number';
    END IF;
  END IF;

  RETURN jsonb_build_object('outcome', 'review', 'detail', coalesce(detail, CASE WHEN v_ref = '' THEN 'No account number was typed' ELSE format('No open invoice or customer matches account number %s', v_ref) END),
    'feed_txn_id', t.id);
END;
$$;

-- Runs mm_record_core as the acting user and logs the event. Internal.
CREATE OR REPLACE FUNCTION accounting.mm_record(c accounting.mobile_money_connections, p JSONB, p_invoice UUID, p_kind TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  acting UUID := accounting.mm_acting_user(c.tenant_id, c.created_by);
  old_claims TEXT := current_setting('request.jwt.claims', true);
  old_sub TEXT := current_setting('request.jwt.claim.sub', true);
  r JSONB;
BEGIN
  -- Serialise repeats of the same transaction (Safaricom retries quickly)
  PERFORM pg_advisory_xact_lock(hashtextextended(c.id::text || coalesce(p->>'external_id', ''), 1095));
  IF acting IS NULL THEN
    r := jsonb_build_object('outcome', 'error', 'detail', 'Nobody in the company can record payments');
  ELSE
    PERFORM set_config('request.jwt.claims', json_build_object('sub', acting, 'role', 'authenticated', 'email', 'Mobile money feed')::text, true);
    PERFORM set_config('request.jwt.claim.sub', acting::text, true);
    BEGIN
      r := accounting.mm_record_core(c, p, p_invoice);
    EXCEPTION WHEN raise_exception OR check_violation OR invalid_text_representation OR datetime_field_overflow OR invalid_datetime_format THEN
      r := jsonb_build_object('outcome', 'error', 'detail', left(SQLERRM, 400));
    END;
    PERFORM set_config('request.jwt.claims', coalesce(old_claims, ''), true);
    PERFORM set_config('request.jwt.claim.sub', coalesce(old_sub, ''), true);
  END IF;
  IF r->>'outcome' <> 'duplicate' THEN
    INSERT INTO accounting.mobile_money_events (tenant_id, connection_id, kind, external_id, amount, account_ref, payer, outcome, detail, invoice_id, feed_txn_id)
    VALUES (c.tenant_id, c.id, p_kind, left(p->>'external_id', 100), nullif(p->>'amount', '')::numeric, left(nullif(btrim(p->>'account_ref'), ''), 100),
      left(nullif(btrim(p->>'payer'), ''), 200), r->>'outcome', left(r->>'detail', 500),
      CASE WHEN r->>'invoice_id' ~ '^[0-9a-f-]{36}$' THEN (r->>'invoice_id')::uuid END,
      CASE WHEN r->>'feed_txn_id' ~ '^[0-9a-f-]{36}$' THEN (r->>'feed_txn_id')::uuid END);
  END IF;
  IF r->>'outcome' = 'error' THEN
    UPDATE accounting.mobile_money_connections SET last_error = left(r->>'detail', 300) WHERE id = c.id;
  END IF;
  RETURN r;
END;
$$;

-- ---------------------------------------------------------------- API: signed-in people

CREATE OR REPLACE FUNCTION accounting.mm_overview(p_tenant UUID) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_role TEXT; manager BOOLEAN;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  manager := v_role IN ('owner', 'admin');
  RETURN jsonb_build_object(
    'role', v_role,
    'currency', accounting.base_currency(p_tenant),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'label', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'::jsonb),
    'shop_mpesa', (SELECT jsonb_build_object('shortcode', s.config->>'shortcode', 'mode', s.mode) FROM commerce.card_connectors s
      WHERE s.tenant_id = p_tenant AND s.provider = 'mpesa' AND s.secret_id IS NOT NULL),
    'connections', coalesce((SELECT jsonb_agg(accounting.mm_public(c, manager) ORDER BY c.created_at)
      FROM accounting.mobile_money_connections c WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'events', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'connection_id', e.connection_id, 'kind', e.kind, 'external_id', e.external_id,
        'amount', e.amount, 'account_ref', e.account_ref, 'payer', e.payer, 'outcome', e.outcome, 'detail', e.detail, 'at', e.created_at,
        'invoice_number', (SELECT i.invoice_number FROM accounting.invoices i WHERE i.id = e.invoice_id),
        'line_status', (SELECT f.status FROM accounting.feed_transactions f WHERE f.id = e.feed_txn_id)) ORDER BY e.created_at DESC)
      FROM (SELECT * FROM accounting.mobile_money_events WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) e), '[]'::jsonb),
    'requests', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'invoice_number', (SELECT i.invoice_number FROM accounting.invoices i WHERE i.id = r.invoice_id),
        'phone', r.phone, 'amount', r.amount, 'currency', r.currency, 'status', r.status, 'reason', r.reason, 'at', r.created_at) ORDER BY r.created_at DESC)
      FROM (SELECT * FROM accounting.momo_requests WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 20) r), '[]'::jsonb),
    'open_invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'customer', i.customer_name,
        'owed', i.amount - i.amount_paid - i.amount_credited, 'currency', i.currency) ORDER BY i.invoice_date DESC)
      FROM (SELECT * FROM accounting.invoices WHERE tenant_id = p_tenant AND status IN ('sent', 'partial') ORDER BY invoice_date DESC LIMIT 200) i), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.mm_remove(p_tenant UUID, p_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connection not found'; END IF;
  IF c.secret_id IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = c.secret_id; END IF;
  UPDATE accounting.feed_connections SET status = 'disconnected' WHERE id = c.feed_connection_id AND tenant_id = p_tenant;
  DELETE FROM accounting.mobile_money_connections WHERE id = c.id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.mm_set_options(p_tenant UUID, p_id UUID, p_auto_match BOOLEAN, p_reject_unknown BOOLEAN) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.mobile_money_connections SET auto_match = coalesce(p_auto_match, auto_match),
    reject_unknown = coalesce(p_reject_unknown, reject_unknown), updated_at = now()
   WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connection not found'; END IF;
END;
$$;

-- ---------------------------------------------------------------- API: server code (needs the server key)

-- Create or update a connection. Secrets: only non-empty values replace what is stored.
CREATE OR REPLACE FUNCTION accounting.mm_srv_save(p_key TEXT, p_tenant UUID, p_data JSONB, p_secret JSONB) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  c accounting.mobile_money_connections;
  v_id UUID := nullif(p_data->>'id', '')::uuid;
  v_provider TEXT := p_data->>'provider';
  v_mode TEXT := coalesce(nullif(p_data->>'mode', ''), 'test');
  v_account UUID := nullif(p_data->>'account_id', '')::uuid;
  v_short TEXT := nullif(regexp_replace(coalesce(p_data->>'shortcode', ''), '\s', '', 'g'), '');
  v_kind TEXT := nullif(p_data->>'shortcode_kind', '');
  v_shop BOOLEAN := coalesce((p_data->>'use_shop_keys')::boolean, false);
  v_config JSONB;
  v_old JSONB := '{}'::jsonb;
  v_new JSONB;
  v_raw TEXT;
  v_code INT;
  v_label TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in again'; END IF;
  PERFORM accounting.require_manager(p_tenant);
  IF v_provider NOT IN ('mpesa', 'momo') THEN RAISE EXCEPTION 'Choose M-Pesa or MTN MoMo'; END IF;
  IF v_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;

  IF v_id IS NOT NULL THEN
    SELECT * INTO c FROM accounting.mobile_money_connections WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND OR c.provider <> v_provider THEN RAISE EXCEPTION 'Connection not found'; END IF;
  END IF;

  IF v_provider = 'mpesa' THEN
    IF v_shop THEN
      IF NOT EXISTS (SELECT 1 FROM commerce.card_connectors WHERE tenant_id = p_tenant AND provider = 'mpesa' AND secret_id IS NOT NULL) THEN
        RAISE EXCEPTION 'No M-Pesa keys are saved in Shop settings';
      END IF;
      v_short := coalesce(v_short, (SELECT config->>'shortcode' FROM commerce.card_connectors WHERE tenant_id = p_tenant AND provider = 'mpesa'));
    END IF;
    IF v_short IS NULL OR v_short !~ '^[0-9]{5,10}$' THEN RAISE EXCEPTION 'Enter the paybill or till number (5 to 10 digits)'; END IF;
    IF v_kind NOT IN ('paybill', 'till') THEN RAISE EXCEPTION 'Choose paybill or till'; END IF;
    v_config := jsonb_strip_nulls(jsonb_build_object('consumer_key',
      CASE WHEN v_shop THEN NULL ELSE coalesce(nullif(btrim(p_data->>'consumer_key'), ''), c.config->>'consumer_key') END));
    IF NOT v_shop AND coalesce(v_config->>'consumer_key', '') !~ '^[A-Za-z0-9]{10,100}$' THEN RAISE EXCEPTION 'Enter the consumer key from your Daraja app'; END IF;
    v_label := 'M-Pesa ' || v_kind || ' ' || v_short;
  ELSE
    v_short := NULL; v_kind := NULL; v_shop := false;
    v_config := jsonb_strip_nulls(jsonb_build_object(
      'api_user', coalesce(nullif(btrim(p_data->>'api_user'), ''), c.config->>'api_user'),
      'currency', upper(coalesce(nullif(btrim(p_data->>'currency'), ''), c.config->>'currency', CASE WHEN v_mode = 'test' THEN 'EUR' END)),
      'target_environment', coalesce(nullif(btrim(p_data->>'target_environment'), ''), c.config->>'target_environment', CASE WHEN v_mode = 'test' THEN 'sandbox' END),
      'base_url', coalesce(nullif(btrim(p_data->>'base_url'), ''), c.config->>'base_url')));
    IF coalesce(v_config->>'currency', '') !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter the MoMo currency, like UGX or GHS'; END IF;
    IF coalesce(v_config->>'target_environment', '') !~ '^[a-z]{3,40}$' THEN RAISE EXCEPTION 'Enter the target environment MTN gave you, like mtnuganda'; END IF;
    IF v_config ? 'base_url' AND v_config->>'base_url' !~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/[A-Za-z0-9._/-]*)?$' THEN RAISE EXCEPTION 'The MoMo API address must start with https://'; END IF;
    IF v_config ? 'api_user' AND v_config->>'api_user' !~ '^[0-9a-fA-F-]{36}$' THEN RAISE EXCEPTION 'The MoMo API user is a UUID'; END IF;
    v_label := 'MTN MoMo ' || (v_config->>'currency');
  END IF;

  -- Ledger account the money lands in: chosen, or a new cash account
  IF v_account IS NULL AND coalesce((p_data->>'create_account')::boolean, false) THEN
    SELECT coalesce(max(code::int), 1009) + 1 INTO v_code FROM accounting.accounts
      WHERE tenant_id = p_tenant AND code ~ '^10[1-9][0-9]$';
    IF v_code > 1099 THEN RAISE EXCEPTION 'No free account code between 1010 and 1099. Create the account in the chart of accounts.'; END IF;
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_cash) VALUES (p_tenant, v_code::text, left(v_label, 60), 'asset', true)
      RETURNING id INTO v_account;
  END IF;
  v_account := coalesce(v_account, c.account_id);
  IF v_account IS NULL THEN RAISE EXCEPTION 'Choose the account the money lands in'; END IF;
  PERFORM accounting.require_bank_account(p_tenant, v_account);

  IF c.id IS NULL THEN
    INSERT INTO accounting.mobile_money_connections (tenant_id, provider, account_id, mode, label, shortcode, shortcode_kind, config, use_shop_keys, created_by)
    VALUES (p_tenant, v_provider, v_account, v_mode, v_label, v_short, v_kind, v_config, v_shop, auth.uid())
    RETURNING * INTO c;
  ELSE
    UPDATE accounting.mobile_money_connections SET account_id = v_account, mode = v_mode, label = v_label, shortcode = v_short,
      shortcode_kind = v_kind, config = v_config, use_shop_keys = v_shop, updated_at = now(),
      registered_at = CASE WHEN shortcode IS DISTINCT FROM v_short OR mode <> v_mode THEN NULL ELSE registered_at END
     WHERE id = c.id RETURNING * INTO c;
  END IF;

  -- Secrets
  IF jsonb_typeof(p_secret) = 'object' AND NOT v_shop THEN
    SELECT jsonb_object_agg(k, btrim(v)) INTO v_new FROM jsonb_each_text(p_secret) AS x(k, v)
      WHERE k IN ('consumer_secret', 'subscription_key', 'api_key') AND length(btrim(v)) BETWEEN 8 AND 500;
    IF v_new IS NOT NULL THEN
      IF c.secret_id IS NOT NULL THEN
        SELECT decrypted_secret INTO v_raw FROM vault.decrypted_secrets WHERE id = c.secret_id;
        BEGIN v_old := coalesce(v_raw::jsonb, '{}'::jsonb); EXCEPTION WHEN others THEN v_old := '{}'::jsonb; END;
        PERFORM vault.update_secret(c.secret_id, (v_old || v_new)::text);
      ELSE
        UPDATE accounting.mobile_money_connections SET secret_id = vault.create_secret(v_new::text, 'mobile_money_' || c.id, 'Mobile money feed keys')
          WHERE id = c.id RETURNING * INTO c;
      END IF;
    END IF;
  END IF;
  IF v_provider = 'mpesa' AND NOT v_shop AND c.secret_id IS NULL THEN RAISE EXCEPTION 'Enter the consumer secret from your Daraja app'; END IF;
  IF v_provider = 'momo' AND c.secret_id IS NULL THEN RAISE EXCEPTION 'Enter your MoMo Collections subscription key'; END IF;

  -- The bank feed connection the lines hang off
  IF c.feed_connection_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.feed_connections WHERE id = c.feed_connection_id) THEN
    INSERT INTO accounting.feed_connections (tenant_id, account_id, provider, status, institution_name, external_account_id, account_mask, created_by)
    VALUES (p_tenant, v_account, v_provider, 'connected', left(v_label, 120), c.id::text, left(coalesce(v_short, v_config->>'currency'), 20), auth.uid())
    RETURNING id INTO c.feed_connection_id;
    UPDATE accounting.mobile_money_connections SET feed_connection_id = c.feed_connection_id WHERE id = c.id;
  ELSE
    UPDATE accounting.feed_connections SET account_id = v_account, institution_name = left(v_label, 120), status = 'connected',
      account_mask = left(coalesce(v_short, v_config->>'currency'), 20) WHERE id = c.feed_connection_id;
  END IF;

  SELECT * INTO c FROM accounting.mobile_money_connections WHERE id = c.id;
  RETURN accounting.mm_public(c, true);
END;
$$;

-- Connection with its keys, for the signed-in person's server-side actions
CREATE OR REPLACE FUNCTION accounting.mm_srv_context(p_key TEXT, p_tenant UUID, p_id UUID) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in again'; END IF;
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connection not found'; END IF;
  RETURN accounting.mm_public(c, true) || jsonb_build_object('config', c.config, 'secrets', accounting.mm_secrets(c),
    'is_manager', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.mm_srv_registered(p_key TEXT, p_tenant UUID, p_id UUID, p_error TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.mobile_money_connections
     SET registered_at = CASE WHEN p_error IS NULL THEN now() ELSE registered_at END, last_error = left(p_error, 300), updated_at = now()
   WHERE id = p_id AND tenant_id = p_tenant;
END;
$$;

-- Callback context by URL token (no one signed in). Keys are needed to verify MoMo results.
CREATE OR REPLACE FUNCTION accounting.mm_srv_hook(p_key TEXT, p_token TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE url_token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('id', c.id, 'tenant_id', c.tenant_id, 'provider', c.provider, 'mode', c.mode, 'shortcode', c.shortcode,
    'config', c.config, 'secrets', CASE WHEN c.provider = 'momo' THEN accounting.mm_secrets(c) END);
END;
$$;

-- Daraja validation: accept, unless the company asked to turn away unknown account numbers
CREATE OR REPLACE FUNCTION accounting.mm_srv_validate(p_key TEXT, p_token TEXT, p_data JSONB) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections; n TEXT := accounting.mm_norm(p_data->>'account_ref'); ok BOOLEAN := true;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE p_token ~ '^[0-9a-f]{64}$' AND url_token = p_token;
  IF NOT FOUND THEN RETURN jsonb_build_object('accept', false, 'known', false); END IF;
  IF c.reject_unknown AND c.shortcode_kind = 'paybill' THEN
    ok := length(n) >= 3 AND (
      EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = c.tenant_id AND i.status IN ('sent', 'partial') AND accounting.mm_norm(i.invoice_number) = n)
      OR EXISTS (SELECT 1 FROM accounting.customers x WHERE x.tenant_id = c.tenant_id AND (accounting.mm_norm(x.name) = n
        OR (length(n) >= 9 AND n ~ '^[0-9]+$' AND right(regexp_replace(coalesce(x.phone, ''), '[^0-9]', '', 'g'), 9) = right(n, 9)))));
    IF NOT ok THEN
      INSERT INTO accounting.mobile_money_events (tenant_id, connection_id, kind, external_id, amount, account_ref, payer, outcome, detail)
      VALUES (c.tenant_id, c.id, 'validation', left(p_data->>'external_id', 100), nullif(p_data->>'amount', '')::numeric,
        left(p_data->>'account_ref', 100), left(p_data->>'payer', 200), 'rejected', 'Turned away: the account number matches no open invoice or customer');
    END IF;
  END IF;
  RETURN jsonb_build_object('accept', ok, 'known', true);
END;
$$;

-- A confirmed payment from a callback (Daraja confirmation)
CREATE OR REPLACE FUNCTION accounting.mm_srv_record(p_key TEXT, p_token TEXT, p_data JSONB) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE p_token ~ '^[0-9a-f]{64}$' AND url_token = p_token;
  IF NOT FOUND THEN RETURN jsonb_build_object('outcome', 'unknown'); END IF;
  IF c.provider <> 'mpesa' THEN RAISE EXCEPTION 'Wrong connection'; END IF;
  RETURN accounting.mm_record(c, p_data, NULL, 'payment');
END;
$$;

-- A test payment typed on the page (test mode only), recorded exactly as a callback would be
CREATE OR REPLACE FUNCTION accounting.mm_srv_test_payment(p_key TEXT, p_tenant UUID, p_id UUID, p_data JSONB) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connection not found'; END IF;
  IF c.mode <> 'test' THEN RAISE EXCEPTION 'Test payments only work on a test connection'; END IF;
  RETURN accounting.mm_record(c, p_data || jsonb_build_object('external_id', 'TEST' || upper(substr(md5(random()::text), 1, 8))), NULL, 'test');
END;
$$;

-- MoMo: start a request to pay for an invoice
CREATE OR REPLACE FUNCTION accounting.mm_srv_momo_request(p_key TEXT, p_tenant UUID, p_id UUID, p_invoice UUID, p_phone TEXT, p_amount NUMERIC)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections; inv accounting.invoices; r accounting.momo_requests; v_amt NUMERIC; v_phone TEXT := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in again'; END IF;
  PERFORM accounting.require_member(p_tenant);
  IF EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role = 'viewer') THEN
    RAISE EXCEPTION 'Your role can only view this company';
  END IF;
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE id = p_id AND tenant_id = p_tenant AND provider = 'momo';
  IF NOT FOUND THEN RAISE EXCEPTION 'Connect MTN MoMo first'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status NOT IN ('sent', 'partial') THEN RAISE EXCEPTION 'Only sent invoices with a balance can be paid'; END IF;
  v_amt := round(coalesce(p_amount, inv.amount - inv.amount_paid - inv.amount_credited), 2);
  IF v_amt <= 0 OR v_amt > inv.amount - inv.amount_paid - inv.amount_credited THEN RAISE EXCEPTION 'Enter an amount up to what is still owed'; END IF;
  IF length(v_phone) NOT BETWEEN 8 AND 15 THEN RAISE EXCEPTION 'Enter the customer''s MoMo number with the country code, like 256772123456'; END IF;
  IF c.mode = 'live' AND inv.currency <> c.config->>'currency' THEN
    RAISE EXCEPTION 'Invoice % is in %, but your MoMo account takes %', inv.invoice_number, inv.currency, c.config->>'currency';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.momo_requests WHERE invoice_id = inv.id AND status IN ('pending', 'sent') AND created_at > now() - interval '10 minutes') THEN
    RAISE EXCEPTION 'A request for this invoice was sent in the last 10 minutes. Wait for the customer to answer it.';
  END IF;
  INSERT INTO accounting.momo_requests (tenant_id, connection_id, invoice_id, external_id, phone, amount, currency, created_by)
  VALUES (p_tenant, c.id, inv.id, left(inv.invoice_number, 60), v_phone, v_amt, c.config->>'currency', auth.uid())
  RETURNING * INTO r;
  RETURN jsonb_build_object('id', r.id, 'reference_id', r.reference_id, 'external_id', r.external_id, 'phone', r.phone,
    'amount', r.amount, 'currency', r.currency, 'url_token', c.url_token);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.mm_srv_momo_sent(p_key TEXT, p_tenant UUID, p_request UUID, p_error TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.momo_requests SET status = CASE WHEN p_error IS NULL THEN 'sent' ELSE 'failed' END, reason = left(p_error, 300), updated_at = now()
   WHERE id = p_request AND tenant_id = p_tenant AND status = 'pending';
END;
$$;

-- Requests still waiting, with the keys to ask MoMo about them (Check now button)
CREATE OR REPLACE FUNCTION accounting.mm_srv_momo_waiting(p_key TEXT, p_tenant UUID) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('reference_id', r.reference_id, 'url_token', c.url_token, 'mode', c.mode,
      'config', c.config, 'secrets', accounting.mm_secrets(c)))
    FROM accounting.momo_requests r JOIN accounting.mobile_money_connections c ON c.id = r.connection_id
    WHERE r.tenant_id = p_tenant AND r.status = 'sent' AND r.created_at > now() - interval '7 days'), '[]'::jsonb);
END;
$$;

-- MoMo's verified answer about one request (the server asked MoMo itself; the callback body is never trusted)
CREATE OR REPLACE FUNCTION accounting.mm_srv_momo_result(p_key TEXT, p_token TEXT, p_reference UUID, p_data JSONB) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c accounting.mobile_money_connections; r accounting.momo_requests; v_status TEXT := upper(coalesce(p_data->>'status', '')); res JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO c FROM accounting.mobile_money_connections WHERE p_token ~ '^[0-9a-f]{64}$' AND url_token = p_token AND provider = 'momo';
  IF NOT FOUND THEN RETURN jsonb_build_object('outcome', 'unknown'); END IF;
  SELECT * INTO r FROM accounting.momo_requests WHERE reference_id = p_reference AND connection_id = c.id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('outcome', 'unknown'); END IF;
  IF r.status IN ('successful', 'failed') THEN RETURN jsonb_build_object('outcome', 'duplicate', 'status', r.status); END IF;

  IF v_status = 'SUCCESSFUL' THEN
    IF round(coalesce(nullif(p_data->>'amount', '')::numeric, 0), 2) <> r.amount OR upper(coalesce(p_data->>'currency', '')) <> r.currency THEN
      UPDATE accounting.momo_requests SET status = 'failed', reason = 'MoMo reported a different amount or currency. Check it in your MoMo portal.', updated_at = now() WHERE id = r.id;
      RETURN jsonb_build_object('outcome', 'error');
    END IF;
    UPDATE accounting.momo_requests SET status = 'successful', financial_txn_id = left(p_data->>'financialTransactionId', 100), updated_at = now() WHERE id = r.id;
    res := accounting.mm_record(c, jsonb_build_object(
      'external_id', coalesce(nullif(p_data->>'financialTransactionId', ''), r.reference_id::text),
      'amount', r.amount, 'currency', r.currency, 'account_ref', r.external_id,
      'payer', '+' || r.phone, 'date', to_char(current_date, 'YYYY-MM-DD')), r.invoice_id, 'payment');
    RETURN res;
  ELSIF v_status IN ('FAILED', 'REJECTED', 'TIMEOUT', 'EXPIRED') THEN
    UPDATE accounting.momo_requests SET status = 'failed', reason = left(coalesce(nullif(p_data->>'reason', ''), initcap(v_status)), 300), updated_at = now() WHERE id = r.id;
    RETURN jsonb_build_object('outcome', 'failed');
  END IF;
  RETURN jsonb_build_object('outcome', 'pending');
END;
$$;

-- ---------------------------------------------------------------- grants
DO $grants$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'accounting.mm_norm(text)', 'accounting.mm_acting_user(uuid,uuid)', 'accounting.mm_secrets(accounting.mobile_money_connections)',
    'accounting.mm_public(accounting.mobile_money_connections,boolean)', 'accounting.mm_record_core(accounting.mobile_money_connections,jsonb,uuid)',
    'accounting.mm_record(accounting.mobile_money_connections,jsonb,uuid,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['accounting.mm_overview(uuid)', 'accounting.mm_remove(uuid,uuid)', 'accounting.mm_set_options(uuid,uuid,boolean,boolean)',
    'accounting.mm_srv_save(text,uuid,jsonb,jsonb)', 'accounting.mm_srv_context(text,uuid,uuid)', 'accounting.mm_srv_registered(text,uuid,uuid,text)',
    'accounting.mm_srv_test_payment(text,uuid,uuid,jsonb)', 'accounting.mm_srv_momo_request(text,uuid,uuid,uuid,text,numeric)',
    'accounting.mm_srv_momo_sent(text,uuid,uuid,text)', 'accounting.mm_srv_momo_waiting(text,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  -- Callbacks arrive with no one signed in; the server key is the gate
  FOREACH f IN ARRAY ARRAY['accounting.mm_srv_hook(text,text)', 'accounting.mm_srv_validate(text,text,jsonb)',
    'accounting.mm_srv_record(text,text,jsonb)', 'accounting.mm_srv_momo_result(text,text,uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon, authenticated', f);
  END LOOP;
END;
$grants$;
