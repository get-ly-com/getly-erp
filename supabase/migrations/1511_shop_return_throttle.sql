-- 1511: The public return lookup counts tries per email like "Track my order" (commerce.track_attempts),
-- so it can't be used to guess orders: 8 tries per email per 15 minutes, 400 per shop per 10 minutes.
CREATE OR REPLACE FUNCTION commerce.return_throttle(p_tenant uuid, p_email text)
  RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_key text := md5('return:' || p_tenant::text || ':' || lower(btrim(coalesce(p_email, ''))));
BEGIN
  IF (SELECT count(*) FROM commerce.track_attempts WHERE tenant_id = p_tenant AND key = v_key AND created_at > now() - interval '15 minutes') >= 8
     OR (SELECT count(*) FROM commerce.track_attempts WHERE tenant_id = p_tenant AND created_at > now() - interval '10 minutes') >= 400 THEN
    RAISE EXCEPTION 'Too many tries. Please wait 15 minutes and try again.';
  END IF;
  INSERT INTO commerce.track_attempts (tenant_id, key) VALUES (p_tenant, v_key);
END $$;
REVOKE ALL ON FUNCTION commerce.return_throttle(uuid, text) FROM PUBLIC, anon, authenticated;

-- A wrong order number or email returns found:false instead of raising, so the counted try is kept
-- (an exception would roll the count back and let guesses through).
CREATE OR REPLACE FUNCTION commerce.shop_return_lookup(p_slug text, p_number text, p_email text)
  RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; o commerce.orders;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(btrim(p_slug)) AND enabled;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'This shop is not open'; END IF;
  IF coalesce(p_email, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter the email you used for the order'; END IF;
  PERFORM commerce.return_throttle(s.tenant_id, p_email);
  SELECT * INTO o FROM commerce.orders
  WHERE tenant_id = s.tenant_id AND channel = 'online' AND number::text = regexp_replace(btrim(coalesce(p_number, '')), '^#', '')
    AND lower(btrim(email)) = lower(btrim(coalesce(p_email, '')));
  IF o.id IS NULL THEN RETURN json_build_object('found', false, 'message', 'We couldn''t find that order. Check the order number and the email you used.'); END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RETURN json_build_object('found', false, 'message', 'This order was ' || o.status || ', so there is nothing to return.'); END IF;
  IF o.paid_at IS NULL THEN RETURN json_build_object('found', false, 'message', 'This order isn''t paid yet, so it can''t be returned. Contact the shop instead.'); END IF;
  IF o.created_at < now() - interval '30 days' THEN RETURN json_build_object('found', false, 'message', 'Returns are open for 30 days after you order. Contact the shop if something is wrong.'); END IF;
  RETURN json_build_object('found', true,
    'number', o.number, 'currency', o.currency, 'pickup_note', s.pickup_note, 'pickup', coalesce(s.pickup_enabled, false),
    'shop', s.shop_name,
    'open_request', (SELECT r.code FROM commerce.return_requests r WHERE r.order_id = o.id AND r.status = 'requested' LIMIT 1),
    'lines', coalesce((SELECT json_agg(json_build_object('line_id', l.id, 'name', l.name, 'quantity', l.quantity - l.returned,
        'unit', round(l.total / nullif(l.quantity, 0), 2)) ORDER BY l.position)
      FROM commerce.order_lines l WHERE l.order_id = o.id AND l.quantity - l.returned > 0), '[]'::json));
END $$;

CREATE OR REPLACE FUNCTION commerce.shop_request_return(p_slug text, p_data jsonb)
  RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s commerce.settings; o commerce.orders; x jsonb; ln commerce.order_lines; v_lines jsonb := '[]'; v_q int;
  v_reason text := left(nullif(btrim(coalesce(p_data->>'reason', '')), ''), 300);
  v_how text := coalesce(p_data->>'how', 'post'); v_code text;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(btrim(p_slug)) AND enabled;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'This shop is not open'; END IF;
  PERFORM commerce.return_throttle(s.tenant_id, p_data->>'email');
  SELECT * INTO o FROM commerce.orders
  WHERE tenant_id = s.tenant_id AND channel = 'online' AND number::text = regexp_replace(btrim(coalesce(p_data->>'number', '')), '^#', '')
    AND lower(btrim(email)) = lower(btrim(coalesce(p_data->>'email', ''))) FOR UPDATE;
  IF o.id IS NULL OR o.status IN ('cancelled', 'refunded') OR o.paid_at IS NULL OR o.created_at < now() - interval '30 days' THEN
    RETURN json_build_object('ok', false, 'message', 'This order can''t be returned online. Contact the shop.');
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.return_requests WHERE order_id = o.id AND status = 'requested') THEN
    RETURN json_build_object('ok', false, 'message', 'You already asked to return items from this order. The shop will be in touch.');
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
  RETURN json_build_object('ok', true, 'code', v_code, 'how', v_how, 'pickup_note', s.pickup_note);
END $$;
REVOKE ALL ON FUNCTION commerce.shop_return_lookup(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_return_lookup(text, text, text) TO anon, authenticated;
REVOKE ALL ON FUNCTION commerce.shop_request_return(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.shop_request_return(text, jsonb) TO anon, authenticated;
