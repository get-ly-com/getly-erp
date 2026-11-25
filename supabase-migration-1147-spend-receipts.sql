-- 1147: Spend receipts. Snap or drop a receipt; it is read (by AI when the company has AI switched on in
-- Settings → AI, otherwise typed in) and matched to its card charge by rules:
--   amount  the same within 1 cent (within 3% when the receipt is in another currency)
--   date    within 5 days of the charge (cards post late)
--   merchant name similarity (pg_trgm) as the tie-breaker
-- One clear winner is linked automatically; anything less certain becomes ranked suggestions to confirm.
-- New card charges (statement import, Stripe Issuing) also look for a receipt that is waiting for them.

INSERT INTO storage.buckets (id, name, public) VALUES ('spend-receipts', 'spend-receipts', false) ON CONFLICT (id) DO NOTHING;

CREATE TABLE IF NOT EXISTS spend.receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  file_path text NOT NULL,
  file_name text,
  vendor text,
  receipt_date date,
  total numeric(14,2),
  currency text,
  tax numeric(14,2),
  read_by text NOT NULL DEFAULT 'manual' CHECK (read_by IN ('ai', 'manual')),
  status text NOT NULL DEFAULT 'unmatched' CHECK (status IN ('unmatched', 'matched', 'ignored')),
  txn_id uuid REFERENCES spend.card_transactions (id) ON DELETE SET NULL,
  matched_by text CHECK (matched_by IN ('auto', 'person')),
  match_score numeric(4,3),
  suggestions jsonb NOT NULL DEFAULT '[]',
  uploaded_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT receipts_file_in_tenant CHECK (file_path LIKE tenant_id::text || '/%')
);
CREATE INDEX IF NOT EXISTS receipts_tenant ON spend.receipts (tenant_id, status, created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS receipts_one_per_txn ON spend.receipts (txn_id) WHERE txn_id IS NOT NULL;
ALTER TABLE spend.receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON spend.receipts FROM PUBLIC, anon, authenticated;

-- Storage: a company's people with spend access can add and read receipts in their company's folder
CREATE OR REPLACE FUNCTION spend.can_use_receipt_file(p_name text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_tenant uuid;
BEGIN
  BEGIN v_tenant := split_part(p_name, '/', 1)::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = v_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin', 'accountant'))
      OR hr.handles_expenses(v_tenant);
END;
$function$;
DROP POLICY IF EXISTS spend_receipts_upload ON storage.objects;
CREATE POLICY spend_receipts_upload ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'spend-receipts' AND spend.can_use_receipt_file(name));
DROP POLICY IF EXISTS spend_receipts_read ON storage.objects;
CREATE POLICY spend_receipts_read ON storage.objects FOR SELECT TO authenticated USING (bucket_id = 'spend-receipts' AND spend.can_use_receipt_file(name));

-- Score every possible card charge for one receipt (best first)
CREATE OR REPLACE FUNCTION spend.receipt_candidates(p_receipt spend.receipts)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(jsonb_agg(c ORDER BY (c->>'score')::numeric DESC), '[]'::jsonb) FROM (
    SELECT jsonb_build_object('txn_id', t.id, 'merchant', t.merchant, 'txn_date', t.txn_date, 'amount', abs(t.amount),
      'card', cd.name, 'last4', cd.last4,
      'score', round((
        -- amount: exact is the main signal; a foreign-currency receipt gets a smaller amount score
        CASE WHEN abs(abs(t.amount) - p_receipt.total) <= 0.01 THEN 0.5 ELSE 0.35 END
        -- date: closer is better, nothing after 5 days
        + 0.3 * greatest(0, 1 - abs(t.txn_date - coalesce(p_receipt.receipt_date, t.txn_date))::numeric / 6)
        -- merchant: how alike the names are
        + 0.2 * coalesce(extensions.similarity(lower(coalesce(t.merchant, '')), lower(coalesce(p_receipt.vendor, ''))), 0)
      )::numeric, 3)) AS c
    FROM spend.card_transactions t
    JOIN spend.cards cd ON cd.id = t.card_id
    WHERE t.tenant_id = p_receipt.tenant_id
      AND p_receipt.total IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM spend.receipts r WHERE r.txn_id = t.id)
      AND (abs(abs(t.amount) - p_receipt.total) <= 0.01
           OR (p_receipt.currency IS NOT NULL AND abs(abs(t.amount) - p_receipt.total) <= p_receipt.total * 0.03))
      AND (p_receipt.receipt_date IS NULL OR abs(t.txn_date - p_receipt.receipt_date) <= 5)
    ORDER BY abs(abs(t.amount) - p_receipt.total), abs(t.txn_date - coalesce(p_receipt.receipt_date, t.txn_date))
    LIMIT 5
  ) x;
$function$;

-- Match one receipt: link automatically when there is one clear winner, else keep the ranked suggestions
CREATE OR REPLACE FUNCTION spend.receipt_match(p_receipt uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r spend.receipts;
  c jsonb;
  best numeric; second numeric;
BEGIN
  SELECT * INTO r FROM spend.receipts WHERE id = p_receipt FOR UPDATE;
  IF NOT FOUND OR r.status <> 'unmatched' THEN RETURN jsonb_build_object('status', coalesce(r.status, 'missing')); END IF;
  c := spend.receipt_candidates(r);
  best := (c->0->>'score')::numeric; second := coalesce((c->1->>'score')::numeric, 0);
  IF best >= 0.75 AND best - second >= 0.1 THEN
    UPDATE spend.receipts SET status = 'matched', txn_id = (c->0->>'txn_id')::uuid, matched_by = 'auto', match_score = best, suggestions = '[]' WHERE id = r.id;
    RETURN jsonb_build_object('status', 'matched', 'txn', c->0, 'score', best);
  END IF;
  UPDATE spend.receipts SET suggestions = c WHERE id = r.id;
  RETURN jsonb_build_object('status', 'unmatched', 'suggestions', c);
END;
$function$;

-- Add a receipt (after its file is uploaded) and try to match it
CREATE OR REPLACE FUNCTION spend.receipt_add(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  v_total numeric := nullif(p_data->>'total', '')::numeric;
  v_currency text := upper(nullif(btrim(coalesce(p_data->>'currency', '')), ''));
BEGIN
  PERFORM spend.require_handler(p_tenant);
  IF coalesce(p_data->>'file_path', '') NOT LIKE p_tenant::text || '/%' THEN RAISE EXCEPTION 'Upload the receipt first'; END IF;
  IF v_total IS NOT NULL AND (v_total <= 0 OR v_total > 10000000) THEN RAISE EXCEPTION 'The receipt total doesn’t look right'; END IF;
  IF v_currency IS NOT NULL AND v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Currency is a 3-letter code like USD'; END IF;
  INSERT INTO spend.receipts (tenant_id, file_path, file_name, vendor, receipt_date, total, currency, tax, read_by, uploaded_by)
  VALUES (p_tenant, p_data->>'file_path', left(p_data->>'file_name', 200), left(nullif(btrim(coalesce(p_data->>'vendor', '')), ''), 160),
    nullif(p_data->>'date', '')::date, v_total, v_currency, nullif(p_data->>'tax', '')::numeric,
    CASE WHEN p_data->>'read_by' = 'ai' THEN 'ai' ELSE 'manual' END, auth.uid())
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id) || spend.receipt_match(v_id);
END;
$function$;

-- Fix a receipt's details (then match again)
CREATE OR REPLACE FUNCTION spend.receipt_update(p_tenant uuid, p_receipt uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  UPDATE spend.receipts SET vendor = left(nullif(btrim(coalesce(p_data->>'vendor', '')), ''), 160), receipt_date = nullif(p_data->>'date', '')::date,
    total = nullif(p_data->>'total', '')::numeric, currency = upper(nullif(btrim(coalesce(p_data->>'currency', '')), '')),
    tax = nullif(p_data->>'tax', '')::numeric
  WHERE id = p_receipt AND tenant_id = p_tenant AND status = 'unmatched';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only unmatched receipts can be changed; unlink it first'; END IF;
  RETURN spend.receipt_match(p_receipt);
END;
$function$;

-- A person links (or unlinks, or ignores) a receipt
CREATE OR REPLACE FUNCTION spend.receipt_link(p_tenant uuid, p_receipt uuid, p_txn uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  IF p_txn IS NULL THEN
    UPDATE spend.receipts SET status = 'unmatched', txn_id = NULL, matched_by = NULL, match_score = NULL WHERE id = p_receipt AND tenant_id = p_tenant;
    RETURN spend.receipt_match(p_receipt) || jsonb_build_object('unlinked', true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM spend.card_transactions WHERE id = p_txn AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Card charge not found'; END IF;
  IF EXISTS (SELECT 1 FROM spend.receipts WHERE txn_id = p_txn AND id <> p_receipt) THEN RAISE EXCEPTION 'That charge already has a receipt'; END IF;
  UPDATE spend.receipts SET status = 'matched', txn_id = p_txn, matched_by = 'person', match_score = NULL, suggestions = '[]'
  WHERE id = p_receipt AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  RETURN jsonb_build_object('status', 'matched');
END;
$function$;

CREATE OR REPLACE FUNCTION spend.receipt_ignore(p_tenant uuid, p_receipt uuid, p_ignore boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  UPDATE spend.receipts SET status = CASE WHEN p_ignore THEN 'ignored' ELSE 'unmatched' END, txn_id = NULL, matched_by = NULL
  WHERE id = p_receipt AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  RETURN CASE WHEN p_ignore THEN jsonb_build_object('status', 'ignored') ELSE spend.receipt_match(p_receipt) END;
END;
$function$;

-- The Receipts screen: every receipt with its match, and the card charges still missing one
CREATE OR REPLACE FUNCTION spend.receipts_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM spend.require_handler(p_tenant);
  RETURN jsonb_build_object(
    'receipts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'file_path', r.file_path, 'file_name', r.file_name, 'vendor', r.vendor,
        'date', r.receipt_date, 'total', r.total, 'currency', r.currency, 'tax', r.tax, 'read_by', r.read_by, 'status', r.status,
        'matched_by', r.matched_by, 'match_score', r.match_score, 'suggestions', r.suggestions, 'created_at', r.created_at,
        'txn', CASE WHEN t.id IS NULL THEN NULL ELSE jsonb_build_object('id', t.id, 'merchant', t.merchant, 'txn_date', t.txn_date, 'amount', abs(t.amount), 'card', cd.name, 'last4', cd.last4) END)
      ORDER BY r.status = 'matched', r.created_at DESC)
      FROM (SELECT * FROM spend.receipts WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 300) r
      LEFT JOIN spend.card_transactions t ON t.id = r.txn_id LEFT JOIN spend.cards cd ON cd.id = t.card_id), '[]'::jsonb),
    'missing', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'merchant', t.merchant, 'txn_date', t.txn_date, 'amount', abs(t.amount), 'card', cd.name, 'last4', cd.last4) ORDER BY t.txn_date DESC)
      FROM (SELECT * FROM spend.card_transactions t WHERE t.tenant_id = p_tenant AND t.status NOT IN ('personal', 'ignored')
              AND NOT EXISTS (SELECT 1 FROM spend.receipts r WHERE r.txn_id = t.id) ORDER BY t.txn_date DESC LIMIT 200) t
      JOIN spend.cards cd ON cd.id = t.card_id), '[]'::jsonb),
    'ai', coalesce((SELECT jsonb_build_object('on', s.mode IS NOT NULL AND s.mode <> 'off') FROM core.ai_settings s WHERE s.tenant_id = p_tenant), '{"on": false}'::jsonb));
END;
$function$;

-- A new card charge looks for a receipt that is already waiting for it
CREATE OR REPLACE FUNCTION spend.receipt_on_new_txn()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r record;
BEGIN
  FOR r IN SELECT id FROM spend.receipts WHERE tenant_id = NEW.tenant_id AND status = 'unmatched' AND total IS NOT NULL
             AND abs(total - abs(NEW.amount)) <= greatest(0.01, total * 0.03)
             AND (receipt_date IS NULL OR abs(receipt_date - NEW.txn_date) <= 5) LOOP
    PERFORM spend.receipt_match(r.id);
  END LOOP;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS receipt_on_new_txn ON spend.card_transactions;
CREATE TRIGGER receipt_on_new_txn AFTER INSERT ON spend.card_transactions FOR EACH ROW EXECUTE FUNCTION spend.receipt_on_new_txn();

REVOKE ALL ON FUNCTION spend.receipt_candidates(spend.receipts) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.receipt_match(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.receipt_on_new_txn() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION spend.can_use_receipt_file(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION spend.can_use_receipt_file(text) TO authenticated;
REVOKE ALL ON FUNCTION spend.receipt_add(uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.receipt_update(uuid, uuid, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.receipt_link(uuid, uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.receipt_ignore(uuid, uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION spend.receipts_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION spend.receipt_add(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.receipt_update(uuid, uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.receipt_link(uuid, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.receipt_ignore(uuid, uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION spend.receipts_overview(uuid) TO authenticated;
