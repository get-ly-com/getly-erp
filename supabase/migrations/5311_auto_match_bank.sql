-- 5311 Auto-Match Bank (wave 2, pain: "bank reconciliation never matches")
-- The bank feed screen (106) scores each line against open invoices and bills (accounting.feed_candidates) but every
-- match is one click at a time and nothing says how well matching is going. Added:
--   feed_sure_matches  lines whose best match is certain: the exact amount owed AND the invoice/bill number in the
--                      bank text (score 85+), with no close second (next best at least 25 points lower)
--   feed_accept_sure   posts the chosen sure lines through the normal accept_feed_line (payments recorded as usual)
--   feed_match_stats   how many lines were matched, posted by rule, by hand, or are still waiting (last 90 days)

CREATE OR REPLACE FUNCTION accounting.feed_sure_matches(p_tenant uuid, p_account uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object('txn_id', t.id, 'date', t.txn_date, 'description', t.description,
        'amount', t.amount, 'kind', c1.kind, 'target_id', c1.target_id, 'label', c1.label, 'confidence', c1.confidence)
        ORDER BY t.txn_date), '[]')
    FROM accounting.feed_transactions t
    CROSS JOIN LATERAL (SELECT * FROM accounting.feed_candidates(p_tenant, t.id) LIMIT 1) c1
    LEFT JOIN LATERAL (SELECT confidence FROM accounting.feed_candidates(p_tenant, t.id) OFFSET 1 LIMIT 1) c2 ON true
    WHERE t.tenant_id = p_tenant AND t.status = 'review'
      AND (p_account IS NULL OR t.account_id = p_account)
      AND c1.confidence >= 85 AND c1.owed = abs(t.amount)
      AND (c2.confidence IS NULL OR c2.confidence <= c1.confidence - 25));
END $$;

CREATE OR REPLACE FUNCTION accounting.feed_accept_sure(p_tenant uuid, p_txns uuid[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  x uuid; c record; second int; amt numeric; v_ok int := 0; v_skip int := 0; v_fail jsonb := '[]';
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_txns IS NULL OR cardinality(p_txns) = 0 THEN RAISE EXCEPTION 'Choose the lines to match'; END IF;
  IF cardinality(p_txns) > 500 THEN RAISE EXCEPTION 'Match up to 500 lines at a time'; END IF;
  FOREACH x IN ARRAY p_txns LOOP
    -- Check again at the moment of posting: the line may have changed since the list was shown
    SELECT amount INTO amt FROM accounting.feed_transactions WHERE id = x AND tenant_id = p_tenant AND status = 'review';
    IF NOT FOUND THEN v_skip := v_skip + 1; CONTINUE; END IF;
    SELECT * INTO c FROM accounting.feed_candidates(p_tenant, x) LIMIT 1;
    SELECT confidence INTO second FROM accounting.feed_candidates(p_tenant, x) OFFSET 1 LIMIT 1;
    IF c.target_id IS NULL OR c.confidence < 85 OR c.owed <> abs(amt) OR (second IS NOT NULL AND second > c.confidence - 25) THEN
      v_skip := v_skip + 1; second := NULL; CONTINUE;
    END IF;
    second := NULL;
    BEGIN
      PERFORM accounting.accept_feed_line(p_tenant, x, NULL,
        CASE WHEN c.kind = 'invoice' THEN c.target_id END, CASE WHEN c.kind = 'bill' THEN c.target_id END, NULL, NULL);
      v_ok := v_ok + 1;
    EXCEPTION WHEN others THEN
      v_fail := v_fail || jsonb_build_object('txn_id', x, 'error', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('matched', v_ok, 'skipped', v_skip, 'failed', v_fail);
END $$;

CREATE OR REPLACE FUNCTION accounting.feed_match_stats(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (
    SELECT jsonb_build_object(
      'total', count(*),
      'waiting', count(*) FILTER (WHERE status = 'review'),
      'matched', count(*) FILTER (WHERE status = 'matched'),
      'posted', count(*) FILTER (WHERE status = 'posted'),
      'by_rule', count(*) FILTER (WHERE status IN ('matched', 'posted') AND rule_id IS NOT NULL),
      'ignored', count(*) FILTER (WHERE status = 'ignored'),
      'done_pct', CASE WHEN count(*) FILTER (WHERE status <> 'ignored') = 0 THEN NULL
        ELSE round(100.0 * count(*) FILTER (WHERE status IN ('matched', 'posted')) / count(*) FILTER (WHERE status <> 'ignored')) END)
    FROM accounting.feed_transactions
    WHERE tenant_id = p_tenant AND txn_date >= current_date - 90);
END $$;

REVOKE ALL ON FUNCTION accounting.feed_sure_matches(uuid, uuid), accounting.feed_accept_sure(uuid, uuid[]),
  accounting.feed_match_stats(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.feed_sure_matches(uuid, uuid), accounting.feed_accept_sure(uuid, uuid[]),
  accounting.feed_match_stats(uuid) TO authenticated;
