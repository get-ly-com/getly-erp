-- 855: Click and collect. Shoppers order on the web shop (pages/shop/[slug]) and pick up in a store.
-- What already existed and is reused:
--   * Checkout already has a fulfilment field: 'delivery' or 'pickup' (migration 806, commerce.storefront_fulfilment_totals).
--     "Pickup" is the collect in store option. This adds a store and an optional collection slot to it.
--   * There is no separate stock reservation. An online order takes stock the moment checkout issues its invoice
--     (accounting.sync_invoice_stock), and voiding that invoice (commerce.cancel_order) puts it back where it came from.
--     Invoice lines already accept a location_id, so a collection order takes the stock from the chosen store's location.
--   * The ready message goes out through the existing senders: marketing.sends (transactional email) and the
--     SMS queue (marketing.sms_campaigns / sms_messages), the same way the car wash "ready" text works.
-- New: commerce.cc_settings, cc_stores, cc_orders, cc_events, the staff RPCs, two public RPCs, and a guarded text
-- patch of commerce.shop_checkout (three small additions, each must be found or nothing changes).

-- Settings: one row per company
CREATE TABLE IF NOT EXISTS commerce.cc_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT true,
  uncollected_days INT NOT NULL DEFAULT 7 CHECK (uncollected_days BETWEEN 1 AND 60),
  send_email BOOLEAN NOT NULL DEFAULT true,
  send_sms BOOLEAN NOT NULL DEFAULT false,
  ready_note TEXT CHECK (char_length(ready_note) <= 300),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID
);

-- Stores that offer collection. Each one is a stock location.
CREATE TABLE IF NOT EXISTS commerce.cc_stores (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  location_id UUID NOT NULL REFERENCES inventory.locations(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  address TEXT CHECK (char_length(address) <= 300),
  phone TEXT CHECK (char_length(phone) <= 40),
  timezone TEXT NOT NULL DEFAULT 'UTC' CHECK (char_length(timezone) <= 64),
  hours JSONB NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(hours) = 'object'),
  prep_minutes INT NOT NULL DEFAULT 120 CHECK (prep_minutes BETWEEN 0 AND 20160),
  slot_minutes INT NOT NULL DEFAULT 60 CHECK (slot_minutes IN (0, 15, 30, 60, 120, 240)),
  slot_capacity INT CHECK (slot_capacity BETWEEN 1 AND 1000),
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, location_id)
);

-- One row per collection order, next to commerce.orders
CREATE TABLE IF NOT EXISTS commerce.cc_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL UNIQUE REFERENCES commerce.orders(id) ON DELETE CASCADE,
  store_id UUID REFERENCES commerce.cc_stores(id) ON DELETE SET NULL,
  location_id UUID,
  store_name TEXT CHECK (char_length(store_name) <= 120),
  slot_start TIMESTAMPTZ,
  slot_end TIMESTAMPTZ,
  status TEXT NOT NULL DEFAULT 'to_pick' CHECK (status IN ('to_pick', 'ready', 'collected', 'not_collected')),
  pickup_code TEXT CHECK (pickup_code ~ '^[0-9]{6}$'),
  token TEXT NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(16), 'hex'),
  wrong_codes INT NOT NULL DEFAULT 0,
  ready_at TIMESTAMPTZ,
  ready_by UUID,
  hold_until TIMESTAMPTZ,
  extended_times INT NOT NULL DEFAULT 0,
  message_sent_at TIMESTAMPTZ,
  message_channels TEXT CHECK (char_length(message_channels) <= 200),
  collected_at TIMESTAMPTZ,
  collected_by UUID,
  collected_name TEXT CHECK (char_length(collected_name) <= 120),
  closed_at TIMESTAMPTZ,
  closed_by UUID,
  closed_reason TEXT CHECK (char_length(closed_reason) <= 300),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS cc_orders_live_code ON commerce.cc_orders (tenant_id, pickup_code) WHERE status = 'ready';
CREATE INDEX IF NOT EXISTS cc_orders_tenant_status ON commerce.cc_orders (tenant_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS cc_orders_store_slot ON commerce.cc_orders (store_id, slot_start);

CREATE TABLE IF NOT EXISTS commerce.cc_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  cc_id UUID NOT NULL REFERENCES commerce.cc_orders(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('created', 'ready', 'message', 'wrong_code', 'collected', 'extended', 'restocked', 'cancelled', 'resent')),
  detail TEXT CHECK (char_length(detail) <= 500),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS cc_events_cc ON commerce.cc_events (cc_id, created_at);

ALTER TABLE commerce.cc_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.cc_stores ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.cc_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.cc_events ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['cc_settings', 'cc_stores', 'cc_orders', 'cc_events'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON commerce.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON commerce.%I FOR SELECT USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;
REVOKE ALL ON commerce.cc_settings, commerce.cc_stores, commerce.cc_orders, commerce.cc_events FROM anon;
GRANT SELECT ON commerce.cc_settings, commerce.cc_stores, commerce.cc_orders, commerce.cc_events TO authenticated;

-- ---------------------------------------------------------------- helpers

CREATE OR REPLACE FUNCTION commerce.cc_uuid(p_value text)
RETURNS uuid LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN btrim(coalesce(p_value, '')) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    THEN btrim(p_value)::uuid END;
$$;

CREATE OR REPLACE FUNCTION commerce.cc_settings_row(p_tenant uuid)
RETURNS commerce.cc_settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_settings;
BEGIN
  SELECT * INTO c FROM commerce.cc_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN
    c.tenant_id := p_tenant; c.enabled := false; c.uncollected_days := 7; c.send_email := true; c.send_sms := false;
  END IF;
  RETURN c;
END $$;

-- Opening hours: {"0": null, "1": {"open": "09:00", "close": "18:00"}, ...} with 0 = Sunday
CREATE OR REPLACE FUNCTION commerce.cc_clean_hours(p_hours jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE d INT; h JSONB; v_out JSONB := '{}'::jsonb;
BEGIN
  IF p_hours IS NULL OR jsonb_typeof(p_hours) <> 'object' THEN RETURN v_out; END IF;
  FOR d IN 0..6 LOOP
    h := p_hours -> d::text;
    CONTINUE WHEN h IS NULL OR jsonb_typeof(h) <> 'object';
    IF coalesce(h->>'open', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' OR coalesce(h->>'close', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' THEN
      RAISE EXCEPTION 'Enter opening hours as times like 09:00 and 18:00';
    END IF;
    IF (h->>'open')::time >= (h->>'close')::time THEN RAISE EXCEPTION 'Closing time must be after opening time'; END IF;
    v_out := v_out || jsonb_build_object(d::text, jsonb_build_object('open', h->>'open', 'close', h->>'close'));
  END LOOP;
  RETURN v_out;
END $$;

-- Collection slots for the next p_days days, after the preparation time, inside opening hours
CREATE OR REPLACE FUNCTION commerce.cc_slots(p_store commerce.cc_stores, p_days int)
RETURNS TABLE (s_start timestamptz, s_end timestamptz, taken int)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d INT; v_day DATE; h JSONB; t TIMESTAMP; v_close TIMESTAMP; v_step INTERVAL; v_earliest TIMESTAMPTZ;
BEGIN
  IF p_store.slot_minutes IS NULL OR p_store.slot_minutes = 0 THEN RETURN; END IF;
  v_step := make_interval(mins => p_store.slot_minutes);
  v_earliest := now() + make_interval(mins => p_store.prep_minutes);
  FOR d IN 0..greatest(least(p_days, 31), 1) - 1 LOOP
    v_day := (now() AT TIME ZONE p_store.timezone)::date + d;
    h := p_store.hours -> extract(dow FROM v_day)::int::text;
    CONTINUE WHEN h IS NULL OR jsonb_typeof(h) <> 'object';
    t := v_day + (h->>'open')::time;
    v_close := v_day + (h->>'close')::time;
    WHILE t + v_step <= v_close LOOP
      s_start := t AT TIME ZONE p_store.timezone;
      s_end := (t + v_step) AT TIME ZONE p_store.timezone;
      IF s_start >= v_earliest THEN
        SELECT count(*)::int INTO taken FROM commerce.cc_orders c
          WHERE c.store_id = p_store.id AND c.slot_start = s_start AND c.status <> 'not_collected';
        RETURN NEXT;
      END IF;
      t := t + v_step;
    END LOOP;
  END LOOP;
END $$;

-- Read the store and slot a shopper picked (shared by the checkout hooks)
CREATE OR REPLACE FUNCTION commerce.cc_pick(p_tenant uuid, p_data jsonb, OUT st commerce.cc_stores, OUT v_slot timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_settings := commerce.cc_settings_row(p_tenant); v_store UUID; x RECORD;
BEGIN
  IF coalesce(p_data->>'fulfilment', '') <> 'pickup' OR NOT c.enabled
     OR NOT EXISTS (SELECT 1 FROM commerce.cc_stores WHERE tenant_id = p_tenant AND active) THEN
    RETURN;
  END IF;
  v_store := commerce.cc_uuid(p_data->>'collect_store');
  IF v_store IS NULL THEN RAISE EXCEPTION 'Choose the store you will collect from'; END IF;
  SELECT * INTO st FROM commerce.cc_stores WHERE id = v_store AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'That store is not taking collection orders right now. Choose another store.'; END IF;
  IF nullif(btrim(coalesce(p_data->>'collect_slot', '')), '') IS NOT NULL THEN
    BEGIN
      v_slot := (p_data->>'collect_slot')::timestamptz;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'Choose a collection time from the list';
    END;
    SELECT * INTO x FROM commerce.cc_slots(st, 14) s WHERE s.s_start = v_slot;
    IF NOT FOUND THEN RAISE EXCEPTION 'That collection time is no longer open. Choose another time.'; END IF;
    IF st.slot_capacity IS NOT NULL AND x.taken >= st.slot_capacity THEN
      RAISE EXCEPTION 'That collection time is full. Choose another time.';
    END IF;
  END IF;
END $$;

-- Checkout hook 1: invoice lines for a collection order take their stock from the store's location
CREATE OR REPLACE FUNCTION commerce.cc_checkout_lines(p_tenant uuid, p_data jsonb, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p RECORD; r RECORD; v_have INT;
BEGIN
  SELECT * INTO p FROM commerce.cc_pick(p_tenant, p_data);
  IF (p.st).id IS NULL THEN RETURN p_lines; END IF;
  FOR r IN
    SELECT (l->>'item_id')::uuid AS item_id, sum((l->>'quantity')::numeric)::int AS q, min(coalesce(l->>'description', l->>'name')) AS nm
    FROM jsonb_array_elements(p_lines) l WHERE coalesce(l->>'item_id', '') <> '' GROUP BY 1
  LOOP
    SELECT quantity INTO v_have FROM inventory.stock_levels WHERE item_id = r.item_id AND location_id = (p.st).location_id;
    IF coalesce(v_have, 0) < r.q THEN
      RAISE EXCEPTION '% has only % of % to collect. Choose another store, fewer items or delivery.',
        (p.st).name, greatest(coalesce(v_have, 0), 0), r.nm;
    END IF;
  END LOOP;
  RETURN (SELECT coalesce(jsonb_agg(CASE WHEN coalesce(l->>'item_id', '') <> '' THEN l || jsonb_build_object('location_id', (p.st).location_id) ELSE l END ORDER BY n), '[]'::jsonb)
          FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(l, n));
END $$;

-- Checkout hook 2: every pickup order joins the collection queue (store left empty when no stores are set up)
CREATE OR REPLACE FUNCTION commerce.cc_after_checkout(p_tenant uuid, p_order uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p RECORD; v_id UUID;
BEGIN
  IF coalesce(p_data->>'fulfilment', '') <> 'pickup' THEN RETURN; END IF;
  SELECT * INTO p FROM commerce.cc_pick(p_tenant, p_data);
  INSERT INTO commerce.cc_orders (tenant_id, order_id, store_id, location_id, store_name, slot_start, slot_end)
    VALUES (p_tenant, p_order, (p.st).id, (p.st).location_id, (p.st).name, p.v_slot,
      CASE WHEN p.v_slot IS NOT NULL THEN p.v_slot + make_interval(mins => (p.st).slot_minutes) END)
    RETURNING id INTO v_id;
  INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail, created_by)
    VALUES (p_tenant, v_id, 'created', coalesce('Collect from ' || (p.st).name, 'Collect from the shop'), NULL);
END $$;

-- Checkout hook 3: what the thank-you screen shows
CREATE OR REPLACE FUNCTION commerce.cc_checkout_info(p_order uuid)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_build_object('token', c.token, 'store', c.store_name, 'address', s.address, 'slot_start', c.slot_start, 'slot_end', c.slot_end,
    'prep_minutes', s.prep_minutes)
  FROM commerce.cc_orders c LEFT JOIN commerce.cc_stores s ON s.id = c.store_id WHERE c.order_id = p_order;
$$;

-- When an order is cancelled or refunded anywhere (for example on the Orders page), close its collection
CREATE OR REPLACE FUNCTION commerce.cc_on_order_status()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.status IN ('cancelled', 'refunded') AND OLD.status IS DISTINCT FROM NEW.status THEN
    UPDATE commerce.cc_orders SET status = 'not_collected', closed_at = coalesce(closed_at, now()),
      closed_reason = coalesce(closed_reason, left('Order ' || NEW.status || coalesce(': ' || NEW.cancel_reason, ''), 300)), updated_at = now()
      WHERE order_id = NEW.id AND status IN ('to_pick', 'ready');
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS cc_order_status ON commerce.orders;
CREATE TRIGGER cc_order_status AFTER UPDATE OF status ON commerce.orders FOR EACH ROW EXECUTE FUNCTION commerce.cc_on_order_status();

-- The "ready for collection" message, through the existing email and SMS senders
CREATE OR REPLACE FUNCTION commerce.cc_send_ready(p_id uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c commerce.cc_orders; o commerce.orders; st commerce.cc_stores; cs commerce.cc_settings; s commerce.settings;
  v_shop TEXT; v_where TEXT; v_link TEXT; v_text TEXT; v_html TEXT; v_sent TEXT[] := '{}'; camp UUID; md TEXT; v_hello TEXT;
BEGIN
  SELECT * INTO c FROM commerce.cc_orders WHERE id = p_id;
  IF NOT FOUND OR c.status <> 'ready' THEN RETURN NULL; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = c.order_id;
  SELECT * INTO st FROM commerce.cc_stores WHERE id = c.store_id;
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = c.tenant_id;
  cs := commerce.cc_settings_row(c.tenant_id);
  IF coalesce(demo.is_demo_tenant(c.tenant_id), false) THEN RETURN 'not sent (demo company)'; END IF;
  v_shop := coalesce(s.shop_name, marketing.company_name(c.tenant_id));
  v_where := coalesce(c.store_name, v_shop) || coalesce(', ' || st.address, '');
  v_link := accounting.app_url() || '/shop/collect/' || c.token;
  v_hello := 'Hi ' || coalesce(split_part(o.customer_name, ' ', 1), 'there') || ',';
  v_text := v_hello || E'\n\n' || 'Your order #' || o.number || ' from ' || v_shop || ' is ready to collect at ' || v_where || '.'
    || E'\n\n' || 'Your pickup code is ' || c.pickup_code || '. Show it at the counter.'
    || CASE WHEN o.paid_at IS NULL THEN E'\n\n' || 'Please pay ' || o.currency || ' ' || to_char(o.total - o.paid_amount, 'FM999999990.00') || ' when you collect.' ELSE '' END
    || coalesce(E'\n\n' || nullif(btrim(cs.ready_note), ''), '')
    || E'\n\n' || 'Your code and QR code: ' || v_link || E'\n\n' || v_shop;

  IF cs.send_email AND o.email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    BEGIN
      v_html := '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
        || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
        || '<p style="margin:0 0 16px;">' || marketing.esc(v_hello) || '</p>'
        || '<p style="margin:0 0 16px;">Your order #' || o.number || ' from ' || marketing.esc(v_shop) || ' is ready to collect at ' || marketing.esc(v_where) || '.</p>'
        || '<p style="margin:0 0 6px;color:#55555e;">Your pickup code</p>'
        || '<p style="margin:0 0 20px;font-size:34px;font-weight:700;letter-spacing:6px;">' || c.pickup_code || '</p>'
        || CASE WHEN o.paid_at IS NULL THEN '<p style="margin:0 0 16px;">Please pay ' || marketing.esc(o.currency || ' ' || to_char(o.total - o.paid_amount, 'FM999999990.00')) || ' when you collect.</p>' ELSE '' END
        || coalesce('<p style="margin:0 0 16px;">' || marketing.esc(nullif(btrim(cs.ready_note), '')) || '</p>', '')
        || '<p style="margin:0 0 8px;"><a href="' || marketing.esc(v_link) || '" style="display:inline-block;background:#16140f;color:#ffffff;text-decoration:none;padding:12px 22px;border-radius:8px;font-weight:600;">Show my QR code</a></p>'
        || '</td></tr><tr><td style="padding:0 32px 24px;font-size:12px;color:#8a8a94;">' || marketing.esc(v_shop) || '</td></tr></table></body></html>';
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
        VALUES (c.tenant_id, 'transactional', 'email', lower(o.email), left(o.customer_name, 120),
          left('Your order #' || o.number || ' is ready to collect', 200), v_text, v_html, auth.uid());
      v_sent := v_sent || 'email'::text;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Click and collect email for % skipped: %', p_id, SQLERRM;
    END;
  END IF;

  IF cs.send_sms AND nullif(btrim(coalesce(o.phone, '')), '') IS NOT NULL THEN
    BEGIN
      md := coalesce((SELECT mode FROM marketing.sms_connections WHERE tenant_id = c.tenant_id), 'test');
      INSERT INTO marketing.sms_campaigns (tenant_id, name, body, status, mode, launched_at, created_by)
        VALUES (c.tenant_id, left('Ready to collect #' || o.number, 120),
          left(v_shop || ': order #' || o.number || ' is ready to collect at ' || coalesce(c.store_name, v_shop) || '. Pickup code ' || c.pickup_code || '. ' || v_link, 1000),
          'sending', md, now(), auth.uid()) RETURNING id INTO camp;
      INSERT INTO marketing.sms_messages (tenant_id, campaign_id, phone, name, status, next_attempt_at)
        VALUES (c.tenant_id, camp, btrim(o.phone), o.customer_name, 'queued', now());
      v_sent := v_sent || 'sms'::text;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Click and collect text for % skipped: %', p_id, SQLERRM;
    END;
  END IF;

  IF cardinality(v_sent) > 0 THEN
    UPDATE commerce.cc_orders SET message_sent_at = now(), message_channels = array_to_string(v_sent, ', ') WHERE id = p_id;
    RETURN array_to_string(v_sent, ', ');
  END IF;
  RETURN 'not sent (no email or phone)';
END $$;

-- One collection order as the page shows it
CREATE OR REPLACE FUNCTION commerce.cc_row(p_id uuid)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_build_object(
    'id', c.id, 'order_id', c.order_id, 'number', o.number, 'customer_name', o.customer_name, 'email', o.email, 'phone', o.phone,
    'total', o.total, 'currency', o.currency, 'payment_method', o.payment_method, 'paid', o.paid_at IS NOT NULL,
    'to_pay', greatest(o.total - o.paid_amount, 0), 'order_status', o.status,
    'store_id', c.store_id, 'store_name', c.store_name, 'slot_start', c.slot_start, 'slot_end', c.slot_end,
    'status', c.status, 'pickup_code', c.pickup_code, 'token', c.token, 'wrong_codes', c.wrong_codes,
    'ready_at', c.ready_at, 'hold_until', c.hold_until, 'extended_times', c.extended_times,
    'due_at', CASE WHEN c.status = 'ready' THEN coalesce(c.hold_until, c.ready_at + make_interval(days => cs.uncollected_days)) END,
    'overdue', c.status = 'ready' AND now() > coalesce(c.hold_until, c.ready_at + make_interval(days => cs.uncollected_days)),
    'message_sent_at', c.message_sent_at, 'message_channels', c.message_channels,
    'collected_at', c.collected_at, 'collected_by', grc.person_name(c.collected_by), 'collected_name', c.collected_name,
    'closed_at', c.closed_at, 'closed_reason', c.closed_reason, 'created_at', c.created_at, 'note', o.note,
    'items', (SELECT coalesce(json_agg(json_build_object('name', l.name, 'sku', l.sku, 'quantity', l.quantity) ORDER BY l.position), '[]'::json)
              FROM commerce.order_lines l WHERE l.order_id = o.id))
  FROM commerce.cc_orders c JOIN commerce.orders o ON o.id = c.order_id
  CROSS JOIN LATERAL commerce.cc_settings_row(c.tenant_id) cs
  WHERE c.id = p_id;
$$;

-- ---------------------------------------------------------------- staff RPCs

CREATE OR REPLACE FUNCTION commerce.cc_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE cs commerce.cc_settings; v_manage BOOLEAN := false; s commerce.settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  cs := commerce.cc_settings_row(p_tenant);
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = p_tenant;
  BEGIN
    PERFORM accounting.require_manager(p_tenant);
    v_manage := true;
  EXCEPTION WHEN others THEN
    v_manage := false;
  END;
  RETURN json_build_object(
    'can_manage', v_manage,
    'shop', json_build_object('saved', s.tenant_id IS NOT NULL, 'enabled', coalesce(s.enabled, false), 'slug', s.slug,
      'pickup_enabled', coalesce(s.pickup_enabled, false), 'currency', s.currency),
    'settings', json_build_object('saved', EXISTS (SELECT 1 FROM commerce.cc_settings WHERE tenant_id = p_tenant), 'enabled', cs.enabled,
      'uncollected_days', cs.uncollected_days, 'send_email', cs.send_email, 'send_sms', cs.send_sms, 'ready_note', cs.ready_note),
    'stores', (SELECT coalesce(json_agg(json_build_object('id', st.id, 'location_id', st.location_id, 'location', l.name, 'name', st.name,
        'address', st.address, 'phone', st.phone, 'timezone', st.timezone, 'hours', st.hours, 'prep_minutes', st.prep_minutes,
        'slot_minutes', st.slot_minutes, 'slot_capacity', st.slot_capacity, 'active', st.active,
        'open_orders', (SELECT count(*) FROM commerce.cc_orders c WHERE c.store_id = st.id AND c.status IN ('to_pick', 'ready')))
        ORDER BY st.active DESC, st.name), '[]'::json)
      FROM commerce.cc_stores st JOIN inventory.locations l ON l.id = st.location_id WHERE st.tenant_id = p_tenant),
    'locations', (SELECT coalesce(json_agg(json_build_object('id', l.id, 'name', l.name, 'is_main', l.is_main) ORDER BY l.is_main DESC, l.name), '[]'::json)
      FROM inventory.locations l WHERE l.tenant_id = p_tenant AND l.active),
    'orders', (SELECT coalesce(json_agg(commerce.cc_row(c.id) ORDER BY c.status = 'ready' DESC, coalesce(c.slot_start, c.created_at)), '[]'::json)
      FROM (SELECT id, status, slot_start, created_at FROM commerce.cc_orders
            WHERE tenant_id = p_tenant AND (status IN ('to_pick', 'ready') OR coalesce(collected_at, closed_at, created_at) > now() - interval '30 days')
            ORDER BY created_at DESC LIMIT 500) c),
    'people', grc.people(p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION commerce.cc_save_settings(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_enabled BOOLEAN := coalesce((p_data->>'enabled')::boolean, true);
  v_days INT;
  v_email BOOLEAN := coalesce((p_data->>'send_email')::boolean, true);
  v_sms BOOLEAN := coalesce((p_data->>'send_sms')::boolean, false);
  v_note TEXT := commerce.clean(p_data->>'ready_note', 301);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  BEGIN
    v_days := coalesce(nullif(btrim(p_data->>'uncollected_days'), '')::int, 7);
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the number of days as a whole number';
  END;
  IF v_days < 1 OR v_days > 60 THEN RAISE EXCEPTION 'Choose between 1 and 60 days before an order counts as not collected'; END IF;
  IF char_length(v_note) > 300 THEN RAISE EXCEPTION 'Keep the extra message under 300 characters'; END IF;
  INSERT INTO commerce.cc_settings (tenant_id, enabled, uncollected_days, send_email, send_sms, ready_note, updated_at, updated_by)
    VALUES (p_tenant, v_enabled, v_days, v_email, v_sms, v_note, now(), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, uncollected_days = EXCLUDED.uncollected_days,
    send_email = EXCLUDED.send_email, send_sms = EXCLUDED.send_sms, ready_note = EXCLUDED.ready_note, updated_at = now(), updated_by = auth.uid();
  -- Collection needs the pickup choice on the web shop
  IF v_enabled THEN
    UPDATE commerce.settings SET pickup_enabled = true, updated_at = now() WHERE tenant_id = p_tenant AND NOT pickup_enabled;
  END IF;
  RETURN commerce.cc_overview(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.cc_save_store(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID := commerce.cc_uuid(p_data->>'id');
  v_loc UUID := commerce.cc_uuid(p_data->>'location_id');
  l inventory.locations;
  v_name TEXT := commerce.clean(p_data->>'name', 121);
  v_address TEXT := commerce.clean(p_data->>'address', 301);
  v_phone TEXT := commerce.clean(p_data->>'phone', 41);
  v_tz TEXT := coalesce(commerce.clean(p_data->>'timezone', 64), 'UTC');
  v_hours JSONB := commerce.cc_clean_hours(p_data->'hours');
  v_prep INT; v_slot INT; v_cap INT;
  v_active BOOLEAN := coalesce((p_data->>'active')::boolean, true);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO l FROM inventory.locations WHERE id = v_loc AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the stock location this store sells from'; END IF;
  v_name := coalesce(v_name, l.name);
  IF char_length(v_name) > 120 THEN RAISE EXCEPTION 'Keep the store name under 120 characters'; END IF;
  IF char_length(v_address) > 300 THEN RAISE EXCEPTION 'Keep the address under 300 characters'; END IF;
  IF char_length(v_phone) > 40 THEN RAISE EXCEPTION 'Enter a phone number up to 40 characters'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = v_tz) THEN RAISE EXCEPTION 'Choose a time zone from the list'; END IF;
  BEGIN
    v_prep := coalesce(nullif(btrim(p_data->>'prep_minutes'), '')::int, 120);
    v_slot := coalesce(nullif(btrim(p_data->>'slot_minutes'), '')::int, 60);
    v_cap := nullif(btrim(coalesce(p_data->>'slot_capacity', '')), '')::int;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the times and the slot limit as whole numbers';
  END;
  IF v_prep < 0 OR v_prep > 20160 THEN RAISE EXCEPTION 'Preparation time is between 0 minutes and 14 days'; END IF;
  IF v_slot NOT IN (0, 15, 30, 60, 120, 240) THEN RAISE EXCEPTION 'Choose a slot length from the list'; END IF;
  IF v_cap IS NOT NULL AND (v_cap < 1 OR v_cap > 1000) THEN RAISE EXCEPTION 'Orders per slot is between 1 and 1000, or leave it empty'; END IF;
  IF v_active AND v_hours = '{}'::jsonb THEN RAISE EXCEPTION 'Add the opening hours for at least one day'; END IF;

  IF v_id IS NULL THEN
    IF EXISTS (SELECT 1 FROM commerce.cc_stores WHERE tenant_id = p_tenant AND location_id = v_loc) THEN
      RAISE EXCEPTION '% is already set up for collection', l.name;
    END IF;
    INSERT INTO commerce.cc_stores (tenant_id, location_id, name, address, phone, timezone, hours, prep_minutes, slot_minutes, slot_capacity, active)
      VALUES (p_tenant, v_loc, v_name, v_address, v_phone, v_tz, v_hours, v_prep, v_slot, v_cap, v_active);
  ELSE
    IF EXISTS (SELECT 1 FROM commerce.cc_stores WHERE tenant_id = p_tenant AND location_id = v_loc AND id <> v_id) THEN
      RAISE EXCEPTION '% is already set up for collection', l.name;
    END IF;
    UPDATE commerce.cc_stores SET location_id = v_loc, name = v_name, address = v_address, phone = v_phone, timezone = v_tz, hours = v_hours,
      prep_minutes = v_prep, slot_minutes = v_slot, slot_capacity = v_cap, active = v_active, updated_at = now()
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Store not found'; END IF;
  END IF;
  RETURN commerce.cc_overview(p_tenant);
END $$;

-- A store with past orders is switched off rather than deleted, so its history stays readable
CREATE OR REPLACE FUNCTION commerce.cc_delete_store(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.cc_stores WHERE id = p_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Store not found'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.cc_orders WHERE store_id = p_id AND status IN ('to_pick', 'ready')) THEN
    RAISE EXCEPTION 'This store has open collection orders. Hand them over or close them first.';
  END IF;
  IF EXISTS (SELECT 1 FROM commerce.cc_orders WHERE store_id = p_id) THEN
    UPDATE commerce.cc_stores SET active = false, updated_at = now() WHERE id = p_id;
    RETURN json_build_object('result', 'switched_off');
  END IF;
  DELETE FROM commerce.cc_stores WHERE id = p_id AND tenant_id = p_tenant;
  RETURN json_build_object('result', 'deleted');
END $$;

-- to pick -> ready: makes the pickup code and sends the ready message
CREATE OR REPLACE FUNCTION commerce.cc_mark_ready(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_orders; o commerce.orders; v_code TEXT; v_sent TEXT; n INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM commerce.cc_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection order not found'; END IF;
  IF c.status <> 'to_pick' THEN RAISE EXCEPTION 'Only orders waiting to be picked can be marked ready'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = c.order_id FOR UPDATE;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order was %', o.status; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 855));
  LOOP
    n := n + 1;
    v_code := lpad(((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.cc_orders WHERE tenant_id = p_tenant AND status = 'ready' AND pickup_code = v_code);
    IF n > 50 THEN RAISE EXCEPTION 'Could not make a pickup code. Please try again.'; END IF;
  END LOOP;
  UPDATE commerce.cc_orders SET status = 'ready', pickup_code = v_code, ready_at = now(), ready_by = auth.uid(), wrong_codes = 0, updated_at = now()
    WHERE id = c.id;
  UPDATE commerce.orders SET status = 'packed', packed_at = coalesce(packed_at, now()) WHERE id = o.id AND status IN ('new', 'paid');
  INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail) VALUES (p_tenant, c.id, 'ready', 'Picked and ready');
  v_sent := commerce.cc_send_ready(c.id);
  INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail) VALUES (p_tenant, c.id, 'message', left('Ready message: ' || coalesce(v_sent, 'not sent'), 500));
  RETURN json_build_object('order', commerce.cc_row(c.id), 'message', v_sent);
END $$;

CREATE OR REPLACE FUNCTION commerce.cc_resend(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_orders; v_sent TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM commerce.cc_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection order not found'; END IF;
  IF c.status <> 'ready' THEN RAISE EXCEPTION 'Only orders that are ready can have the message sent again'; END IF;
  IF c.message_sent_at > now() - interval '10 minutes' THEN RAISE EXCEPTION 'The message went out a few minutes ago. Try again later.'; END IF;
  v_sent := commerce.cc_send_ready(c.id);
  INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail) VALUES (p_tenant, c.id, 'resent', left('Sent again: ' || coalesce(v_sent, 'not sent'), 500));
  RETURN json_build_object('order', commerce.cc_row(c.id), 'message', v_sent);
END $$;

-- The counter: find a ready order by its pickup code
CREATE OR REPLACE FUNCTION commerce.cc_find_code(p_tenant uuid, p_code text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID; v_code TEXT := regexp_replace(coalesce(p_code, ''), '\D', '', 'g');
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  IF v_code !~ '^[0-9]{6}$' THEN RAISE EXCEPTION 'A pickup code is 6 digits'; END IF;
  SELECT id INTO v_id FROM commerce.cc_orders WHERE tenant_id = p_tenant AND status = 'ready' AND pickup_code = v_code;
  IF v_id IS NULL THEN RETURN NULL; END IF;
  RETURN commerce.cc_row(v_id);
END $$;

-- ready -> collected, only with the right code. A wrong code is counted and refused, not raised, so the count is kept.
CREATE OR REPLACE FUNCTION commerce.cc_collect(p_tenant uuid, p_id uuid, p_code text, p_payment text DEFAULT NULL, p_collected_name text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_orders; o commerce.orders; v_code TEXT := regexp_replace(coalesce(p_code, ''), '\D', '', 'g');
  v_name TEXT := commerce.clean(p_collected_name, 121);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM commerce.cc_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection order not found'; END IF;
  IF c.status = 'collected' THEN RAISE EXCEPTION 'This order was already collected'; END IF;
  IF c.status <> 'ready' THEN RAISE EXCEPTION 'Mark the order ready before it is handed over'; END IF;
  IF c.pickup_code IS NULL OR v_code <> c.pickup_code THEN
    UPDATE commerce.cc_orders SET wrong_codes = wrong_codes + 1, updated_at = now() WHERE id = c.id;
    INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail) VALUES (p_tenant, c.id, 'wrong_code', 'A wrong pickup code was entered');
    RETURN json_build_object('ok', false, 'wrong_code', true, 'wrong_codes', c.wrong_codes + 1,
      'message', 'That code does not match this order. Ask for the code in the ready message.');
  END IF;
  IF char_length(v_name) > 120 THEN RAISE EXCEPTION 'Keep the name under 120 characters'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = c.order_id FOR UPDATE;
  IF o.status IN ('cancelled', 'refunded') THEN RAISE EXCEPTION 'This order was %', o.status; END IF;
  IF o.paid_at IS NULL THEN
    IF coalesce(p_payment, '') NOT IN ('cash', 'card', 'bank') THEN
      RETURN json_build_object('ok', false, 'needs_payment', true, 'to_pay', greatest(o.total - o.paid_amount, 0), 'currency', o.currency,
        'message', 'This order is not paid yet. Take the payment, then choose how it was paid.');
    END IF;
    PERFORM commerce.mark_order_paid(p_tenant, o.id, p_payment, 'Click and collect #' || o.number);
  END IF;
  UPDATE commerce.orders SET status = 'shipped', packed_at = coalesce(packed_at, now()), shipped_at = now(),
    tracking = coalesce(tracking, left('Collected from ' || coalesce(c.store_name, 'the shop'), 200)) WHERE id = o.id;
  UPDATE commerce.cc_orders SET status = 'collected', collected_at = now(), collected_by = auth.uid(), collected_name = v_name, updated_at = now()
    WHERE id = c.id;
  INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail)
    VALUES (p_tenant, c.id, 'collected', left('Handed over' || coalesce(' to ' || v_name, '') || CASE WHEN o.paid_at IS NULL THEN ', paid by ' || p_payment ELSE '' END, 500));
  RETURN json_build_object('ok', true, 'order', commerce.cc_row(c.id));
END $$;

-- Not collected: cancel and put the stock back in the store, or give the customer more days
CREATE OR REPLACE FUNCTION commerce.cc_uncollected(p_tenant uuid, p_id uuid, p_action text, p_days int DEFAULT NULL, p_reason text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_orders; o commerce.orders; cs commerce.cc_settings := commerce.cc_settings_row(p_tenant);
  v_reason TEXT := commerce.clean(p_reason, 301); v_until TIMESTAMPTZ;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM commerce.cc_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection order not found'; END IF;
  IF char_length(v_reason) > 300 THEN RAISE EXCEPTION 'Keep the reason under 300 characters'; END IF;
  IF p_action = 'extend' THEN
    IF c.status <> 'ready' THEN RAISE EXCEPTION 'Only orders waiting for collection can be given more time'; END IF;
    IF p_days IS NULL OR p_days < 1 OR p_days > 30 THEN RAISE EXCEPTION 'Give between 1 and 30 more days'; END IF;
    v_until := greatest(coalesce(c.hold_until, c.ready_at + make_interval(days => cs.uncollected_days)), now()) + make_interval(days => p_days);
    UPDATE commerce.cc_orders SET hold_until = v_until, extended_times = extended_times + 1, updated_at = now() WHERE id = c.id;
    INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail)
      VALUES (p_tenant, c.id, 'extended', left(p_days || ' more ' || CASE WHEN p_days = 1 THEN 'day' ELSE 'days' END || coalesce(': ' || v_reason, ''), 500));
  ELSIF p_action = 'cancel' THEN
    IF c.status NOT IN ('to_pick', 'ready') THEN RAISE EXCEPTION 'This collection is already closed'; END IF;
    SELECT * INTO o FROM commerce.orders WHERE id = c.order_id FOR UPDATE;
    IF o.paid_at IS NOT NULL OR o.paid_amount > 0 THEN
      RAISE EXCEPTION 'This order has been paid. Refund it from Orders, which also puts the stock back.';
    END IF;
    -- Voiding the invoice returns the stock to the location it was taken from (accounting.sync_invoice_stock)
    PERFORM commerce.cancel_order(p_tenant, o.id, coalesce(v_reason, 'Not collected from ' || coalesce(c.store_name, 'the shop')));
    UPDATE commerce.cc_orders SET status = 'not_collected', closed_at = now(), closed_by = auth.uid(),
      closed_reason = coalesce(v_reason, 'Not collected'), updated_at = now() WHERE id = c.id;
    INSERT INTO commerce.cc_events (tenant_id, cc_id, kind, detail)
      VALUES (p_tenant, c.id, 'restocked', left('Cancelled and stock put back' || coalesce(' at ' || c.store_name, '') || coalesce(': ' || v_reason, ''), 500));
  ELSE
    RAISE EXCEPTION 'Choose cancel or extend';
  END IF;
  RETURN commerce.cc_row(c.id);
END $$;

CREATE OR REPLACE FUNCTION commerce.cc_history(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('kind', e.kind, 'detail', e.detail, 'by', grc.person_name(e.created_by), 'at', e.created_at) ORDER BY e.created_at), '[]'::json)
    FROM commerce.cc_events e WHERE e.cc_id = p_id AND e.tenant_id = p_tenant);
END $$;

-- Delete path: a manager can remove a closed collection record. The sale itself stays in Orders.
CREATE OR REPLACE FUNCTION commerce.cc_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_orders;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM commerce.cc_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection order not found'; END IF;
  IF c.status IN ('to_pick', 'ready') THEN RAISE EXCEPTION 'Hand the order over or close it before you remove it'; END IF;
  DELETE FROM commerce.cc_orders WHERE id = p_id;
END $$;

-- ---------------------------------------------------------------- public RPCs (no sign-in)

CREATE OR REPLACE FUNCTION commerce.shop_collect_options(p_slug text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.settings; cs commerce.cc_settings;
BEGIN
  SELECT * INTO s FROM commerce.settings WHERE slug = lower(btrim(coalesce(p_slug, ''))) AND enabled;
  IF NOT FOUND OR NOT s.pickup_enabled THEN RETURN json_build_object('enabled', false); END IF;
  cs := commerce.cc_settings_row(s.tenant_id);
  IF NOT cs.enabled OR NOT EXISTS (SELECT 1 FROM commerce.cc_stores WHERE tenant_id = s.tenant_id AND active) THEN
    RETURN json_build_object('enabled', false);
  END IF;
  RETURN json_build_object('enabled', true, 'stores', (
    SELECT coalesce(json_agg(json_build_object('id', st.id, 'name', st.name, 'address', st.address, 'phone', st.phone,
      'timezone', st.timezone, 'hours', st.hours, 'prep_minutes', st.prep_minutes, 'slot_minutes', st.slot_minutes,
      'slots', (SELECT coalesce(json_agg(json_build_object('start', x.s_start, 'end', x.s_end,
                  'full', st.slot_capacity IS NOT NULL AND x.taken >= st.slot_capacity) ORDER BY x.s_start), '[]'::json)
                FROM (SELECT * FROM commerce.cc_slots(st, 7) LIMIT 120) x)) ORDER BY st.name), '[]'::json)
    FROM commerce.cc_stores st WHERE st.tenant_id = s.tenant_id AND st.active));
END $$;

-- The shopper's collection page (link in the ready message): status, store, and the code once it is ready
CREATE OR REPLACE FUNCTION commerce.shop_collect_status(p_token text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.cc_orders; o commerce.orders; s commerce.settings; st commerce.cc_stores;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{32}$' THEN RETURN NULL; END IF;
  SELECT * INTO c FROM commerce.cc_orders WHERE token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = c.order_id;
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = c.tenant_id;
  SELECT * INTO st FROM commerce.cc_stores WHERE id = c.store_id;
  RETURN json_build_object('shop', coalesce(s.shop_name, 'Shop'), 'slug', s.slug, 'logo_url', s.logo_url, 'brand_color', s.brand_color,
    'number', o.number, 'status', c.status, 'code', CASE WHEN c.status = 'ready' THEN c.pickup_code END,
    'store', c.store_name, 'address', st.address, 'phone', st.phone, 'hours', st.hours, 'timezone', st.timezone,
    'pickup_note', s.pickup_note, 'slot_start', c.slot_start, 'slot_end', c.slot_end, 'ready_at', c.ready_at,
    'to_pay', CASE WHEN o.paid_at IS NULL THEN greatest(o.total - o.paid_amount, 0) ELSE 0 END, 'currency', o.currency,
    'items', (SELECT coalesce(json_agg(json_build_object('name', l.name, 'quantity', l.quantity) ORDER BY l.position), '[]'::json)
              FROM commerce.order_lines l WHERE l.order_id = o.id));
END $$;

-- ---------------------------------------------------------------- patch shop_checkout in place
DO $patch$
DECLARE d TEXT := pg_get_functiondef('commerce.shop_checkout(text,jsonb)'::regprocedure); o TEXT;
BEGIN
  IF position('cc_checkout_lines' IN d) > 0 THEN RETURN; END IF;
  o := d;
  d := replace(d, 'commerce.invoice_lines(v_lines, v_shipping), ''Online order #'' || v_number, true);',
    'commerce.cc_checkout_lines(v_tenant, p_data, commerce.invoice_lines(v_lines, v_shipping)), ''Online order #'' || v_number, true);');
  IF d = o THEN RAISE EXCEPTION 'shop_checkout: invoice lines call not found'; END IF;
  o := d;
  d := replace(d, 'UPDATE commerce.orders SET invoice_id = v_invoice WHERE id = v_order;',
    'UPDATE commerce.orders SET invoice_id = v_invoice WHERE id = v_order;' || E'\n  PERFORM commerce.cc_after_checkout(v_tenant, v_order, p_data);');
  IF d = o THEN RAISE EXCEPTION 'shop_checkout: invoice update line not found'; END IF;
  o := d;
  d := replace(d, '''payment_method'', v_method, ''pay_token'', v_token,',
    '''payment_method'', v_method, ''pay_token'', v_token, ''collect'', commerce.cc_checkout_info(v_order),');
  IF d = o THEN RAISE EXCEPTION 'shop_checkout: result line not found'; END IF;
  EXECUTE d;
END $patch$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION commerce.cc_settings_row(uuid), commerce.cc_slots(commerce.cc_stores, int), commerce.cc_pick(uuid, jsonb),
  commerce.cc_checkout_lines(uuid, jsonb, jsonb), commerce.cc_after_checkout(uuid, uuid, jsonb), commerce.cc_checkout_info(uuid),
  commerce.cc_on_order_status(), commerce.cc_send_ready(uuid), commerce.cc_row(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.cc_overview(uuid), commerce.cc_save_settings(uuid, jsonb), commerce.cc_save_store(uuid, jsonb),
  commerce.cc_delete_store(uuid, uuid), commerce.cc_mark_ready(uuid, uuid), commerce.cc_resend(uuid, uuid), commerce.cc_find_code(uuid, text),
  commerce.cc_collect(uuid, uuid, text, text, text), commerce.cc_uncollected(uuid, uuid, text, int, text), commerce.cc_history(uuid, uuid),
  commerce.cc_delete(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.shop_collect_options(text), commerce.shop_collect_status(text) TO anon, authenticated;
