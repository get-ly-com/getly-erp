-- 912: Customer emails for the shop and for subscriptions.
--
-- Shop (commerce): order confirmation and "your order is on its way".
--   * Hooked with deferred triggers on commerce.orders and commerce.shipments (shop_checkout is NOT edited, 913 owns it).
--     Deferred so the order lines, the click and collect row (855) and the courier shipment are all in place at commit.
--   * Confirmation: online orders when placed (bank transfer, pay on delivery), or when the card payment lands
--     (card_online orders are confirmed once paid_at is set, never while still unpaid).
--   * Shipped: when an online order moves to shipped (set_order_status, book_shipment, courier labels). Click and collect
--     orders are skipped, 855 already sends the ready message and marks them shipped on collection.
--   * Both carry the order tracking link from 873: <app>/shop/track/<commerce.order_track_token(order)>.
-- Subscriptions (billing): trial ending, renewal coming up, payment overdue (past due), plan change.
--   * Payment failed and plan change: trigger on billing.events (written by billing.log_event: 'past_due', 'upgraded',
--     'downgraded', 'changed'). Card auto-charging is not switched on in Get-ly, so "payment failed" means the
--     subscription invoice is still unpaid after the dunning days and the subscription turned past due.
--   * Trial ending and renewal are date based, so a daily job (billing.sub_email_daily) queues them N days ahead.
--
-- Every email goes through the existing marketing.sends queue as kind 'transactional' (sent by marketing.send_queue,
-- which uses the company's sender identity, 911). Each email type has a per-company on/off switch, and nothing is
-- ever queued for demo companies (demo.is_demo_tenant), on top of send_queue skipping demo rows.
-- A log (unique per order/kind and per subscription/kind/key) makes every email send at most once.

-- Settings ------------------------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS commerce.order_email_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  confirmation BOOLEAN NOT NULL DEFAULT true,
  shipped BOOLEAN NOT NULL DEFAULT true,
  note TEXT CHECK (char_length(note) <= 300),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID
);

CREATE TABLE IF NOT EXISTS commerce.order_emails (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  order_id UUID NOT NULL REFERENCES commerce.orders(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('confirmation', 'shipped')),
  address TEXT CHECK (char_length(address) <= 254),
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'skipped')),
  reason TEXT CHECK (char_length(reason) <= 200),
  send_id BIGINT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (order_id, kind)
);
CREATE INDEX IF NOT EXISTS order_emails_tenant ON commerce.order_emails (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS billing.email_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  trial_ending BOOLEAN NOT NULL DEFAULT true,
  trial_days INT NOT NULL DEFAULT 3 CHECK (trial_days BETWEEN 1 AND 30),
  renewal BOOLEAN NOT NULL DEFAULT true,
  renewal_days INT NOT NULL DEFAULT 7 CHECK (renewal_days BETWEEN 1 AND 60),
  renewal_yearly_only BOOLEAN NOT NULL DEFAULT true,
  payment_failed BOOLEAN NOT NULL DEFAULT true,
  plan_change BOOLEAN NOT NULL DEFAULT true,
  note TEXT CHECK (char_length(note) <= 300),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID
);

CREATE TABLE IF NOT EXISTS billing.email_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subscription_id UUID NOT NULL REFERENCES billing.subscriptions(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('trial_ending', 'renewal', 'payment_failed', 'plan_change')),
  key TEXT NOT NULL CHECK (char_length(key) <= 80),
  address TEXT CHECK (char_length(address) <= 254),
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'skipped')),
  reason TEXT CHECK (char_length(reason) <= 200),
  send_id BIGINT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (subscription_id, kind, key)
);
CREATE INDEX IF NOT EXISTS email_log_tenant ON billing.email_log (tenant_id, created_at DESC);

ALTER TABLE commerce.order_email_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.order_emails ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.email_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.email_log ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['commerce.order_email_settings', 'commerce.order_emails', 'billing.email_settings', 'billing.email_log'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON %s', t);
    EXECUTE format('CREATE POLICY tenant_rows ON %s FOR SELECT USING (tenant_id IN (SELECT tenant_members.tenant_id FROM public.tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())))', t);
  END LOOP;
END $$;
REVOKE ALL ON commerce.order_email_settings, commerce.order_emails, billing.email_settings, billing.email_log FROM anon;
GRANT SELECT ON commerce.order_email_settings, commerce.order_emails, billing.email_settings, billing.email_log TO authenticated;

-- Shared email layout ---------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION marketing.notice_money(p_amount numeric, p_currency text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT coalesce(p_currency || ' ', '') || to_char(round(coalesce(p_amount, 0), 2), 'FM999,999,999,990.00')
$$;

-- p_body is already-escaped html. p_url may be NULL (no button).
CREATE OR REPLACE FUNCTION marketing.notice_email_html(p_color text, p_logo text, p_heading text, p_body text,
  p_button text, p_url text, p_footer text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  v_color TEXT := CASE WHEN coalesce(p_color, '') ~ '^#[0-9a-fA-F]{6}$' THEN p_color ELSE '#16140f' END;
BEGIN
  RETURN '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;margin:0 auto;background:#ffffff;border-radius:12px;">'
    || CASE WHEN coalesce(p_logo, '') ~* '^https://' THEN '<tr><td style="padding:24px 32px 0;"><img src="' || marketing.esc(p_logo) || '" alt="" style="max-height:48px;max-width:200px;border:0;"></td></tr>' ELSE '' END
    || '<tr><td style="padding:28px 32px 8px;font-size:16px;line-height:1.6;">'
    || '<h2 style="margin:0 0 14px;font-size:22px;line-height:1.3;">' || marketing.esc(p_heading) || '</h2>'
    || coalesce(p_body, '')
    || CASE WHEN p_url IS NOT NULL THEN '<p style="margin:20px 0 8px;"><a href="' || marketing.esc(p_url) || '" style="display:inline-block;background:' || v_color
      || ';color:#ffffff;text-decoration:none;padding:12px 22px;border-radius:8px;font-weight:600;">' || marketing.esc(p_button) || '</a></p>' ELSE '' END
    || '</td></tr><tr><td style="padding:12px 32px 24px;font-size:12px;line-height:1.5;color:#8a8a94;">' || coalesce(p_footer, '') || '</td></tr></table></body></html>';
END $$;

CREATE OR REPLACE FUNCTION marketing.notice_para(p_text text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN nullif(btrim(coalesce(p_text, '')), '') IS NULL THEN ''
    ELSE '<p style="margin:0 0 16px;">' || replace(marketing.esc(btrim(p_text)), E'\n', '<br>') || '</p>' END
$$;

-- Shop: settings ------------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION commerce.order_email_conf(p_tenant uuid)
RETURNS commerce.order_email_settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.order_email_settings;
BEGIN
  SELECT * INTO c FROM commerce.order_email_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN c.tenant_id := p_tenant; c.confirmation := true; c.shipped := true; END IF;
  RETURN c;
END $$;

-- Shop: build one email (subject, html, text). p_sample builds the preview from sample data.
CREATE OR REPLACE FUNCTION commerce.order_email_build(p_order uuid, p_kind text, p_tenant uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o commerce.orders; s commerce.settings; cf commerce.order_email_settings; v_sample BOOLEAN := p_order IS NULL;
  v_tenant UUID; v_shop TEXT; v_link TEXT; v_hello TEXT; v_body TEXT := ''; v_text TEXT := ''; v_subject TEXT; v_heading TEXT;
  v_rows TEXT := ''; v_rows_text TEXT := ''; v_store TEXT; v_cc BOOLEAN := false; v_track TEXT; v_due NUMERIC; v_addr TEXT; v_footer TEXT;
  l RECORD;
BEGIN
  IF v_sample THEN
    v_tenant := p_tenant;
    o.tenant_id := p_tenant; o.number := 1001; o.customer_name := 'Sam Taylor'; o.email := 'sam@example.com'; o.currency := 'USD';
    o.subtotal := 48; o.discount := 0; o.shipping := 5; o.tax := 0; o.total := 53; o.paid_amount := 0; o.payment_method := 'bank_transfer';
    o.address_line1 := '12 High Street'; o.city := 'Springfield'; o.postcode := 'SP1 2AB'; o.country := 'United Kingdom'; o.tracking := 'Courier AB123456';
    o.channel := 'online';
  ELSE
    SELECT * INTO o FROM commerce.orders WHERE id = p_order;
    IF NOT FOUND THEN RETURN NULL; END IF;
    v_tenant := o.tenant_id;
  END IF;
  SELECT * INTO s FROM commerce.settings WHERE tenant_id = v_tenant;
  cf := commerce.order_email_conf(v_tenant);
  v_shop := coalesce(nullif(btrim(s.shop_name), ''), marketing.company_name(v_tenant), 'Our shop');
  v_link := accounting.app_url() || '/shop/track/' || CASE WHEN v_sample THEN repeat('0', 32) ELSE commerce.order_track_token(o.id) END;
  v_hello := 'Hi ' || coalesce(nullif(split_part(btrim(coalesce(o.customer_name, '')), ' ', 1), ''), 'there') || ',';
  IF NOT v_sample THEN
    SELECT c.store_name INTO v_store FROM commerce.cc_orders c WHERE c.order_id = o.id;
    v_cc := FOUND;
  END IF;
  v_due := greatest(coalesce(o.total, 0) - coalesce(o.paid_amount, 0), 0);
  v_footer := marketing.esc(v_shop) || coalesce('<br>' || marketing.esc(nullif(btrim(s.contact_email), '')), '');

  IF p_kind = 'confirmation' THEN
    v_subject := 'Order #' || o.number || ' confirmed';
    v_heading := 'Thank you for your order';
    -- the lines
    IF v_sample THEN
      v_rows := '<tr><td style="padding:6px 0;">Sample item x 2</td><td align="right" style="padding:6px 0;">' || marketing.notice_money(48, o.currency) || '</td></tr>';
      v_rows_text := 'Sample item x 2: ' || marketing.notice_money(48, o.currency) || E'\n';
    ELSE
      FOR l IN SELECT name, quantity, total FROM commerce.order_lines WHERE order_id = o.id ORDER BY position, id LIMIT 50 LOOP
        v_rows := v_rows || '<tr><td style="padding:6px 0;">' || marketing.esc(l.name) || ' x ' || l.quantity || '</td><td align="right" style="padding:6px 0;">'
          || marketing.notice_money(l.total, o.currency) || '</td></tr>';
        v_rows_text := v_rows_text || l.name || ' x ' || l.quantity || ': ' || marketing.notice_money(l.total, o.currency) || E'\n';
      END LOOP;
    END IF;
    v_rows := v_rows
      || CASE WHEN coalesce(o.discount, 0) > 0 THEN '<tr><td style="padding:4px 0;color:#55555e;">Discount</td><td align="right" style="padding:4px 0;color:#55555e;">-' || marketing.notice_money(o.discount, o.currency) || '</td></tr>' ELSE '' END
      || CASE WHEN coalesce(o.shipping, 0) > 0 THEN '<tr><td style="padding:4px 0;color:#55555e;">Delivery</td><td align="right" style="padding:4px 0;color:#55555e;">' || marketing.notice_money(o.shipping, o.currency) || '</td></tr>' ELSE '' END
      || CASE WHEN coalesce(o.tax, 0) > 0 THEN '<tr><td style="padding:4px 0;color:#55555e;">Tax</td><td align="right" style="padding:4px 0;color:#55555e;">' || marketing.notice_money(o.tax, o.currency) || '</td></tr>' ELSE '' END
      || '<tr><td style="padding:8px 0;border-top:1px solid #e6e6ea;font-weight:700;">Total</td><td align="right" style="padding:8px 0;border-top:1px solid #e6e6ea;font-weight:700;">' || marketing.notice_money(o.total, o.currency) || '</td></tr>';
    v_body := marketing.notice_para(v_hello)
      || marketing.notice_para('We have your order #' || o.number || ' from ' || v_shop || '.')
      || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 18px;font-size:15px;">' || v_rows || '</table>';
    v_text := v_hello || E'\n\n' || 'We have your order #' || o.number || ' from ' || v_shop || '.' || E'\n\n' || v_rows_text
      || 'Total: ' || marketing.notice_money(o.total, o.currency) || E'\n\n';
    -- how to pay
    v_track := CASE
      WHEN o.paid_at IS NOT NULL OR v_due = 0 THEN 'Paid, thank you.'
      WHEN o.payment_method = 'bank_transfer' THEN 'Please pay ' || marketing.notice_money(v_due, o.currency) || ' by bank transfer and use order #' || o.number || ' as the reference.'
        || coalesce(E'\n' || nullif(btrim(s.bank_details), ''), '')
      WHEN o.payment_method = 'pay_on_delivery' AND v_cc THEN 'Please pay ' || marketing.notice_money(v_due, o.currency) || ' when you collect.'
      WHEN o.payment_method = 'pay_on_delivery' THEN 'Please pay ' || marketing.notice_money(v_due, o.currency) || ' when your order arrives.'
      ELSE NULL END;
    v_body := v_body || marketing.notice_para(v_track);
    v_text := v_text || coalesce(v_track || E'\n\n', '');
    -- where it goes
    IF v_cc THEN
      v_addr := 'We will email you when it is ready to collect' || coalesce(' at ' || v_store, '') || '.';
    ELSE
      v_addr := nullif(concat_ws(', ', nullif(btrim(o.address_line1), ''), nullif(btrim(o.address_line2), ''), nullif(btrim(o.city), ''),
        nullif(btrim(o.postcode), ''), nullif(btrim(o.country), '')), '');
      v_addr := CASE WHEN v_addr IS NOT NULL THEN 'Delivering to ' || v_addr || '. We will email you when it is on its way.' END;
    END IF;
    v_body := v_body || marketing.notice_para(v_addr);
    v_text := v_text || coalesce(v_addr || E'\n\n', '');
  ELSIF p_kind = 'shipped' THEN
    v_subject := 'Your order #' || o.number || ' is on its way';
    v_heading := 'Your order is on its way';
    IF NOT v_sample THEN
      SELECT coalesce(c.name || ' ', '') || sh.awb INTO v_track FROM commerce.shipments sh LEFT JOIN commerce.couriers c ON c.id = sh.courier_id
        WHERE sh.order_id = o.id AND sh.status IN ('booked', 'delivered') ORDER BY sh.created_at DESC LIMIT 1;
    END IF;
    v_track := coalesce(nullif(btrim(o.tracking), ''), v_track);
    v_body := marketing.notice_para(v_hello)
      || marketing.notice_para('Good news: your order #' || o.number || ' from ' || v_shop || ' has been sent.')
      || marketing.notice_para(CASE WHEN v_track IS NOT NULL THEN 'Tracking: ' || v_track END)
      || marketing.notice_para(CASE WHEN o.paid_at IS NULL AND v_due > 0 AND o.payment_method = 'pay_on_delivery'
           THEN 'Please have ' || marketing.notice_money(v_due, o.currency) || ' ready to pay when it arrives.' END);
    v_text := v_hello || E'\n\n' || 'Good news: your order #' || o.number || ' from ' || v_shop || ' has been sent.' || E'\n\n'
      || coalesce('Tracking: ' || v_track || E'\n\n', '')
      || CASE WHEN o.paid_at IS NULL AND v_due > 0 AND o.payment_method = 'pay_on_delivery'
           THEN 'Please have ' || marketing.notice_money(v_due, o.currency) || ' ready to pay when it arrives.' || E'\n\n' ELSE '' END;
  ELSE
    RETURN NULL;
  END IF;

  v_body := v_body || marketing.notice_para(cf.note);
  v_text := v_text || coalesce(nullif(btrim(cf.note), '') || E'\n\n', '') || 'Track your order: ' || v_link || E'\n\n' || v_shop;
  RETURN jsonb_build_object('subject', left(v_subject, 200), 'to', lower(btrim(o.email)), 'name', left(o.customer_name, 120), 'text', v_text,
    'html', marketing.notice_email_html(s.brand_color, s.logo_url, v_heading, v_body, 'Track your order', v_link, v_footer));
END $$;

-- Shop: queue one email (at most once per order and kind)
CREATE OR REPLACE FUNCTION commerce.order_email_queue(p_order uuid, p_kind text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o commerce.orders; cf commerce.order_email_settings; v_log UUID; v_send BIGINT; m JSONB;
BEGIN
  IF p_kind NOT IN ('confirmation', 'shipped') THEN RETURN NULL; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = p_order;
  IF NOT FOUND OR o.channel <> 'online' THEN RETURN NULL; END IF;
  IF coalesce(demo.is_demo_tenant(o.tenant_id), false) THEN RETURN 'not sent (demo company)'; END IF;
  cf := commerce.order_email_conf(o.tenant_id);
  IF (p_kind = 'confirmation' AND NOT cf.confirmation) OR (p_kind = 'shipped' AND NOT cf.shipped) THEN RETURN 'not sent (switched off)'; END IF;
  IF o.status IN ('cancelled', 'refunded') THEN RETURN 'not sent (order closed)'; END IF;
  IF p_kind = 'confirmation' AND o.payment_method = 'card_online' AND o.paid_at IS NULL THEN RETURN 'not sent (waiting for card payment)'; END IF;
  IF p_kind = 'shipped' AND EXISTS (SELECT 1 FROM commerce.cc_orders WHERE order_id = o.id) THEN RETURN 'not sent (click and collect)'; END IF;

  INSERT INTO commerce.order_emails (tenant_id, order_id, kind, address)
    VALUES (o.tenant_id, o.id, p_kind, left(lower(btrim(o.email)), 254))
    ON CONFLICT (order_id, kind) DO NOTHING RETURNING id INTO v_log;
  IF v_log IS NULL THEN RETURN 'already sent'; END IF;
  IF coalesce(o.email, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    UPDATE commerce.order_emails SET status = 'skipped', reason = 'No valid email address on the order' WHERE id = v_log;
    RETURN 'not sent (no email)';
  END IF;

  m := commerce.order_email_build(o.id, p_kind);
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    VALUES (o.tenant_id, 'transactional', 'email', m->>'to', m->>'name', m->>'subject', m->>'text', m->>'html', NULL)
    RETURNING id INTO v_send;
  UPDATE commerce.order_emails SET send_id = v_send WHERE id = v_log;
  RETURN 'queued';
END $$;

-- Shop: triggers (deferred to commit, so lines, click and collect rows and shipments are in place). Never block an order.
CREATE OR REPLACE FUNCTION commerce.order_email_on_order()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  BEGIN
    IF TG_OP = 'INSERT' THEN
      PERFORM commerce.order_email_queue(NEW.id, 'confirmation');
    ELSE
      IF NEW.payment_method = 'card_online' AND OLD.paid_at IS NULL AND NEW.paid_at IS NOT NULL THEN
        PERFORM commerce.order_email_queue(NEW.id, 'confirmation');
      END IF;
      IF NEW.status = 'shipped' AND OLD.status IS DISTINCT FROM 'shipped' THEN
        PERFORM commerce.order_email_queue(NEW.id, 'shipped');
      END IF;
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Order email for % skipped: %', NEW.id, SQLERRM;
  END;
  RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION commerce.order_email_on_shipment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  BEGIN
    IF EXISTS (SELECT 1 FROM commerce.orders WHERE id = NEW.order_id AND status = 'shipped') THEN
      PERFORM commerce.order_email_queue(NEW.order_id, 'shipped');
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Shipped email for % skipped: %', NEW.order_id, SQLERRM;
  END;
  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS zz_order_email_insert ON commerce.orders;
CREATE CONSTRAINT TRIGGER zz_order_email_insert AFTER INSERT ON commerce.orders DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW WHEN (NEW.channel = 'online') EXECUTE FUNCTION commerce.order_email_on_order();
DROP TRIGGER IF EXISTS zz_order_email_update ON commerce.orders;
CREATE CONSTRAINT TRIGGER zz_order_email_update AFTER UPDATE ON commerce.orders DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW WHEN (NEW.channel = 'online' AND (OLD.status IS DISTINCT FROM NEW.status OR OLD.paid_at IS DISTINCT FROM NEW.paid_at))
  EXECUTE FUNCTION commerce.order_email_on_order();
DROP TRIGGER IF EXISTS zz_order_email_shipment ON commerce.shipments;
CREATE CONSTRAINT TRIGGER zz_order_email_shipment AFTER INSERT ON commerce.shipments DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION commerce.order_email_on_shipment();

-- Shop: RPCs for the page
CREATE OR REPLACE FUNCTION commerce.order_email_settings_get(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c commerce.order_email_settings;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  c := commerce.order_email_conf(p_tenant);
  RETURN json_build_object(
    'settings', json_build_object('confirmation', c.confirmation, 'shipped', c.shipped, 'note', c.note, 'updated_at', c.updated_at),
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'email_connected', accounting.email_connected(),
    'counts', (SELECT json_build_object(
      'confirmation', count(*) FILTER (WHERE e.kind = 'confirmation' AND e.send_id IS NOT NULL),
      'shipped', count(*) FILTER (WHERE e.kind = 'shipped' AND e.send_id IS NOT NULL),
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

CREATE OR REPLACE FUNCTION commerce.order_email_settings_save(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(v_note) > 300 THEN RAISE EXCEPTION 'Keep the extra note under 300 characters'; END IF;
  INSERT INTO commerce.order_email_settings (tenant_id, confirmation, shipped, note, updated_at, updated_by)
    VALUES (p_tenant, coalesce((p_data->>'confirmation')::boolean, true), coalesce((p_data->>'shipped')::boolean, true), v_note, now(), auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET confirmation = EXCLUDED.confirmation, shipped = EXCLUDED.shipped, note = EXCLUDED.note,
      updated_at = now(), updated_by = auth.uid();
  RETURN commerce.order_email_settings_get(p_tenant);
END $$;

-- Preview: the latest online order of this company, or sample data
CREATE OR REPLACE FUNCTION commerce.order_email_preview(p_tenant uuid, p_kind text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_order UUID; m JSONB;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  IF p_kind NOT IN ('confirmation', 'shipped') THEN RAISE EXCEPTION 'Choose an email to preview'; END IF;
  -- order_track_token may create the tracking link row, which is harmless; read-only otherwise
  SELECT id INTO v_order FROM commerce.orders WHERE tenant_id = p_tenant AND channel = 'online'
    AND (p_kind = 'confirmation' OR status = 'shipped') ORDER BY created_at DESC LIMIT 1;
  m := commerce.order_email_build(v_order, p_kind, p_tenant);
  RETURN json_build_object('subject', m->>'subject', 'html', m->>'html', 'sample', v_order IS NULL);
END $$;

-- Subscriptions: settings ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION billing.email_conf(p_tenant uuid)
RETURNS billing.email_settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c billing.email_settings;
BEGIN
  SELECT * INTO c FROM billing.email_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN
    c.tenant_id := p_tenant; c.trial_ending := true; c.trial_days := 3; c.renewal := true; c.renewal_days := 7;
    c.renewal_yearly_only := true; c.payment_failed := true; c.plan_change := true;
  END IF;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION billing.sub_email_build(p_sub uuid, p_kind text, p_detail jsonb DEFAULT NULL, p_tenant uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sub billing.subscriptions; cf billing.email_settings; ms marketing.settings; v_sample BOOLEAN := p_sub IS NULL; v_tenant UUID;
  v_company TEXT; v_name TEXT; v_email TEXT; v_plans TEXT; v_amount NUMERIC; v_period TEXT; v_ref TEXT; v_hello TEXT;
  v_subject TEXT; v_heading TEXT; v_lines TEXT[] := '{}'; v_button TEXT := 'Manage my subscription'; v_url TEXT; v_portal TEXT;
  v_inv RECORD; v_date DATE; v_from TEXT; v_to TEXT; v_body TEXT := ''; v_text TEXT; v_footer TEXT; ln TEXT;
BEGIN
  IF v_sample THEN
    v_tenant := p_tenant;
    sub.tenant_id := p_tenant; sub.number := 12; sub.currency := 'USD'; sub.interval_unit := 'year'; sub.interval_count := 1;
    sub.trial_end := current_date + 3; sub.next_billing_date := current_date + 7; sub.status := 'active';
    v_name := 'Sam Taylor'; v_email := 'sam@example.com'; v_plans := 'Pro plan'; v_amount := 240;
  ELSE
    SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub;
    IF NOT FOUND THEN RETURN NULL; END IF;
    v_tenant := sub.tenant_id;
    SELECT c.name, c.email INTO v_name, v_email FROM accounting.customers c WHERE c.id = sub.customer_id;
    SELECT string_agg(p.name || CASE WHEN l.quantity > 1 THEN ' x ' || l.quantity ELSE '' END, ', ' ORDER BY p.name) INTO v_plans
      FROM billing.subscription_lines l JOIN billing.plans p ON p.id = l.plan_id WHERE l.subscription_id = sub.id;
    v_amount := billing.period_amount(sub.id);
    -- the customer portal link (same token billing.portal_link makes), so every email has a manage button
    IF sub.portal_token IS NULL THEN
      UPDATE billing.subscriptions SET portal_token = coalesce(portal_token, encode(extensions.gen_random_bytes(32), 'hex'))
        WHERE id = sub.id RETURNING portal_token INTO sub.portal_token;
    END IF;
  END IF;
  cf := billing.email_conf(v_tenant);
  SELECT * INTO ms FROM marketing.settings WHERE tenant_id = v_tenant;
  v_company := coalesce(marketing.company_name(v_tenant), 'Our team');
  v_plans := coalesce(v_plans, 'your plan');
  v_ref := 'SUB-' || lpad(sub.number::text, 4, '0');
  v_period := CASE WHEN sub.interval_count = 1 THEN sub.interval_unit ELSE sub.interval_count || ' ' || sub.interval_unit || 's' END;
  v_hello := 'Hi ' || coalesce(nullif(split_part(btrim(coalesce(v_name, '')), ' ', 1), ''), 'there') || ',';
  v_portal := CASE WHEN v_sample THEN accounting.app_url() || '/billing/' || repeat('0', 64)
    WHEN sub.portal_token IS NOT NULL THEN accounting.app_url() || '/billing/' || sub.portal_token END;
  v_url := v_portal;

  IF p_kind = 'trial_ending' THEN
    v_date := coalesce(sub.trial_end, sub.next_billing_date);
    v_subject := 'Your trial ends on ' || to_char(v_date, 'FMDD Mon YYYY');
    v_heading := 'Your free trial ends soon';
    v_lines := ARRAY['Your trial of ' || v_plans || ' with ' || v_company || ' ends on ' || to_char(v_date, 'FMDD Mon YYYY') || '.',
      'After that your subscription carries on at ' || marketing.notice_money(v_amount, sub.currency) || ' every ' || v_period || '. You do not need to do anything to keep it.',
      'If you would rather not continue, you can cancel before then.'];
  ELSIF p_kind = 'renewal' THEN
    v_date := sub.next_billing_date;
    v_subject := 'Your subscription renews on ' || to_char(v_date, 'FMDD Mon YYYY');
    v_heading := 'Your subscription renews soon';
    v_lines := ARRAY['Your ' || v_plans || ' subscription (' || v_ref || ') with ' || v_company || ' renews on ' || to_char(v_date, 'FMDD Mon YYYY') || '.',
      'The renewal is ' || marketing.notice_money(v_amount, sub.currency) || ' for the next ' || v_period || '. We will send the invoice on that day.',
      'If you want to change or cancel it, please do so before the renewal date.'];
  ELSIF p_kind = 'payment_failed' THEN
    v_subject := 'Payment overdue for your ' || v_company || ' subscription';
    v_heading := 'Your payment is overdue';
    IF v_sample THEN
      v_lines := ARRAY['We have not received payment for invoice INV-0042 (' || marketing.notice_money(240, sub.currency) || ', due on '
        || to_char(current_date - 10, 'FMDD Mon YYYY') || ') for your ' || v_plans || ' subscription.'];
    ELSE
      SELECT i.id, i.invoice_number, i.due_date, greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0) AS due
        INTO v_inv FROM billing.subscription_invoices si JOIN accounting.invoices i ON i.id = si.invoice_id
        WHERE si.subscription_id = sub.id AND i.status IN ('sent', 'partial') ORDER BY i.due_date NULLS LAST, i.created_at LIMIT 1;
      IF v_inv.id IS NOT NULL THEN
        v_lines := ARRAY['We have not received payment for invoice ' || coalesce(v_inv.invoice_number, 'for this period') || ' ('
          || marketing.notice_money(v_inv.due, sub.currency) || coalesce(', due on ' || to_char(v_inv.due_date, 'FMDD Mon YYYY'), '') || ') for your ' || v_plans || ' subscription.'];
        v_url := accounting.app_url() || '/pay/' || accounting.pay_token(sub.tenant_id, v_inv.id);
        v_button := 'Pay now';
      ELSE
        v_lines := ARRAY['A payment for your ' || v_plans || ' subscription is overdue.'];
      END IF;
    END IF;
    v_lines := v_lines || 'Please pay as soon as you can so your subscription keeps running. If you have already paid, thank you, you can ignore this email.'::text;
  ELSIF p_kind = 'plan_change' THEN
    v_subject := 'Your ' || v_company || ' plan has changed';
    v_heading := 'Your plan has changed';
    IF v_sample THEN
      v_from := 'Starter plan'; v_to := 'Pro plan';
    ELSE
      SELECT string_agg(coalesce(x->>'name', 'plan') || CASE WHEN (x->>'quantity')::int > 1 THEN ' x ' || (x->>'quantity') ELSE '' END, ', ') INTO v_from
        FROM jsonb_array_elements(coalesce(p_detail->'from', '[]'::jsonb)) x;
      SELECT string_agg(coalesce(p.name, 'plan') || CASE WHEN (x->>'quantity')::int > 1 THEN ' x ' || (x->>'quantity') ELSE '' END, ', ') INTO v_to
        FROM jsonb_array_elements(coalesce(p_detail->'to', '[]'::jsonb)) x LEFT JOIN billing.plans p ON p.id::text = x->>'plan_id';
    END IF;
    v_lines := ARRAY['Your subscription ' || v_ref || ' with ' || v_company || ' has changed'
        || CASE WHEN v_from IS NOT NULL AND v_to IS NOT NULL THEN ' from ' || v_from || ' to ' || v_to ELSE ' to ' || v_plans END || '.',
      'From now on it is ' || marketing.notice_money(coalesce((p_detail->>'new_amount')::numeric, v_amount), sub.currency) || ' every ' || v_period || '.'];
    IF coalesce((p_detail->>'net')::numeric, 0) > 0 THEN
      v_lines := v_lines || ('We have sent invoice ' || coalesce(p_detail->>'invoice_number', '') || ' for ' || marketing.notice_money((p_detail->>'net')::numeric, sub.currency)
        || ' to cover the rest of this billing period.');
      IF (p_detail->>'invoice_id') ~* '^[0-9a-f-]{36}$' THEN
        v_url := accounting.app_url() || '/pay/' || accounting.pay_token(sub.tenant_id, (p_detail->>'invoice_id')::uuid);
        v_button := 'Pay the difference';
      END IF;
    ELSIF coalesce((p_detail->>'net')::numeric, 0) < 0 THEN
      v_lines := v_lines || ('We have added ' || marketing.notice_money(-(p_detail->>'net')::numeric, sub.currency)
        || ' credit for the unused time on your old plan. It comes off your next invoice.');
    END IF;
  ELSE
    RETURN NULL;
  END IF;

  IF nullif(btrim(cf.note), '') IS NOT NULL THEN v_lines := v_lines || btrim(cf.note); END IF;
  v_body := marketing.notice_para(v_hello);
  v_text := v_hello || E'\n\n';
  FOREACH ln IN ARRAY v_lines LOOP
    v_body := v_body || marketing.notice_para(ln);
    v_text := v_text || ln || E'\n\n';
  END LOOP;
  v_text := v_text || CASE WHEN v_url IS NOT NULL THEN v_button || ': ' || v_url || E'\n\n' ELSE '' END || v_company;
  v_footer := marketing.esc(v_company) || coalesce('<br>' || marketing.esc(nullif(btrim(ms.physical_address), '')), '');
  RETURN jsonb_build_object('subject', left(v_subject, 200), 'to', lower(btrim(v_email)), 'name', left(v_name, 120), 'text', v_text,
    'html', marketing.notice_email_html(coalesce(ms.button_color, ms.brand_color), ms.logo_url, v_heading, v_body, v_button, v_url, v_footer));
END $$;

CREATE OR REPLACE FUNCTION billing.sub_email_queue(p_sub uuid, p_kind text, p_key text, p_detail jsonb DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE sub billing.subscriptions; cf billing.email_settings; v_email TEXT; v_log UUID; v_send BIGINT; m JSONB;
BEGIN
  IF p_kind NOT IN ('trial_ending', 'renewal', 'payment_failed', 'plan_change') THEN RETURN NULL; END IF;
  SELECT * INTO sub FROM billing.subscriptions WHERE id = p_sub;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF coalesce(demo.is_demo_tenant(sub.tenant_id), false) THEN RETURN 'not sent (demo company)'; END IF;
  cf := billing.email_conf(sub.tenant_id);
  IF (p_kind = 'trial_ending' AND NOT cf.trial_ending) OR (p_kind = 'renewal' AND NOT cf.renewal)
     OR (p_kind = 'payment_failed' AND NOT cf.payment_failed) OR (p_kind = 'plan_change' AND NOT cf.plan_change) THEN
    RETURN 'not sent (switched off)';
  END IF;
  SELECT c.email INTO v_email FROM accounting.customers c WHERE c.id = sub.customer_id;
  INSERT INTO billing.email_log (tenant_id, subscription_id, kind, key, address)
    VALUES (sub.tenant_id, sub.id, p_kind, left(coalesce(p_key, 'once'), 80), left(lower(btrim(v_email)), 254))
    ON CONFLICT (subscription_id, kind, key) DO NOTHING RETURNING id INTO v_log;
  IF v_log IS NULL THEN RETURN 'already sent'; END IF;
  IF coalesce(v_email, '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    UPDATE billing.email_log SET status = 'skipped', reason = 'The customer has no valid email address' WHERE id = v_log;
    RETURN 'not sent (no email)';
  END IF;
  m := billing.sub_email_build(sub.id, p_kind, p_detail);
  INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    VALUES (sub.tenant_id, 'transactional', 'email', m->>'to', m->>'name', m->>'subject', m->>'text', m->>'html', NULL)
    RETURNING id INTO v_send;
  UPDATE billing.email_log SET send_id = v_send WHERE id = v_log;
  RETURN 'queued';
END $$;

-- Payment overdue and plan change, from the subscription event log. Never blocks billing.
CREATE OR REPLACE FUNCTION billing.sub_email_on_event()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  BEGIN
    IF NEW.kind = 'past_due' THEN
      PERFORM billing.sub_email_queue(NEW.subscription_id, 'payment_failed', NEW.id::text, NEW.detail);
    ELSIF NEW.kind IN ('upgraded', 'downgraded', 'changed') THEN
      PERFORM billing.sub_email_queue(NEW.subscription_id, 'plan_change', NEW.id::text, NEW.detail);
    END IF;
  EXCEPTION WHEN others THEN
    RAISE WARNING 'Subscription email for % skipped: %', NEW.subscription_id, SQLERRM;
  END;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS zz_sub_email_event ON billing.events;
CREATE TRIGGER zz_sub_email_event AFTER INSERT ON billing.events
  FOR EACH ROW WHEN (NEW.kind IN ('past_due', 'upgraded', 'downgraded', 'changed')) EXECUTE FUNCTION billing.sub_email_on_event();

-- Trial ending and renewal reminders, once a day
CREATE OR REPLACE FUNCTION billing.sub_email_daily()
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD; v_res TEXT; trials INT := 0; renewals INT := 0;
BEGIN
  FOR r IN
    SELECT s.id, coalesce(s.trial_end, s.next_billing_date) AS d
    FROM billing.subscriptions s LEFT JOIN billing.email_settings e ON e.tenant_id = s.tenant_id
    WHERE s.status = 'trial' AND NOT s.cancel_at_period_end AND coalesce(e.trial_ending, true)
      AND coalesce(s.trial_end, s.next_billing_date) BETWEEN current_date AND current_date + coalesce(e.trial_days, 3)
      AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
      AND NOT EXISTS (SELECT 1 FROM billing.email_log g WHERE g.subscription_id = s.id AND g.kind = 'trial_ending' AND g.key = coalesce(s.trial_end, s.next_billing_date)::text)
  LOOP
    BEGIN
      v_res := billing.sub_email_queue(r.id, 'trial_ending', r.d::text, NULL);
      IF v_res = 'queued' THEN trials := trials + 1; END IF;
    EXCEPTION WHEN others THEN RAISE WARNING 'Trial email for % skipped: %', r.id, SQLERRM;
    END;
  END LOOP;

  FOR r IN
    SELECT s.id, s.next_billing_date AS d
    FROM billing.subscriptions s LEFT JOIN billing.email_settings e ON e.tenant_id = s.tenant_id
    WHERE s.status = 'active' AND s.auto_renew AND NOT s.cancel_at_period_end AND coalesce(e.renewal, true)
      AND (NOT coalesce(e.renewal_yearly_only, true) OR s.interval_unit = 'year' OR (s.interval_unit = 'month' AND s.interval_count >= 12))
      AND s.next_billing_date BETWEEN current_date + 1 AND current_date + coalesce(e.renewal_days, 7)
      AND (s.end_date IS NULL OR s.next_billing_date < s.end_date)
      AND NOT coalesce(demo.is_demo_tenant(s.tenant_id), false)
      AND NOT EXISTS (SELECT 1 FROM billing.email_log g WHERE g.subscription_id = s.id AND g.kind = 'renewal' AND g.key = s.next_billing_date::text)
  LOOP
    BEGIN
      v_res := billing.sub_email_queue(r.id, 'renewal', r.d::text, NULL);
      IF v_res = 'queued' THEN renewals := renewals + 1; END IF;
    EXCEPTION WHEN others THEN RAISE WARNING 'Renewal email for % skipped: %', r.id, SQLERRM;
    END;
  END LOOP;
  RETURN json_build_object('trial_ending', trials, 'renewal', renewals);
END $$;

-- Subscriptions: RPCs for the page
CREATE OR REPLACE FUNCTION billing.sub_email_settings_get(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c billing.email_settings;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  c := billing.email_conf(p_tenant);
  RETURN json_build_object(
    'settings', json_build_object('trial_ending', c.trial_ending, 'trial_days', c.trial_days, 'renewal', c.renewal, 'renewal_days', c.renewal_days,
      'renewal_yearly_only', c.renewal_yearly_only, 'payment_failed', c.payment_failed, 'plan_change', c.plan_change, 'note', c.note, 'updated_at', c.updated_at),
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'email_connected', accounting.email_connected(),
    'counts', (SELECT json_build_object(
      'trial_ending', count(*) FILTER (WHERE e.kind = 'trial_ending' AND e.send_id IS NOT NULL),
      'renewal', count(*) FILTER (WHERE e.kind = 'renewal' AND e.send_id IS NOT NULL),
      'payment_failed', count(*) FILTER (WHERE e.kind = 'payment_failed' AND e.send_id IS NOT NULL),
      'plan_change', count(*) FILTER (WHERE e.kind = 'plan_change' AND e.send_id IS NOT NULL),
      'skipped', count(*) FILTER (WHERE e.status = 'skipped'))
      FROM billing.email_log e WHERE e.tenant_id = p_tenant AND e.created_at > now() - interval '30 days'),
    'recent', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT e.id, e.kind, e.address, e.created_at, 'SUB-' || lpad(s.number::text, 4, '0') AS ref, c2.name AS name, s.id AS record_id,
        CASE WHEN e.status = 'skipped' THEN 'skipped' ELSE coalesce(sd.status, 'queued') END AS status,
        coalesce(e.reason, sd.last_error) AS reason, sd.sent_at, sd.opened_at
      FROM billing.email_log e JOIN billing.subscriptions s ON s.id = e.subscription_id
      LEFT JOIN accounting.customers c2 ON c2.id = s.customer_id
      LEFT JOIN marketing.sends sd ON sd.id = e.send_id
      WHERE e.tenant_id = p_tenant ORDER BY e.created_at DESC LIMIT 50) x), '[]'::json));
END $$;

CREATE OR REPLACE FUNCTION billing.sub_email_settings_save(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_trial INT := coalesce(nullif(p_data->>'trial_days', '')::int, 3);
  v_renew INT := coalesce(nullif(p_data->>'renewal_days', '')::int, 7);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_trial NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'Send the trial email 1 to 30 days before it ends'; END IF;
  IF v_renew NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Send the renewal email 1 to 60 days before it renews'; END IF;
  IF char_length(v_note) > 300 THEN RAISE EXCEPTION 'Keep the extra note under 300 characters'; END IF;
  INSERT INTO billing.email_settings (tenant_id, trial_ending, trial_days, renewal, renewal_days, renewal_yearly_only, payment_failed, plan_change, note, updated_at, updated_by)
    VALUES (p_tenant, coalesce((p_data->>'trial_ending')::boolean, true), v_trial, coalesce((p_data->>'renewal')::boolean, true), v_renew,
      coalesce((p_data->>'renewal_yearly_only')::boolean, true), coalesce((p_data->>'payment_failed')::boolean, true),
      coalesce((p_data->>'plan_change')::boolean, true), v_note, now(), auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET trial_ending = EXCLUDED.trial_ending, trial_days = EXCLUDED.trial_days, renewal = EXCLUDED.renewal,
      renewal_days = EXCLUDED.renewal_days, renewal_yearly_only = EXCLUDED.renewal_yearly_only, payment_failed = EXCLUDED.payment_failed,
      plan_change = EXCLUDED.plan_change, note = EXCLUDED.note, updated_at = now(), updated_by = auth.uid();
  RETURN billing.sub_email_settings_get(p_tenant);
END $$;

-- Preview always uses sample data, so it never creates payment links for real invoices
CREATE OR REPLACE FUNCTION billing.sub_email_preview(p_tenant uuid, p_kind text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m JSONB;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  IF p_kind NOT IN ('trial_ending', 'renewal', 'payment_failed', 'plan_change') THEN RAISE EXCEPTION 'Choose an email to preview'; END IF;
  m := billing.sub_email_build(NULL, p_kind,
    CASE WHEN p_kind = 'plan_change' THEN jsonb_build_object('new_amount', 360, 'net', 60, 'invoice_number', 'INV-0043') END, p_tenant);
  RETURN json_build_object('subject', m->>'subject', 'html', m->>'html', 'sample', true);
END $$;

-- Grants ----------------------------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION marketing.notice_money(numeric, text), marketing.notice_email_html(text, text, text, text, text, text, text),
  marketing.notice_para(text), commerce.order_email_conf(uuid), commerce.order_email_build(uuid, text, uuid),
  commerce.order_email_queue(uuid, text), commerce.order_email_on_order(), commerce.order_email_on_shipment(),
  billing.email_conf(uuid), billing.sub_email_build(uuid, text, jsonb, uuid), billing.sub_email_queue(uuid, text, text, jsonb),
  billing.sub_email_on_event(), billing.sub_email_daily(),
  commerce.order_email_settings_get(uuid), commerce.order_email_settings_save(uuid, jsonb), commerce.order_email_preview(uuid, text),
  billing.sub_email_settings_get(uuid), billing.sub_email_settings_save(uuid, jsonb), billing.sub_email_preview(uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.order_email_settings_get(uuid), commerce.order_email_settings_save(uuid, jsonb), commerce.order_email_preview(uuid, text),
  billing.sub_email_settings_get(uuid), billing.sub_email_settings_save(uuid, jsonb), billing.sub_email_preview(uuid, text) TO authenticated;

SELECT cron.schedule('subscription-emails-daily', '30 6 * * *', 'SELECT billing.sub_email_daily()');
