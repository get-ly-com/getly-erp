-- 322: Banks and co-ops (pack bank_coop): know-your-customer and AML, payment rails and card/ATM files, member web page.
-- Run after 192b and 321.
--
-- 1. KYC. One record per member: status, risk rating, ID document reference and expiry, politically exposed flag,
--    source of funds, next review date. Screening runs against the watchlists you load (CSV of names: sanctions,
--    PEP, internal blacklists). A name match scores 0-100 on shared words; 80+ opens a hit for someone to clear or confirm.
--    An outside KYC/screening provider can push results through the webhook (type "kyc").
-- 2. AML monitoring: cash at or above the reporting threshold, and several smaller amounts on one account inside the
--    window that add up to it (structuring), raise alerts for review.
-- 3. Payment rails. A member's outgoing transfer (SWIFT, local rail, ACH) is drafted, approved (a second person
--    above the approval limit), which takes the money off the member account into the settlement bank account,
--    then exported as a file for the bank or rail. Settled or rejected results come back by CSV or webhook;
--    a rejection puts the money back. Card switch and ATM settlement files are imported the same way: each line
--    becomes a deposit or withdrawal on the member account, once per reference.
-- 4. Member web page. Each member can get a private link that shows their accounts, balances, recent transactions
--    and loans, and lets them send a request (statement, withdrawal, change of details) to staff.
-- Not included: a live connection to a card switch, ATM network, SWIFT or a licensed screening provider. Those need
-- membership and a contract; the files and webhook here are where such a connection plugs in.

CREATE TABLE accounting.fin_rail_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  webhook_token text UNIQUE,
  settlement_account_id uuid REFERENCES accounting.accounts(id),
  cash_threshold numeric NOT NULL DEFAULT 10000 CHECK (cash_threshold > 0),
  structuring_hours int NOT NULL DEFAULT 72 CHECK (structuring_hours BETWEEN 1 AND 720),
  match_score int NOT NULL DEFAULT 80 CHECK (match_score BETWEEN 50 AND 100),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.fin_kyc (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'verified', 'rejected', 'expired')),
  risk_rating text NOT NULL DEFAULT 'medium' CHECK (risk_rating IN ('low', 'medium', 'high')),
  id_type text CHECK (length(id_type) <= 60),
  id_reference text CHECK (length(id_reference) <= 80),
  id_expiry date,
  pep boolean NOT NULL DEFAULT false,
  source_of_funds text CHECK (length(source_of_funds) <= 300),
  verified_on date,
  next_review date,
  provider text CHECK (length(provider) <= 80),
  provider_ref text CHECK (length(provider_ref) <= 120),
  notes text CHECK (length(notes) <= 1000),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, contact_id)
);

CREATE TABLE accounting.fin_watchlist (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  list_name text NOT NULL CHECK (length(btrim(list_name)) BETWEEN 1 AND 80),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  norm text NOT NULL,
  country text CHECK (length(country) <= 80),
  notes text CHECK (length(notes) <= 300),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, list_name, norm)
);

CREATE TABLE accounting.fin_screening_hits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  watch_id uuid REFERENCES accounting.fin_watchlist(id) ON DELETE SET NULL,
  list_name text NOT NULL,
  matched_name text NOT NULL,
  score int NOT NULL,
  source text NOT NULL DEFAULT 'own list',
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'cleared', 'confirmed')),
  decided_by uuid,
  note text CHECK (length(note) <= 500),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX fin_screening_once ON accounting.fin_screening_hits (tenant_id, contact_id, list_name, matched_name);

CREATE TABLE accounting.fin_aml_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid REFERENCES crm.contacts(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('large_cash', 'structuring', 'watchlist')),
  ref text NOT NULL,
  detail text NOT NULL,
  amount numeric,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed', 'reported')),
  note text CHECK (length(note) <= 1000),
  decided_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, kind, ref)
);

CREATE TABLE accounting.fin_payment_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  account_id uuid NOT NULL REFERENCES accounting.deposit_accounts(id),
  rail text NOT NULL CHECK (rail IN ('swift', 'local', 'ach')),
  beneficiary_name text NOT NULL CHECK (length(btrim(beneficiary_name)) BETWEEN 1 AND 160),
  beneficiary_account text NOT NULL CHECK (length(btrim(beneficiary_account)) BETWEEN 4 AND 40),
  bank_code text CHECK (length(bank_code) <= 20),
  amount numeric NOT NULL CHECK (amount > 0),
  purpose text CHECK (length(purpose) <= 140),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'approved', 'exported', 'settled', 'rejected', 'cancelled')),
  txn_id uuid REFERENCES accounting.deposit_txns(id),
  refund_txn_id uuid REFERENCES accounting.deposit_txns(id),
  export_batch text,
  external_ref text,
  reject_reason text CHECK (length(reject_reason) <= 300),
  made_by uuid DEFAULT auth.uid(),
  approved_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE accounting.fin_external_txns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel text NOT NULL CHECK (channel IN ('atm', 'card', 'pos', 'swift', 'local', 'ach')),
  external_ref text NOT NULL CHECK (length(external_ref) BETWEEN 1 AND 120),
  account_number int,
  kind text NOT NULL CHECK (kind IN ('deposit', 'withdrawal')),
  amount numeric NOT NULL,
  txn_date date NOT NULL,
  status text NOT NULL CHECK (status IN ('posted', 'failed')),
  error text,
  txn_id uuid REFERENCES accounting.deposit_txns(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, channel, external_ref)
);

CREATE TABLE accounting.fin_member_links (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  token text NOT NULL UNIQUE,
  active boolean NOT NULL DEFAULT true,
  last_seen timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, contact_id)
);

CREATE TABLE accounting.fin_member_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('statement', 'withdrawal', 'details', 'other')),
  message text NOT NULL CHECK (length(btrim(message)) BETWEEN 1 AND 1000),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done')),
  created_at timestamptz NOT NULL DEFAULT now()
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['fin_rail_settings', 'fin_kyc', 'fin_watchlist', 'fin_screening_hits', 'fin_aml_alerts', 'fin_payment_orders',
    'fin_external_txns', 'fin_member_links', 'fin_member_requests'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- Helpers ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.fin_norm_name(p text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT btrim(regexp_replace(regexp_replace(lower(coalesce(p, '')), '[^a-z0-9 ]', ' ', 'g'), '\s+', ' ', 'g')); $$;

-- 0-100: share of words in common (order does not matter)
CREATE OR REPLACE FUNCTION accounting.fin_name_score(a text, b text)
 RETURNS int LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
  WITH x AS (SELECT DISTINCT unnest(string_to_array(accounting.fin_norm_name(a), ' ')) w),
       y AS (SELECT DISTINCT unnest(string_to_array(accounting.fin_norm_name(b), ' ')) w)
  SELECT CASE WHEN greatest((SELECT count(*) FROM x WHERE w <> ''), (SELECT count(*) FROM y WHERE w <> '')) = 0 THEN 0 ELSE
    (100 * (SELECT count(*) FROM x JOIN y USING (w) WHERE w <> '') / greatest((SELECT count(*) FROM x WHERE w <> ''), (SELECT count(*) FROM y WHERE w <> '')))::int END;
$$;

CREATE OR REPLACE FUNCTION accounting.fin_rail_row(p_tenant uuid)
 RETURNS accounting.fin_rail_settings LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.fin_rail_settings;
BEGIN
  INSERT INTO accounting.fin_rail_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  SELECT * INTO s FROM accounting.fin_rail_settings WHERE tenant_id = p_tenant;
  RETURN s;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_rail_settings(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_acc uuid := nullif(p_data->>'settlement_account_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.fin_rail_row(p_tenant);
  IF v_acc IS NOT NULL THEN PERFORM accounting.check_cash_account(p_tenant, v_acc); END IF;
  UPDATE accounting.fin_rail_settings SET
    settlement_account_id = CASE WHEN p_data ? 'settlement_account_id' THEN v_acc ELSE settlement_account_id END,
    cash_threshold = coalesce(nullif(p_data->>'cash_threshold', '')::numeric, cash_threshold),
    structuring_hours = coalesce(nullif(p_data->>'structuring_hours', '')::int, structuring_hours),
    match_score = coalesce(nullif(p_data->>'match_score', '')::int, match_score),
    webhook_token = CASE WHEN (p_data->>'new_webhook_token')::boolean IS TRUE THEN encode(extensions.gen_random_bytes(24), 'hex')
                         WHEN (p_data->>'new_webhook_token')::boolean IS FALSE THEN NULL ELSE webhook_token END,
    updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN (SELECT to_jsonb(s) - 'tenant_id' FROM accounting.fin_rail_settings s WHERE tenant_id = p_tenant);
END;
$$;

-- KYC and screening -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.kyc_upsert_internal(p_tenant uuid, p_contact uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Member not found'; END IF;
  IF coalesce(p_data->>'status', 'pending') NOT IN ('pending', 'verified', 'rejected', 'expired') THEN RAISE EXCEPTION 'Unknown KYC status'; END IF;
  IF coalesce(p_data->>'risk_rating', 'medium') NOT IN ('low', 'medium', 'high') THEN RAISE EXCEPTION 'Risk must be low, medium or high'; END IF;
  INSERT INTO accounting.fin_kyc (tenant_id, contact_id) VALUES (p_tenant, p_contact) ON CONFLICT DO NOTHING;
  UPDATE accounting.fin_kyc SET
    status = coalesce(nullif(p_data->>'status', ''), status),
    risk_rating = coalesce(nullif(p_data->>'risk_rating', ''), risk_rating),
    id_type = CASE WHEN p_data ? 'id_type' THEN nullif(btrim(left(p_data->>'id_type', 60)), '') ELSE id_type END,
    id_reference = CASE WHEN p_data ? 'id_reference' THEN nullif(btrim(left(p_data->>'id_reference', 80)), '') ELSE id_reference END,
    id_expiry = CASE WHEN p_data ? 'id_expiry' THEN nullif(p_data->>'id_expiry', '')::date ELSE id_expiry END,
    pep = coalesce((p_data->>'pep')::boolean, pep),
    source_of_funds = CASE WHEN p_data ? 'source_of_funds' THEN nullif(btrim(left(p_data->>'source_of_funds', 300)), '') ELSE source_of_funds END,
    verified_on = CASE WHEN p_data->>'status' = 'verified' THEN coalesce(nullif(p_data->>'verified_on', '')::date, current_date) ELSE verified_on END,
    next_review = CASE WHEN p_data ? 'next_review' THEN nullif(p_data->>'next_review', '')::date
                       WHEN p_data->>'status' = 'verified' THEN current_date + CASE coalesce(p_data->>'risk_rating', risk_rating) WHEN 'high' THEN 365 WHEN 'medium' THEN 730 ELSE 1095 END
                       ELSE next_review END,
    provider = CASE WHEN p_data ? 'provider' THEN nullif(btrim(left(p_data->>'provider', 80)), '') ELSE provider END,
    provider_ref = CASE WHEN p_data ? 'provider_ref' THEN nullif(btrim(left(p_data->>'provider_ref', 120)), '') ELSE provider_ref END,
    notes = CASE WHEN p_data ? 'notes' THEN nullif(btrim(left(p_data->>'notes', 1000)), '') ELSE notes END,
    updated_by = auth.uid(), updated_at = now()
  WHERE tenant_id = p_tenant AND contact_id = p_contact;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.save_kyc(p_tenant uuid, p_contact uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_data->>'status' IN ('verified', 'rejected') OR p_data->>'risk_rating' IS NOT NULL THEN PERFORM accounting.require_manager(p_tenant); END IF;
  PERFORM accounting.kyc_upsert_internal(p_tenant, p_contact, p_data);
  RETURN accounting.screen_members_internal(p_tenant, p_contact);
END;
$$;

-- Screens one member (or every member with KYC or a deposit account) against the watchlists
CREATE OR REPLACE FUNCTION accounting.screen_members_internal(p_tenant uuid, p_contact uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.fin_rail_settings; n int := 0; r record;
BEGIN
  s := accounting.fin_rail_row(p_tenant);
  FOR r IN
    SELECT c.id AS contact_id, c.name, w.id AS watch_id, w.list_name, w.name AS wname, accounting.fin_name_score(c.name, w.name) AS score
    FROM crm.contacts c JOIN accounting.fin_watchlist w ON w.tenant_id = p_tenant
    WHERE c.tenant_id = p_tenant AND (c.id = p_contact OR (p_contact IS NULL AND (
        EXISTS (SELECT 1 FROM accounting.fin_kyc k WHERE k.contact_id = c.id AND k.tenant_id = p_tenant)
        OR EXISTS (SELECT 1 FROM accounting.deposit_accounts d WHERE d.contact_id = c.id AND d.tenant_id = p_tenant))))
      AND accounting.fin_name_score(c.name, w.name) >= s.match_score
  LOOP
    INSERT INTO accounting.fin_screening_hits (tenant_id, contact_id, watch_id, list_name, matched_name, score)
      VALUES (p_tenant, r.contact_id, r.watch_id, r.list_name, r.wname, r.score) ON CONFLICT DO NOTHING;
    IF FOUND THEN
      n := n + 1;
      INSERT INTO accounting.fin_aml_alerts (tenant_id, contact_id, kind, ref, detail)
        VALUES (p_tenant, r.contact_id, 'watchlist', r.contact_id || ':' || r.watch_id, left(r.name || ' looks like "' || r.wname || '" on ' || r.list_name || ' (' || r.score || '% match)', 500))
        ON CONFLICT DO NOTHING;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('new_hits', n);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.screen_members(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN accounting.screen_members_internal(p_tenant, NULL);
END;
$$;

-- p_rows: [{name, list_name, country, notes}]; p_replace drops the named lists first
CREATE OR REPLACE FUNCTION accounting.import_watchlist(p_tenant uuid, p_rows jsonb, p_replace boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE n int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no names'; END IF;
  IF jsonb_array_length(p_rows) > 50000 THEN RAISE EXCEPTION 'Load at most 50,000 names at a time'; END IF;
  IF p_replace THEN
    DELETE FROM accounting.fin_watchlist WHERE tenant_id = p_tenant AND list_name IN (SELECT DISTINCT coalesce(nullif(btrim(r->>'list_name'), ''), 'Watchlist') FROM jsonb_array_elements(p_rows) r);
  END IF;
  INSERT INTO accounting.fin_watchlist (tenant_id, list_name, name, norm, country, notes)
    SELECT p_tenant, left(coalesce(nullif(btrim(r->>'list_name'), ''), 'Watchlist'), 80), left(btrim(r->>'name'), 200), accounting.fin_norm_name(r->>'name'),
      nullif(btrim(left(r->>'country', 80)), ''), nullif(btrim(left(r->>'notes', 300)), '')
    FROM jsonb_array_elements(p_rows) r WHERE accounting.fin_norm_name(r->>'name') <> ''
    ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('added', n) || accounting.screen_members_internal(p_tenant, NULL);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.decide_screening_hit(p_tenant uuid, p_hit uuid, p_status text, p_note text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE h accounting.fin_screening_hits;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('cleared', 'confirmed') THEN RAISE EXCEPTION 'Clear the match or confirm it'; END IF;
  IF btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Note how you decided'; END IF;
  UPDATE accounting.fin_screening_hits SET status = p_status, note = btrim(left(p_note, 500)), decided_by = auth.uid()
    WHERE id = p_hit AND tenant_id = p_tenant RETURNING * INTO h;
  IF h.id IS NULL THEN RAISE EXCEPTION 'Match not found'; END IF;
  IF p_status = 'confirmed' THEN
    PERFORM accounting.kyc_upsert_internal(p_tenant, h.contact_id, '{"risk_rating":"high"}');
  END IF;
END;
$$;

-- AML monitoring --------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.aml_scan(p_tenant uuid, p_days int)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.fin_rail_settings; n1 int; n2 int; v_from date := current_date - greatest(coalesce(p_days, 30), 1);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  s := accounting.fin_rail_row(p_tenant);
  INSERT INTO accounting.fin_aml_alerts (tenant_id, contact_id, kind, ref, detail, amount)
    SELECT p_tenant, d.contact_id, 'large_cash', t.id::text,
      left(initcap(t.kind) || ' of ' || t.amount || ' on account ' || d.number || ' on ' || to_char(t.txn_date, 'DD Mon YYYY'), 500), t.amount
    FROM accounting.deposit_txns t JOIN accounting.deposit_accounts d ON d.id = t.account_id
    WHERE t.tenant_id = p_tenant AND t.status = 'posted' AND t.kind IN ('deposit', 'withdrawal') AND t.txn_date >= v_from AND t.amount >= s.cash_threshold
    ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS n1 = ROW_COUNT;
  INSERT INTO accounting.fin_aml_alerts (tenant_id, contact_id, kind, ref, detail, amount)
    SELECT p_tenant, d.contact_id, 'structuring', t.id::text,
      left(x.cnt || ' amounts under the threshold on account ' || d.number || ' within ' || s.structuring_hours || ' hours add up to ' || x.total, 500), x.total
    FROM accounting.deposit_txns t JOIN accounting.deposit_accounts d ON d.id = t.account_id
    CROSS JOIN LATERAL (SELECT count(*) AS cnt, sum(u.amount) AS total FROM accounting.deposit_txns u
      WHERE u.account_id = t.account_id AND u.kind = t.kind AND u.status = 'posted' AND u.amount < s.cash_threshold
        AND u.created_at BETWEEN t.created_at - make_interval(hours => s.structuring_hours) AND t.created_at) x
    WHERE t.tenant_id = p_tenant AND t.status = 'posted' AND t.kind IN ('deposit', 'withdrawal') AND t.txn_date >= v_from
      AND t.amount < s.cash_threshold AND x.cnt >= 2 AND x.total >= s.cash_threshold
      AND NOT EXISTS (SELECT 1 FROM accounting.fin_aml_alerts a WHERE a.tenant_id = p_tenant AND a.kind = 'structuring' AND a.contact_id = d.contact_id
        AND a.created_at > now() - make_interval(hours => s.structuring_hours))
    ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS n2 = ROW_COUNT;
  RETURN jsonb_build_object('large_cash', n1, 'structuring', n2);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.decide_aml_alert(p_tenant uuid, p_alert uuid, p_status text, p_note text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('closed', 'reported') THEN RAISE EXCEPTION 'Close the alert or mark it reported to the authority'; END IF;
  IF btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Note what you found'; END IF;
  UPDATE accounting.fin_aml_alerts SET status = p_status, note = btrim(left(p_note, 1000)), decided_by = auth.uid() WHERE id = p_alert AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Alert not found'; END IF;
END;
$$;

-- Payment rails ---------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.save_payment_order(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE a accounting.deposit_accounts; v_id uuid; v_num int; v_amt numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO a FROM accounting.deposit_accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND OR a.status <> 'open' OR a.kind <> 'savings' THEN RAISE EXCEPTION 'Choose an open savings account to pay from'; END IF;
  IF coalesce(p_data->>'rail', '') NOT IN ('swift', 'local', 'ach') THEN RAISE EXCEPTION 'Choose SWIFT, local transfer or ACH'; END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter the amount'; END IF;
  IF v_amt > a.balance THEN RAISE EXCEPTION 'Not enough in the account (balance %)', a.balance; END IF;
  IF btrim(coalesce(p_data->>'beneficiary_name', '')) = '' OR length(btrim(coalesce(p_data->>'beneficiary_account', ''))) < 4 THEN
    RAISE EXCEPTION 'Enter who is paid and their account number or IBAN';
  END IF;
  IF p_data->>'rail' = 'swift' AND coalesce(btrim(p_data->>'bank_code'), '') !~* '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' THEN
    RAISE EXCEPTION 'Enter the receiving bank''s SWIFT/BIC code (8 or 11 letters and numbers)';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 32201));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM accounting.fin_payment_orders WHERE tenant_id = p_tenant;
  INSERT INTO accounting.fin_payment_orders (tenant_id, number, account_id, rail, beneficiary_name, beneficiary_account, bank_code, amount, purpose)
    VALUES (p_tenant, v_num, a.id, p_data->>'rail', btrim(left(p_data->>'beneficiary_name', 160)), upper(replace(btrim(left(p_data->>'beneficiary_account', 40)), ' ', '')),
      upper(nullif(btrim(left(p_data->>'bank_code', 20)), '')), v_amt, nullif(btrim(left(p_data->>'purpose', 140)), ''))
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.decide_payment_order(p_tenant uuid, p_order uuid, p_approve boolean)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE o accounting.fin_payment_orders; s accounting.fin_rail_settings; st accounting.fin_settings; v_txn uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO o FROM accounting.fin_payment_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR o.status <> 'draft' THEN RAISE EXCEPTION 'Only draft transfers can be approved or cancelled'; END IF;
  IF NOT p_approve THEN UPDATE accounting.fin_payment_orders SET status = 'cancelled' WHERE id = o.id; RETURN 'cancelled'; END IF;
  st := accounting.fin_settings_row(p_tenant);
  IF o.amount > st.approval_limit AND o.made_by = auth.uid() THEN RAISE EXCEPTION 'Above the approval limit, someone other than the person who entered it must approve'; END IF;
  s := accounting.fin_rail_row(p_tenant);
  IF s.settlement_account_id IS NULL THEN RAISE EXCEPTION 'Choose the settlement bank account first'; END IF;
  INSERT INTO accounting.deposit_txns (tenant_id, account_id, kind, amount, txn_date, cash_account_id, reference, status, made_by, checked_by, checked_at)
    VALUES (p_tenant, o.account_id, 'withdrawal', o.amount, current_date, s.settlement_account_id,
      left(upper(o.rail) || ' transfer ' || o.number || ' to ' || o.beneficiary_name, 120), 'pending', o.made_by, auth.uid(), now()) RETURNING id INTO v_txn;
  PERFORM accounting.post_deposit_txn(v_txn);
  UPDATE accounting.fin_payment_orders SET status = 'approved', approved_by = auth.uid(), txn_id = v_txn WHERE id = o.id;
  RETURN 'approved';
END;
$$;

-- Marks approved transfers as exported and returns the rows for the file
CREATE OR REPLACE FUNCTION accounting.export_payment_orders(p_tenant uuid, p_rail text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_batch text := to_char(now(), 'YYYYMMDDHH24MISS'); rows_ jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  WITH u AS (
    UPDATE accounting.fin_payment_orders o SET status = 'exported', export_batch = v_batch
    WHERE o.tenant_id = p_tenant AND o.status = 'approved' AND o.rail = p_rail RETURNING o.*)
  SELECT coalesce(jsonb_agg(jsonb_build_object('reference', 'PO' || u.number, 'debtor_account', d.number, 'debtor_name', c.name,
      'beneficiary_name', u.beneficiary_name, 'beneficiary_account', u.beneficiary_account, 'bank_code', u.bank_code,
      'amount', u.amount, 'currency', accounting.base_currency(p_tenant), 'purpose', u.purpose) ORDER BY u.number), '[]')
    INTO rows_ FROM u JOIN accounting.deposit_accounts d ON d.id = u.account_id JOIN crm.contacts c ON c.id = d.contact_id;
  RETURN jsonb_build_object('batch', v_batch, 'rows', rows_);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.payment_order_result_internal(p_tenant uuid, p_ref text, p_status text, p_external_ref text, p_reason text)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE o accounting.fin_payment_orders; s accounting.fin_rail_settings; v_txn uuid;
BEGIN
  SELECT * INTO o FROM accounting.fin_payment_orders WHERE tenant_id = p_tenant
    AND (('PO' || number) = upper(btrim(p_ref)) OR number::text = btrim(p_ref) OR id::text = btrim(p_ref)) FOR UPDATE;
  IF NOT FOUND THEN RETURN 'not found'; END IF;
  IF o.status NOT IN ('approved', 'exported') THEN RETURN 'already ' || o.status; END IF;
  IF lower(p_status) IN ('settled', 'paid', 'accepted', 'ok') THEN
    UPDATE accounting.fin_payment_orders SET status = 'settled', external_ref = nullif(btrim(left(p_external_ref, 120)), '') WHERE id = o.id;
    RETURN 'settled';
  END IF;
  s := accounting.fin_rail_row(p_tenant);
  INSERT INTO accounting.deposit_txns (tenant_id, account_id, kind, amount, txn_date, cash_account_id, reference, status)
    VALUES (p_tenant, o.account_id, 'deposit', o.amount, current_date, s.settlement_account_id, left('Transfer ' || o.number || ' returned', 120), 'pending') RETURNING id INTO v_txn;
  PERFORM accounting.post_deposit_txn(v_txn);
  UPDATE accounting.fin_payment_orders SET status = 'rejected', refund_txn_id = v_txn, reject_reason = coalesce(nullif(btrim(left(p_reason, 300)), ''), 'Rejected by the receiving bank'),
    external_ref = nullif(btrim(left(p_external_ref, 120)), '') WHERE id = o.id;
  RETURN 'rejected';
END;
$$;

-- p_rows: [{reference, status, external_ref, reason}]
CREATE OR REPLACE FUNCTION accounting.import_payment_results(p_tenant uuid, p_rows jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r jsonb; out_ jsonb := '[]';
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_rows, '[]')) LOOP
    out_ := out_ || jsonb_build_object('reference', r->>'reference', 'result',
      accounting.payment_order_result_internal(p_tenant, r->>'reference', coalesce(r->>'status', ''), r->>'external_ref', r->>'reason'));
  END LOOP;
  RETURN out_;
END;
$$;

-- Card switch / ATM / rail settlement lines. Each external reference posts once.
CREATE OR REPLACE FUNCTION accounting.external_txns_internal(p_tenant uuid, p_rows jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r jsonb; s accounting.fin_rail_settings; a accounting.deposit_accounts; v_txn uuid; v_err text; ok int := 0; failed int := 0; dup int := 0;
  v_ch text; v_kind text; v_amt numeric; v_ref text;
BEGIN
  s := accounting.fin_rail_row(p_tenant);
  IF s.settlement_account_id IS NULL THEN RAISE EXCEPTION 'Choose the settlement bank account first'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_rows, '[]')) LOOP
    v_ch := lower(coalesce(r->>'channel', 'card')); v_kind := lower(coalesce(r->>'kind', 'withdrawal'));
    v_amt := round(nullif(r->>'amount', '')::numeric, 2); v_ref := btrim(left(r->>'reference', 120));
    IF v_ref IS NULL OR v_ref = '' THEN failed := failed + 1; CONTINUE; END IF;
    IF EXISTS (SELECT 1 FROM accounting.fin_external_txns WHERE tenant_id = p_tenant AND channel = v_ch AND external_ref = v_ref) THEN dup := dup + 1; CONTINUE; END IF;
    v_txn := NULL; v_err := NULL;
    BEGIN
      IF v_ch NOT IN ('atm', 'card', 'pos', 'swift', 'local', 'ach') THEN RAISE EXCEPTION 'Unknown channel %', v_ch; END IF;
      IF v_kind NOT IN ('deposit', 'withdrawal') THEN RAISE EXCEPTION 'Kind must be deposit or withdrawal'; END IF;
      IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Amount must be above zero'; END IF;
      SELECT * INTO a FROM accounting.deposit_accounts WHERE tenant_id = p_tenant AND number = nullif(r->>'account_number', '')::int;
      IF NOT FOUND THEN RAISE EXCEPTION 'No account %', r->>'account_number'; END IF;
      INSERT INTO accounting.deposit_txns (tenant_id, account_id, kind, amount, txn_date, cash_account_id, reference, status)
        VALUES (p_tenant, a.id, v_kind, v_amt, least(coalesce(nullif(r->>'date', '')::date, current_date), current_date), s.settlement_account_id,
          left(upper(v_ch) || ' ' || v_ref, 120), 'pending') RETURNING id INTO v_txn;
      PERFORM accounting.post_deposit_txn(v_txn);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_err = MESSAGE_TEXT; v_txn := NULL;
    END;
    INSERT INTO accounting.fin_external_txns (tenant_id, channel, external_ref, account_number, kind, amount, txn_date, status, error, txn_id)
      VALUES (p_tenant, CASE WHEN v_ch IN ('atm', 'card', 'pos', 'swift', 'local', 'ach') THEN v_ch ELSE 'card' END, v_ref, nullif(r->>'account_number', '')::int,
        CASE WHEN v_kind = 'deposit' THEN 'deposit' ELSE 'withdrawal' END, coalesce(v_amt, 0), coalesce(nullif(r->>'date', '')::date, current_date),
        CASE WHEN v_err IS NULL THEN 'posted' ELSE 'failed' END, left(v_err, 300), v_txn);
    IF v_err IS NULL THEN ok := ok + 1; ELSE failed := failed + 1; END IF;
  END LOOP;
  RETURN jsonb_build_object('posted', ok, 'failed', failed, 'duplicates', dup);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.import_external_txns(p_tenant uuid, p_rows jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.external_txns_internal(p_tenant, p_rows);
END;
$$;

-- Webhook for a switch, rail or KYC provider (no sign-in; the token is the key).
-- {type:"external_txns", rows:[...]} | {type:"payment_results", rows:[...]} | {type:"kyc", contact_id, status, risk_rating, provider, provider_ref, hits:[{list_name, name, score}]}
CREATE OR REPLACE FUNCTION accounting.fin_rail_webhook(p_token text, p_payload jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.fin_rail_settings; r jsonb; out_ jsonb := '[]'; h jsonb;
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'Not authorised'; END IF;
  SELECT * INTO s FROM accounting.fin_rail_settings WHERE webhook_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not authorised'; END IF;
  IF p_payload->>'type' = 'external_txns' THEN
    RETURN accounting.external_txns_internal(s.tenant_id, p_payload->'rows');
  ELSIF p_payload->>'type' = 'payment_results' THEN
    FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'rows', '[]')) LOOP
      out_ := out_ || jsonb_build_object('reference', r->>'reference', 'result',
        accounting.payment_order_result_internal(s.tenant_id, r->>'reference', coalesce(r->>'status', ''), r->>'external_ref', r->>'reason'));
    END LOOP;
    RETURN out_;
  ELSIF p_payload->>'type' = 'kyc' THEN
    PERFORM accounting.kyc_upsert_internal(s.tenant_id, (p_payload->>'contact_id')::uuid,
      jsonb_strip_nulls(jsonb_build_object('status', p_payload->>'status', 'risk_rating', p_payload->>'risk_rating', 'provider', coalesce(p_payload->>'provider', 'Provider'),
        'provider_ref', p_payload->>'provider_ref', 'pep', (p_payload->>'pep')::boolean)));
    FOR h IN SELECT * FROM jsonb_array_elements(coalesce(p_payload->'hits', '[]')) LOOP
      INSERT INTO accounting.fin_screening_hits (tenant_id, contact_id, list_name, matched_name, score, source)
        VALUES (s.tenant_id, (p_payload->>'contact_id')::uuid, left(coalesce(h->>'list_name', 'Provider list'), 80), left(coalesce(h->>'name', '?'), 200),
          coalesce((h->>'score')::int, 100), left(coalesce(p_payload->>'provider', 'Provider'), 80)) ON CONFLICT DO NOTHING;
    END LOOP;
    RETURN jsonb_build_object('ok', true);
  END IF;
  RAISE EXCEPTION 'Unknown type';
END;
$$;

-- Member web page -------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.member_link(p_tenant uuid, p_contact uuid, p_active boolean)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Member not found'; END IF;
  IF NOT coalesce(p_active, true) THEN
    UPDATE accounting.fin_member_links SET active = false WHERE tenant_id = p_tenant AND contact_id = p_contact;
    RETURN NULL;
  END IF;
  INSERT INTO accounting.fin_member_links (tenant_id, contact_id, token) VALUES (p_tenant, p_contact, encode(extensions.gen_random_bytes(24), 'hex'))
    ON CONFLICT (tenant_id, contact_id) DO UPDATE SET active = true, token = CASE WHEN accounting.fin_member_links.active THEN accounting.fin_member_links.token ELSE EXCLUDED.token END;
  SELECT token INTO v FROM accounting.fin_member_links WHERE tenant_id = p_tenant AND contact_id = p_contact;
  RETURN v;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.fin_member_portal(p_token text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE l accounting.fin_member_links;
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO l FROM accounting.fin_member_links WHERE token = p_token AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid any more. Ask us for a new one.'; END IF;
  UPDATE accounting.fin_member_links SET last_seen = now() WHERE token = p_token;
  RETURN jsonb_build_object(
    'institution', (SELECT name FROM public.tenants WHERE id = l.tenant_id),
    'member', (SELECT name FROM crm.contacts WHERE id = l.contact_id),
    'currency', accounting.base_currency(l.tenant_id),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('number', d.number, 'product', p.name, 'kind', d.kind, 'rate', d.annual_rate, 'balance', d.balance,
        'status', d.status, 'maturity_date', d.maturity_date,
        'txns', coalesce((SELECT jsonb_agg(jsonb_build_object('date', t.txn_date, 'kind', t.kind, 'amount', t.amount, 'reference', t.reference) ORDER BY t.txn_date DESC, t.created_at DESC)
          FROM (SELECT * FROM accounting.deposit_txns t WHERE t.account_id = d.id AND t.status = 'posted' ORDER BY t.txn_date DESC, t.created_at DESC LIMIT 50) t), '[]')) ORDER BY d.number)
      FROM accounting.deposit_accounts d JOIN accounting.deposit_products p ON p.id = d.product_id WHERE d.tenant_id = l.tenant_id AND d.contact_id = l.contact_id), '[]'),
    'loans', coalesce((SELECT jsonb_agg(jsonb_build_object('number', ln.number, 'principal', ln.principal, 'status', ln.status,
        'left', (SELECT coalesce(sum(principal_due - principal_paid), 0) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id),
        'next_due', (SELECT min(due_date) FROM accounting.loan_schedule s WHERE s.loan_id = ln.id AND principal_paid + interest_paid < principal_due + interest_due),
        'next_amount', (SELECT principal_due + interest_due - principal_paid - interest_paid FROM accounting.loan_schedule s WHERE s.loan_id = ln.id
          AND principal_paid + interest_paid < principal_due + interest_due ORDER BY due_date LIMIT 1)) ORDER BY ln.number)
      FROM accounting.loans ln WHERE ln.tenant_id = l.tenant_id AND ln.contact_id = l.contact_id AND ln.status = 'active'), '[]'),
    'requests', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', r.kind, 'message', r.message, 'status', r.status, 'created_at', r.created_at) ORDER BY r.created_at DESC)
      FROM (SELECT * FROM accounting.fin_member_requests WHERE tenant_id = l.tenant_id AND contact_id = l.contact_id ORDER BY created_at DESC LIMIT 20) r), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.fin_member_request(p_token text, p_kind text, p_message text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE l accounting.fin_member_links;
BEGIN
  SELECT * INTO l FROM accounting.fin_member_links WHERE token = p_token AND active AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  IF coalesce(p_kind, '') NOT IN ('statement', 'withdrawal', 'details', 'other') THEN RAISE EXCEPTION 'Choose what you need'; END IF;
  IF btrim(coalesce(p_message, '')) = '' THEN RAISE EXCEPTION 'Write a short message'; END IF;
  IF (SELECT count(*) FROM accounting.fin_member_requests WHERE tenant_id = l.tenant_id AND contact_id = l.contact_id AND created_at > now() - interval '1 day') >= 10 THEN
    RAISE EXCEPTION 'You have sent a lot of requests today. We will be in touch.';
  END IF;
  INSERT INTO accounting.fin_member_requests (tenant_id, contact_id, kind, message) VALUES (l.tenant_id, l.contact_id, p_kind, btrim(left(p_message, 1000)));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.close_member_request(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.fin_member_requests SET status = 'done' WHERE id = p_id AND tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.bank_compliance_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.fin_rail_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  s := accounting.fin_rail_row(p_tenant);
  RETURN jsonb_build_object(
    'is_manager', accounting.fin_is_manager(p_tenant),
    'me', auth.uid(),
    'settings', CASE WHEN accounting.fin_is_manager(p_tenant) THEN to_jsonb(s) - 'tenant_id' ELSE to_jsonb(s) - 'tenant_id' - 'webhook_token' END,
    'banks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code) FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'members', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', c.id, 'name', c.name, 'email', c.email,
        'accounts', (SELECT jsonb_agg(jsonb_build_object('id', d.id, 'number', d.number, 'kind', d.kind, 'balance', d.balance) ORDER BY d.number) FROM accounting.deposit_accounts d WHERE d.contact_id = c.id AND d.tenant_id = p_tenant AND d.status = 'open'),
        'kyc', (SELECT to_jsonb(k) - 'tenant_id' FROM accounting.fin_kyc k WHERE k.contact_id = c.id AND k.tenant_id = p_tenant),
        'link', (SELECT CASE WHEN m.active THEN m.token END FROM accounting.fin_member_links m WHERE m.contact_id = c.id AND m.tenant_id = p_tenant),
        'open_hits', (SELECT count(*) FROM accounting.fin_screening_hits h WHERE h.contact_id = c.id AND h.status = 'open')) ORDER BY c.name)
      FROM crm.contacts c WHERE c.tenant_id = p_tenant AND (EXISTS (SELECT 1 FROM accounting.deposit_accounts d WHERE d.contact_id = c.id AND d.tenant_id = p_tenant)
        OR EXISTS (SELECT 1 FROM accounting.fin_kyc k WHERE k.contact_id = c.id AND k.tenant_id = p_tenant))), '[]'),
    'watchlists', coalesce((SELECT jsonb_agg(jsonb_build_object('list_name', list_name, 'names', n) ORDER BY list_name) FROM (SELECT list_name, count(*) n FROM accounting.fin_watchlist WHERE tenant_id = p_tenant GROUP BY 1) w), '[]'),
    'hits', coalesce((SELECT jsonb_agg(jsonb_build_object('id', h.id, 'member', c.name, 'list_name', h.list_name, 'matched_name', h.matched_name, 'score', h.score, 'source', h.source,
        'status', h.status, 'note', h.note, 'created_at', h.created_at) ORDER BY h.status = 'open' DESC, h.created_at DESC)
      FROM (SELECT * FROM accounting.fin_screening_hits WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 200) h JOIN crm.contacts c ON c.id = h.contact_id), '[]'),
    'alerts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'member', c.name, 'kind', a.kind, 'detail', a.detail, 'amount', a.amount, 'status', a.status, 'note', a.note, 'created_at', a.created_at)
        ORDER BY a.status = 'open' DESC, a.created_at DESC)
      FROM (SELECT * FROM accounting.fin_aml_alerts WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 200) a LEFT JOIN crm.contacts c ON c.id = a.contact_id), '[]'),
    'orders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'number', o.number, 'account', d.number, 'member', c.name, 'rail', o.rail, 'beneficiary_name', o.beneficiary_name,
        'beneficiary_account', o.beneficiary_account, 'bank_code', o.bank_code, 'amount', o.amount, 'purpose', o.purpose, 'status', o.status, 'made_by', o.made_by,
        'export_batch', o.export_batch, 'external_ref', o.external_ref, 'reject_reason', o.reject_reason, 'created_at', o.created_at) ORDER BY o.number DESC)
      FROM (SELECT * FROM accounting.fin_payment_orders WHERE tenant_id = p_tenant ORDER BY number DESC LIMIT 200) o
      JOIN accounting.deposit_accounts d ON d.id = o.account_id JOIN crm.contacts c ON c.id = d.contact_id), '[]'),
    'external', coalesce((SELECT jsonb_agg(to_jsonb(x) - 'tenant_id' ORDER BY x.created_at DESC) FROM (SELECT * FROM accounting.fin_external_txns WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) x), '[]'),
    'requests', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'member', c.name, 'kind', r.kind, 'message', r.message, 'status', r.status, 'created_at', r.created_at) ORDER BY r.status = 'open' DESC, r.created_at DESC)
      FROM (SELECT * FROM accounting.fin_member_requests WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) r JOIN crm.contacts c ON c.id = r.contact_id), '[]'));
END;
$$;

REVOKE ALL ON FUNCTION accounting.fin_rail_row(uuid), accounting.kyc_upsert_internal(uuid, uuid, jsonb), accounting.screen_members_internal(uuid, uuid),
  accounting.payment_order_result_internal(uuid, text, text, text, text), accounting.external_txns_internal(uuid, jsonb) FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['save_rail_settings(uuid,jsonb)', 'save_kyc(uuid,uuid,jsonb)', 'screen_members(uuid)', 'import_watchlist(uuid,jsonb,boolean)',
    'decide_screening_hit(uuid,uuid,text,text)', 'aml_scan(uuid,integer)', 'decide_aml_alert(uuid,uuid,text,text)', 'save_payment_order(uuid,jsonb)',
    'decide_payment_order(uuid,uuid,boolean)', 'export_payment_orders(uuid,text)', 'import_payment_results(uuid,jsonb)', 'import_external_txns(uuid,jsonb)',
    'member_link(uuid,uuid,boolean)', 'close_member_request(uuid,uuid)', 'bank_compliance_overview(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION accounting.fin_rail_webhook(text, jsonb), accounting.fin_member_portal(text), accounting.fin_member_request(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION accounting.fin_rail_webhook(text, jsonb), accounting.fin_member_portal(text), accounting.fin_member_request(text, text, text) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
