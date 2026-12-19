-- 8680 Weighted bid scoring for tenders (Ariba gap #4: best-value award, not just lowest price).
-- Managers can define extra scoring criteria (quality, delivery, experience, ...) alongside price.
-- Price always counts as a criterion: price_weight_pct + sum(criteria weight_pct) = 100.
-- Price itself scores automatically (lowest bid = 100, others scaled); other criteria are scored
-- by hand once bids are opened. ps_tenders_list returns each bid's weighted_score for ranking,
-- and ps_tender_award is relaxed to compare against the top weighted score instead of raw price.

ALTER TABLE accounting.ps_tenders ADD COLUMN IF NOT EXISTS price_weight_pct integer NOT NULL DEFAULT 100;
ALTER TABLE accounting.ps_tenders ADD CONSTRAINT ps_tenders_price_weight_range CHECK (price_weight_pct BETWEEN 0 AND 100);

CREATE TABLE IF NOT EXISTS accounting.ps_tender_criteria (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  tender_id uuid NOT NULL REFERENCES accounting.ps_tenders(id) ON DELETE CASCADE,
  label text NOT NULL,
  weight_pct integer NOT NULL CHECK (weight_pct BETWEEN 1 AND 100),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ps_tender_criteria_tender_idx ON accounting.ps_tender_criteria(tender_id);
ALTER TABLE accounting.ps_tender_criteria ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.ps_tender_criteria FROM anon, authenticated;

CREATE TABLE IF NOT EXISTS accounting.ps_bid_scores (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  bid_id uuid NOT NULL REFERENCES accounting.ps_tender_bids(id) ON DELETE CASCADE,
  criterion_id uuid NOT NULL REFERENCES accounting.ps_tender_criteria(id) ON DELETE CASCADE,
  score integer NOT NULL CHECK (score BETWEEN 0 AND 100),
  scored_by uuid,
  scored_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (bid_id, criterion_id)
);
CREATE INDEX IF NOT EXISTS ps_bid_scores_bid_idx ON accounting.ps_bid_scores(bid_id);
ALTER TABLE accounting.ps_bid_scores ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.ps_bid_scores FROM anon, authenticated;

-- Replace a tender's scoring criteria. Only while it hasn't been opened yet, so bidders and
-- scorers can't see or react to the weights changing mid-process.
CREATE OR REPLACE FUNCTION accounting.ps_tender_criteria_save(p_tenant uuid, p_tender uuid, p_price_weight integer, p_criteria jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE t accounting.ps_tenders; v_total integer := coalesce(p_price_weight, 0); v_item jsonb; v_label text; v_weight integer; v_count integer := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = p_tender AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Tender not found'; END IF;
  IF t.status NOT IN ('draft', 'open') THEN RAISE EXCEPTION 'Scoring criteria can only be set before bids are opened'; END IF;
  IF p_price_weight IS NULL OR p_price_weight NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Price weight must be 0 to 100'; END IF;
  IF jsonb_typeof(coalesce(p_criteria, '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Bad criteria'; END IF;
  IF jsonb_array_length(coalesce(p_criteria, '[]'::jsonb)) > 6 THEN RAISE EXCEPTION 'At most 6 extra criteria'; END IF;
  DELETE FROM accounting.ps_tender_criteria WHERE tender_id = t.id;
  FOR v_item IN SELECT * FROM jsonb_array_elements(coalesce(p_criteria, '[]'::jsonb)) LOOP
    v_label := btrim(coalesce(v_item->>'label', ''));
    v_weight := nullif(v_item->>'weight_pct', '')::integer;
    IF v_label = '' THEN RAISE EXCEPTION 'Give each criterion a name'; END IF;
    IF v_weight IS NULL OR v_weight NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Each criterion needs a weight from 1 to 100'; END IF;
    v_count := v_count + 1;
    v_total := v_total + v_weight;
    INSERT INTO accounting.ps_tender_criteria (tenant_id, tender_id, label, weight_pct) VALUES (p_tenant, t.id, left(v_label, 120), v_weight);
  END LOOP;
  IF v_total <> 100 THEN RAISE EXCEPTION 'Price weight plus criteria weights must add up to 100 (currently %)', v_total; END IF;
  UPDATE accounting.ps_tenders SET price_weight_pct = p_price_weight WHERE id = t.id;
END;
$function$;

-- Score one bid against every extra criterion. Scoring only while bids are open for review,
-- before an award is made.
CREATE OR REPLACE FUNCTION accounting.ps_bid_score_save(p_tenant uuid, p_bid uuid, p_scores jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE b accounting.ps_tender_bids; t accounting.ps_tenders; v_item jsonb; v_crit uuid; v_score integer;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO b FROM accounting.ps_tender_bids WHERE id = p_bid AND tenant_id = p_tenant AND NOT withdrawn;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bid not found'; END IF;
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = b.tender_id FOR UPDATE;
  IF t.status <> 'opened' THEN RAISE EXCEPTION 'Open the bids before scoring them'; END IF;
  IF jsonb_typeof(coalesce(p_scores, '[]'::jsonb)) <> 'array' THEN RAISE EXCEPTION 'Bad scores'; END IF;
  FOR v_item IN SELECT * FROM jsonb_array_elements(coalesce(p_scores, '[]'::jsonb)) LOOP
    v_crit := nullif(v_item->>'criterion_id', '')::uuid;
    v_score := nullif(v_item->>'score', '')::integer;
    IF v_crit IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.ps_tender_criteria WHERE id = v_crit AND tender_id = t.id) THEN
      RAISE EXCEPTION 'Criterion not found on this tender';
    END IF;
    IF v_score IS NULL OR v_score NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Scores must be 0 to 100'; END IF;
    INSERT INTO accounting.ps_bid_scores (tenant_id, bid_id, criterion_id, score, scored_by)
      VALUES (p_tenant, b.id, v_crit, v_score, auth.uid())
      ON CONFLICT (bid_id, criterion_id) DO UPDATE SET score = excluded.score, scored_by = excluded.scored_by, scored_at = now();
  END LOOP;
END;
$function$;

-- Best value, not just lowest price: compare the chosen bid's weighted score against the top one.
CREATE OR REPLACE FUNCTION accounting.ps_tender_award(p_tenant uuid, p_tender uuid, p_bid uuid, p_note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE t accounting.ps_tenders; b accounting.ps_tender_bids; v_vendor uuid; v_po uuid; v_cc uuid;
  v_min_amount numeric; v_chosen_score numeric; v_top_score numeric;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('accounting.ps_tender_award', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO t FROM accounting.ps_tenders WHERE id = p_tender AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR t.status <> 'opened' THEN RAISE EXCEPTION 'Open the bids before awarding'; END IF;
  SELECT * INTO b FROM accounting.ps_tender_bids WHERE id = p_bid AND tender_id = t.id AND NOT withdrawn;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bid not found'; END IF;

  SELECT min(amount) INTO v_min_amount FROM accounting.ps_tender_bids WHERE tender_id = t.id AND NOT withdrawn;

  SELECT max(score_table.weighted_score) INTO v_top_score FROM (
    SELECT bid.id,
      (t.price_weight_pct * least(v_min_amount / bid.amount, 1) * 100
        + coalesce((SELECT sum(c.weight_pct * sc.score) FROM accounting.ps_tender_criteria c
            JOIN accounting.ps_bid_scores sc ON sc.criterion_id = c.id AND sc.bid_id = bid.id
            WHERE c.tender_id = t.id), 0)) / 100.0 AS weighted_score
    FROM accounting.ps_tender_bids bid WHERE bid.tender_id = t.id AND NOT bid.withdrawn
  ) score_table;

  v_chosen_score := (t.price_weight_pct * least(v_min_amount / b.amount, 1) * 100
      + coalesce((SELECT sum(c.weight_pct * sc.score) FROM accounting.ps_tender_criteria c
          JOIN accounting.ps_bid_scores sc ON sc.criterion_id = c.id AND sc.bid_id = b.id
          WHERE c.tender_id = t.id), 0)) / 100.0;

  IF v_chosen_score < v_top_score AND btrim(coalesce(p_note, '')) = '' THEN
    RAISE EXCEPTION 'This is not the top-scoring bid. Write down why it wins.';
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
$function$;

-- Surface criteria, per-bid scores and each bid's weighted_score so the screen can rank bids.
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
        'bid_count', (SELECT count(*) FROM accounting.ps_tender_bids b WHERE b.tender_id = t.id AND NOT b.withdrawn),
        'criteria', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'label', c.label, 'weight_pct', c.weight_pct) ORDER BY c.created_at)
          FROM accounting.ps_tender_criteria c WHERE c.tender_id = t.id), '[]'),
        'bids', CASE WHEN t.status IN ('opened', 'awarded') THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', ws.id, 'bidder', ws.bidder, 'email', ws.email, 'phone', ws.phone,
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

NOTIFY pgrst, 'reload schema';
