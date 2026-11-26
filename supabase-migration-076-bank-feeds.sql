-- Run after supabase-migration-075.
-- Live bank feeds through Lean (Saudi Arabia and the Gulf, under SAMA open banking).
--
-- * Get-ly holds one Lean app for the whole platform; its keys live only on the server. Each company
--   gets its own Lean customer. Bank logins never touch Get-ly: the person signs in on Lean's screen.
-- * A connected bank (a Lean "entity") can have several accounts. Each one is linked to one cash
--   account in the chart, chosen by an owner or admin, and only linked accounts are synced.
-- * Synced transactions land in accounting.bank_lines with the fingerprint "lean:<transaction id>",
--   so a sync can be repeated or overlap safely and two identical payments on one day both arrive.
--   From there the usual matching, rules and AI suggestions apply.

CREATE TABLE accounting.feed_customers (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('lean')),
  customer_id TEXT NOT NULL CHECK (length(customer_id) BETWEEN 1 AND 100),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, provider)
);

CREATE TABLE accounting.bank_feeds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('lean')),
  entity_id TEXT NOT NULL CHECK (length(entity_id) BETWEEN 1 AND 100),
  external_account_id TEXT NOT NULL CHECK (length(external_account_id) BETWEEN 1 AND 100),
  bank_name TEXT CHECK (length(bank_name) <= 120),
  account_name TEXT CHECK (length(account_name) <= 120),
  account_hint TEXT CHECK (length(account_hint) <= 20),
  currency TEXT CHECK (length(currency) <= 3),
  account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'connected' CHECK (status IN ('connected', 'reconnect', 'removed')),
  last_sync_at TIMESTAMPTZ,
  synced_through DATE,
  last_result JSONB,
  last_error TEXT CHECK (length(last_error) <= 300),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, provider, external_account_id)
);
CREATE INDEX idx_bank_feeds_tenant ON accounting.bank_feeds (tenant_id);

ALTER TABLE accounting.feed_customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.bank_feeds ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.bank_feeds FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.bank_feeds TO authenticated;

CREATE FUNCTION accounting.feed_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT; result JSON;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT json_build_object(
    'role', r,
    'customer_id', (SELECT customer_id FROM accounting.feed_customers WHERE tenant_id = p_tenant AND provider = 'lean'),
    'feeds', coalesce((SELECT json_agg(json_build_object('id', f.id, 'entity_id', f.entity_id, 'external_account_id', f.external_account_id,
        'bank_name', f.bank_name, 'account_name', f.account_name, 'account_hint', f.account_hint, 'currency', f.currency,
        'account_id', f.account_id, 'account_label', a.code || ' ' || a.name, 'status', f.status, 'last_sync_at', f.last_sync_at,
        'synced_through', f.synced_through, 'last_result', f.last_result, 'last_error', f.last_error) ORDER BY f.bank_name, f.account_name)
      FROM accounting.bank_feeds f LEFT JOIN accounting.accounts a ON a.id = f.account_id
      WHERE f.tenant_id = p_tenant AND f.status <> 'removed'), '[]'::json),
    'cash_accounts', coalesce((SELECT json_agg(json_build_object('id', id, 'label', code || ' ' || name) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION accounting.set_feed_customer(p_tenant UUID, p_customer TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.feed_customers (tenant_id, provider, customer_id) VALUES (p_tenant, 'lean', btrim(p_customer))
  ON CONFLICT (tenant_id, provider) DO NOTHING;
END;
$$;

-- Accounts of a newly connected bank: [{external_account_id, account_name, account_hint, currency}]
CREATE FUNCTION accounting.save_feed_accounts(p_tenant UUID, p_entity TEXT, p_bank TEXT, p_accounts JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.bank_feeds (tenant_id, provider, entity_id, external_account_id, bank_name, account_name, account_hint, currency, created_by)
  SELECT p_tenant, 'lean', left(p_entity, 100), left(a->>'external_account_id', 100), left(p_bank, 120),
    left(a->>'account_name', 120), left(a->>'account_hint', 20), left(upper(a->>'currency'), 3), auth.uid()
  FROM jsonb_array_elements(coalesce(p_accounts, '[]'::jsonb)) a
  WHERE length(coalesce(a->>'external_account_id', '')) > 0
  ON CONFLICT (tenant_id, provider, external_account_id) DO UPDATE SET
    entity_id = EXCLUDED.entity_id, bank_name = EXCLUDED.bank_name, account_name = EXCLUDED.account_name,
    account_hint = EXCLUDED.account_hint, currency = EXCLUDED.currency, status = 'connected', last_error = NULL;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

CREATE FUNCTION accounting.link_feed_account(p_tenant UUID, p_feed UUID, p_account UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_account IS NOT NULL THEN
    PERFORM accounting.require_bank_account(p_tenant, p_account);
    IF EXISTS (SELECT 1 FROM accounting.bank_feeds WHERE tenant_id = p_tenant AND account_id = p_account AND id <> p_feed AND status <> 'removed') THEN
      RAISE EXCEPTION 'That account already receives another bank feed';
    END IF;
  END IF;
  UPDATE accounting.bank_feeds SET account_id = p_account WHERE id = p_feed AND tenant_id = p_tenant AND status <> 'removed';
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
END;
$$;

CREATE FUNCTION accounting.remove_feed(p_tenant UUID, p_feed UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.bank_feeds SET status = 'removed', account_id = NULL WHERE id = p_feed AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
END;
$$;

-- What the sync route reads: linked feeds and where each sync should start
CREATE FUNCTION accounting.feeds_to_sync(p_tenant UUID, p_feed UUID DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT coalesce(json_agg(json_build_object('id', id, 'entity_id', entity_id, 'external_account_id', external_account_id,
      'account_id', account_id, 'bank_name', bank_name, 'account_name', account_name,
      -- A few days of overlap catch late-booked lines; repeats are skipped by fingerprint
      'from', coalesce(synced_through - 5, current_date - 90))), '[]'::json) INTO result
  FROM accounting.bank_feeds
  WHERE tenant_id = p_tenant AND status = 'connected' AND account_id IS NOT NULL AND (p_feed IS NULL OR id = p_feed);
  RETURN result;
END;
$$;

-- One sync's booked lines: [{id, line_date, description, amount}], or an error to show on the feed
CREATE FUNCTION accounting.import_feed_lines(p_tenant UUID, p_feed UUID, p_lines JSONB, p_through DATE, p_error TEXT DEFAULT NULL, p_reconnect BOOLEAN DEFAULT false)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE f accounting.bank_feeds; added INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO f FROM accounting.bank_feeds WHERE id = p_feed AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR f.account_id IS NULL THEN RAISE EXCEPTION 'Bank feed not found'; END IF;
  IF p_error IS NULL THEN
    WITH ins AS (
      INSERT INTO accounting.bank_lines (tenant_id, account_id, line_date, description, amount, fingerprint)
      SELECT p_tenant, f.account_id, (l->>'line_date')::date, left(btrim(l->>'description'), 500), round((l->>'amount')::numeric, 2),
        'lean:' || (l->>'id')
      FROM jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) l
      WHERE (l->>'line_date') ~ '^\d{4}-\d{2}-\d{2}$' AND length(btrim(coalesce(l->>'description', ''))) > 0
        AND (l->>'amount') ~ '^-?\d+(\.\d+)?$' AND (l->>'amount')::numeric <> 0 AND length(coalesce(l->>'id', '')) BETWEEN 1 AND 200
      ON CONFLICT (tenant_id, account_id, fingerprint) DO NOTHING
      RETURNING 1)
    SELECT count(*) INTO added FROM ins;
    UPDATE accounting.bank_feeds SET last_sync_at = now(), last_error = NULL,
      synced_through = greatest(coalesce(synced_through, p_through), p_through),
      last_result = jsonb_build_object('received', jsonb_array_length(coalesce(p_lines, '[]'::jsonb)), 'added', added)
    WHERE id = p_feed;
  ELSE
    UPDATE accounting.bank_feeds SET last_sync_at = now(), last_error = left(p_error, 300),
      status = CASE WHEN p_reconnect THEN 'reconnect' ELSE status END
    WHERE id = p_feed;
  END IF;
  RETURN added;
END;
$$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['feed_overview(UUID)', 'set_feed_customer(UUID, TEXT)', 'save_feed_accounts(UUID, TEXT, TEXT, JSONB)',
    'link_feed_account(UUID, UUID, UUID)', 'remove_feed(UUID, UUID)', 'feeds_to_sync(UUID, UUID)',
    'import_feed_lines(UUID, UUID, JSONB, DATE, TEXT, BOOLEAN)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM public, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
