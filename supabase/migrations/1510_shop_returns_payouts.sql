-- 1510: Returns desk and payout matching (disruption round 2)
--  * commerce.return_requests: a shopper asks to return items from an online order on the shop's own site
--    (order number + email). The shop handles it at the Returns desk, which refunds through commerce.refund_order:
--    one step for the credit note, the restock and the money (cash from the till, card, bank or store credit).
--  * commerce.payout_lines: lines of a payment gateway payout file, matched to card payments and orders, so the
--    shop sees what was paid out, what the fees were and what is still unmatched. Rules only.

CREATE TABLE IF NOT EXISTS commerce.return_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  code text NOT NULL,
  lines jsonb NOT NULL,
  reason text NOT NULL,
  how text NOT NULL CHECK (how IN ('store', 'post')),
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'refunded', 'declined')),
  note text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
CREATE INDEX IF NOT EXISTS return_requests_open ON commerce.return_requests (tenant_id, status, created_at DESC);
ALTER TABLE commerce.return_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.return_requests FROM PUBLIC, anon, authenticated;

-- Public: the lines a shopper can still return. Needs the order number AND the email on the order.
CREATE OR REPLACE FUNCTION commerce.shop_return_lookup(p_slug text, p_number text, p_email text)
  RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; o commerce.orders;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(btrim(p_slug)) AND enabled;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'This shop is not open'; END IF;
  SELECT * INTO o FROM commerce.orders
  WHERE tenant_id = s.tenant_id AND channel = 'online' AND number::text = regexp_replace(btrim(coalesce(p_number, '')), '^#', '')
    AND lower(btrim(email)) = lower(btrim(coalesce(p_email, '')));
  IF o.id IS NULL THEN RAISE EXCEPTION 'We couldn''t find that order. Check the order number and the email you used.'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order was %, so there is nothing to return', o.status; END IF;
  IF o.paid_at IS NULL THEN RAISE EXCEPTION 'This order isn''t paid yet, so it can''t be returned. Contact the shop instead.'; END IF;
  IF o.created_at < now() - interval '30 days' THEN RAISE EXCEPTION 'Returns are open for 30 days after you order. Contact the shop if something is wrong.'; END IF;
  RETURN json_build_object(
    'number', o.number, 'currency', o.currency, 'pickup_note', s.pickup_note, 'pickup', coalesce(s.pickup_enabled, false),
    'open_request', (SELECT r.code FROM commerce.return_requests r WHERE r.order_id = o.id AND r.status = 'requested' LIMIT 1),
    'lines', coalesce((SELECT json_agg(json_build_object('line_id', l.id, 'name', l.name, 'quantity', l.quantity - l.returned,
        'unit', round(l.total / nullif(l.quantity, 0), 2)) ORDER BY l.position)
      FROM commerce.order_lines l WHERE l.order_id = o.id AND l.quantity - l.returned > 0), '[]'::json));
END $$;

-- Public: ask to return items. One open request per order; quantities checked against what is left to return.
CREATE OR REPLACE FUNCTION commerce.shop_request_return(p_slug text, p_data jsonb)
  RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; o commerce.orders; x jsonb; ln commerce.order_lines; v_lines jsonb := '[]'; v_q int;
  v_reason text := left(nullif(btrim(coalesce(p_data->>'reason', '')), ''), 300);
  v_how text := coalesce(p_data->>'how', 'post'); v_code text;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(btrim(p_slug)) AND enabled;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'This shop is not open'; END IF;
  SELECT * INTO o FROM commerce.orders
  WHERE tenant_id = s.tenant_id AND channel = 'online' AND number::text = regexp_replace(btrim(coalesce(p_data->>'number', '')), '^#', '')
    AND lower(btrim(email)) = lower(btrim(coalesce(p_data->>'email', ''))) FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'We couldn''t find that order. Check the order number and the email you used.'; END IF;
  IF o.status IN ('cancelled', 'refunded') OR o.paid_at IS NULL OR o.created_at < now() - interval '30 days' THEN
    RAISE EXCEPTION 'This order can''t be returned online. Contact the shop.';
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.return_requests WHERE order_id = o.id AND status = 'requested') THEN
    RAISE EXCEPTION 'You already asked to return items from this order. The shop will be in touch.';
  END IF;
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Tell the shop why you are returning it'; END IF;
  IF v_how NOT IN ('store', 'post') THEN v_how := 'post'; END IF;
  IF v_how = 'store' AND NOT coalesce(s.pickup_enabled, false) THEN v_how := 'post'; END IF;
  IF jsonb_typeof(p_data->'lines') <> 'array' THEN RAISE EXCEPTION 'Choose what to return'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_data->'lines') LIMIT 50 LOOP
    v_q := CASE WHEN coalesce(x->>'quantity', '') ~ '^\d{1,4}$' THEN (x->>'quantity')::int ELSE 0 END;
    CONTINUE WHEN v_q = 0;
    IF coalesce(x->>'line_id', '') !~* '^[0-9a-f-]{36}$' THEN RAISE EXCEPTION 'Choose what to return'; END IF;
    SELECT * INTO ln FROM commerce.order_lines WHERE id = (x->>'line_id')::uuid AND order_id = o.id;
    IF ln.id IS NULL OR v_q > ln.quantity - ln.returned THEN RAISE EXCEPTION 'You can return up to % of %', greatest(coalesce(ln.quantity - ln.returned, 0), 0), coalesce(ln.name, 'that item'); END IF;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('line_id', ln.id, 'name', ln.name, 'quantity', v_q));
  END LOOP;
  IF jsonb_array_length(v_lines) = 0 THEN RAISE EXCEPTION 'Choose at least one item to return'; END IF;
  v_code := 'R' || o.number || '-' || upper(substr(md5(gen_random_uuid()::text), 1, 4));
  INSERT INTO commerce.return_requests (tenant_id, order_id, code, lines, reason, how)
  VALUES (s.tenant_id, o.id, v_code, v_lines, v_reason, v_how);
  RETURN json_build_object('code', v_code, 'how', v_how, 'pickup_note', s.pickup_note);
END $$;

CREATE OR REPLACE FUNCTION commerce.list_return_requests(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'code', r.code, 'order_id', r.order_id, 'number', o.number,
      'customer_name', o.customer_name, 'email', o.email, 'lines', r.lines, 'reason', r.reason, 'how', r.how, 'status', r.status,
      'note', r.note, 'created_at', r.created_at, 'currency', o.currency) ORDER BY (r.status = 'requested') DESC, r.created_at DESC)
    FROM commerce.return_requests r JOIN commerce.orders o ON o.id = r.order_id
    WHERE r.tenant_id = p_tenant AND (r.status = 'requested' OR r.updated_at > now() - interval '60 days')), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION commerce.set_return_request(p_tenant uuid, p_id uuid, p_status text, p_note text)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role <> 'viewer'), 'You can’t change returns');
  IF p_status NOT IN ('requested', 'refunded', 'declined') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE commerce.return_requests SET status = p_status, note = left(nullif(btrim(coalesce(p_note, '')), ''), 300), updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return not found'; END IF;
  RETURN commerce.list_return_requests(p_tenant);
END $$;

-- ---------------------------------------------------------------- payouts
CREATE TABLE IF NOT EXISTS commerce.payout_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  batch text NOT NULL,
  paid_on date,
  reference text,
  description text,
  gross numeric NOT NULL DEFAULT 0,
  fee numeric NOT NULL DEFAULT 0,
  net numeric NOT NULL DEFAULT 0,
  order_id uuid REFERENCES commerce.orders(id) ON DELETE SET NULL,
  match_rule text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS payout_lines_tenant ON commerce.payout_lines (tenant_id, batch);
ALTER TABLE commerce.payout_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON commerce.payout_lines FROM PUBLIC, anon, authenticated;

-- Match one payout line to an online order: card payment reference, then an order number in the text,
-- then a single paid order with the same amount within 10 days before the payout. Each order matches once.
CREATE OR REPLACE FUNCTION commerce.match_payout_line(p_tenant uuid, l commerce.payout_lines)
  RETURNS TABLE (order_id uuid, rule text) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v uuid; n text;
BEGIN
  IF nullif(l.reference, '') IS NOT NULL THEN
    SELECT cp.order_id INTO v FROM commerce.card_payments cp
    WHERE cp.tenant_id = p_tenant AND cp.order_id IS NOT NULL AND (cp.provider_ref = l.reference OR cp.reference = l.reference) LIMIT 1;
    IF v IS NOT NULL THEN order_id := v; rule := 'Gateway reference'; RETURN NEXT; RETURN; END IF;
  END IF;
  n := substring(coalesce(l.description, '') || ' ' || coalesce(l.reference, '') from '#?\m(\d{3,9})\M');
  IF n IS NOT NULL THEN
    SELECT o.id INTO v FROM commerce.orders o WHERE o.tenant_id = p_tenant AND o.number::text = n AND o.channel = 'online' LIMIT 1;
    IF v IS NOT NULL THEN order_id := v; rule := 'Order number'; RETURN NEXT; RETURN; END IF;
  END IF;
  IF l.gross > 0 AND l.paid_on IS NOT NULL THEN
    SELECT min(o.id::text)::uuid INTO v FROM commerce.orders o
    WHERE o.tenant_id = p_tenant AND o.channel = 'online' AND o.paid_at IS NOT NULL
      AND round(o.paid_amount, 2) = round(l.gross, 2)
      AND o.paid_at::date BETWEEN l.paid_on - 10 AND l.paid_on
      AND NOT EXISTS (SELECT 1 FROM commerce.payout_lines p WHERE p.tenant_id = p_tenant AND p.order_id = o.id)
    HAVING count(*) = 1;
    IF v IS NOT NULL THEN order_id := v; rule := 'Same amount and date'; RETURN NEXT; RETURN; END IF;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION commerce.import_payout(p_tenant uuid, p_batch text, p_rows jsonb)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE x jsonb; l commerce.payout_lines; m record; v_batch text := left(nullif(btrim(coalesce(p_batch, '')), ''), 80); v_n int := 0;
  num_re text := '^-?\d{1,12}(\.\d{1,4})?$';
BEGIN
  PERFORM access.check(p_tenant, true, EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin', 'member')), 'You can’t import payouts');
  IF v_batch IS NULL THEN RAISE EXCEPTION 'Name this payout, for example the payout date'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no lines'; END IF;
  IF jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Import up to 5,000 lines at a time'; END IF;
  DELETE FROM commerce.payout_lines WHERE tenant_id = p_tenant AND batch = v_batch;
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    l := NULL;
    l.id := gen_random_uuid(); l.tenant_id := p_tenant; l.batch := v_batch;
    l.paid_on := CASE WHEN coalesce(x->>'date', '') ~ '^\d{4}-\d{2}-\d{2}' THEN left(x->>'date', 10)::date END;
    l.reference := left(nullif(btrim(coalesce(x->>'reference', '')), ''), 120);
    l.description := left(nullif(btrim(coalesce(x->>'description', '')), ''), 300);
    l.gross := CASE WHEN replace(coalesce(x->>'gross', ''), ',', '') ~ num_re THEN replace(x->>'gross', ',', '')::numeric ELSE 0 END;
    l.fee := abs(CASE WHEN replace(coalesce(x->>'fee', ''), ',', '') ~ num_re THEN replace(x->>'fee', ',', '')::numeric ELSE 0 END);
    l.net := CASE WHEN replace(coalesce(x->>'net', ''), ',', '') ~ num_re THEN replace(x->>'net', ',', '')::numeric ELSE l.gross - l.fee END;
    SELECT * INTO m FROM commerce.match_payout_line(p_tenant, l);
    l.order_id := m.order_id; l.match_rule := m.rule;
    INSERT INTO commerce.payout_lines (id, tenant_id, batch, paid_on, reference, description, gross, fee, net, order_id, match_rule)
    VALUES (l.id, l.tenant_id, l.batch, l.paid_on, l.reference, l.description, l.gross, l.fee, l.net, l.order_id, l.match_rule);
    v_n := v_n + 1;
  END LOOP;
  RETURN commerce.payout_report(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.payout_report(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'batches', coalesce((SELECT jsonb_agg(b ORDER BY b->>'last' DESC) FROM (
      SELECT jsonb_build_object('batch', batch, 'lines', count(*), 'matched', count(order_id), 'gross', sum(gross), 'fee', sum(fee), 'net', sum(net),
        'last', max(created_at)) b FROM commerce.payout_lines WHERE tenant_id = p_tenant GROUP BY batch) q), '[]'::jsonb),
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'batch', p.batch, 'paid_on', p.paid_on, 'reference', p.reference,
        'description', p.description, 'gross', p.gross, 'fee', p.fee, 'net', p.net, 'order_id', p.order_id, 'number', o.number,
        'order_total', o.paid_amount, 'rule', p.match_rule) ORDER BY p.paid_on DESC NULLS LAST, p.created_at DESC)
      FROM (SELECT * FROM commerce.payout_lines WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 1000) p
      LEFT JOIN commerce.orders o ON o.id = p.order_id), '[]'::jsonb),
    -- Paid online orders in the last 60 days that no payout line covers yet
    'unpaid_out', coalesce((SELECT jsonb_agg(jsonb_build_object('order_id', o.id, 'number', o.number, 'paid_at', o.paid_at, 'amount', o.paid_amount,
        'method', o.payment_method) ORDER BY o.paid_at DESC)
      FROM commerce.orders o WHERE o.tenant_id = p_tenant AND o.channel = 'online' AND o.paid_at > now() - interval '60 days'
        AND o.payment_method = 'card_online'
        AND NOT EXISTS (SELECT 1 FROM commerce.payout_lines p WHERE p.tenant_id = p_tenant AND p.order_id = o.id)), '[]'::jsonb));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY array['commerce.list_return_requests(uuid)', 'commerce.set_return_request(uuid,uuid,text,text)',
    'commerce.import_payout(uuid,text,jsonb)', 'commerce.payout_report(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION commerce.match_payout_line(uuid, commerce.payout_lines) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.shop_return_lookup(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_return_lookup(text, text, text) TO anon, authenticated;
REVOKE ALL ON FUNCTION commerce.shop_request_return(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_request_return(text, jsonb) TO anon, authenticated;
