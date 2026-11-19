-- 330: Public sector (pack public_sector): public tender portal with sealed bids. Run after 193b.
-- A tender has a closing time and an opening time (at or after closing). Once published, suppliers see it on the
-- organisation's public tender page and submit a bid. Bids are sealed: nobody in the organisation can see amounts,
-- names or even the bid list before the opening time - the table has no read access and the functions only return a
-- count until the tender is opened. Suppliers get a receipt code, and can withdraw with it before closing.
-- After the opening time an owner or admin opens the bids (recorded with who and when). Awarding a bid creates or
-- finds the supplier and raises a draft purchase order on the tender's fund and account.

ALTER TABLE accounting.ps_settings ADD COLUMN IF NOT EXISTS tender_token text UNIQUE;

CREATE TABLE accounting.ps_tenders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number text NOT NULL,
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  description text NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 5000),
  fund_id uuid REFERENCES accounting.funds(id),
  account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  estimate numeric CHECK (estimate >= 0),
  closes_at timestamptz NOT NULL,
  opens_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'open', 'opened', 'awarded', 'cancelled')),
  opened_by uuid,
  opened_at timestamptz,
  awarded_bid uuid,
  po_id uuid REFERENCES accounting.purchase_orders(id),
  award_note text CHECK (length(award_note) <= 1000),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (opens_at >= closes_at)
);

CREATE TABLE accounting.ps_tender_bids (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tender_id uuid NOT NULL REFERENCES accounting.ps_tenders(id) ON DELETE CASCADE,
  bidder text NOT NULL CHECK (length(btrim(bidder)) BETWEEN 1 AND 160),
  email text NOT NULL CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text CHECK (length(phone) <= 40),
  tax_number text CHECK (length(tax_number) <= 40),
  amount numeric NOT NULL CHECK (amount > 0),
  notes text CHECK (length(notes) <= 3000),
  receipt text NOT NULL UNIQUE,
  withdrawn boolean NOT NULL DEFAULT false,
  submitted_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON accounting.ps_tender_bids (tender_id);

ALTER TABLE accounting.ps_tenders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.ps_tenders FROM PUBLIC, anon, authenticated;
CREATE POLICY members_read ON accounting.ps_tenders FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()));
-- Sealed: RLS on, no policy, no grants. Only the functions below read bids, and only after opening.
ALTER TABLE accounting.ps_tender_bids ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.ps_tender_bids FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION accounting.ps_tender_save(p_tenant uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_close timestamptz := nullif(p_data->>'closes_at', '')::timestamptz;
  v_open timestamptz := coalesce(nullif(p_data->>'opens_at', '')::timestamptz, nullif(p_data->>'closes_at', '')::timestamptz); v_no text; v_fund uuid := nullif(p_data->>'fund_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'title', '')) = '' OR btrim(coalesce(p_data->>'description', '')) = '' THEN RAISE EXCEPTION 'Give the tender a title and say what you are buying'; END IF;
  IF v_close IS NULL OR v_close <= now() THEN RAISE EXCEPTION 'The closing time must be in the future'; END IF;
  IF v_open < v_close THEN RAISE EXCEPTION 'Bids can only be opened at or after the closing time'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant AND type IN ('expense', 'asset')) THEN
    RAISE EXCEPTION 'Pick the cost or asset account the purchase goes to';
  END IF;
  IF v_fund IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = v_fund AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a fund'; END IF;
  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 33001));
    v_no := 'TND-' || lpad(((SELECT count(*) FROM accounting.ps_tenders WHERE tenant_id = p_tenant) + 1)::text, 4, '0');
    INSERT INTO accounting.ps_tenders (tenant_id, number, title, description, fund_id, account_id, estimate, closes_at, opens_at)
      VALUES (p_tenant, v_no, btrim(left(p_data->>'title', 200)), btrim(left(p_data->>'description', 5000)), v_fund, (p_data->>'account_id')::uuid,
        nullif(p_data->>'estimate', '')::numeric, v_close, v_open) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ps_tenders SET title = btrim(left(p_data->>'title', 200)), description = btrim(left(p_data->>'description', 5000)), fund_id = v_fund,
      account_id = (p_data->>'account_id')::uuid, estimate = nullif(p_data->>'estimate', '')::numeric, closes_at = v_close, opens_at = v_open
    WHERE id = v_id AND tenant_id = p_tenant AND status = 'draft';
    IF NOT FOUND THEN RAISE EXCEPTION 'Only draft tenders can be changed'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_tender_status(p_tenant uuid, p_id uuid, p_action text, p_note text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t accounting.ps_tenders;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Tender not found'; END IF;
  IF p_action = 'publish' THEN
    IF t.status <> 'draft' THEN RAISE EXCEPTION 'Only drafts can be published'; END IF;
    IF t.closes_at <= now() THEN RAISE EXCEPTION 'The closing time has passed. Change it first.'; END IF;
    INSERT INTO accounting.ps_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
    UPDATE accounting.ps_settings SET tender_token = coalesce(tender_token, encode(extensions.gen_random_bytes(24), 'hex')) WHERE tenant_id = p_tenant;
    UPDATE accounting.ps_tenders SET status = 'open' WHERE id = t.id;
  ELSIF p_action = 'open_bids' THEN
    IF t.status <> 'open' THEN RAISE EXCEPTION 'Only published tenders can be opened'; END IF;
    IF now() < t.opens_at THEN RAISE EXCEPTION 'Bids stay sealed until %', to_char(t.opens_at, 'DD Mon YYYY HH24:MI'); END IF;
    UPDATE accounting.ps_tenders SET status = 'opened', opened_by = auth.uid(), opened_at = now() WHERE id = t.id;
  ELSIF p_action = 'cancel' THEN
    IF t.status IN ('awarded', 'cancelled') THEN RAISE EXCEPTION 'This tender is already %', t.status; END IF;
    IF btrim(coalesce(p_note, '')) = '' THEN RAISE EXCEPTION 'Give a reason for cancelling'; END IF;
    UPDATE accounting.ps_tenders SET status = 'cancelled', award_note = btrim(left(p_note, 1000)) WHERE id = t.id;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_tender_award(p_tenant uuid, p_tender uuid, p_bid uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE t accounting.ps_tenders; b accounting.ps_tender_bids; v_vendor uuid; v_po uuid; v_cc uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = p_tender AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR t.status <> 'opened' THEN RAISE EXCEPTION 'Open the bids before awarding'; END IF;
  SELECT * INTO b FROM accounting.ps_tender_bids WHERE id = p_bid AND tender_id = t.id AND NOT withdrawn;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bid not found'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.ps_tender_bids WHERE tender_id = t.id AND NOT withdrawn AND amount < b.amount) AND btrim(coalesce(p_note, '')) = '' THEN
    RAISE EXCEPTION 'This is not the lowest bid. Write down why it wins.';
  END IF;
  SELECT id INTO v_vendor FROM accounting.vendors WHERE tenant_id = p_tenant AND (lower(email) = lower(b.email) OR lower(name) = lower(b.bidder)) ORDER BY created_at LIMIT 1;
  IF v_vendor IS NULL THEN
    INSERT INTO accounting.vendors (tenant_id, name, email, phone, tax_number) VALUES (p_tenant, b.bidder, lower(b.email), b.phone, b.tax_number) RETURNING id INTO v_vendor;
  END IF;
  SELECT cost_center_id INTO v_cc FROM accounting.funds WHERE id = t.fund_id;
  v_po := accounting.save_purchase_order(p_tenant, NULL, v_vendor, current_date, NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', left(t.number || ' ' || t.title, 500), 'quantity', 1, 'unit_price', b.amount, 'account_id', t.account_id, 'cost_center_id', v_cc)),
    left('Awarded from tender ' || t.number, 500));
  UPDATE accounting.ps_tenders SET status = 'awarded', awarded_bid = b.id, po_id = v_po, award_note = nullif(btrim(left(p_note, 1000)), '') WHERE id = t.id;
  RETURN v_po;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_tenders_list(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', accounting.ps_can_edit(p_tenant),
    'tender_token', (SELECT tender_token FROM accounting.ps_settings WHERE tenant_id = p_tenant),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND type IN ('expense', 'asset') AND NOT coalesce(is_cash, false)), '[]'),
    'tenders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'number', t.number, 'title', t.title, 'description', t.description, 'fund_id', t.fund_id, 'fund', f.name,
        'account_id', t.account_id, 'estimate', t.estimate, 'closes_at', t.closes_at, 'opens_at', t.opens_at, 'status', t.status, 'opened_at', t.opened_at,
        'award_note', t.award_note, 'po_id', t.po_id, 'po_number', po.po_number,
        'bid_count', (SELECT count(*) FROM accounting.ps_tender_bids b WHERE b.tender_id = t.id AND NOT b.withdrawn),
        -- Sealed until opened
        'bids', CASE WHEN t.status IN ('opened', 'awarded') THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'bidder', b.bidder, 'email', b.email, 'phone', b.phone,
            'tax_number', b.tax_number, 'amount', b.amount, 'notes', b.notes, 'submitted_at', b.submitted_at, 'awarded', b.id = t.awarded_bid) ORDER BY b.amount)
          FROM accounting.ps_tender_bids b WHERE b.tender_id = t.id AND NOT b.withdrawn), '[]') END) ORDER BY t.created_at DESC)
      FROM accounting.ps_tenders t LEFT JOIN accounting.funds f ON f.id = t.fund_id LEFT JOIN accounting.purchase_orders po ON po.id = t.po_id WHERE t.tenant_id = p_tenant), '[]'));
END;
$$;

-- Public portal (no sign-in) -----------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ps_public_tenders(p_token text)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ps_settings;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE tender_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This tender page isn’t available'; END IF;
  RETURN jsonb_build_object('organisation', (SELECT name FROM public.tenants WHERE id = s.tenant_id), 'currency', accounting.base_currency(s.tenant_id),
    'tenders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'number', t.number, 'title', t.title, 'description', t.description, 'closes_at', t.closes_at,
        'opens_at', t.opens_at, 'status', CASE WHEN t.status = 'open' AND t.closes_at <= now() THEN 'closed' ELSE t.status END,
        'winner', CASE WHEN t.status = 'awarded' THEN (SELECT b.bidder FROM accounting.ps_tender_bids b WHERE b.id = t.awarded_bid) END,
        'winning_amount', CASE WHEN t.status = 'awarded' THEN (SELECT b.amount FROM accounting.ps_tender_bids b WHERE b.id = t.awarded_bid) END) ORDER BY t.closes_at DESC)
      FROM accounting.ps_tenders t WHERE t.tenant_id = s.tenant_id AND t.status IN ('open', 'opened', 'awarded') AND t.closes_at > now() - interval '180 days'), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_tender_bid(p_token text, p_tender uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ps_settings; t accounting.ps_tenders; v_receipt text := upper(encode(extensions.gen_random_bytes(8), 'hex'));
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE tender_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This tender page isn’t available'; END IF;
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = p_tender AND tenant_id = s.tenant_id FOR SHARE;
  IF NOT FOUND OR t.status <> 'open' THEN RAISE EXCEPTION 'This tender is not taking bids'; END IF;
  IF now() >= t.closes_at THEN RAISE EXCEPTION 'This tender closed on %', to_char(t.closes_at, 'DD Mon YYYY HH24:MI'); END IF;
  IF btrim(coalesce(p_data->>'bidder', '')) = '' THEN RAISE EXCEPTION 'Enter your company name'; END IF;
  IF coalesce(p_data->>'email', '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF coalesce(nullif(p_data->>'amount', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter your price'; END IF;
  IF (SELECT count(*) FROM accounting.ps_tender_bids WHERE tender_id = t.id AND lower(email) = lower(btrim(p_data->>'email')) AND NOT withdrawn) >= 3 THEN
    RAISE EXCEPTION 'You already have bids in. Withdraw one with its receipt code first.';
  END IF;
  INSERT INTO accounting.ps_tender_bids (tenant_id, tender_id, bidder, email, phone, tax_number, amount, notes, receipt)
    VALUES (s.tenant_id, t.id, btrim(left(p_data->>'bidder', 160)), lower(btrim(p_data->>'email')), nullif(btrim(left(p_data->>'phone', 40)), ''),
      nullif(btrim(left(p_data->>'tax_number', 40)), ''), round((p_data->>'amount')::numeric, 2), nullif(btrim(left(p_data->>'notes', 3000)), ''), v_receipt);
  RETURN jsonb_build_object('receipt', v_receipt, 'tender', t.number, 'closes_at', t.closes_at);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_tender_withdraw(p_token text, p_receipt text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ps_settings;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE tender_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This tender page isn’t available'; END IF;
  UPDATE accounting.ps_tender_bids b SET withdrawn = true FROM accounting.ps_tenders t
    WHERE b.receipt = upper(btrim(p_receipt)) AND b.tenant_id = s.tenant_id AND t.id = b.tender_id AND t.status = 'open' AND now() < t.closes_at AND NOT b.withdrawn;
  IF NOT FOUND THEN RAISE EXCEPTION 'No open bid with that receipt code (bids cannot be withdrawn after closing)'; END IF;
END;
$$;

DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['ps_tender_save(uuid,jsonb)', 'ps_tender_status(uuid,uuid,text,text)', 'ps_tender_award(uuid,uuid,uuid,text)', 'ps_tenders_list(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['ps_public_tenders(text)', 'ps_tender_bid(text,uuid,jsonb)', 'ps_tender_withdraw(text,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO anon, authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
