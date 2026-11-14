-- 381: Media pack, the rest.
--   Royalties: sales pulled from shop orders and invoice lines, tiered (escalating) rates, reserves against returns,
--   statements in the payee's currency, an author portal link and statement emails (sent through the CRM email sender).
--   Production costs posted to the books from the budget screen. Rights availability search with holdbacks.
--   Ad traffic log (proof of play) by hand, CSV or webhook from an ad server or playout system, and make-goods.
--   Residuals and guild payments.
-- Additive. Tables reached only through the functions; webhook and portal functions live in the marketing schema
-- (the one the public API routes and pages call) and check their own token.

-- =====================================================================================
-- Columns and tables
-- =====================================================================================
ALTER TABLE projects.media_royalty_contracts
  ADD COLUMN IF NOT EXISTS item_id uuid REFERENCES inventory.items(id),
  ADD COLUMN IF NOT EXISTS match_text text,
  ADD COLUMN IF NOT EXISTS currency text,
  ADD COLUMN IF NOT EXISTS tiers jsonb,
  ADD COLUMN IF NOT EXISTS reserve_pct numeric(5,2) NOT NULL DEFAULT 0 CHECK (reserve_pct >= 0 AND reserve_pct <= 100),
  ADD COLUMN IF NOT EXISTS reserve_release_months int NOT NULL DEFAULT 6 CHECK (reserve_release_months >= 0),
  ADD COLUMN IF NOT EXISTS portal_token text UNIQUE,
  ADD COLUMN IF NOT EXISTS contact_id uuid;
ALTER TABLE projects.media_royalty_sales
  ADD COLUMN IF NOT EXISTS source text NOT NULL DEFAULT 'manual',
  ADD COLUMN IF NOT EXISTS source_ref text;
CREATE UNIQUE INDEX IF NOT EXISTS media_royalty_sales_source ON projects.media_royalty_sales (contract_id, source, source_ref) WHERE source_ref IS NOT NULL;
ALTER TABLE projects.media_royalty_statements
  ADD COLUMN IF NOT EXISTS currency text,
  ADD COLUMN IF NOT EXISTS fx_rate numeric(18,8) NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS payable_fx numeric(14,2),
  ADD COLUMN IF NOT EXISTS reserve_held numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS reserve_released numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS reserve_released_by uuid,
  ADD COLUMN IF NOT EXISTS emailed_at timestamptz;

ALTER TABLE projects.media_costs
  ADD COLUMN IF NOT EXISTS expense_account uuid REFERENCES accounting.accounts(id),
  ADD COLUMN IF NOT EXISTS credit_account uuid REFERENCES accounting.accounts(id),
  ADD COLUMN IF NOT EXISTS entry_id uuid;

ALTER TABLE projects.media_rights
  ADD COLUMN IF NOT EXISTS holdback_media text,
  ADD COLUMN IF NOT EXISTS holdback_territory text,
  ADD COLUMN IF NOT EXISTS holdback_until date;

ALTER TABLE projects.media_io_lines ADD COLUMN IF NOT EXISTS makegood_of uuid REFERENCES projects.media_io_lines(id);

CREATE TABLE IF NOT EXISTS projects.media_ad_connections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'other' CHECK (kind IN ('ad_server', 'broadcast', 'other')),
  token text NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(24), 'hex'),
  is_active boolean NOT NULL DEFAULT true,
  last_at timestamptz,
  received int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS projects.media_ad_airings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  io_line_id uuid NOT NULL REFERENCES projects.media_io_lines(id) ON DELETE CASCADE,
  aired_at timestamptz,
  status text NOT NULL DEFAULT 'aired' CHECK (status IN ('aired', 'missed')),
  spots int NOT NULL DEFAULT 1 CHECK (spots > 0),
  impressions bigint,
  proof text,
  source text NOT NULL DEFAULT 'manual',
  connection_id uuid REFERENCES projects.media_ad_connections(id) ON DELETE SET NULL,
  external_ref text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS media_ad_airings_ref ON projects.media_ad_airings (tenant_id, source, external_ref) WHERE external_ref IS NOT NULL;
CREATE INDEX IF NOT EXISTS media_ad_airings_line ON projects.media_ad_airings (io_line_id);

CREATE TABLE IF NOT EXISTS projects.media_residual_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  guild text NOT NULL,
  payee text NOT NULL,
  pct numeric(7,3) NOT NULL CHECK (pct > 0 AND pct <= 100),
  basis text NOT NULL DEFAULT 'licence_fees' CHECK (basis IN ('licence_fees', 'manual')),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.media_residual_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_id uuid NOT NULL REFERENCES projects.media_residual_rules(id),
  period_start date NOT NULL, period_end date NOT NULL,
  base_amount numeric(14,2) NOT NULL,
  amount numeric(14,2) NOT NULL,
  entry_id uuid, paid_entry_id uuid, paid_at date,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (period_end >= period_start)
);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['projects.media_ad_connections','projects.media_ad_airings','projects.media_residual_rules','projects.media_residual_runs'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_members_read ON %s', t);
    EXECUTE format('CREATE POLICY tenant_members_read ON %s FOR SELECT TO authenticated USING (projects.is_member(tenant_id))', t);
  END LOOP;
END $$;

-- =====================================================================================
-- Royalties: contract terms, automatic sales, tiers, reserves, currency
-- =====================================================================================
CREATE OR REPLACE FUNCTION projects.media_royalty_terms_save(p_tenant uuid, p_contract uuid, p_data jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE item uuid := nullif(p_data->>'item_id', '')::uuid; cur text := upper(nullif(btrim(p_data->>'currency'), '')); v_tiers jsonb := p_data->'tiers';
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.media_royalty_contracts WHERE id = p_contract AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF item IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Product not found'; END IF;
  IF cur IS NOT NULL AND cur !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use a three-letter currency code, like USD or EUR'; END IF;
  IF v_tiers IS NOT NULL AND jsonb_typeof(v_tiers) = 'array' AND jsonb_array_length(v_tiers) > 0 THEN
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_tiers) t WHERE (t->>'from_units') IS NULL OR (t->>'rate_pct') IS NULL
        OR (t->>'from_units')::numeric < 0 OR (t->>'rate_pct')::numeric < 0 OR (t->>'rate_pct')::numeric > 100) THEN
      RAISE EXCEPTION 'Each rate step needs the copies it starts at and a rate between 0 and 100';
    END IF;
    SELECT jsonb_agg(jsonb_build_object('from_units', (t->>'from_units')::numeric, 'rate_pct', (t->>'rate_pct')::numeric) ORDER BY (t->>'from_units')::numeric)
      INTO v_tiers FROM jsonb_array_elements(v_tiers) t;
    IF (v_tiers->0->>'from_units')::numeric <> 0 THEN RAISE EXCEPTION 'The first rate step must start at 0 copies'; END IF;
  ELSE
    v_tiers := NULL;
  END IF;
  UPDATE projects.media_royalty_contracts SET item_id = item, match_text = nullif(btrim(p_data->>'match_text'), ''), currency = cur, tiers = v_tiers,
    reserve_pct = coalesce(nullif(p_data->>'reserve_pct', '')::numeric, 0),
    reserve_release_months = coalesce(nullif(p_data->>'reserve_release_months', '')::int, 6)
  WHERE id = p_contract;
END $$;

-- Pull sales for every active contract linked to a product or a line description:
-- paid shop orders (less returns) and issued invoices. Each source line is added once.
CREATE OR REPLACE FUNCTION projects.media_royalty_pull(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c record; shop int := 0; inv int := 0; n int;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  FOR c IN SELECT * FROM projects.media_royalty_contracts WHERE tenant_id = p_tenant AND active AND (item_id IS NOT NULL OR match_text IS NOT NULL) LOOP
    INSERT INTO projects.media_royalty_sales (tenant_id, contract_id, sale_date, channel, units, net_revenue, source, source_ref, created_by)
      SELECT p_tenant, c.id, coalesce(o.paid_at, o.created_at)::date, 'Shop ' || o.channel, l.quantity - coalesce(l.returned, 0),
        round(coalesce(l.net, 0) * (l.quantity - coalesce(l.returned, 0)) / nullif(l.quantity, 0), 2), 'shop', l.id::text, auth.uid()
      FROM commerce.order_lines l JOIN commerce.orders o ON o.id = l.order_id
      WHERE l.tenant_id = p_tenant AND o.status IN ('paid', 'packed', 'shipped', 'refunded') AND l.quantity > 0
        AND coalesce(o.paid_at, o.created_at)::date BETWEEN p_from AND p_to
        AND ((c.item_id IS NOT NULL AND l.item_id = c.item_id) OR (c.match_text IS NOT NULL AND l.name ILIKE '%' || c.match_text || '%'))
    ON CONFLICT (contract_id, source, source_ref) WHERE source_ref IS NOT NULL DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT; shop := shop + n;
    INSERT INTO projects.media_royalty_sales (tenant_id, contract_id, sale_date, channel, units, net_revenue, source, source_ref, created_by)
      SELECT p_tenant, c.id, i.invoice_date, 'Invoice ' || i.invoice_number, coalesce((li->>'quantity')::numeric, 1),
        round(coalesce((li->>'quantity')::numeric, 1) * coalesce((li->>'unit_price')::numeric, 0) * coalesce(i.exchange_rate, 1), 2),
        'invoice', i.id::text || ':' || li_no, auth.uid()
      FROM accounting.invoices i, jsonb_array_elements(coalesce(i.line_items, '[]')) WITH ORDINALITY AS x(li, li_no)
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date BETWEEN p_from AND p_to
        AND ((c.item_id IS NOT NULL AND nullif(li->>'item_id', '')::uuid = c.item_id) OR (c.match_text IS NOT NULL AND li->>'description' ILIKE '%' || c.match_text || '%'))
    ON CONFLICT (contract_id, source, source_ref) WHERE source_ref IS NOT NULL DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT; inv := inv + n;
  END LOOP;
  RETURN jsonb_build_object('shop_lines', shop, 'invoice_lines', inv);
END $$;

-- Rate on base currency, units of contract currency per 1 base: we store base per 1 foreign (as invoices do)
CREATE OR REPLACE FUNCTION projects.media_fx(p_tenant uuid, p_currency text, p_date date) RETURNS numeric
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r numeric;
BEGIN
  IF p_currency IS NULL OR p_currency = accounting.base_currency(p_tenant) THEN RETURN 1; END IF;
  SELECT rate INTO r FROM accounting.exchange_rates WHERE tenant_id = p_tenant AND currency = p_currency AND rate_date <= p_date ORDER BY rate_date DESC LIMIT 1;
  IF r IS NULL OR r <= 0 THEN RAISE EXCEPTION 'Add an exchange rate for % on or before % (Accounting, Currencies)', p_currency, to_char(p_date, 'DD Mon YYYY'); END IF;
  RETURN r;
END $$;

CREATE OR REPLACE FUNCTION projects.media_royalty_preview(p_tenant uuid, p_contract uuid, p_through date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c projects.media_royalty_contracts; u numeric; rev numeric; earned numeric := 0; unrec numeric; rec numeric; first date;
  prior numeric; t jsonb; nxt numeric; lo numeric; hi numeric; band numeric; steps jsonb := '[]'; i int; held numeric; released numeric; net_due numeric;
  fx numeric; base_cur text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM projects.media_royalty_contracts WHERE id = p_contract AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  SELECT coalesce(sum(units), 0), coalesce(sum(net_revenue), 0), min(sale_date) INTO u, rev, first
    FROM projects.media_royalty_sales WHERE contract_id = c.id AND statement_id IS NULL AND sale_date <= p_through;
  IF c.tiers IS NOT NULL AND jsonb_array_length(c.tiers) > 0 AND u > 0 THEN
    -- Escalating: each step's rate applies to the copies sold while the lifetime total is in that step
    SELECT coalesce(sum(units), 0) INTO prior FROM projects.media_royalty_statements WHERE contract_id = c.id;
    FOR i IN 0 .. jsonb_array_length(c.tiers) - 1 LOOP
      t := c.tiers->i;
      nxt := CASE WHEN i < jsonb_array_length(c.tiers) - 1 THEN (c.tiers->(i + 1)->>'from_units')::numeric END;
      lo := greatest(prior, (t->>'from_units')::numeric);
      hi := least(prior + u, coalesce(nxt, prior + u));
      band := greatest(hi - lo, 0);
      IF band > 0 THEN
        earned := earned + rev * band / u * (t->>'rate_pct')::numeric / 100;
        steps := steps || jsonb_build_object('from_units', t->>'from_units', 'rate_pct', t->>'rate_pct', 'units', band);
      END IF;
    END LOOP;
    earned := round(earned + u * c.per_unit, 2);
  ELSE
    earned := round(rev * c.rate_pct / 100 + u * c.per_unit, 2);
  END IF;
  held := CASE WHEN earned > 0 THEN round(earned * c.reserve_pct / 100, 2) ELSE 0 END;
  SELECT coalesce(sum(reserve_held), 0) INTO released FROM projects.media_royalty_statements
    WHERE contract_id = c.id AND reserve_held > 0 AND reserve_released_by IS NULL
      AND period_end <= (p_through - make_interval(months => c.reserve_release_months))::date;
  net_due := earned - held + released;
  unrec := greatest(c.advance - coalesce((SELECT sum(recouped) FROM projects.media_royalty_statements WHERE contract_id = c.id), 0), 0);
  rec := least(greatest(net_due, 0), unrec);
  base_cur := accounting.base_currency(p_tenant);
  fx := projects.media_fx(p_tenant, coalesce(c.currency, base_cur), p_through);
  RETURN jsonb_build_object('contract_id', c.id, 'payee', c.payee, 'title', c.title, 'period_start', first, 'period_end', p_through,
    'units', u, 'net_revenue', rev, 'rate_pct', c.rate_pct, 'per_unit', c.per_unit, 'tiers', steps, 'earned', earned,
    'reserve_held', held, 'reserve_released', released,
    'advance_left', unrec, 'recouped', rec, 'payable', net_due - rec,
    'base_currency', base_cur, 'currency', coalesce(c.currency, base_cur), 'fx_rate', fx, 'payable_fx', round((net_due - rec) / fx, 2));
END $$;

CREATE OR REPLACE FUNCTION projects.media_royalty_post(p_tenant uuid, p_contract uuid, p_through date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pv jsonb; st uuid; entry uuid; exp_acc uuid; pay_acc uuid; conf projects.media_settings; c projects.media_royalty_contracts;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM projects.media_royalty_contracts WHERE id = p_contract AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  pv := projects.media_royalty_preview(p_tenant, p_contract, p_through);
  IF (pv->>'units')::numeric = 0 AND (pv->>'net_revenue')::numeric = 0 AND (pv->>'reserve_released')::numeric = 0 THEN RAISE EXCEPTION 'There are no new sales up to that date'; END IF;
  SELECT * INTO conf FROM projects.media_settings WHERE tenant_id = p_tenant;
  exp_acc := coalesce(conf.royalty_expense_account, accounting.account_by_code(p_tenant, '5000'));
  pay_acc := coalesce(conf.royalty_payable_account, accounting.account_by_code(p_tenant, '2550'));
  IF exp_acc IS NULL OR pay_acc IS NULL THEN RAISE EXCEPTION 'Choose the royalty accounts in royalty settings first'; END IF;
  INSERT INTO projects.media_royalty_statements (tenant_id, contract_id, period_start, period_end, units, net_revenue, earned, recouped, payable,
      currency, fx_rate, payable_fx, reserve_held, reserve_released, created_by)
  VALUES (p_tenant, p_contract, coalesce((pv->>'period_start')::date, p_through), p_through, (pv->>'units')::numeric, (pv->>'net_revenue')::numeric,
    (pv->>'earned')::numeric, (pv->>'recouped')::numeric, (pv->>'payable')::numeric,
    pv->>'currency', (pv->>'fx_rate')::numeric, (pv->>'payable_fx')::numeric, (pv->>'reserve_held')::numeric, (pv->>'reserve_released')::numeric, auth.uid())
  RETURNING id INTO st;
  UPDATE projects.media_royalty_sales SET statement_id = st WHERE contract_id = p_contract AND statement_id IS NULL AND sale_date <= p_through;
  UPDATE projects.media_royalty_statements SET reserve_released_by = st
    WHERE contract_id = p_contract AND id <> st AND reserve_held > 0 AND reserve_released_by IS NULL
      AND period_end <= (p_through - make_interval(months => c.reserve_release_months))::date;
  IF (pv->>'payable')::numeric > 0 THEN
    entry := accounting.insert_entry(p_tenant, p_through, format('Royalties %s, %s, to %s', pv->>'payee', pv->>'title', to_char(p_through, 'DD Mon YYYY')),
      'accrual', st, NULL, jsonb_build_array(
        jsonb_build_object('account_id', exp_acc, 'debit', (pv->>'payable')::numeric, 'credit', 0),
        jsonb_build_object('account_id', pay_acc, 'debit', 0, 'credit', (pv->>'payable')::numeric)));
    UPDATE projects.media_royalty_statements SET entry_id = entry, payable_account = pay_acc WHERE id = st;
  END IF;
  RETURN pv || jsonb_build_object('statement_id', st, 'entry_id', entry);
END $$;

-- Author portal link (a long random key); a new link replaces the old one
CREATE OR REPLACE FUNCTION projects.media_royalty_portal_link(p_tenant uuid, p_contract uuid, p_new boolean DEFAULT false) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tok text;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT portal_token INTO tok FROM projects.media_royalty_contracts WHERE id = p_contract AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  IF tok IS NULL OR p_new THEN
    tok := encode(extensions.gen_random_bytes(32), 'hex');
    UPDATE projects.media_royalty_contracts SET portal_token = tok WHERE id = p_contract;
  END IF;
  RETURN tok;
END $$;

-- Ready a statement email: makes sure the payee is a CRM contact (the CRM sender only mails saved contacts)
-- and returns the subject and message. The screen sends it through the CRM email sender, then marks it emailed.
CREATE OR REPLACE FUNCTION projects.media_statement_email(p_tenant uuid, p_statement uuid, p_portal_url text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE st projects.media_royalty_statements; c projects.media_royalty_contracts; contact uuid; company text; body text;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO st FROM projects.media_royalty_statements WHERE id = p_statement AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Statement not found'; END IF;
  SELECT * INTO c FROM projects.media_royalty_contracts WHERE id = st.contract_id;
  IF c.payee_email IS NULL THEN RAISE EXCEPTION 'Add the author''s email on the contract first'; END IF;
  SELECT id INTO contact FROM crm.contacts WHERE tenant_id = p_tenant AND lower(email) = lower(c.payee_email) ORDER BY created_at LIMIT 1;
  IF contact IS NULL THEN
    INSERT INTO crm.contacts (tenant_id, name, email, source) VALUES (p_tenant, c.payee, lower(c.payee_email), 'royalties') RETURNING id INTO contact;
  END IF;
  UPDATE projects.media_royalty_contracts SET contact_id = contact WHERE id = c.id;
  SELECT name INTO company FROM public.tenants WHERE id = p_tenant;
  body := format(E'Dear %s,\n\nHere is your royalty statement for %s, %s to %s.\n\nCopies sold: %s\nNet receipts: %s %s\nRoyalty earned: %s %s\nHeld against returns: %s %s\nReleased from earlier reserves: %s %s\nSet against your advance: %s %s\nAmount due to you: %s %s%s\n%s\nKind regards,\n%s',
    c.payee, c.title, to_char(st.period_start, 'DD Mon YYYY'), to_char(st.period_end, 'DD Mon YYYY'),
    st.units, accounting.base_currency(p_tenant), st.net_revenue, accounting.base_currency(p_tenant), st.earned,
    accounting.base_currency(p_tenant), st.reserve_held, accounting.base_currency(p_tenant), st.reserve_released,
    accounting.base_currency(p_tenant), st.recouped, accounting.base_currency(p_tenant), st.payable,
    CASE WHEN coalesce(st.currency, accounting.base_currency(p_tenant)) <> accounting.base_currency(p_tenant)
      THEN format(' (%s %s at %s)', st.currency, st.payable_fx, st.fx_rate) ELSE '' END,
    CASE WHEN nullif(btrim(p_portal_url), '') IS NOT NULL THEN E'\nSee all your statements any time: ' || btrim(p_portal_url) || E'\n' ELSE '' END,
    company);
  RETURN jsonb_build_object('contact_id', contact, 'to', lower(c.payee_email), 'subject', format('Royalty statement: %s to %s', c.title, to_char(st.period_end, 'DD Mon YYYY')), 'body', body);
END $$;

CREATE OR REPLACE FUNCTION projects.media_statement_emailed(p_tenant uuid, p_statement uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  UPDATE projects.media_royalty_statements SET emailed_at = now() WHERE id = p_statement AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Statement not found'; END IF;
END $$;

-- Public: what the author sees from their link
CREATE OR REPLACE FUNCTION marketing.media_author_portal(p_token text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c projects.media_royalty_contracts;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link is not available'; END IF;
  SELECT * INTO c FROM projects.media_royalty_contracts WHERE portal_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link is not available'; END IF;
  RETURN jsonb_build_object('company', (SELECT name FROM public.tenants WHERE id = c.tenant_id), 'payee', c.payee, 'title', c.title,
    'base_currency', accounting.base_currency(c.tenant_id), 'currency', coalesce(c.currency, accounting.base_currency(c.tenant_id)),
    'rate_pct', c.rate_pct, 'per_unit', c.per_unit, 'tiers', c.tiers, 'reserve_pct', c.reserve_pct,
    'advance', c.advance, 'recouped', coalesce((SELECT sum(recouped) FROM projects.media_royalty_statements WHERE contract_id = c.id), 0),
    'statements', coalesce((SELECT jsonb_agg(jsonb_build_object('period_start', period_start, 'period_end', period_end, 'units', units, 'net_revenue', net_revenue,
        'earned', earned, 'reserve_held', reserve_held, 'reserve_released', reserve_released, 'recouped', recouped, 'payable', payable,
        'currency', currency, 'payable_fx', payable_fx, 'paid_at', paid_at) ORDER BY period_end DESC)
      FROM projects.media_royalty_statements WHERE contract_id = c.id), '[]'),
    'unbilled', jsonb_build_object('units', coalesce((SELECT sum(units) FROM projects.media_royalty_sales WHERE contract_id = c.id AND statement_id IS NULL), 0),
      'net_revenue', coalesce((SELECT sum(net_revenue) FROM projects.media_royalty_sales WHERE contract_id = c.id AND statement_id IS NULL), 0)),
    'by_month', coalesce((SELECT jsonb_agg(jsonb_build_object('month', m, 'units', un, 'net_revenue', nr) ORDER BY m DESC) FROM (
        SELECT to_char(date_trunc('month', sale_date), 'YYYY-MM') m, sum(units) un, sum(net_revenue) nr FROM projects.media_royalty_sales
        WHERE contract_id = c.id AND sale_date >= current_date - 730 GROUP BY 1) s), '[]'));
END $$;

-- Extra royalty data for the screen
CREATE OR REPLACE FUNCTION projects.media_royalty_extras(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'contracts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'payee', c.payee, 'title', c.title, 'payee_email', c.payee_email, 'item_id', c.item_id,
        'item_name', (SELECT name FROM inventory.items WHERE id = c.item_id), 'match_text', c.match_text, 'currency', c.currency, 'tiers', c.tiers,
        'reserve_pct', c.reserve_pct, 'reserve_release_months', c.reserve_release_months, 'has_portal', c.portal_token IS NOT NULL,
        'reserve_open', coalesce((SELECT sum(reserve_held) FROM projects.media_royalty_statements s WHERE s.contract_id = c.id AND s.reserve_released_by IS NULL), 0)) ORDER BY c.payee)
      FROM projects.media_royalty_contracts c WHERE c.tenant_id = p_tenant), '[]'),
    'statements', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'currency', s.currency, 'fx_rate', s.fx_rate, 'payable_fx', s.payable_fx,
        'reserve_held', s.reserve_held, 'reserve_released', s.reserve_released, 'emailed_at', s.emailed_at))
      FROM projects.media_royalty_statements s WHERE s.tenant_id = p_tenant), '[]'),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM (SELECT id, name FROM inventory.items WHERE tenant_id = p_tenant ORDER BY name LIMIT 1000) i), '[]'),
    'base_currency', accounting.base_currency(p_tenant));
END $$;

-- =====================================================================================
-- Production costs to the books
-- =====================================================================================
CREATE OR REPLACE FUNCTION projects.media_cost_post(p_tenant uuid, p_cost uuid, p_expense uuid, p_credit uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c projects.media_costs; entry uuid; pname text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM projects.media_costs WHERE id = p_cost AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cost not found'; END IF;
  IF c.entry_id IS NOT NULL THEN RAISE EXCEPTION 'This cost is already in the books'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_expense AND tenant_id = p_tenant AND type IN ('expense', 'asset') AND is_active) THEN
    RAISE EXCEPTION 'Choose the cost account (an expense, or an asset if you capitalise production costs)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_credit AND tenant_id = p_tenant AND (type = 'liability' OR is_cash) AND is_active) THEN
    RAISE EXCEPTION 'Choose where it was paid from (a bank or cash account) or a supplier payable account';
  END IF;
  SELECT name INTO pname FROM projects.projects WHERE id = c.project_id;
  entry := accounting.insert_entry(p_tenant, c.cost_date, left(format('%s, %s%s%s', pname, c.department, coalesce(', ' || c.supplier, ''), coalesce(': ' || c.memo, '')), 500),
    'expense', c.id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', p_expense, 'debit', c.amount, 'credit', 0),
      jsonb_build_object('account_id', p_credit, 'debit', 0, 'credit', c.amount)));
  UPDATE projects.media_costs SET entry_id = entry, expense_account = p_expense, credit_account = p_credit WHERE id = c.id;
  RETURN entry;
END $$;

-- Removing a cost that is already in the books is refused (reverse the journal first)
CREATE OR REPLACE FUNCTION projects.media_cost_remove(p_tenant uuid, p_cost uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF EXISTS (SELECT 1 FROM projects.media_costs WHERE id = p_cost AND tenant_id = p_tenant AND entry_id IS NOT NULL) THEN
    RAISE EXCEPTION 'This cost is in the books. Reverse its journal entry in Accounting instead.';
  END IF;
  DELETE FROM projects.media_costs WHERE id = p_cost AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cost not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION projects.media_cost_postings(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'costs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'project', p.name, 'department', c.department, 'cost_date', c.cost_date, 'amount', c.amount,
        'supplier', c.supplier, 'memo', c.memo, 'entry_id', c.entry_id,
        'entry_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = c.entry_id)) ORDER BY c.entry_id IS NOT NULL, c.cost_date DESC)
      FROM projects.media_costs c JOIN projects.projects p ON p.id = c.project_id WHERE c.tenant_id = p_tenant), '[]'),
    'expense_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', code || ' ' || name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND type IN ('expense', 'asset') AND NOT is_cash), '[]'),
    'credit_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', code || ' ' || name) ORDER BY is_cash DESC, code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND (type = 'liability' OR is_cash)), '[]'));
END $$;

-- =====================================================================================
-- Rights availability
-- =====================================================================================
CREATE OR REPLACE FUNCTION projects.media_right_holdback(p_tenant uuid, p_id uuid, p_media text, p_territory text, p_until date) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  UPDATE projects.media_rights SET holdback_media = nullif(btrim(p_media), ''), holdback_territory = nullif(btrim(p_territory), ''), holdback_until = p_until
    WHERE id = p_id AND tenant_id = p_tenant AND direction = 'out';
  IF NOT FOUND THEN RAISE EXCEPTION 'Licence not found (holdbacks go on licences you sold)'; END IF;
END $$;

-- Can we license this title in this territory and media for these dates?
CREATE OR REPLACE FUNCTION projects.media_rights_availability(p_tenant uuid, p_title text, p_territory text, p_media text, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE terr text := lower(coalesce(nullif(btrim(p_territory), ''), 'worldwide')); med text := lower(nullif(btrim(p_media), '')); q text := nullif(btrim(p_title), '');
  out jsonb := '[]'; ttl record; held jsonb; blocks jsonb; holds jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL THEN RAISE EXCEPTION 'Enter the start date'; END IF;
  IF p_to IS NOT NULL AND p_to < p_from THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  FOR ttl IN SELECT DISTINCT title FROM projects.media_rights WHERE tenant_id = p_tenant AND (q IS NULL OR title ILIKE '%' || q || '%') ORDER BY title LIMIT 200 LOOP
    SELECT jsonb_agg(jsonb_build_object('id', r.id, 'party', r.party, 'territory', r.territory, 'media', r.media, 'starts_on', r.starts_on, 'ends_on', r.ends_on))
      INTO held FROM projects.media_rights r
      WHERE r.tenant_id = p_tenant AND r.direction = 'in' AND lower(r.title) = lower(ttl.title)
        AND (lower(r.territory) IN (terr, 'worldwide')) AND (r.media IS NULL OR med IS NULL OR lower(r.media) = med)
        AND r.starts_on <= p_from AND (r.ends_on IS NULL OR (p_to IS NOT NULL AND r.ends_on >= p_to));
    SELECT jsonb_agg(jsonb_build_object('id', r.id, 'party', r.party, 'territory', r.territory, 'media', r.media, 'starts_on', r.starts_on, 'ends_on', r.ends_on))
      INTO blocks FROM projects.media_rights r
      WHERE r.tenant_id = p_tenant AND r.direction = 'out' AND r.exclusive AND lower(r.title) = lower(ttl.title)
        AND (lower(r.territory) = terr OR lower(r.territory) = 'worldwide' OR terr = 'worldwide')
        AND (r.media IS NULL OR med IS NULL OR lower(r.media) = med)
        AND r.starts_on <= coalesce(p_to, 'infinity'::date) AND p_from <= coalesce(r.ends_on, 'infinity'::date);
    SELECT jsonb_agg(jsonb_build_object('id', r.id, 'party', r.party, 'holdback_media', r.holdback_media, 'holdback_territory', r.holdback_territory, 'holdback_until', r.holdback_until))
      INTO holds FROM projects.media_rights r
      WHERE r.tenant_id = p_tenant AND r.direction = 'out' AND r.holdback_until IS NOT NULL AND r.holdback_until >= p_from AND lower(r.title) = lower(ttl.title)
        AND (r.holdback_media IS NULL OR med IS NULL OR lower(r.holdback_media) = med)
        AND (r.holdback_territory IS NULL OR lower(r.holdback_territory) IN (terr, 'worldwide') OR terr = 'worldwide');
    out := out || jsonb_build_object('title', ttl.title,
      'status', CASE WHEN held IS NULL THEN 'not_held' WHEN blocks IS NOT NULL THEN 'licensed_exclusively' WHEN holds IS NOT NULL THEN 'held_back' ELSE 'available' END,
      'held_by', coalesce(held, '[]'), 'exclusive_licences', coalesce(blocks, '[]'), 'holdbacks', coalesce(holds, '[]'));
  END LOOP;
  RETURN out;
END $$;

-- =====================================================================================
-- Ad traffic, proof of play and make-goods
-- =====================================================================================
-- Rows: [{io_line_id} or {io_number, slot, run_date}, status aired|missed, aired_at, spots, impressions, proof, external_ref}]
CREATE OR REPLACE FUNCTION projects.media_airings_write(p_tenant uuid, p_rows jsonb, p_source text, p_connection uuid, p_actor uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; line uuid; n int := 0; added int := 0; dup int := 0; skipped jsonb := '[]'; st text;
BEGIN
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'Send at least one airing'; END IF;
  IF jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Send up to 5000 airings at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    n := n + 1; line := NULL;
    BEGIN
      IF nullif(r->>'io_line_id', '') IS NOT NULL THEN
        SELECT l.id INTO line FROM projects.media_io_lines l WHERE l.id = (r->>'io_line_id')::uuid AND l.tenant_id = p_tenant;
      ELSE
        SELECT l.id INTO line FROM projects.media_io_lines l JOIN projects.media_insertion_orders o ON o.id = l.io_id JOIN projects.media_ad_slots s ON s.id = l.slot_id
          WHERE l.tenant_id = p_tenant AND o.number = regexp_replace(coalesce(r->>'io_number', ''), '[^0-9]', '', 'g')::int
            AND lower(s.name) = lower(btrim(r->>'slot')) AND l.run_date = coalesce((r->>'run_date')::date, (r->>'aired_at')::timestamptz::date)
          ORDER BY l.makegood_of NULLS FIRST LIMIT 1;
      END IF;
      st := lower(coalesce(nullif(r->>'status', ''), 'aired'));
      IF st NOT IN ('aired', 'missed') THEN st := CASE WHEN st IN ('played', 'delivered', 'ok', 'ran') THEN 'aired' ELSE 'missed' END; END IF;
      IF line IS NULL THEN
        skipped := skipped || jsonb_build_object('row', n, 'reason', 'No booked spot for that order, slot and date');
        CONTINUE;
      END IF;
      INSERT INTO projects.media_ad_airings (tenant_id, io_line_id, aired_at, status, spots, impressions, proof, source, connection_id, external_ref, created_by)
        VALUES (p_tenant, line, nullif(r->>'aired_at', '')::timestamptz, st, coalesce(nullif(r->>'spots', '')::int, 1), nullif(r->>'impressions', '')::bigint,
          nullif(btrim(r->>'proof'), ''), p_source, p_connection, nullif(btrim(r->>'external_ref'), ''), p_actor)
      ON CONFLICT (tenant_id, source, external_ref) WHERE external_ref IS NOT NULL DO NOTHING;
      IF FOUND THEN added := added + 1; ELSE dup := dup + 1; END IF;
    EXCEPTION WHEN invalid_text_representation OR invalid_datetime_format OR datetime_field_overflow OR numeric_value_out_of_range OR check_violation THEN
      skipped := skipped || jsonb_build_object('row', n, 'reason', 'Check the dates and numbers');
    END;
  END LOOP;
  RETURN jsonb_build_object('rows', n, 'added', added, 'duplicates', dup, 'skipped', skipped);
END $$;

CREATE OR REPLACE FUNCTION projects.media_airings_add(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  RETURN projects.media_airings_write(p_tenant, p_rows, CASE WHEN jsonb_array_length(p_rows) > 1 THEN 'csv' ELSE 'manual' END, NULL, auth.uid());
END $$;

-- Booked vs aired per spot line, with what is still owed as make-goods
CREATE OR REPLACE FUNCTION projects.media_traffic(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'lines', coalesce((SELECT jsonb_agg(x ORDER BY x->>'run_date', x->>'slot') FROM (
      SELECT jsonb_build_object('id', l.id, 'io_id', o.id, 'io_number', o.number, 'campaign', o.campaign, 'customer', (SELECT name FROM accounting.customers WHERE id = o.customer_id),
        'slot', s.name, 'channel', s.channel, 'run_date', l.run_date, 'booked', l.quantity, 'rate', l.rate, 'makegood_of', l.makegood_of,
        'aired', coalesce((SELECT sum(spots) FROM projects.media_ad_airings a WHERE a.io_line_id = l.id AND a.status = 'aired'), 0),
        'missed', coalesce((SELECT sum(spots) FROM projects.media_ad_airings a WHERE a.io_line_id = l.id AND a.status = 'missed'), 0),
        'impressions', (SELECT sum(impressions) FROM projects.media_ad_airings a WHERE a.io_line_id = l.id),
        'made_good', coalesce((SELECT sum(m.quantity) FROM projects.media_io_lines m WHERE m.makegood_of = l.id), 0),
        'proof', (SELECT jsonb_agg(jsonb_build_object('aired_at', a.aired_at, 'status', a.status, 'spots', a.spots, 'proof', a.proof, 'source', a.source) ORDER BY a.aired_at)
          FROM projects.media_ad_airings a WHERE a.io_line_id = l.id)) AS x
      FROM projects.media_io_lines l JOIN projects.media_insertion_orders o ON o.id = l.io_id JOIN projects.media_ad_slots s ON s.id = l.slot_id
      WHERE l.tenant_id = p_tenant AND o.status <> 'cancelled' AND l.run_date BETWEEN p_from AND p_to) q), '[]'),
    'connections', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'kind', c.kind, 'is_active', c.is_active, 'last_at', c.last_at, 'received', c.received,
        'token', CASE WHEN projects.is_manager(p_tenant) THEN c.token END) ORDER BY c.name)
      FROM projects.media_ad_connections c WHERE c.tenant_id = p_tenant), '[]'));
END $$;

-- Book a free replacement spot for missed ones (counts against the slot's capacity that day)
CREATE OR REPLACE FUNCTION projects.media_makegood(p_tenant uuid, p_line uuid, p_run_date date, p_quantity int DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l projects.media_io_lines; s projects.media_ad_slots; owed int; q int; used int; nl uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO l FROM projects.media_io_lines WHERE id = p_line AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Spot not found'; END IF;
  IF EXISTS (SELECT 1 FROM projects.media_insertion_orders WHERE id = l.io_id AND status = 'cancelled') THEN RAISE EXCEPTION 'This order is cancelled'; END IF;
  owed := coalesce((SELECT sum(spots) FROM projects.media_ad_airings WHERE io_line_id = l.id AND status = 'missed'), 0)
        - coalesce((SELECT sum(quantity) FROM projects.media_io_lines WHERE makegood_of = l.id), 0);
  IF owed <= 0 THEN RAISE EXCEPTION 'No missed spots are waiting for a make-good on this line'; END IF;
  q := coalesce(p_quantity, owed);
  IF q < 1 OR q > owed THEN RAISE EXCEPTION 'You can make good between 1 and % spots here', owed; END IF;
  IF p_run_date IS NULL THEN RAISE EXCEPTION 'Choose the date for the make-good'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('media_io:' || p_tenant::text, 0));
  SELECT * INTO s FROM projects.media_ad_slots WHERE id = l.slot_id;
  SELECT coalesce(sum(x.quantity), 0) INTO used FROM projects.media_io_lines x JOIN projects.media_insertion_orders o ON o.id = x.io_id
    WHERE x.slot_id = s.id AND x.run_date = p_run_date AND o.status <> 'cancelled';
  IF used + q > s.capacity_per_day THEN RAISE EXCEPTION '% is full on % (% of % booked)', s.name, to_char(p_run_date, 'DD Mon YYYY'), used, s.capacity_per_day; END IF;
  INSERT INTO projects.media_io_lines (tenant_id, io_id, slot_id, run_date, quantity, rate, makegood_of)
    VALUES (p_tenant, l.io_id, l.slot_id, p_run_date, q, 0, l.id) RETURNING id INTO nl;
  RETURN nl;
END $$;

CREATE OR REPLACE FUNCTION projects.media_ad_connection_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the connection, for example the ad server or playout system'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.media_ad_connections (tenant_id, name) VALUES (p_tenant, btrim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.media_ad_connections WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Connection not found';
  END IF;
  UPDATE projects.media_ad_connections SET name = btrim(p_data->>'name'), kind = coalesce(nullif(p_data->>'kind', ''), 'other'),
    is_active = coalesce((p_data->>'is_active')::boolean, true),
    token = CASE WHEN coalesce((p_data->>'new_token')::boolean, false) THEN encode(extensions.gen_random_bytes(24), 'hex') ELSE token END
  WHERE id = v;
  RETURN v;
END $$;

-- Public webhook (via /api/media/traffic): an ad server or playout system posts airings with its token
CREATE OR REPLACE FUNCTION marketing.media_traffic_inbound(p_token text, p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c projects.media_ad_connections; res jsonb; rows jsonb;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{48}$' THEN RAISE EXCEPTION 'Unknown connection' USING ERRCODE = '28000'; END IF;
  SELECT * INTO c FROM projects.media_ad_connections WHERE token = p_token AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown connection' USING ERRCODE = '28000'; END IF;
  rows := CASE WHEN jsonb_typeof(p_payload) = 'array' THEN p_payload WHEN jsonb_typeof(p_payload->'airings') = 'array' THEN p_payload->'airings' ELSE jsonb_build_array(p_payload) END;
  res := projects.media_airings_write(c.tenant_id, rows, 'webhook', c.id, NULL);
  UPDATE projects.media_ad_connections SET last_at = now(), received = received + (res->>'added')::int WHERE id = c.id;
  RETURN res;
END $$;

-- =====================================================================================
-- Residuals and guild payments
-- =====================================================================================
CREATE OR REPLACE FUNCTION projects.media_residuals(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'rules', coalesce((SELECT jsonb_agg(to_jsonb(r) || jsonb_build_object('project', p.name,
        'owed', coalesce((SELECT sum(amount) FROM projects.media_residual_runs x WHERE x.rule_id = r.id AND x.paid_at IS NULL), 0),
        'paid', coalesce((SELECT sum(amount) FROM projects.media_residual_runs x WHERE x.rule_id = r.id AND x.paid_at IS NOT NULL), 0),
        'last_period_end', (SELECT max(period_end) FROM projects.media_residual_runs x WHERE x.rule_id = r.id)) ORDER BY p.name, r.guild)
      FROM projects.media_residual_rules r JOIN projects.projects p ON p.id = r.project_id WHERE r.tenant_id = p_tenant), '[]'),
    'runs', coalesce((SELECT jsonb_agg(to_jsonb(x) || jsonb_build_object('guild', r.guild, 'payee', r.payee, 'project', p.name) ORDER BY x.created_at DESC)
      FROM projects.media_residual_runs x JOIN projects.media_residual_rules r ON r.id = x.rule_id JOIN projects.projects p ON p.id = r.project_id WHERE x.tenant_id = p_tenant), '[]'),
    'projects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM projects.projects WHERE tenant_id = p_tenant), '[]'));
END $$;

CREATE OR REPLACE FUNCTION projects.media_residual_rule_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; proj uuid := nullif(p_data->>'project_id', '')::uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF proj IS NULL OR NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = proj AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the production'; END IF;
  IF coalesce(btrim(p_data->>'guild'), '') = '' OR coalesce(btrim(p_data->>'payee'), '') = '' THEN RAISE EXCEPTION 'Enter the guild or union and who is paid'; END IF;
  IF nullif(p_data->>'pct', '') IS NULL OR (p_data->>'pct')::numeric <= 0 OR (p_data->>'pct')::numeric > 100 THEN RAISE EXCEPTION 'Enter the residual percentage'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.media_residual_rules (tenant_id, project_id, guild, payee, pct) VALUES (p_tenant, proj, btrim(p_data->>'guild'), btrim(p_data->>'payee'), (p_data->>'pct')::numeric) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.media_residual_rules WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Rule not found';
  END IF;
  UPDATE projects.media_residual_rules SET project_id = proj, guild = btrim(p_data->>'guild'), payee = btrim(p_data->>'payee'), pct = (p_data->>'pct')::numeric,
    basis = coalesce(nullif(p_data->>'basis', ''), 'licence_fees'), is_active = coalesce((p_data->>'is_active')::boolean, true)
  WHERE id = v;
  RETURN v;
END $$;

-- Base: licence fees invoiced for the production in the period (or a figure you enter for 'manual')
CREATE OR REPLACE FUNCTION projects.media_residual_preview(p_tenant uuid, p_rule uuid, p_from date, p_to date, p_base numeric DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r projects.media_residual_rules; base numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM projects.media_residual_rules WHERE id = p_rule AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  IF r.basis = 'manual' THEN
    IF p_base IS NULL OR p_base < 0 THEN RAISE EXCEPTION 'Enter the receipts this residual is based on'; END IF;
    base := p_base;
  ELSE
    SELECT coalesce(sum(round(i.subtotal * coalesce(i.exchange_rate, 1), 2)), 0) INTO base
      FROM projects.media_rights m JOIN accounting.invoices i ON i.id = m.invoice_id
      WHERE m.tenant_id = p_tenant AND m.project_id = r.project_id AND m.direction = 'out' AND i.status <> 'void'
        AND i.invoice_date BETWEEN p_from AND p_to;
  END IF;
  RETURN jsonb_build_object('rule_id', r.id, 'guild', r.guild, 'payee', r.payee, 'pct', r.pct, 'basis', r.basis,
    'period_start', p_from, 'period_end', p_to, 'base_amount', base, 'amount', round(base * r.pct / 100, 2));
END $$;

CREATE OR REPLACE FUNCTION projects.media_residual_post(p_tenant uuid, p_rule uuid, p_from date, p_to date, p_base numeric DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pv jsonb; run uuid; entry uuid; conf projects.media_settings; exp_acc uuid; pay_acc uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM 1 FROM projects.media_residual_rules WHERE id = p_rule AND tenant_id = p_tenant FOR UPDATE;
  IF EXISTS (SELECT 1 FROM projects.media_residual_runs WHERE rule_id = p_rule AND period_start <= p_to AND p_from <= period_end) THEN
    RAISE EXCEPTION 'Residuals for part of that period are already worked out';
  END IF;
  pv := projects.media_residual_preview(p_tenant, p_rule, p_from, p_to, p_base);
  IF (pv->>'amount')::numeric <= 0 THEN RAISE EXCEPTION 'Nothing is due for that period'; END IF;
  SELECT * INTO conf FROM projects.media_settings WHERE tenant_id = p_tenant;
  exp_acc := coalesce(conf.royalty_expense_account, accounting.account_by_code(p_tenant, '5000'));
  pay_acc := coalesce(conf.royalty_payable_account, accounting.account_by_code(p_tenant, '2550'));
  IF exp_acc IS NULL OR pay_acc IS NULL THEN RAISE EXCEPTION 'Choose the royalty accounts in royalty settings first'; END IF;
  INSERT INTO projects.media_residual_runs (tenant_id, rule_id, period_start, period_end, base_amount, amount, created_by)
    VALUES (p_tenant, p_rule, p_from, p_to, (pv->>'base_amount')::numeric, (pv->>'amount')::numeric, auth.uid()) RETURNING id INTO run;
  entry := accounting.insert_entry(p_tenant, p_to, format('Residuals %s to %s, %s to %s', pv->>'guild', pv->>'payee', to_char(p_from, 'DD Mon YYYY'), to_char(p_to, 'DD Mon YYYY')),
    'accrual', run, NULL, jsonb_build_array(
      jsonb_build_object('account_id', exp_acc, 'debit', (pv->>'amount')::numeric, 'credit', 0),
      jsonb_build_object('account_id', pay_acc, 'debit', 0, 'credit', (pv->>'amount')::numeric)));
  UPDATE projects.media_residual_runs SET entry_id = entry WHERE id = run;
  RETURN pv || jsonb_build_object('run_id', run, 'entry_id', entry);
END $$;

CREATE OR REPLACE FUNCTION projects.media_residual_pay(p_tenant uuid, p_run uuid, p_account uuid, p_date date DEFAULT current_date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x projects.media_residual_runs; r projects.media_residual_rules; entry uuid; pay_acc uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  SELECT * INTO x FROM projects.media_residual_runs WHERE id = p_run AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Residual not found'; END IF;
  IF x.paid_at IS NOT NULL THEN RAISE EXCEPTION 'Already paid'; END IF;
  SELECT * INTO r FROM projects.media_residual_rules WHERE id = x.rule_id;
  pay_acc := coalesce((SELECT royalty_payable_account FROM projects.media_settings WHERE tenant_id = p_tenant), accounting.account_by_code(p_tenant, '2550'));
  entry := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), format('Residual payment %s to %s', r.guild, r.payee), 'payment', x.id, NULL, jsonb_build_array(
    jsonb_build_object('account_id', pay_acc, 'debit', x.amount, 'credit', 0),
    jsonb_build_object('account_id', p_account, 'debit', 0, 'credit', x.amount)));
  UPDATE projects.media_residual_runs SET paid_entry_id = entry, paid_at = coalesce(p_date, current_date) WHERE id = x.id;
  RETURN entry;
END $$;

-- =====================================================================================
-- Grants
-- =====================================================================================
DO $$ DECLARE f text; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'projects' AND p.proname IN ('media_royalty_terms_save','media_royalty_pull','media_royalty_preview','media_royalty_post',
      'media_royalty_portal_link','media_statement_email','media_statement_emailed','media_royalty_extras','media_cost_post','media_cost_remove','media_cost_postings',
      'media_right_holdback','media_rights_availability','media_airings_add','media_traffic','media_makegood','media_ad_connection_save',
      'media_residuals','media_residual_rule_save','media_residual_preview','media_residual_post','media_residual_pay')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'projects' AND p.proname IN ('media_airings_write','media_fx')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION marketing.media_author_portal(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.media_author_portal(text) TO anon, authenticated;
REVOKE ALL ON FUNCTION marketing.media_traffic_inbound(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.media_traffic_inbound(text, jsonb) TO anon;

NOTIFY pgrst, 'reload schema';
