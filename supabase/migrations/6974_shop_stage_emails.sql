-- 6974: shipment stage emails to shoppers.
-- Three more order emails, fired from the shipment timeline (6972): out for delivery, delivered and
-- delivery failed (with the reason). Each can be switched off in Shop > Order emails and goes once per
-- order, like the confirmation and shipped emails. Updates older than 2 days (late courier imports) send nothing.
-- order_email_build is left as it is; the new emails have their own builder.

ALTER TABLE commerce.order_email_settings ADD COLUMN IF NOT EXISTS out_for_delivery boolean NOT NULL DEFAULT true;
ALTER TABLE commerce.order_email_settings ADD COLUMN IF NOT EXISTS delivered boolean NOT NULL DEFAULT true;
ALTER TABLE commerce.order_email_settings ADD COLUMN IF NOT EXISTS failed_delivery boolean NOT NULL DEFAULT true;

ALTER TABLE commerce.order_emails DROP CONSTRAINT IF EXISTS order_emails_kind_check;
ALTER TABLE commerce.order_emails ADD CONSTRAINT order_emails_kind_check
  CHECK (kind IN ('confirmation', 'shipped', 'out_for_delivery', 'delivered', 'failed_delivery'));

-- Is this stage email on for the shop? (no settings row = all on)
CREATE OR REPLACE FUNCTION commerce.stage_email_on(p_tenant uuid, p_kind text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT coalesce((SELECT CASE p_kind WHEN 'out_for_delivery' THEN out_for_delivery WHEN 'delivered' THEN delivered
                                      WHEN 'failed_delivery' THEN failed_delivery END
                   FROM commerce.order_email_settings WHERE tenant_id = p_tenant), true)
$$;
REVOKE ALL ON FUNCTION commerce.stage_email_on(uuid, text) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- builder for the three stage emails

CREATE OR REPLACE FUNCTION commerce.order_stage_email_build(p_order uuid, p_kind text, p_tenant uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  o commerce.orders; s commerce.settings; cf commerce.order_email_settings; sh RECORD; v_sample boolean := p_order IS NULL;
  v_tenant uuid; v_shop text; v_link text; v_hello text; v_subject text; v_heading text; v_lines text[] := '{}';
  v_track text; v_due numeric; v_footer text; v_body text := ''; v_text text; x text;
BEGIN
  IF p_kind NOT IN ('out_for_delivery', 'delivered', 'failed_delivery') THEN RETURN NULL; END IF;
  IF v_sample THEN
    v_tenant := p_tenant;
    o.tenant_id := p_tenant; o.number := 1001; o.customer_name := 'Sam Taylor'; o.email := 'sam@example.com'; o.currency := 'USD';
    o.total := 53; o.paid_amount := 0; o.payment_method := 'pay_on_delivery';
    SELECT 'Courier' AS courier, 'AB123456' AS awb, current_date AS expected_date, 'Nobody was home' AS fail_reason INTO sh;
  ELSE
    SELECT * INTO o FROM commerce.orders WHERE id = p_order;
    IF NOT FOUND THEN RETURN NULL; END IF;
    v_tenant := o.tenant_id;
    SELECT c.name AS courier, x2.awb, x2.expected_date, x2.fail_reason INTO sh
      FROM commerce.shipments x2 LEFT JOIN commerce.couriers c ON c.id = x2.courier_id
      WHERE x2.order_id = o.id ORDER BY x2.created_at DESC LIMIT 1;
  END IF;
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = v_tenant;
  cf := commerce.order_email_conf(v_tenant);
  v_shop := coalesce(nullif(btrim(s.shop_name), ''), marketing.company_name(v_tenant), 'Our shop');
  v_link := accounting.app_url() || '/shop/track/' || CASE WHEN v_sample THEN repeat('0', 32) ELSE commerce.order_track_token(o.id) END;
  v_hello := 'Hi ' || coalesce(nullif(split_part(btrim(coalesce(o.customer_name, '')), ' ', 1), ''), 'there') || ',';
  v_footer := marketing.esc(v_shop) || coalesce('<br>' || marketing.esc(nullif(btrim(s.contact_email), '')), '');
  v_due := greatest(coalesce(o.total, 0) - coalesce(o.paid_amount, 0), 0);
  v_track := nullif(btrim(concat_ws(' ', sh.courier, sh.awb)), '');

  IF p_kind = 'out_for_delivery' THEN
    v_subject := 'Your order #' || o.number || ' arrives today';
    v_heading := 'Out for delivery today';
    v_lines := ARRAY[v_hello, 'Your order #' || o.number || ' from ' || v_shop || ' is out for delivery and should reach you today.',
      CASE WHEN v_track IS NOT NULL THEN 'Tracking: ' || v_track END,
      CASE WHEN o.paid_at IS NULL AND v_due > 0 AND o.payment_method = 'pay_on_delivery'
        THEN 'Please have ' || marketing.notice_money(v_due, o.currency) || ' ready to pay the driver.' END];
  ELSIF p_kind = 'delivered' THEN
    v_subject := 'Your order #' || o.number || ' has been delivered';
    v_heading := 'Delivered';
    v_lines := ARRAY[v_hello, 'Your order #' || o.number || ' from ' || v_shop || ' has been delivered. We hope you enjoy it.',
      'If anything is missing or not right, just reply to this email.'];
  ELSE
    v_subject := 'We could not deliver your order #' || o.number;
    v_heading := 'We missed you';
    v_lines := ARRAY[v_hello, 'The courier tried to deliver your order #' || o.number || ' from ' || v_shop || ' but could not.',
      CASE WHEN nullif(btrim(sh.fail_reason), '') IS NOT NULL THEN 'Reason: ' || btrim(sh.fail_reason) END,
      CASE WHEN v_track IS NOT NULL THEN 'Tracking: ' || v_track END,
      'Reply to this email if you want to change the address or delivery time, and we will arrange another try.'];
  END IF;
  v_lines := array_append(v_lines, nullif(btrim(cf.note), ''));

  v_text := '';
  FOREACH x IN ARRAY v_lines LOOP
    CONTINUE WHEN x IS NULL;
    v_body := v_body || marketing.notice_para(x);
    v_text := v_text || x || E'\n\n';
  END LOOP;
  v_text := v_text || 'Track your order: ' || v_link || E'\n\n' || v_shop;
  RETURN jsonb_build_object('subject', left(v_subject, 200), 'to', lower(btrim(o.email)), 'name', left(o.customer_name, 120), 'text', v_text,
    'html', marketing.notice_email_html(s.brand_color, s.logo_url, v_heading, v_body, 'Track your order', v_link, v_footer));
END $$;
REVOKE ALL ON FUNCTION commerce.order_stage_email_build(uuid, text, uuid) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- queue: same as before, plus the three stage kinds

CREATE OR REPLACE FUNCTION commerce.order_email_queue(p_order uuid, p_kind text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE o commerce.orders; cf commerce.order_email_settings; v_log UUID; v_send BIGINT; m JSONB;
  v_stage boolean := p_kind IN ('out_for_delivery', 'delivered', 'failed_delivery');
BEGIN
  IF p_kind NOT IN ('confirmation', 'shipped') AND NOT v_stage THEN RETURN NULL; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = p_order;
  IF NOT FOUND OR o.channel <> 'online' THEN RETURN NULL; END IF;
  IF coalesce(demo.is_demo_tenant(o.tenant_id), false) THEN RETURN 'not sent (demo company)'; END IF;
  cf := commerce.order_email_conf(o.tenant_id);
  IF (p_kind = 'confirmation' AND NOT cf.confirmation) OR (p_kind = 'shipped' AND NOT cf.shipped)
     OR (v_stage AND NOT commerce.stage_email_on(o.tenant_id, p_kind)) THEN RETURN 'not sent (switched off)'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RETURN 'not sent (order closed)'; END IF;
  IF p_kind = 'confirmation' AND o.payment_method = 'card_online' AND o.paid_at IS NULL THEN RETURN 'not sent (waiting for card payment)'; END IF;
  IF (p_kind = 'shipped' OR v_stage) AND EXISTS (SELECT 1 FROM commerce.cc_orders WHERE order_id = o.id) THEN RETURN 'not sent (click and collect)'; END IF;

  INSERT INTO commerce.order_emails (tenant_id, order_id, kind, address)
    VALUES (o.tenant_id, o.id, p_kind, left(lower(btrim(o.email)), 254))
    ON CONFLICT (order_id, kind) DO NOTHING RETURNING id INTO v_log;
  IF v_log IS NULL THEN RETURN 'already sent'; END IF;
  IF coalesce(o.email, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    UPDATE commerce.order_emails SET status = 'skipped', reason = 'No valid email address on the order' WHERE id = v_log;
    RETURN 'not sent (no email)';
  END IF;

  m := CASE WHEN v_stage THEN commerce.order_stage_email_build(o.id, p_kind) ELSE commerce.order_email_build(o.id, p_kind) END;
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    VALUES (o.tenant_id, 'transactional', 'email', m->>'to', m->>'name', m->>'subject', m->>'text', m->>'html', NULL)
    RETURNING id INTO v_send;
  UPDATE commerce.order_emails SET send_id = v_send WHERE id = v_log;
  RETURN 'queued';
END $$;

-- ---------------------------------------------------------------- trigger on the shipment timeline

CREATE OR REPLACE FUNCTION commerce.order_email_on_stage()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_order uuid; v_kind text;
BEGIN
  v_kind := CASE NEW.stage WHEN 'out_for_delivery' THEN 'out_for_delivery' WHEN 'delivered' THEN 'delivered' WHEN 'failed' THEN 'failed_delivery' END;
  IF v_kind IS NULL OR NEW.happened_at < now() - interval '2 days' THEN RETURN NULL; END IF;
  BEGIN
    SELECT order_id INTO v_order FROM commerce.shipments WHERE id = NEW.shipment_id;
    -- Only when this is still the shipment's stage (an old update arriving late is not news)
    IF v_order IS NOT NULL AND EXISTS (SELECT 1 FROM commerce.shipments WHERE id = NEW.shipment_id AND stage = NEW.stage) THEN
      PERFORM commerce.order_email_queue(v_order, v_kind);
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Stage email for shipment % skipped: %', NEW.shipment_id, SQLERRM;
  END;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION commerce.order_email_on_stage() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS zz_order_email_stage ON commerce.shipment_events;
CREATE CONSTRAINT TRIGGER zz_order_email_stage AFTER INSERT ON commerce.shipment_events
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION commerce.order_email_on_stage();

-- ---------------------------------------------------------------- settings screen: get, save, preview

CREATE OR REPLACE FUNCTION commerce.order_email_settings_get(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c commerce.order_email_settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  c := commerce.order_email_conf(p_tenant);
  RETURN json_build_object(
    'settings', json_build_object('confirmation', c.confirmation, 'shipped', c.shipped, 'note', c.note, 'updated_at', c.updated_at,
      'out_for_delivery', commerce.stage_email_on(p_tenant, 'out_for_delivery'), 'delivered', commerce.stage_email_on(p_tenant, 'delivered'),
      'failed_delivery', commerce.stage_email_on(p_tenant, 'failed_delivery')),
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'email_connected', accounting.email_connected(),
    'counts', (SELECT json_build_object(
      'confirmation', count(*) FILTER (WHERE e.kind = 'confirmation' AND e.send_id IS NOT NULL),
      'shipped', count(*) FILTER (WHERE e.kind = 'shipped' AND e.send_id IS NOT NULL),
      'out_for_delivery', count(*) FILTER (WHERE e.kind = 'out_for_delivery' AND e.send_id IS NOT NULL),
      'delivered', count(*) FILTER (WHERE e.kind = 'delivered' AND e.send_id IS NOT NULL),
      'failed_delivery', count(*) FILTER (WHERE e.kind = 'failed_delivery' AND e.send_id IS NOT NULL),
      'skipped', count(*) FILTER (WHERE e.status = 'skipped'))
      FROM commerce.order_emails e WHERE e.tenant_id = p_tenant AND e.created_at > now() - interval '30 days'),
    'recent', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT e.id, e.kind, e.address, e.created_at, o.number AS ref, o.customer_name AS name, o.id AS record_id,
        CASE WHEN e.status = 'skipped' THEN 'skipped' ELSE coalesce(sd.status, 'queued') END AS status,
        coalesce(e.reason, sd.last_error) AS reason, sd.sent_at, sd.opened_at
      FROM commerce.order_emails e JOIN commerce.orders o ON o.id = e.order_id
      LEFT JOIN marketing.sends sd ON sd.id = e.send_id
      WHERE e.tenant_id = p_tenant ORDER BY e.created_at DESC LIMIT 50) x), '[]'::json));
END $$;

-- A switch left out of p_data keeps its current value
CREATE OR REPLACE FUNCTION commerce.order_email_settings_save(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
  b_out boolean := coalesce((p_data->>'out_for_delivery')::boolean, commerce.stage_email_on(p_tenant, 'out_for_delivery'));
  b_del boolean := coalesce((p_data->>'delivered')::boolean, commerce.stage_email_on(p_tenant, 'delivered'));
  b_fail boolean := coalesce((p_data->>'failed_delivery')::boolean, commerce.stage_email_on(p_tenant, 'failed_delivery'));
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.order_email_settings_save', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(v_note) > 300 THEN RAISE EXCEPTION 'Keep the extra note under 300 characters'; END IF;
  INSERT INTO commerce.order_email_settings (tenant_id, confirmation, shipped, note, out_for_delivery, delivered, failed_delivery, updated_at, updated_by)
    VALUES (p_tenant, coalesce((p_data->>'confirmation')::boolean, true), coalesce((p_data->>'shipped')::boolean, true), v_note,
      b_out, b_del, b_fail, now(), auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET confirmation = EXCLUDED.confirmation, shipped = EXCLUDED.shipped, note = EXCLUDED.note,
      out_for_delivery = EXCLUDED.out_for_delivery, delivered = EXCLUDED.delivered, failed_delivery = EXCLUDED.failed_delivery,
      updated_at = now(), updated_by = auth.uid();
  RETURN commerce.order_email_settings_get(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.order_email_preview(p_tenant uuid, p_kind text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_order UUID; m JSONB; v_stage boolean := p_kind IN ('out_for_delivery', 'delivered', 'failed_delivery');
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  IF p_kind NOT IN ('confirmation', 'shipped') AND NOT v_stage THEN RAISE EXCEPTION 'Choose an email to preview'; END IF;
  IF v_stage THEN
    SELECT o.id INTO v_order FROM commerce.orders o JOIN commerce.shipments sh ON sh.order_id = o.id
      WHERE o.tenant_id = p_tenant AND o.channel = 'online'
        AND sh.stage = CASE p_kind WHEN 'failed_delivery' THEN 'failed' ELSE p_kind END
      ORDER BY sh.created_at DESC LIMIT 1;
    m := commerce.order_stage_email_build(v_order, p_kind, p_tenant);
  ELSE
    SELECT id INTO v_order FROM commerce.orders WHERE tenant_id = p_tenant AND channel = 'online'
      AND (p_kind = 'confirmation' OR status = 'shipped') ORDER BY created_at DESC LIMIT 1;
    m := commerce.order_email_build(v_order, p_kind, p_tenant);
  END IF;
  RETURN json_build_object('subject', m->>'subject', 'html', m->>'html', 'sample', v_order IS NULL);
END $$;
