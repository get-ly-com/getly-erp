-- 364: Car wash, the rest of the pack
--   Memberships billed every month or year through Subscriptions (the customer pays by the online payment link,
--   and the membership stays valid while the subscription is paid up), add-on extras per wash, a customer wait
--   screen (public link, no names or phone numbers shown) with a text message when the car is ready, prepaid washes
--   held as deferred revenue until used or expired, and tunnel controller events through a device key.

CREATE TABLE IF NOT EXISTS commerce.cw_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  screen_token text UNIQUE,
  tunnel_token text UNIQUE,
  sms_when_ready boolean NOT NULL DEFAULT true,
  ready_text text NOT NULL DEFAULT 'Hi {name}, your car {plate} is ready to collect. Thank you!',
  defer_prepaid boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS commerce.cw_extras (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  price numeric(12,2) NOT NULL CHECK (price >= 0),
  minutes int NOT NULL DEFAULT 0 CHECK (minutes >= 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS commerce.cw_queue_extras (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  queue_id uuid NOT NULL REFERENCES commerce.cw_queue(id) ON DELETE CASCADE,
  extra_id uuid NOT NULL REFERENCES commerce.cw_extras(id),
  name text NOT NULL,
  price numeric(12,2) NOT NULL,
  UNIQUE (queue_id, extra_id)
);

CREATE TABLE IF NOT EXISTS commerce.cw_tunnel_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  queue_id uuid REFERENCES commerce.cw_queue(id) ON DELETE SET NULL,
  event text NOT NULL,
  plate text, bay text, message text,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE commerce.cw_queue ADD COLUMN IF NOT EXISTS sms_ok boolean NOT NULL DEFAULT false;
ALTER TABLE commerce.cw_queue ADD COLUMN IF NOT EXISTS sms_sent_at timestamptz;
ALTER TABLE commerce.cw_plans ADD COLUMN IF NOT EXISTS billing_plan_id uuid;
ALTER TABLE commerce.cw_cards ADD COLUMN IF NOT EXISTS subscription_id uuid;
ALTER TABLE commerce.cw_cards ADD COLUMN IF NOT EXISTS price_paid numeric(12,2) NOT NULL DEFAULT 0;
ALTER TABLE commerce.cw_cards ADD COLUMN IF NOT EXISTS deferred numeric(12,2) NOT NULL DEFAULT 0;
ALTER TABLE commerce.cw_cards ADD COLUMN IF NOT EXISTS recognised numeric(12,2) NOT NULL DEFAULT 0;
ALTER TABLE commerce.cw_cards ADD COLUMN IF NOT EXISTS starts_on date;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['cw_settings','cw_extras','cw_queue_extras','cw_tunnel_events'] LOOP
    EXECUTE format('ALTER TABLE commerce.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON commerce.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ============ Settings ============
CREATE OR REPLACE FUNCTION commerce.cw_save_settings(p_tenant uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.cw_settings;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  INSERT INTO commerce.cw_settings (tenant_id, sms_when_ready, ready_text, defer_prepaid)
    VALUES (p_tenant, coalesce((p_data->>'sms_when_ready')::boolean, true),
      coalesce(nullif(btrim(p_data->>'ready_text'), ''), 'Hi {name}, your car {plate} is ready to collect. Thank you!'), coalesce((p_data->>'defer_prepaid')::boolean, true))
  ON CONFLICT (tenant_id) DO UPDATE SET sms_when_ready = excluded.sms_when_ready, ready_text = excluded.ready_text, defer_prepaid = excluded.defer_prepaid, updated_at = now()
  RETURNING * INTO s;
  IF length(s.ready_text) > 300 THEN RAISE EXCEPTION 'Keep the message under 300 characters'; END IF;
  RETURN to_jsonb(s) - 'screen_token' - 'tunnel_token';
END $$;

-- New or replacement key for the wait screen ('screen') or the tunnel controller ('tunnel')
CREATE OR REPLACE FUNCTION commerce.cw_new_key(p_tenant uuid, p_kind text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k text := encode(extensions.gen_random_bytes(24), 'hex');
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF p_kind NOT IN ('screen','tunnel') THEN RAISE EXCEPTION 'Choose screen or tunnel'; END IF;
  INSERT INTO commerce.cw_settings (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  IF p_kind = 'screen' THEN UPDATE commerce.cw_settings SET screen_token = k, updated_at = now() WHERE tenant_id = p_tenant;
  ELSE UPDATE commerce.cw_settings SET tunnel_token = k, updated_at = now() WHERE tenant_id = p_tenant; END IF;
  RETURN k;
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_keys(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  RETURN (SELECT jsonb_build_object('screen', screen_token, 'tunnel', tunnel_token) FROM commerce.cw_settings WHERE tenant_id = p_tenant);
END $$;

-- ============ Extras ============
CREATE OR REPLACE FUNCTION commerce.cw_extra_save(p_tenant uuid, p_id uuid, p_name text, p_price numeric, p_minutes int, p_active boolean DEFAULT true) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Give the extra a name'; END IF;
  IF coalesce(p_price, -1) < 0 THEN RAISE EXCEPTION 'Enter the price'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.cw_extras (tenant_id, name, price, minutes) VALUES (p_tenant, btrim(p_name), round(p_price, 2), coalesce(p_minutes, 0)) RETURNING id INTO v;
  ELSE
    UPDATE commerce.cw_extras SET name = btrim(p_name), price = round(p_price, 2), minutes = coalesce(p_minutes, 0), active = coalesce(p_active, true)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Extra not found'; END IF;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_set_extras(p_tenant uuid, p_queue uuid, p_extras uuid[]) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q commerce.cw_queue;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO q FROM commerce.cw_queue WHERE id = p_queue AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car not found'; END IF;
  IF q.status IN ('paid','cancelled') THEN RAISE EXCEPTION 'This car is already settled'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_extras, '{}')) x WHERE NOT EXISTS (SELECT 1 FROM commerce.cw_extras e WHERE e.id = x AND e.tenant_id = p_tenant AND e.active)) THEN
    RAISE EXCEPTION 'Extra not found';
  END IF;
  DELETE FROM commerce.cw_queue_extras WHERE queue_id = q.id;
  INSERT INTO commerce.cw_queue_extras (tenant_id, queue_id, extra_id, name, price)
    SELECT p_tenant, q.id, e.id, e.name, e.price FROM commerce.cw_extras e WHERE e.id = ANY (coalesce(p_extras, '{}'));
  RETURN jsonb_build_object('extras', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.extra_id, 'name', x.name, 'price', x.price)) FROM commerce.cw_queue_extras x WHERE x.queue_id = q.id), '[]'),
    'extras_total', (SELECT coalesce(sum(price), 0) FROM commerce.cw_queue_extras WHERE queue_id = q.id));
END $$;

-- ============ Deferred revenue for prepaid cards ============
-- Moves part of a card's money between Sales (4000) and Deferred Revenue (2200)
CREATE OR REPLACE FUNCTION commerce.cw_move_revenue(p_tenant uuid, p_card uuid, p_amount numeric, p_to_deferred boolean, p_memo text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE sales uuid := accounting.account_by_code(p_tenant, '4000'); def uuid := accounting.account_by_code(p_tenant, '2200');
BEGIN
  IF coalesce(p_amount, 0) <= 0 THEN RETURN NULL; END IF;
  RETURN accounting.insert_entry(p_tenant, current_date, left(p_memo, 300), CASE WHEN p_to_deferred THEN 'revenue' ELSE 'prepayment_release' END, p_card, NULL,
    jsonb_build_array(jsonb_build_object('account_id', CASE WHEN p_to_deferred THEN sales ELSE def END, 'debit', round(p_amount, 2)),
      jsonb_build_object('account_id', CASE WHEN p_to_deferred THEN def ELSE sales END, 'credit', round(p_amount, 2))));
END $$;

-- Selling a punch card or prepaid membership: as before, then the money waits in Deferred Revenue
CREATE OR REPLACE FUNCTION commerce.cw_sell_card(p_tenant uuid, p_plan uuid, p_name text, p_phone text, p_plate text, p_method text, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.cw_plans; cust uuid; bill jsonb; c commerce.cw_cards; v_code text; defer boolean;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the sale first'; END IF;
  SELECT * INTO p FROM commerce.cw_plans WHERE id = p_plan AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Enter the customer''s name'; END IF;
  cust := commerce.ind3_customer(p_tenant, p_name, p_phone);
  IF p.price > 0 THEN
    bill := commerce.ind3_bill(p_tenant, cust, jsonb_build_array(jsonb_build_object('description',
      'Car wash ' || CASE p.kind WHEN 'punch' THEN p.washes || '-wash card' ELSE 'membership' END || ': ' || p.name, 'quantity', 1, 'unit_price', p.price)), 'Car wash ' || p.name, p_method, NULL);
  END IF;
  LOOP
    v_code := 'W' || commerce.ind3_code(6);
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.cw_cards x WHERE x.tenant_id = p_tenant AND x.code = v_code);
  END LOOP;
  defer := coalesce((SELECT defer_prepaid FROM commerce.cw_settings WHERE tenant_id = p_tenant), true) AND p.price > 0;
  INSERT INTO commerce.cw_cards (tenant_id, plan_id, code, customer_id, plate, washes_left, valid_to, invoice_id, created_by, price_paid, deferred, starts_on)
    VALUES (p_tenant, p.id, v_code, cust, commerce.pk_plate(p_plate), p.washes, current_date + p.days, (bill->>'invoice_id')::uuid, auth.uid(),
      p.price, CASE WHEN defer THEN p.price ELSE 0 END, current_date)
    RETURNING * INTO c;
  IF defer THEN PERFORM commerce.cw_move_revenue(p_tenant, c.id, p.price, true, 'Car wash card ' || c.code || ' paid in advance'); END IF;
  RETURN to_jsonb(c) || jsonb_build_object('invoice_number', bill->>'invoice_number');
END $$;

-- Earn deferred money: punch cards per wash used (in cw_settle), unlimited cards day by day, and whatever is left
-- when a card runs out. Safe to run again; it only moves what hasn't been moved yet.
CREATE OR REPLACE FUNCTION commerce.cw_recognise(p_tenant uuid, p_through date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c record; due numeric; total numeric := 0; n int := 0; thru date := coalesce(p_through, current_date);
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  FOR c IN SELECT cc.*, p.kind, p.days FROM commerce.cw_cards cc JOIN commerce.cw_plans p ON p.id = cc.plan_id
      WHERE cc.tenant_id = p_tenant AND cc.deferred > cc.recognised AND cc.subscription_id IS NULL FOR UPDATE OF cc LOOP
    IF c.valid_to < thru THEN
      due := c.deferred - c.recognised;                                  -- ran out: the rest is earned
    ELSIF c.kind = 'unlimited' THEN
      due := round(c.deferred * least(1, greatest(0, (thru - coalesce(c.starts_on, c.created_at::date))::numeric / greatest(c.days, 1))), 2) - c.recognised;
    ELSE
      due := 0;                                                           -- punch cards earn as washes are used
    END IF;
    IF due > 0 THEN
      PERFORM commerce.cw_move_revenue(p_tenant, c.id, due, false, 'Car wash card ' || c.code || ' earned');
      UPDATE commerce.cw_cards SET recognised = recognised + due WHERE id = c.id;
      total := total + due; n := n + 1;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('cards', n, 'amount', total,
    'still_deferred', (SELECT coalesce(sum(deferred - recognised), 0) FROM commerce.cw_cards WHERE tenant_id = p_tenant));
END $$;

-- ============ Memberships billed by subscription ============
-- Starts a monthly or yearly membership: makes the subscription plan if needed, the subscription (customer pays by
-- the online payment link on each invoice) and the membership card. The card stays valid while the subscription is paid up.
CREATE OR REPLACE FUNCTION commerce.cw_start_membership(p_tenant uuid, p_plan uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.cw_plans; cust uuid; bp uuid; sub uuid; c commerce.cw_cards; v_code text; unit text; every int; cur text := accounting.base_currency(p_tenant);
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO p FROM commerce.cw_plans WHERE id = p_plan AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF p.kind <> 'unlimited' THEN RAISE EXCEPTION 'Only unlimited memberships can renew automatically'; END IF;
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the customer''s name'; END IF;
  cust := commerce.ind3_customer(p_tenant, p_data->>'name', p_data->>'phone', p_data->>'email');
  IF nullif(btrim(p_data->>'email'), '') IS NOT NULL THEN
    UPDATE accounting.customers SET email = coalesce(email, btrim(p_data->>'email')) WHERE id = cust;
  END IF;
  unit := CASE WHEN p.days BETWEEN 6 AND 8 THEN 'week' WHEN p.days >= 360 THEN 'year' ELSE 'month' END;
  every := CASE unit WHEN 'week' THEN 1 WHEN 'year' THEN greatest(1, round(p.days / 365.0))::int ELSE greatest(1, round(p.days / 30.0))::int END;
  bp := p.billing_plan_id;
  IF bp IS NULL OR NOT EXISTS (SELECT 1 FROM billing.plans WHERE id = bp) THEN
    bp := billing.save_plan(p_tenant, NULL, jsonb_build_object('name', 'Car wash: ' || p.name, 'interval_unit', unit, 'interval_count', every,
      'prices', jsonb_build_array(jsonb_build_object('currency', cur, 'price', round(p.price, 2)::text))));
    UPDATE commerce.cw_plans SET billing_plan_id = bp WHERE id = p.id;
  END IF;
  sub := billing.create_subscription(p_tenant, jsonb_build_object('customer_id', cust, 'start_date', current_date, 'auto_renew', true,
    'pay_link', 'online', 'skip_trial', true, 'lines', jsonb_build_array(jsonb_build_object('plan_id', bp, 'quantity', 1)),
    'notes', 'Car wash membership'));
  LOOP
    v_code := 'W' || commerce.ind3_code(6);
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.cw_cards x WHERE x.tenant_id = p_tenant AND x.code = v_code);
  END LOOP;
  INSERT INTO commerce.cw_cards (tenant_id, plan_id, code, customer_id, plate, washes_left, valid_to, created_by, subscription_id, starts_on)
    VALUES (p_tenant, p.id, v_code, cust, commerce.pk_plate(p_data->>'plate'), NULL, current_date + 3, auth.uid(), sub, current_date)
    RETURNING * INTO c;
  RETURN to_jsonb(c) || jsonb_build_object('subscription_id', sub, 'note', 'Valid for 3 days until the first payment comes in');
END $$;

-- Membership cards follow their subscription: paid up = valid to the next bill date (plus 3 days' grace); stopped = ends
CREATE OR REPLACE FUNCTION commerce.cw_sync_memberships(p_tenant uuid) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  WITH s AS (
    SELECT c.id, sb.status, sb.next_billing_date, sb.ended_at,
      NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = sb.customer_id
        AND i.status NOT IN ('paid','void','draft','cancelled') AND i.due_date < current_date - 3
        AND EXISTS (SELECT 1 FROM billing.subscription_lines sl WHERE sl.subscription_id = sb.id)) AS paid_up
    FROM commerce.cw_cards c JOIN billing.subscriptions sb ON sb.id = c.subscription_id WHERE c.tenant_id = p_tenant)
  UPDATE commerce.cw_cards c SET valid_to = CASE
      WHEN s.status IN ('active','trial') AND s.paid_up THEN greatest(c.valid_to, s.next_billing_date + 3)
      WHEN s.status IN ('canceled','cancelled','ended','paused') THEN least(c.valid_to, greatest(current_date - 1, coalesce(s.ended_at::date, current_date - 1)))
      ELSE c.valid_to END
  FROM s WHERE s.id = c.id;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- ============ Queue: ready text, extras, settle ============
CREATE OR REPLACE FUNCTION commerce.cw_add(p_tenant uuid, p_plate text, p_package uuid, p_name text, p_phone text, p_sms_ok boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k commerce.cw_packages; q commerce.cw_queue; num int; pl text := commerce.pk_plate(p_plate);
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF pl IS NULL THEN RAISE EXCEPTION 'Enter the vehicle number'; END IF;
  SELECT * INTO k FROM commerce.cw_packages WHERE id = p_package AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a wash package'; END IF;
  IF coalesce(p_sms_ok, false) AND nullif(btrim(p_phone), '') IS NULL THEN RAISE EXCEPTION 'Enter the phone number for the text'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('cw_queue' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM commerce.cw_queue WHERE tenant_id = p_tenant AND created_at::date = current_date;
  INSERT INTO commerce.cw_queue (tenant_id, number, plate, package_id, customer_name, phone, price, created_by, sms_ok)
    VALUES (p_tenant, num, pl, k.id, nullif(btrim(p_name), ''), nullif(btrim(p_phone), ''), k.price, auth.uid(), coalesce(p_sms_ok, false)) RETURNING * INTO q;
  -- The customer agreed to a text, so record that consent for this number
  IF q.sms_ok THEN PERFORM marketing.sms_set_consent(p_tenant, q.phone, 'opted_in', q.customer_name, 'Car wash: text when ready'); END IF;
  RETURN to_jsonb(q);
END $$;

-- Queue a "your car is ready" text through the SMS sender (test mode until a live SMS account is connected)
CREATE OR REPLACE FUNCTION commerce.cw_send_ready_text(p_tenant uuid, q commerce.cw_queue) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s commerce.cw_settings; camp uuid; body text; md text;
BEGIN
  SELECT * INTO s FROM commerce.cw_settings WHERE tenant_id = p_tenant;
  IF NOT coalesce(s.sms_when_ready, true) OR NOT q.sms_ok OR q.phone IS NULL OR q.sms_sent_at IS NOT NULL THEN RETURN false; END IF;
  body := replace(replace(coalesce(s.ready_text, 'Hi {name}, your car {plate} is ready to collect. Thank you!'), '{plate}', q.plate), '{name}', coalesce(q.customer_name, 'there'));
  md := coalesce((SELECT mode FROM marketing.sms_connections WHERE tenant_id = p_tenant), 'test');
  INSERT INTO marketing.sms_campaigns (tenant_id, name, body, status, mode, launched_at, created_by)
    VALUES (p_tenant, left('Car wash ready #' || q.number || ' ' || q.plate, 120), left(body, 1000), 'sending', md, now(), auth.uid()) RETURNING id INTO camp;
  INSERT INTO marketing.sms_messages (tenant_id, campaign_id, phone, name, status, next_attempt_at)
    VALUES (p_tenant, camp, q.phone, q.customer_name, 'queued', now());
  UPDATE commerce.cw_queue SET sms_sent_at = now() WHERE id = q.id;
  RETURN true;
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_move_core(p_tenant uuid, p_id uuid, p_status text, p_bay text) RETURNS commerce.cw_queue
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q commerce.cw_queue;
BEGIN
  IF p_status NOT IN ('waiting','washing','ready','cancelled') THEN RAISE EXCEPTION 'Choose waiting, washing, ready or cancelled'; END IF;
  UPDATE commerce.cw_queue SET status = p_status, bay = coalesce(nullif(btrim(p_bay), ''), bay),
    started_at = CASE WHEN p_status = 'washing' THEN coalesce(started_at, now()) ELSE started_at END,
    ready_at = CASE WHEN p_status = 'ready' THEN now() ELSE ready_at END
  WHERE id = p_id AND tenant_id = p_tenant AND status IN ('waiting','washing','ready') RETURNING * INTO q;
  IF NOT FOUND THEN RAISE EXCEPTION 'This car is already paid or cancelled'; END IF;
  IF p_status = 'ready' THEN PERFORM commerce.cw_send_ready_text(p_tenant, q); END IF;
  RETURN q;
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_move(p_tenant uuid, p_id uuid, p_status text, p_bay text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  PERFORM commerce.cw_move_core(p_tenant, p_id, p_status, p_bay);
END $$;

-- Settle a wash: with a card (the wash is covered, extras are still charged) or paid by cash, card or bank
CREATE OR REPLACE FUNCTION commerce.cw_settle(p_tenant uuid, p_id uuid, p_method text, p_card_code text, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q commerce.cw_queue; c commerce.cw_cards; p commerce.cw_plans; bill jsonb; lines jsonb; per_wash numeric;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm first'; END IF;
  SELECT * INTO q FROM commerce.cw_queue WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car not found'; END IF;
  IF q.status IN ('paid','cancelled') THEN RAISE EXCEPTION 'This car is already settled'; END IF;
  lines := coalesce((SELECT jsonb_agg(jsonb_build_object('description', 'Extra: ' || x.name || ', ' || q.plate, 'quantity', 1, 'unit_price', x.price))
    FROM commerce.cw_queue_extras x WHERE x.queue_id = q.id AND x.price > 0), '[]');
  IF nullif(btrim(p_card_code), '') IS NOT NULL THEN
    PERFORM commerce.cw_sync_memberships(p_tenant);
    SELECT * INTO c FROM commerce.cw_cards WHERE tenant_id = p_tenant AND code = upper(btrim(p_card_code)) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'No card with that code'; END IF;
    SELECT * INTO p FROM commerce.cw_plans WHERE id = c.plan_id;
    IF c.valid_to < current_date THEN RAISE EXCEPTION 'This card ran out on %', c.valid_to; END IF;
    IF p.package_id IS NOT NULL AND p.package_id <> q.package_id THEN RAISE EXCEPTION 'This card covers a different wash package'; END IF;
    IF c.plate IS NOT NULL AND c.plate <> q.plate THEN RAISE EXCEPTION 'This card belongs to vehicle %', c.plate; END IF;
    IF p.kind = 'punch' THEN
      IF c.washes_left <= 0 THEN RAISE EXCEPTION 'No washes left on this card'; END IF;
      UPDATE commerce.cw_cards SET washes_left = washes_left - 1 WHERE id = c.id RETURNING * INTO c;
      -- One wash's share of the prepaid money is now earned
      IF c.deferred > c.recognised THEN
        per_wash := CASE WHEN c.washes_left = 0 THEN c.deferred - c.recognised ELSE least(c.deferred - c.recognised, round(c.deferred / greatest(p.washes, 1), 2)) END;
        PERFORM commerce.cw_move_revenue(p_tenant, c.id, per_wash, false, 'Car wash card ' || c.code || ': wash used');
        UPDATE commerce.cw_cards SET recognised = recognised + per_wash WHERE id = c.id RETURNING * INTO c;
      END IF;
    END IF;
    IF jsonb_array_length(lines) > 0 THEN
      bill := commerce.ind3_bill(p_tenant, c.customer_id, lines, 'Car wash #' || q.number || ' extras', coalesce(p_method, 'cash'), NULL);
    END IF;
    UPDATE commerce.cw_queue SET status = 'paid', paid_at = now(), card_id = c.id, invoice_id = (bill->>'invoice_id')::uuid WHERE id = q.id RETURNING * INTO q;
    RETURN to_jsonb(q) || jsonb_build_object('washes_left', c.washes_left, 'invoice_number', bill->>'invoice_number');
  END IF;
  IF q.price > 0 THEN
    lines := jsonb_build_array(jsonb_build_object('description', (SELECT name FROM commerce.cw_packages WHERE id = q.package_id) || ', ' || q.plate, 'quantity', 1, 'unit_price', q.price)) || lines;
  END IF;
  IF jsonb_array_length(lines) > 0 THEN
    bill := commerce.ind3_bill(p_tenant, commerce.ind3_customer(p_tenant, coalesce(q.customer_name, 'Car wash customers'), q.phone),
      lines, 'Car wash #' || q.number, coalesce(p_method, 'cash'), NULL);
  END IF;
  UPDATE commerce.cw_queue SET status = 'paid', paid_at = now(), invoice_id = (bill->>'invoice_id')::uuid WHERE id = q.id RETURNING * INTO q;
  RETURN to_jsonb(q) || jsonb_build_object('invoice_number', bill->>'invoice_number');
END $$;

-- ============ Wait screen (public link) ============
CREATE OR REPLACE FUNCTION commerce.cw_screen(p_key text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t uuid;
BEGIN
  SELECT tenant_id INTO t FROM commerce.cw_settings WHERE screen_token = p_key AND length(p_key) >= 32;
  IF t IS NULL THEN RAISE EXCEPTION 'This screen link is not valid'; END IF;
  RETURN jsonb_build_object('company', (SELECT name FROM public.tenants WHERE id = t), 'now', now(),
    'cars', coalesce((SELECT jsonb_agg(jsonb_build_object('number', q.number,
        -- only the last 3 characters of the plate, so the screen doesn't show full plates to everyone
        'plate', '...' || right(q.plate, 3), 'status', q.status, 'bay', q.bay, 'package', k.name,
        'ready_in_minutes', CASE WHEN q.status = 'washing' THEN greatest(0, k.minutes + coalesce((SELECT sum(e.minutes) FROM commerce.cw_queue_extras x JOIN commerce.cw_extras e ON e.id = x.extra_id WHERE x.queue_id = q.id), 0)
            - floor(extract(epoch FROM now() - q.started_at) / 60))::int END) ORDER BY q.number)
      FROM commerce.cw_queue q JOIN commerce.cw_packages k ON k.id = q.package_id
      WHERE q.tenant_id = t AND q.status IN ('waiting','washing','ready') AND q.created_at > now() - interval '1 day'), '[]'));
END $$;

-- ============ Tunnel controller events (device key, no login) ============
-- p_event: {event: 'entered' | 'finished' | 'fault', plate?, number?, bay?, message?}
CREATE OR REPLACE FUNCTION commerce.cw_tunnel_event(p_key text, p_event jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t uuid; q commerce.cw_queue; ev text := lower(coalesce(p_event->>'event', '')); pl text := commerce.pk_plate(p_event->>'plate'); res jsonb;
BEGIN
  SELECT tenant_id INTO t FROM commerce.cw_settings WHERE tunnel_token = p_key AND length(p_key) >= 32;
  IF t IS NULL THEN RAISE EXCEPTION 'Unknown tunnel key'; END IF;
  IF ev NOT IN ('entered','finished','fault') THEN RAISE EXCEPTION 'Event must be entered, finished or fault'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', (SELECT m.user_id FROM public.tenant_members m
    WHERE m.tenant_id = t AND m.role = 'owner' ORDER BY m.user_id LIMIT 1), 'role', 'authenticated')::text, true);
  SELECT * INTO q FROM commerce.cw_queue WHERE tenant_id = t AND status IN ('waiting','washing')
    AND ((pl IS NOT NULL AND plate = pl) OR (nullif(p_event->>'number', '') IS NOT NULL AND number = (p_event->>'number')::int AND created_at::date = current_date))
    ORDER BY created_at LIMIT 1;
  IF q.id IS NULL AND ev = 'entered' THEN
    -- No match: the oldest waiting car goes in
    SELECT * INTO q FROM commerce.cw_queue WHERE tenant_id = t AND status = 'waiting' ORDER BY created_at LIMIT 1;
  END IF;
  IF q.id IS NOT NULL AND ev = 'entered' THEN q := commerce.cw_move_core(t, q.id, 'washing', coalesce(p_event->>'bay', 'Tunnel')); END IF;
  IF q.id IS NOT NULL AND ev = 'finished' THEN q := commerce.cw_move_core(t, q.id, 'ready', NULL); END IF;
  res := jsonb_build_object('matched', q.id IS NOT NULL, 'number', q.number, 'status', q.status);
  INSERT INTO commerce.cw_tunnel_events (tenant_id, queue_id, event, plate, bay, message)
    VALUES (t, q.id, ev, pl, p_event->>'bay', left(coalesce(p_event->>'message', CASE WHEN q.id IS NULL THEN 'No car matched' END), 300));
  RETURN res;
END $$;

-- ============ Screen data ============
CREATE OR REPLACE FUNCTION commerce.cw_tools(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant); s commerce.cw_settings;
BEGIN
  PERFORM commerce.cw_sync_memberships(p_tenant);
  SELECT * INTO s FROM commerce.cw_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('can_manage', r IN ('owner','admin'), 'currency', commerce.ind3_currency(p_tenant),
    'settings', jsonb_build_object('sms_when_ready', coalesce(s.sms_when_ready, true), 'ready_text', coalesce(s.ready_text, 'Hi {name}, your car {plate} is ready to collect. Thank you!'),
      'defer_prepaid', coalesce(s.defer_prepaid, true), 'has_screen', s.screen_token IS NOT NULL, 'has_tunnel', s.tunnel_token IS NOT NULL),
    'sms_live', EXISTS (SELECT 1 FROM marketing.sms_connections WHERE tenant_id = p_tenant AND mode = 'live'),
    'extras', coalesce((SELECT jsonb_agg(to_jsonb(e) || jsonb_build_object('value', e.id, 'label', e.name || ' (' || e.price || ')') ORDER BY e.name) FROM commerce.cw_extras e WHERE e.tenant_id = p_tenant AND e.active), '[]'),
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('value', p.id, 'label', p.name || ' (' || p.price || ')', 'kind', p.kind) ORDER BY p.name) FROM commerce.cw_plans p WHERE p.tenant_id = p_tenant AND p.active), '[]'),
    'queue', coalesce((SELECT jsonb_agg(jsonb_build_object('value', q.id, 'label', '#' || q.number || ' ' || q.plate, 'status', q.status, 'sms_ok', q.sms_ok, 'sms_sent_at', q.sms_sent_at,
        'extras', coalesce((SELECT jsonb_agg(x.name) FROM commerce.cw_queue_extras x WHERE x.queue_id = q.id), '[]')) ORDER BY q.number)
      FROM commerce.cw_queue q WHERE q.tenant_id = p_tenant AND q.status IN ('waiting','washing','ready')), '[]'),
    'memberships', coalesce((SELECT jsonb_agg(jsonb_build_object('code', c.code, 'customer', cu.name, 'plate', c.plate, 'valid_to', c.valid_to, 'plan', p.name,
        'subscription_status', sb.status, 'next_bill', sb.next_billing_date) ORDER BY c.created_at DESC)
      FROM commerce.cw_cards c JOIN commerce.cw_plans p ON p.id = c.plan_id JOIN accounting.customers cu ON cu.id = c.customer_id
      JOIN billing.subscriptions sb ON sb.id = c.subscription_id WHERE c.tenant_id = p_tenant), '[]'),
    'deferred', jsonb_build_object('held', (SELECT coalesce(sum(deferred - recognised), 0) FROM commerce.cw_cards WHERE tenant_id = p_tenant),
      'cards', (SELECT count(*) FROM commerce.cw_cards WHERE tenant_id = p_tenant AND deferred > recognised)),
    'tunnel_events', coalesce((SELECT jsonb_agg(to_jsonb(e) ORDER BY e.created_at DESC) FROM (SELECT * FROM commerce.cw_tunnel_events WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 30) e), '[]'));
END $$;

DROP FUNCTION IF EXISTS commerce.cw_add(uuid,text,uuid,text,text);
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['commerce.cw_move_revenue(uuid,uuid,numeric,boolean,text)','commerce.cw_send_ready_text(uuid,commerce.cw_queue)',
    'commerce.cw_move_core(uuid,uuid,text,text)','commerce.cw_sync_memberships(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['commerce.cw_save_settings(uuid,jsonb)','commerce.cw_new_key(uuid,text)','commerce.cw_keys(uuid)',
    'commerce.cw_extra_save(uuid,uuid,text,numeric,int,boolean)','commerce.cw_set_extras(uuid,uuid,uuid[])','commerce.cw_sell_card(uuid,uuid,text,text,text,text,boolean)',
    'commerce.cw_recognise(uuid,date)','commerce.cw_start_membership(uuid,uuid,jsonb)','commerce.cw_add(uuid,text,uuid,text,text,boolean)',
    'commerce.cw_move(uuid,uuid,text,text)','commerce.cw_settle(uuid,uuid,text,text,boolean)','commerce.cw_tools(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['commerce.cw_screen(text)','commerce.cw_tunnel_event(text,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon, authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
