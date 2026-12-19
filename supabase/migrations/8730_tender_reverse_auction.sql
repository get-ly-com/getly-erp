-- 8730 Reverse auctions for tenders (Ariba gap #4). A tender can run as a live auction instead
-- of one round of sealed bids: bidders see their own rank and the current leading price in real
-- time and can resubmit a lower price any number of times. A bid that lands close to the
-- deadline pushes it back (anti-sniping), up to a cap. Award, scoring and the rest of the tender
-- lifecycle are unchanged and reuse the existing sealed-tender machinery once the auction ends.

ALTER TABLE accounting.ps_tenders ADD COLUMN IF NOT EXISTS is_auction boolean NOT NULL DEFAULT false;
ALTER TABLE accounting.ps_tenders ADD COLUMN IF NOT EXISTS extend_minutes integer NOT NULL DEFAULT 5;
ALTER TABLE accounting.ps_tenders ADD COLUMN IF NOT EXISTS extend_window_minutes integer NOT NULL DEFAULT 5;
ALTER TABLE accounting.ps_tenders ADD COLUMN IF NOT EXISTS max_extensions integer NOT NULL DEFAULT 12;
ALTER TABLE accounting.ps_tenders ADD COLUMN IF NOT EXISTS extension_count integer NOT NULL DEFAULT 0;
DO $$ BEGIN
  ALTER TABLE accounting.ps_tenders ADD CONSTRAINT ps_tenders_auction_ranges CHECK (
    extend_minutes BETWEEN 1 AND 60 AND extend_window_minutes BETWEEN 1 AND 60 AND max_extensions BETWEEN 0 AND 50);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Accept tender-save fields for auction mode, and validate the auction settings. Everything else
-- about a tender (title, dates, account, fund, estimate) is unchanged.
CREATE OR REPLACE FUNCTION accounting.ps_tender_save(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_close timestamptz := nullif(p_data->>'closes_at', '')::timestamptz;
  v_open timestamptz := coalesce(nullif(p_data->>'opens_at', '')::timestamptz, nullif(p_data->>'closes_at', '')::timestamptz); v_no text; v_fund uuid := nullif(p_data->>'fund_id', '')::uuid;
  v_auction boolean := coalesce((p_data->>'is_auction')::boolean, false);
  v_extend_min integer := coalesce(nullif(p_data->>'extend_minutes', '')::integer, 5);
  v_extend_win integer := coalesce(nullif(p_data->>'extend_window_minutes', '')::integer, 5);
  v_max_ext integer := coalesce(nullif(p_data->>'max_extensions', '')::integer, 12);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF btrim(coalesce(p_data->>'title', '')) = '' OR btrim(coalesce(p_data->>'description', '')) = '' THEN RAISE EXCEPTION 'Give the tender a title and say what you are buying'; END IF;
  IF v_close IS NULL OR v_close <= now() THEN RAISE EXCEPTION 'The closing time must be in the future'; END IF;
  IF v_open < v_close THEN RAISE EXCEPTION 'Bids can only be opened at or after the closing time'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant AND type IN ('expense', 'asset')) THEN
    RAISE EXCEPTION 'Pick the cost or asset account the purchase goes to';
  END IF;
  IF v_fund IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = v_fund AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a fund'; END IF;
  IF v_extend_min NOT BETWEEN 1 AND 60 OR v_extend_win NOT BETWEEN 1 AND 60 OR v_max_ext NOT BETWEEN 0 AND 50 THEN RAISE EXCEPTION 'Bad auction settings'; END IF;
  IF v_auction AND v_open <> v_close THEN RAISE EXCEPTION 'An auction opens the moment it closes: bids are never sealed'; END IF;
  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 33001));
    v_no := 'TND-' || lpad(((SELECT count(*) FROM accounting.ps_tenders WHERE tenant_id = p_tenant) + 1)::text, 4, '0');
    INSERT INTO accounting.ps_tenders (tenant_id, number, title, description, fund_id, account_id, estimate, closes_at, opens_at, is_auction, extend_minutes, extend_window_minutes, max_extensions)
      VALUES (p_tenant, v_no, btrim(left(p_data->>'title', 200)), btrim(left(p_data->>'description', 5000)), v_fund, (p_data->>'account_id')::uuid,
        nullif(p_data->>'estimate', '')::numeric, v_close, v_open, v_auction, v_extend_min, v_extend_win, v_max_ext) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ps_tenders SET title = btrim(left(p_data->>'title', 200)), description = btrim(left(p_data->>'description', 5000)), fund_id = v_fund,
      account_id = (p_data->>'account_id')::uuid, estimate = nullif(p_data->>'estimate', '')::numeric, closes_at = v_close, opens_at = v_open,
      is_auction = v_auction, extend_minutes = v_extend_min, extend_window_minutes = v_extend_win, max_extensions = v_max_ext
    WHERE id = v_id AND tenant_id = p_tenant AND status = 'draft';
    IF NOT FOUND THEN RAISE EXCEPTION 'Only draft tenders can be changed'; END IF;
  END IF;
  RETURN v_id;
END;
$function$;

-- Sealed submission (unchanged) plus live auction rebidding: unlimited resubmits, each one must
-- beat the bidder's own last price, and a late bid pushes the deadline back.
CREATE OR REPLACE FUNCTION accounting.ps_tender_bid(p_token text, p_tender uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE s accounting.ps_settings; t accounting.ps_tenders; v_receipt text := upper(encode(extensions.gen_random_bytes(8), 'hex'));
  v_amount numeric; v_email text; v_prior_best numeric; v_new_close timestamptz;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE tender_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This tender page isn’t available'; END IF;
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = p_tender AND tenant_id = s.tenant_id FOR UPDATE;
  IF NOT FOUND OR t.status <> 'open' THEN RAISE EXCEPTION 'This tender is not taking bids'; END IF;
  IF now() >= t.closes_at THEN RAISE EXCEPTION 'This tender closed on %', to_char(t.closes_at, 'DD Mon YYYY HH24:MI'); END IF;
  IF btrim(coalesce(p_data->>'bidder', '')) = '' THEN RAISE EXCEPTION 'Enter your company name'; END IF;
  v_email := lower(btrim(p_data->>'email'));
  IF v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  v_amount := nullif(p_data->>'amount', '')::numeric;
  IF coalesce(v_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter your price'; END IF;

  IF t.is_auction THEN
    SELECT min(amount) INTO v_prior_best FROM accounting.ps_tender_bids WHERE tender_id = t.id AND lower(email) = v_email AND NOT withdrawn;
    IF v_prior_best IS NOT NULL AND v_amount >= v_prior_best THEN
      RAISE EXCEPTION 'Your new bid must be lower than your current bid of %', v_prior_best;
    END IF;
    -- supersede the bidder's standing bid (if any) so "not withdrawn" always means "current"
    UPDATE accounting.ps_tender_bids SET withdrawn = true WHERE tender_id = t.id AND lower(email) = v_email AND NOT withdrawn;
  ELSE
    IF (SELECT count(*) FROM accounting.ps_tender_bids WHERE tender_id = t.id AND lower(email) = v_email AND NOT withdrawn) >= 3 THEN
      RAISE EXCEPTION 'You already have bids in. Withdraw one with its receipt code first.';
    END IF;
  END IF;

  INSERT INTO accounting.ps_tender_bids (tenant_id, tender_id, bidder, email, phone, tax_number, amount, notes, receipt)
    VALUES (s.tenant_id, t.id, btrim(left(p_data->>'bidder', 160)), v_email, nullif(btrim(left(p_data->>'phone', 40)), ''),
      nullif(btrim(left(p_data->>'tax_number', 40)), ''), round(v_amount, 2), nullif(btrim(left(p_data->>'notes', 3000)), ''), v_receipt);

  IF t.is_auction AND t.closes_at - now() <= (t.extend_window_minutes || ' minutes')::interval AND t.extension_count < t.max_extensions THEN
    v_new_close := t.closes_at + (t.extend_minutes || ' minutes')::interval;
    -- opens_at tracks closes_at for an auction (bids are never sealed), so both move together
    UPDATE accounting.ps_tenders SET closes_at = v_new_close, opens_at = v_new_close, extension_count = extension_count + 1 WHERE id = t.id;
  ELSE
    v_new_close := t.closes_at;
  END IF;

  RETURN jsonb_build_object('receipt', v_receipt, 'tender', t.number, 'closes_at', v_new_close);
END;
$function$;

-- One bidder's own standing in a live auction: their current price, rank and the leading price,
-- authenticated with the receipt code from their last bid (same secret the sealed flow uses for
-- withdrawal). Never reveals who else is bidding.
CREATE OR REPLACE FUNCTION accounting.ps_auction_status(p_token text, p_tender uuid, p_receipt text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE s accounting.ps_settings; t accounting.ps_tenders; v_email text; v_amount numeric; v_rank integer; v_count integer; v_leading numeric;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE tender_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This tender page isn’t available'; END IF;
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = p_tender AND tenant_id = s.tenant_id;
  IF NOT FOUND OR NOT t.is_auction THEN RAISE EXCEPTION 'Not a live auction'; END IF;
  SELECT lower(email) INTO v_email FROM accounting.ps_tender_bids WHERE tender_id = t.id AND receipt = upper(btrim(p_receipt));
  IF v_email IS NULL THEN RAISE EXCEPTION 'Receipt code not recognised'; END IF;
  SELECT amount INTO v_amount FROM accounting.ps_tender_bids WHERE tender_id = t.id AND lower(email) = v_email AND NOT withdrawn;
  IF v_amount IS NULL THEN RAISE EXCEPTION 'That bid was replaced by a later one. Use the receipt from your latest bid.'; END IF;
  SELECT count(*) INTO v_count FROM accounting.ps_tender_bids WHERE tender_id = t.id AND NOT withdrawn;
  SELECT count(*) + 1 INTO v_rank FROM accounting.ps_tender_bids WHERE tender_id = t.id AND NOT withdrawn AND amount < v_amount;
  SELECT min(amount) INTO v_leading FROM accounting.ps_tender_bids WHERE tender_id = t.id AND NOT withdrawn;
  RETURN jsonb_build_object('your_amount', v_amount, 'your_rank', v_rank, 'bid_count', v_count, 'leading_amount', v_leading,
    'is_leading', v_amount = v_leading, 'closes_at', t.closes_at, 'status', CASE WHEN t.status = 'open' AND t.closes_at <= now() THEN 'closed' ELSE t.status END);
END;
$function$;

-- Staff can watch a live auction's bids as they come in (not sealed), and see the auction fields.
CREATE OR REPLACE FUNCTION accounting.ps_tenders_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', accounting.ps_can_edit(p_tenant),
    'tender_token', (SELECT tender_token FROM accounting.ps_settings WHERE tenant_id = p_tenant),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND type IN ('expense', 'asset') AND NOT coalesce(is_cash, false)), '[]'),
    'tenders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'number', t.number, 'title', t.title, 'description', t.description, 'fund_id', t.fund_id, 'fund', f.name,
        'account_id', t.account_id, 'estimate', t.estimate, 'closes_at', t.closes_at, 'opens_at', t.opens_at, 'status', t.status, 'opened_at', t.opened_at,
        'award_note', t.award_note, 'po_id', t.po_id, 'po_number', po.po_number, 'price_weight_pct', t.price_weight_pct,
        'is_auction', t.is_auction, 'extend_minutes', t.extend_minutes, 'extend_window_minutes', t.extend_window_minutes,
        'max_extensions', t.max_extensions, 'extension_count', t.extension_count,
        'bid_count', (SELECT count(*) FROM accounting.ps_tender_bids b WHERE b.tender_id = t.id AND NOT b.withdrawn),
        'criteria', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'label', c.label, 'weight_pct', c.weight_pct) ORDER BY c.created_at)
          FROM accounting.ps_tender_criteria c WHERE c.tender_id = t.id), '[]'),
        'bids', CASE WHEN t.status IN ('opened', 'awarded') OR (t.is_auction AND t.status = 'open') THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', ws.id, 'bidder', ws.bidder, 'email', ws.email, 'phone', ws.phone,
            'tax_number', ws.tax_number, 'amount', ws.amount, 'notes', ws.notes, 'submitted_at', ws.submitted_at, 'awarded', ws.id = t.awarded_bid,
            'scores', coalesce((SELECT jsonb_object_agg(sc.criterion_id, sc.score) FROM accounting.ps_bid_scores sc WHERE sc.bid_id = ws.id), '{}'),
            'weighted_score', ws.weighted_score) ORDER BY ws.weighted_score DESC NULLS LAST, ws.amount)
          FROM (
            SELECT b.*, round(((t.price_weight_pct * least((SELECT min(amount) FROM accounting.ps_tender_bids WHERE tender_id = t.id AND NOT withdrawn) / b.amount, 1) * 100
              + coalesce((SELECT sum(c.weight_pct * sc.score) FROM accounting.ps_tender_criteria c
                  JOIN accounting.ps_bid_scores sc ON sc.criterion_id = c.id AND sc.bid_id = b.id WHERE c.tender_id = t.id), 0)) / 100.0)::numeric, 1) AS weighted_score
            FROM accounting.ps_tender_bids b WHERE b.tender_id = t.id AND NOT b.withdrawn
          ) ws), '[]') END) ORDER BY t.created_at DESC)
      FROM accounting.ps_tenders t LEFT JOIN accounting.funds f ON f.id = t.fund_id LEFT JOIN accounting.purchase_orders po ON po.id = t.po_id WHERE t.tenant_id = p_tenant), '[]'));
END;
$function$;

-- Public listing gains is_auction and closes_at reflects live extensions (closes_at column already
-- updates in place, so no change needed there beyond exposing the flag).
CREATE OR REPLACE FUNCTION accounting.ps_public_tenders(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE s accounting.ps_settings;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE tender_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This tender page isn’t available'; END IF;
  RETURN jsonb_build_object('organisation', (SELECT name FROM public.tenants WHERE id = s.tenant_id), 'currency', accounting.base_currency(s.tenant_id),
    'tenders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'number', t.number, 'title', t.title, 'description', t.description, 'closes_at', t.closes_at,
        'opens_at', t.opens_at, 'is_auction', t.is_auction, 'status', CASE WHEN t.status = 'open' AND t.closes_at <= now() THEN 'closed' ELSE t.status END,
        'winner', CASE WHEN t.status = 'awarded' THEN (SELECT b.bidder FROM accounting.ps_tender_bids b WHERE b.id = t.awarded_bid) END,
        'winning_amount', CASE WHEN t.status = 'awarded' THEN (SELECT b.amount FROM accounting.ps_tender_bids b WHERE b.id = t.awarded_bid) END) ORDER BY t.closes_at DESC)
      FROM accounting.ps_tenders t WHERE t.tenant_id = s.tenant_id AND t.status IN ('open', 'opened', 'awarded') AND t.closes_at > now() - interval '180 days'), '[]'));
END;
$function$;

-- Public wrapper so anonymous bidders can poll their live rank (same pattern as 8632/8633:
-- anon has no USAGE on the accounting schema).
CREATE OR REPLACE FUNCTION public.ps_auction_status(p_token text, p_tender uuid, p_receipt text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT accounting.ps_auction_status(p_token, p_tender, p_receipt)
$$;
REVOKE ALL ON FUNCTION public.ps_auction_status(text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.ps_auction_status(text, uuid, text) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
