-- 897 Courier connection framework for shipping (rates, labels, cancel, tracking)
--
-- Couriers plug in like the other partner connectors (Duffel travel, Stripe Issuing): one connection per
-- company, the provider's key kept in Supabase Vault (spend.put_secret / spend.read_secret), and the key only
-- ever read by our server through functions that need the server key (einvoice.require_server).
--
-- Providers (the TypeScript side is lib/carriers/*):
--   * test_courier  built-in simulated courier. No account, no network calls. Labels say TEST and tracking
--                   moves on by itself (pre transit, in transit, out for delivery, delivered).
--   * shippo        multi-carrier aggregator. TEST tokens only (shippo_test_...). Live tokens are refused here.
-- No provider set up: the pick list keeps today's manual form (type the carrier and tracking number).
--
-- Flow on /saas/inventory/shipping/[id]:
--   Get rates  -> /api/inventory/courier {action: rates}   (reads procure.courier_server_context, writes nothing)
--   Buy label  -> /api/inventory/courier {action: buy}     -> procure.courier_record_label: saves the label and
--                 ships the pick list through procure.ship_pick_list (same stock moves as a manual ship)
--   Cancel     -> /api/inventory/courier {action: cancel}  -> procure.courier_record_cancel: label cancelled,
--                 pick list back to packed so it can be shipped again
--   Track      -> /api/inventory/courier {action: track}   -> procure.courier_record_tracking
-- Background: pg_cron 'procure-courier-tracking' every 15 minutes runs procure.courier_kick(), which calls
-- /api/inventory/courier-poll with the server key when labels are due. Shippo can also push tracking to
-- /api/inventory/courier-webhook?h=<hook token>; the route then fetches the status again from Shippo with the
-- company's own token, so a forged webhook can't set a status.
--
-- Customer notice: when a label is bought ("on its way") and when it is delivered, through the existing
-- transactional email sender (marketing.sends, same as the click and collect ready message). A linked shop
-- order (commerce.orders.invoice_id) gets status shipped and its tracking text, which the customer portal shows.
-- While everything is in test mode the email goes to the person who bought the label, not the customer, and
-- shop orders are left alone, so no customer ever hears about a simulated parcel.

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS procure.carrier_connections (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('test_courier', 'shippo')),
  -- live mode is not switched on yet: one ALTER of this check (and the token check in save) turns it on
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode = 'test'),
  secret_id UUID,
  hook_secret_id UUID,
  hook_hash TEXT UNIQUE,
  ship_from JSONB NOT NULL DEFAULT '{}'::jsonb,
  label_format TEXT NOT NULL DEFAULT 'PDF' CHECK (label_format IN ('PDF', 'PDF_4x6', 'ZPLII')),
  notify_customer BOOLEAN NOT NULL DEFAULT true,
  is_active BOOLEAN NOT NULL DEFAULT true,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS procure.carrier_labels (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pick_list_id UUID NOT NULL REFERENCES procure.pick_lists(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('test_courier', 'shippo')),
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode IN ('test', 'live')),
  carrier TEXT NOT NULL CHECK (char_length(carrier) BETWEEN 1 AND 80),
  service TEXT CHECK (char_length(service) <= 80),
  amount NUMERIC(12, 2) CHECK (amount >= 0),
  currency TEXT CHECK (currency ~ '^[A-Z]{3}$'),
  est_days INT CHECK (est_days BETWEEN 0 AND 90),
  provider_shipment_id TEXT CHECK (char_length(provider_shipment_id) <= 100),
  provider_rate_id TEXT CHECK (char_length(provider_rate_id) <= 100),
  provider_label_id TEXT CHECK (char_length(provider_label_id) <= 100),
  carrier_token TEXT CHECK (char_length(carrier_token) <= 40),
  tracking_number TEXT NOT NULL CHECK (tracking_number ~ '^[A-Za-z0-9_-]{4,60}$'),
  tracking_url TEXT CHECK (char_length(tracking_url) <= 500 AND tracking_url ~ '^https://'),
  label_url TEXT NOT NULL CHECK (char_length(label_url) <= 1000 AND label_url ~ '^(https://|http://localhost[:/])'),
  label_format TEXT NOT NULL DEFAULT 'PDF' CHECK (label_format IN ('PDF', 'PDF_4x6', 'ZPLII')),
  address_to JSONB NOT NULL DEFAULT '{}'::jsonb,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'cancelled')),
  cancel_detail TEXT CHECK (char_length(cancel_detail) <= 300),
  tracking_status TEXT NOT NULL DEFAULT 'pre_transit'
    CHECK (tracking_status IN ('pre_transit', 'in_transit', 'out_for_delivery', 'delivered', 'returned', 'failure', 'unknown')),
  tracking_detail TEXT CHECK (char_length(tracking_detail) <= 300),
  tracking_location TEXT CHECK (char_length(tracking_location) <= 120),
  tracking_at TIMESTAMPTZ,
  delivered_at TIMESTAMPTZ,
  next_poll_at TIMESTAMPTZ DEFAULT now() + interval '15 minutes',
  poll_errors INT NOT NULL DEFAULT 0,
  last_error TEXT CHECK (char_length(last_error) <= 300),
  shipped_notice TEXT CHECK (char_length(shipped_notice) <= 120),
  delivered_notice TEXT CHECK (char_length(delivered_notice) <= 120),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  cancelled_by UUID,
  cancelled_at TIMESTAMPTZ
);
CREATE UNIQUE INDEX IF NOT EXISTS carrier_labels_one_active ON procure.carrier_labels (pick_list_id) WHERE status = 'active';
CREATE INDEX IF NOT EXISTS carrier_labels_tenant ON procure.carrier_labels (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS carrier_labels_tracking ON procure.carrier_labels (tenant_id, tracking_number);
CREATE INDEX IF NOT EXISTS carrier_labels_poll ON procure.carrier_labels (next_poll_at) WHERE status = 'active' AND next_poll_at IS NOT NULL;

CREATE TABLE IF NOT EXISTS procure.carrier_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  label_id UUID NOT NULL REFERENCES procure.carrier_labels(id) ON DELETE CASCADE,
  status TEXT NOT NULL CHECK (status IN ('label', 'cancelled', 'pre_transit', 'in_transit', 'out_for_delivery', 'delivered', 'returned', 'failure', 'unknown')),
  detail TEXT CHECK (char_length(detail) <= 300),
  location TEXT CHECK (char_length(location) <= 120),
  source TEXT NOT NULL CHECK (source IN ('label', 'track', 'poll', 'webhook', 'cancel')),
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (label_id, status, occurred_at)
);
CREATE INDEX IF NOT EXISTS carrier_events_label ON procure.carrier_events (label_id, occurred_at DESC);

ALTER TABLE procure.carrier_connections ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.carrier_labels ENABLE ROW LEVEL SECURITY;
ALTER TABLE procure.carrier_events ENABLE ROW LEVEL SECURITY;
-- Connections: functions only (no direct reads; the secret ids stay out of the browser)
REVOKE ALL ON procure.carrier_connections FROM anon, authenticated;
DROP POLICY IF EXISTS tenant_rows ON procure.carrier_labels;
CREATE POLICY tenant_rows ON procure.carrier_labels FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_rows ON procure.carrier_events;
CREATE POLICY tenant_rows ON procure.carrier_events FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
REVOKE ALL ON procure.carrier_labels, procure.carrier_events FROM anon;
GRANT SELECT ON procure.carrier_labels, procure.carrier_events TO authenticated;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION procure.courier_name(p_provider text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_provider WHEN 'test_courier' THEN 'Test courier (built in)' WHEN 'shippo' THEN 'Shippo' ELSE p_provider END
$$;

CREATE OR REPLACE FUNCTION procure.courier_status_label(p_status text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_status WHEN 'pre_transit' THEN 'Label made, waiting for the courier' WHEN 'in_transit' THEN 'On its way'
    WHEN 'out_for_delivery' THEN 'Out for delivery' WHEN 'delivered' THEN 'Delivered' WHEN 'returned' THEN 'Returned to you'
    WHEN 'failure' THEN 'Delivery problem' WHEN 'cancelled' THEN 'Label cancelled' WHEN 'label' THEN 'Label bought' ELSE 'No news yet' END
$$;

-- One label as the pages see it (never the provider key)
CREATE OR REPLACE FUNCTION procure.courier_label_row(p_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', l.id, 'pick_list_id', l.pick_list_id, 'provider', l.provider, 'provider_name', procure.courier_name(l.provider),
    'mode', l.mode, 'carrier', l.carrier, 'service', l.service, 'amount', l.amount, 'currency', l.currency, 'est_days', l.est_days,
    'tracking_number', l.tracking_number, 'tracking_url', l.tracking_url, 'label_url', l.label_url, 'label_format', l.label_format,
    'address_to', l.address_to, 'status', l.status, 'cancel_detail', l.cancel_detail,
    'tracking_status', l.tracking_status, 'tracking_label', procure.courier_status_label(CASE WHEN l.status = 'cancelled' THEN 'cancelled' ELSE l.tracking_status END),
    'tracking_detail', l.tracking_detail, 'tracking_location', l.tracking_location, 'tracking_at', l.tracking_at, 'delivered_at', l.delivered_at,
    'last_error', l.last_error, 'shipped_notice', l.shipped_notice, 'delivered_notice', l.delivered_notice,
    'can_cancel', l.status = 'active' AND l.tracking_status IN ('pre_transit', 'unknown'),
    'created_by', procure.user_name(l.created_by), 'created_at', l.created_at, 'cancelled_at', l.cancelled_at,
    'events', (SELECT coalesce(jsonb_agg(jsonb_build_object('status', e.status, 'label', procure.courier_status_label(e.status), 'detail', e.detail,
        'location', e.location, 'source', e.source, 'occurred_at', e.occurred_at) ORDER BY e.occurred_at DESC, e.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM procure.carrier_events x WHERE x.label_id = l.id ORDER BY x.occurred_at DESC LIMIT 30) e))
  FROM procure.carrier_labels l WHERE l.id = p_id
$$;

-- ---------------------------------------------------------------- connection (browser)
CREATE OR REPLACE FUNCTION procure.carrier_connection(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c procure.carrier_connections; v_admin BOOLEAN;
BEGIN
  PERFORM procure.require_read(p_tenant);
  v_admin := EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'));
  SELECT * INTO c FROM procure.carrier_connections WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN jsonb_build_object('connected', false, 'can_manage', v_admin); END IF;
  RETURN jsonb_build_object('connected', c.is_active AND (c.provider = 'test_courier' OR c.secret_id IS NOT NULL),
    'provider', c.provider, 'provider_name', procure.courier_name(c.provider), 'mode', c.mode, 'is_active', c.is_active,
    'has_secret', c.secret_id IS NOT NULL, 'ship_from', c.ship_from, 'label_format', c.label_format, 'notify_customer', c.notify_customer,
    'can_manage', v_admin, 'updated_at', c.updated_at, 'updated_by', procure.user_name(c.updated_by),
    'webhook_url', CASE WHEN v_admin AND c.provider = 'shippo' AND c.hook_secret_id IS NOT NULL
      THEN accounting.app_url() || '/api/inventory/courier-webhook?h=' || spend.read_secret(c.hook_secret_id) END);
END $$;

CREATE OR REPLACE FUNCTION procure.save_carrier_connection(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c procure.carrier_connections;
  v_provider TEXT := lower(btrim(coalesce(p_data->>'provider', '')));
  v_token TEXT := CASE WHEN p_data ? 'token' THEN btrim(coalesce(p_data->>'token', '')) END;
  v_format TEXT := coalesce(nullif(p_data->>'label_format', ''), 'PDF');
  f JSONB := coalesce(p_data->'ship_from', '{}'::jsonb);
  v_from JSONB;
  v_hook TEXT;
  v_found BOOLEAN;
BEGIN
  PERFORM spend.require_admin(p_tenant, 'courier labels');
  IF v_provider NOT IN ('test_courier', 'shippo') THEN RAISE EXCEPTION 'Choose a courier connection'; END IF;
  IF v_format NOT IN ('PDF', 'PDF_4x6', 'ZPLII') THEN RAISE EXCEPTION 'Choose PDF, 4x6 PDF or ZPL labels'; END IF;
  IF jsonb_typeof(f) <> 'object' THEN RAISE EXCEPTION 'Add the address parcels are sent from'; END IF;
  v_from := jsonb_strip_nulls(jsonb_build_object(
    'name', nullif(btrim(f->>'name'), ''), 'company', nullif(btrim(f->>'company'), ''), 'street1', nullif(btrim(f->>'street1'), ''),
    'street2', nullif(btrim(f->>'street2'), ''), 'city', nullif(btrim(f->>'city'), ''), 'state', nullif(btrim(f->>'state'), ''),
    'zip', nullif(btrim(f->>'zip'), ''), 'country', upper(nullif(btrim(f->>'country'), '')), 'phone', nullif(btrim(f->>'phone'), ''),
    'email', lower(nullif(btrim(f->>'email'), ''))));
  IF v_from->>'name' IS NULL OR v_from->>'street1' IS NULL OR v_from->>'city' IS NULL OR v_from->>'zip' IS NULL OR v_from->>'country' IS NULL THEN
    RAISE EXCEPTION 'Add the sender name, street, city, postcode and country parcels are sent from';
  END IF;
  IF (v_from->>'country') !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the 2-letter country code, like GB, US or PK'; END IF;
  IF length(v_from->>'name') > 80 OR length(v_from->>'company') > 80 OR length(v_from->>'street1') > 120 OR length(v_from->>'street2') > 120
     OR length(v_from->>'city') > 80 OR length(v_from->>'state') > 40 OR length(v_from->>'zip') > 20 OR length(v_from->>'phone') > 30 OR length(v_from->>'email') > 200 THEN
    RAISE EXCEPTION 'One of the sender address lines is too long';
  END IF;
  IF v_from->>'email' IS NOT NULL AND (v_from->>'email') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Check the sender email'; END IF;

  SELECT * INTO c FROM procure.carrier_connections WHERE tenant_id = p_tenant FOR UPDATE;
  v_found := FOUND;
  IF v_provider = 'shippo' THEN
    IF v_token ~* '^shippo_live_' THEN RAISE EXCEPTION 'Live Shippo tokens are not switched on yet. Paste a test token (it starts with shippo_test_).'; END IF;
    IF v_token IS NOT NULL AND v_token <> '' AND v_token !~ '^shippo_test_[A-Za-z0-9]{10,100}$' THEN
      RAISE EXCEPTION 'Use a Shippo test token (it starts with shippo_test_)';
    END IF;
    IF coalesce(v_token, '') = '' AND (NOT v_found OR c.provider <> 'shippo' OR c.secret_id IS NULL) THEN
      RAISE EXCEPTION 'Paste your Shippo test token';
    END IF;
  END IF;

  INSERT INTO procure.carrier_connections (tenant_id, provider, mode, ship_from, label_format, notify_customer, is_active, updated_by, updated_at)
  VALUES (p_tenant, v_provider, 'test', v_from, v_format, coalesce((p_data->>'notify_customer')::boolean, true),
    coalesce((p_data->>'is_active')::boolean, true), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET provider = EXCLUDED.provider, ship_from = EXCLUDED.ship_from, label_format = EXCLUDED.label_format,
    notify_customer = EXCLUDED.notify_customer, is_active = EXCLUDED.is_active, updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO c;

  -- the provider key: kept when the box is left empty, removed when the provider no longer needs one
  UPDATE procure.carrier_connections
    SET secret_id = spend.put_secret(c.secret_id, CASE WHEN v_provider = 'shippo' THEN nullif(v_token, '') ELSE '' END, 'courier_token')
    WHERE tenant_id = p_tenant;
  -- the webhook token, made once
  IF c.hook_secret_id IS NULL THEN
    v_hook := encode(extensions.gen_random_bytes(24), 'hex');
    UPDATE procure.carrier_connections SET hook_secret_id = spend.put_secret(NULL, v_hook, 'courier_hook'),
      hook_hash = encode(extensions.digest(v_hook, 'sha256'), 'hex') WHERE tenant_id = p_tenant;
  END IF;
  RETURN procure.carrier_connection(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION procure.remove_carrier_connection(p_tenant uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c procure.carrier_connections;
BEGIN
  PERFORM spend.require_admin(p_tenant, 'courier labels');
  SELECT * INTO c FROM procure.carrier_connections WHERE tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  PERFORM spend.put_secret(c.secret_id, '', 'courier_token');
  PERFORM spend.put_secret(c.hook_secret_id, '', 'courier_hook');
  DELETE FROM procure.carrier_connections WHERE tenant_id = p_tenant;
END $$;

-- Labels and connection for one pick list
CREATE OR REPLACE FUNCTION procure.courier_panel(p_tenant uuid, p_pick_list uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM procure.require_read(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM procure.pick_lists WHERE id = p_pick_list AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object('connection', procure.carrier_connection(p_tenant),
    'labels', (SELECT coalesce(jsonb_agg(procure.courier_label_row(l.id) ORDER BY l.created_at DESC), '[]'::jsonb)
      FROM procure.carrier_labels l WHERE l.pick_list_id = p_pick_list AND l.tenant_id = p_tenant));
END $$;

-- ---------------------------------------------------------------- customer notice
CREATE OR REPLACE FUNCTION procure.courier_notify_customer(p_label uuid, p_kind text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  l procure.carrier_labels; pl procure.pick_lists; c procure.carrier_connections; o commerce.orders;
  v_to TEXT; v_name TEXT; v_shop TEXT; v_ref TEXT; v_subject TEXT; v_line TEXT; v_text TEXT; v_html TEXT; v_note TEXT;
BEGIN
  IF p_kind NOT IN ('shipped', 'delivered') THEN RETURN NULL; END IF;
  SELECT * INTO l FROM procure.carrier_labels WHERE id = p_label;
  IF NOT FOUND OR l.status <> 'active' THEN RETURN NULL; END IF;
  SELECT * INTO pl FROM procure.pick_lists WHERE id = l.pick_list_id;
  SELECT * INTO c FROM procure.carrier_connections WHERE tenant_id = l.tenant_id;
  IF c.tenant_id IS NOT NULL AND NOT c.notify_customer THEN v_note := 'off'; END IF;
  IF v_note IS NULL AND coalesce(demo.is_demo_tenant(l.tenant_id), false) THEN v_note := 'not sent (demo company)'; END IF;
  IF v_note IS NULL THEN
    SELECT * INTO o FROM commerce.orders WHERE tenant_id = l.tenant_id AND invoice_id = pl.source_id ORDER BY created_at DESC LIMIT 1;
    IF l.mode = 'test' THEN
      -- test labels: the notice goes to the person who bought the label, never the customer
      SELECT u.email INTO v_to FROM auth.users u WHERE u.id = l.created_by;
      v_name := NULL;
    ELSE
      SELECT coalesce(nullif(btrim(o.email), ''), nullif(btrim(i.customer_email), ''), nullif(btrim(cu.email), '')), coalesce(o.customer_name, i.customer_name, cu.name)
        INTO v_to, v_name
        FROM accounting.invoices i LEFT JOIN accounting.customers cu ON cu.id = i.customer_id
        WHERE i.id = pl.source_id AND i.tenant_id = l.tenant_id;
      IF v_to IS NULL THEN v_to := nullif(btrim(o.email), ''); v_name := o.customer_name; END IF;
    END IF;
    IF v_to IS NULL OR v_to !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN v_note := 'not sent (no email)'; END IF;
  END IF;

  IF v_note IS NULL THEN
    BEGIN
      v_shop := coalesce((SELECT s.shop_name FROM commerce.settings s WHERE s.tenant_id = l.tenant_id), marketing.company_name(l.tenant_id));
      v_ref := CASE WHEN o.id IS NOT NULL THEN '#' || o.number ELSE pl.source_ref END;
      v_subject := CASE WHEN l.mode = 'test' THEN '[Test] ' ELSE '' END
        || CASE p_kind WHEN 'shipped' THEN 'Your order ' || v_ref || ' is on its way' ELSE 'Your order ' || v_ref || ' was delivered' END;
      v_line := CASE p_kind
        WHEN 'shipped' THEN 'Your order ' || v_ref || ' from ' || v_shop || ' is on its way with ' || l.carrier || coalesce(' ' || l.service, '') || '.'
        ELSE 'Your order ' || v_ref || ' from ' || v_shop || ' was delivered' || coalesce(' (' || l.tracking_detail || ')', '') || '.' END;
      v_text := 'Hi ' || coalesce(split_part(v_name, ' ', 1), 'there') || ',' || E'\n\n' || v_line
        || E'\n\n' || 'Tracking number: ' || l.tracking_number || coalesce(E'\n' || 'Track it: ' || l.tracking_url, '')
        || CASE WHEN l.mode = 'test' THEN E'\n\n' || 'This is a test label, so nothing was really sent and the customer did not get this email.' ELSE '' END
        || E'\n\n' || v_shop;
      v_html := '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
        || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
        || '<p style="margin:0 0 16px;">Hi ' || marketing.esc(coalesce(split_part(v_name, ' ', 1), 'there')) || ',</p>'
        || '<p style="margin:0 0 16px;">' || marketing.esc(v_line) || '</p>'
        || '<p style="margin:0 0 6px;color:#55555e;">Tracking number</p>'
        || '<p style="margin:0 0 20px;font-size:20px;font-weight:700;letter-spacing:1px;">' || marketing.esc(l.tracking_number) || '</p>'
        || CASE WHEN l.tracking_url IS NOT NULL THEN '<p style="margin:0 0 8px;"><a href="' || marketing.esc(l.tracking_url) || '" style="display:inline-block;background:#16140f;color:#ffffff;text-decoration:none;padding:12px 22px;border-radius:8px;font-weight:600;">Track my parcel</a></p>' ELSE '' END
        || CASE WHEN l.mode = 'test' THEN '<p style="margin:16px 0 0;color:#8a8a94;font-size:13px;">This is a test label, so nothing was really sent and the customer did not get this email.</p>' ELSE '' END
        || '</td></tr><tr><td style="padding:0 32px 24px;font-size:12px;color:#8a8a94;">' || marketing.esc(v_shop) || '</td></tr></table></body></html>';
      INSERT INTO marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
        VALUES (l.tenant_id, 'transactional', 'email', lower(v_to), left(v_name, 120), left(v_subject, 200), v_text, v_html, auth.uid());
      v_note := 'email to ' || lower(v_to);
    EXCEPTION WHEN others THEN
      RAISE WARNING 'Courier notice for % skipped: %', p_label, SQLERRM;
      v_note := 'not sent (email failed)';
    END;
  END IF;

  IF p_kind = 'shipped' THEN
    UPDATE procure.carrier_labels SET shipped_notice = left(v_note, 120) WHERE id = p_label;
  ELSE
    UPDATE procure.carrier_labels SET delivered_notice = left(v_note, 120) WHERE id = p_label;
  END IF;
  RETURN v_note;
END $$;

-- ---------------------------------------------------------------- tracking (shared by the routes and the poller)
CREATE OR REPLACE FUNCTION procure.courier_apply_tracking(p_label uuid, p_data jsonb, p_source text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  l procure.carrier_labels;
  v_status TEXT := lower(coalesce(p_data->>'status', 'unknown'));
  v_at TIMESTAMPTZ;
  v_detail TEXT := left(nullif(btrim(p_data->>'detail'), ''), 300);
  v_loc TEXT := left(nullif(btrim(p_data->>'location'), ''), 120);
  v_old TEXT;
  ev JSONB;
  ev_status TEXT;
BEGIN
  IF p_source NOT IN ('track', 'poll', 'webhook') THEN RAISE EXCEPTION 'Unknown tracking source'; END IF;
  SELECT * INTO l FROM procure.carrier_labels WHERE id = p_label FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Label not found'; END IF;
  IF l.status = 'cancelled' THEN RETURN procure.courier_label_row(l.id); END IF;
  BEGIN v_at := coalesce(nullif(p_data->>'occurred_at', '')::timestamptz, now()); EXCEPTION WHEN others THEN v_at := now(); END;
  IF v_at > now() + interval '1 day' THEN v_at := now(); END IF;
  IF v_status NOT IN ('pre_transit', 'in_transit', 'out_for_delivery', 'delivered', 'returned', 'failure', 'unknown') THEN v_status := 'unknown'; END IF;

  -- history from the carrier, deduplicated
  IF jsonb_typeof(p_data->'events') = 'array' THEN
    FOR ev IN SELECT e FROM jsonb_array_elements(p_data->'events') WITH ORDINALITY AS t(e, n) WHERE n <= 50 LOOP
      ev_status := lower(coalesce(ev->>'status', 'unknown'));
      IF ev_status NOT IN ('pre_transit', 'in_transit', 'out_for_delivery', 'delivered', 'returned', 'failure', 'unknown') THEN ev_status := 'unknown'; END IF;
      BEGIN
        INSERT INTO procure.carrier_events (tenant_id, label_id, status, detail, location, source, occurred_at)
          VALUES (l.tenant_id, l.id, ev_status, left(nullif(btrim(ev->>'detail'), ''), 300), left(nullif(btrim(ev->>'location'), ''), 120), p_source,
            least(coalesce(nullif(ev->>'occurred_at', '')::timestamptz, v_at), now() + interval '1 day'))
          ON CONFLICT (label_id, status, occurred_at) DO NOTHING;
      EXCEPTION WHEN others THEN NULL;  -- a bad date in one history line never blocks the update
      END;
    END LOOP;
  END IF;
  IF v_status <> 'unknown' THEN
    INSERT INTO procure.carrier_events (tenant_id, label_id, status, detail, location, source, occurred_at)
      VALUES (l.tenant_id, l.id, v_status, v_detail, v_loc, p_source, v_at) ON CONFLICT (label_id, status, occurred_at) DO NOTHING;
  END IF;

  v_old := l.tracking_status;
  IF v_status = 'unknown' AND v_old <> 'unknown' THEN v_status := v_old; END IF;  -- "no news" never wipes what we know
  UPDATE procure.carrier_labels SET tracking_status = v_status,
      tracking_detail = coalesce(v_detail, CASE WHEN v_status = v_old THEN tracking_detail END),
      tracking_location = coalesce(v_loc, CASE WHEN v_status = v_old THEN tracking_location END),
      tracking_at = v_at,
      delivered_at = CASE WHEN v_status = 'delivered' THEN coalesce(delivered_at, v_at) ELSE delivered_at END,
      poll_errors = 0, last_error = NULL,
      next_poll_at = CASE WHEN v_status IN ('delivered', 'returned') THEN NULL
        WHEN provider = 'test_courier' THEN now() + interval '15 minutes' ELSE now() + interval '1 hour' END
    WHERE id = l.id;

  IF v_status IS DISTINCT FROM v_old THEN
    PERFORM core.emit(l.tenant_id, 'shipment.' || v_status, 'procure.carrier_labels', l.id,
      jsonb_build_object('pick_list_id', l.pick_list_id, 'tracking_number', l.tracking_number, 'carrier', l.carrier, 'from', v_old));
    PERFORM integrations.safe_enqueue(l.tenant_id, 'shipment.updated', jsonb_build_object('label_id', l.id, 'pick_list_id', l.pick_list_id,
      'carrier', l.carrier, 'tracking_number', l.tracking_number, 'status', v_status, 'test', l.mode = 'test'));
    IF v_status = 'delivered' AND l.delivered_notice IS NULL THEN
      PERFORM procure.courier_notify_customer(l.id, 'delivered');
    ELSIF v_status IN ('failure', 'returned') AND l.created_by IS NOT NULL THEN
      PERFORM spend.notify(l.tenant_id, l.created_by,
        left(CASE v_status WHEN 'failure' THEN 'Delivery problem: ' ELSE 'Parcel coming back: ' END || l.tracking_number, 200),
        left(coalesce(v_detail, procure.courier_status_label(v_status)), 500), '/saas/inventory/shipping/' || l.pick_list_id,
        'courier:' || l.id || ':' || v_status);
    END IF;
  END IF;
  RETURN procure.courier_label_row(l.id);
END $$;

-- ---------------------------------------------------------------- server side (needs the server key)
-- Everything the courier route needs to quote and buy a label for one packed pick list
CREATE OR REPLACE FUNCTION procure.courier_server_context(p_key text, p_tenant uuid, p_pick_list uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c procure.carrier_connections; pl procure.pick_lists; o commerce.orders; v_to JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM procure.carrier_connections WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND OR (c.provider <> 'test_courier' AND c.secret_id IS NULL) THEN
    RAISE EXCEPTION 'Courier labels aren’t set up. An owner or admin can connect a courier on Pick, pack and ship.';
  END IF;
  SELECT * INTO pl FROM procure.pick_lists WHERE id = p_pick_list AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE tenant_id = p_tenant AND invoice_id = pl.source_id ORDER BY created_at DESC LIMIT 1;
  SELECT jsonb_strip_nulls(jsonb_build_object('name', coalesce(o.customer_name, i.customer_name, cu.name, pl.customer),
      'street1', o.address_line1, 'street2', o.address_line2, 'city', o.city, 'zip', o.postcode, 'country', o.country,
      'email', coalesce(nullif(o.email, ''), nullif(i.customer_email, ''), nullif(cu.email, '')), 'phone', coalesce(nullif(o.phone, ''), nullif(cu.phone, '')),
      'text', coalesce(nullif(pl.ship_to, ''), cu.address)))
    INTO v_to
    FROM (SELECT 1) one LEFT JOIN accounting.invoices i ON i.id = pl.source_id AND i.tenant_id = p_tenant
    LEFT JOIN accounting.customers cu ON cu.id = i.customer_id;
  RETURN jsonb_build_object('provider', c.provider, 'mode', c.mode, 'label_format', c.label_format, 'ship_from', c.ship_from,
    'secret', CASE WHEN c.secret_id IS NOT NULL THEN spend.read_secret(c.secret_id) END,
    'pick_list', jsonb_build_object('id', pl.id, 'number', procure.ref('PK', pl.number), 'status', pl.status, 'source_ref', pl.source_ref,
      'customer', pl.customer, 'currency', (SELECT i.currency FROM accounting.invoices i WHERE i.id = pl.source_id)),
    'cartons', (SELECT coalesce(jsonb_agg(jsonb_build_object('number', ct.number, 'weight_kg', ct.weight_kg, 'length_cm', ct.length_cm,
        'width_cm', ct.width_cm, 'height_cm', ct.height_cm) ORDER BY ct.number), '[]'::jsonb) FROM procure.cartons ct WHERE ct.pick_list_id = pl.id),
    'address_to', v_to,
    'active_label', (SELECT l.id FROM procure.carrier_labels l WHERE l.pick_list_id = pl.id AND l.status = 'active'));
END $$;

-- Saves a bought label and ships the pick list with it
CREATE OR REPLACE FUNCTION procure.courier_record_label(p_key text, p_tenant uuid, p_pick_list uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c procure.carrier_connections; pl procure.pick_lists; o commerce.orders; v_id UUID;
  v_tracking TEXT := btrim(coalesce(p_data->>'tracking_number', ''));
  v_carrier TEXT := left(btrim(coalesce(p_data->>'carrier', '')), 80);
  v_service TEXT := left(nullif(btrim(coalesce(p_data->>'service', '')), ''), 80);
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM procure.carrier_connections WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Courier labels aren’t set up'; END IF;
  IF coalesce(p_data->>'provider', '') <> c.provider THEN RAISE EXCEPTION 'The courier connection changed. Get rates again.'; END IF;
  SELECT * INTO pl FROM procure.pick_lists WHERE id = p_pick_list AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF pl.status <> 'packed' THEN RAISE EXCEPTION 'Pack the order before you buy a label'; END IF;
  IF EXISTS (SELECT 1 FROM procure.carrier_labels WHERE pick_list_id = pl.id AND status = 'active') THEN RAISE EXCEPTION 'This order already has a label'; END IF;
  IF v_carrier = '' THEN RAISE EXCEPTION 'The courier didn’t say which carrier'; END IF;
  IF v_tracking !~ '^[A-Za-z0-9_-]{4,60}$' THEN RAISE EXCEPTION 'The courier sent a tracking number we can’t read'; END IF;

  INSERT INTO procure.carrier_labels (tenant_id, pick_list_id, provider, mode, carrier, service, amount, currency, est_days,
    provider_shipment_id, provider_rate_id, provider_label_id, carrier_token, tracking_number, tracking_url, label_url, label_format, address_to, created_by)
  VALUES (p_tenant, pl.id, c.provider, c.mode, v_carrier, v_service,
    round(nullif(p_data->>'amount', '')::numeric, 2), upper(nullif(p_data->>'currency', '')), nullif(p_data->>'est_days', '')::int,
    left(nullif(p_data->>'provider_shipment_id', ''), 100), left(nullif(p_data->>'provider_rate_id', ''), 100), left(nullif(p_data->>'provider_label_id', ''), 100),
    left(lower(nullif(p_data->>'carrier_token', '')), 40), v_tracking, nullif(p_data->>'tracking_url', ''), p_data->>'label_url',
    coalesce(nullif(p_data->>'label_format', ''), c.label_format), coalesce(p_data->'address_to', '{}'::jsonb), auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO procure.carrier_events (tenant_id, label_id, status, detail, source)
    VALUES (p_tenant, v_id, 'label', left(v_carrier || coalesce(' ' || v_service, '') || CASE WHEN c.mode = 'test' THEN ' (test label)' ELSE '' END, 300), 'label');

  -- same ship step as the manual form: stock moves between places, wave closes, shipped by this person
  PERFORM procure.ship_pick_list(p_tenant, pl.id, jsonb_build_object('carrier', v_carrier, 'service', v_service,
    'tracking_number', v_tracking, 'shipped_on', current_date));

  -- a linked shop order shows the tracking to the customer (live labels only)
  IF c.mode = 'live' THEN
    UPDATE commerce.orders SET status = 'shipped', packed_at = coalesce(packed_at, now()), shipped_at = now(),
        tracking = left(v_carrier || ' ' || v_tracking, 200)
      WHERE tenant_id = p_tenant AND invoice_id = pl.source_id AND status IN ('new', 'paid', 'packed');
  END IF;
  PERFORM procure.courier_notify_customer(v_id, 'shipped');
  PERFORM core.emit(p_tenant, 'shipment.label', 'procure.carrier_labels', v_id,
    jsonb_build_object('pick_list_id', pl.id, 'tracking_number', v_tracking, 'carrier', v_carrier, 'test', c.mode = 'test'));
  RETURN procure.courier_label_row(v_id);
END $$;

-- The key and label facts for cancel and track
CREATE OR REPLACE FUNCTION procure.courier_label_context(p_key text, p_tenant uuid, p_label uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c procure.carrier_connections; l procure.carrier_labels;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO l FROM procure.carrier_labels WHERE id = p_label AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Label not found'; END IF;
  SELECT * INTO c FROM procure.carrier_connections WHERE tenant_id = p_tenant;
  IF NOT FOUND OR c.provider <> l.provider THEN
    RAISE EXCEPTION 'This label was bought through % and that connection is gone. Track or cancel it on their site.', procure.courier_name(l.provider);
  END IF;
  RETURN jsonb_build_object('provider', l.provider, 'mode', l.mode,
    'secret', CASE WHEN c.secret_id IS NOT NULL THEN spend.read_secret(c.secret_id) END,
    'label', jsonb_build_object('id', l.id, 'status', l.status, 'tracking_status', l.tracking_status, 'tracking_number', l.tracking_number,
      'carrier', l.carrier, 'carrier_token', l.carrier_token, 'provider_label_id', l.provider_label_id, 'provider_shipment_id', l.provider_shipment_id,
      'created_at', l.created_at, 'can_cancel', l.status = 'active' AND l.tracking_status IN ('pre_transit', 'unknown')));
END $$;

-- The courier accepted the cancel (or the refund request): label off, pick list back to packed
CREATE OR REPLACE FUNCTION procure.courier_record_cancel(p_key text, p_tenant uuid, p_label uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l procure.carrier_labels; pl procure.pick_lists; v_detail TEXT := left(nullif(btrim(p_data->>'detail'), ''), 300);
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO l FROM procure.carrier_labels WHERE id = p_label AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Label not found'; END IF;
  IF l.status <> 'active' THEN RAISE EXCEPTION 'This label is already cancelled'; END IF;
  IF l.tracking_status NOT IN ('pre_transit', 'unknown') THEN RAISE EXCEPTION 'The courier already has this parcel, so the label can’t be cancelled'; END IF;
  UPDATE procure.carrier_labels SET status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(), next_poll_at = NULL,
      cancel_detail = coalesce(v_detail, 'Cancelled')
    WHERE id = l.id;
  INSERT INTO procure.carrier_events (tenant_id, label_id, status, detail, source) VALUES (p_tenant, l.id, 'cancelled', coalesce(v_detail, 'Cancelled'), 'cancel');
  SELECT * INTO pl FROM procure.pick_lists WHERE id = l.pick_list_id FOR UPDATE;
  -- back to packed only when it is still shipped with this label (stock moves made at shipping stay where they are)
  IF pl.status = 'shipped' AND pl.tracking_number IS NOT DISTINCT FROM l.tracking_number THEN
    UPDATE procure.pick_lists SET status = 'packed', carrier = NULL, service = NULL, tracking_number = NULL, shipped_on = NULL,
        shipped_by = NULL, shipped_at = NULL
      WHERE id = pl.id;
    UPDATE procure.waves SET status = 'open' WHERE id = pl.wave_id AND status = 'done';
  END IF;
  IF l.mode = 'live' THEN
    UPDATE commerce.orders SET status = 'packed', shipped_at = NULL, tracking = NULL
      WHERE tenant_id = p_tenant AND invoice_id = pl.source_id AND status = 'shipped' AND tracking = left(l.carrier || ' ' || l.tracking_number, 200);
  END IF;
  PERFORM core.emit(p_tenant, 'shipment.cancelled', 'procure.carrier_labels', l.id, jsonb_build_object('pick_list_id', l.pick_list_id, 'tracking_number', l.tracking_number));
  RETURN procure.courier_label_row(l.id);
END $$;

CREATE OR REPLACE FUNCTION procure.courier_record_tracking(p_key text, p_tenant uuid, p_label uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM procure.require_read(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM procure.carrier_labels WHERE id = p_label AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Label not found'; END IF;
  RETURN procure.courier_apply_tracking(p_label, p_data, 'track');
END $$;

-- ---------------------------------------------------------------- background (server key only, no person)
-- Labels due a tracking check. Claims them for 10 minutes so two runs never poll the same label.
CREATE OR REPLACE FUNCTION procure.courier_srv_due(p_key text, p_limit int DEFAULT 40)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_out JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  WITH due AS (
    SELECT l.id FROM procure.carrier_labels l
      JOIN procure.carrier_connections c ON c.tenant_id = l.tenant_id AND c.provider = l.provider AND c.is_active
      WHERE l.status = 'active' AND l.next_poll_at IS NOT NULL AND l.next_poll_at <= now()
        AND l.tracking_status NOT IN ('delivered', 'returned') AND l.created_at > now() - interval '45 days'
      ORDER BY l.next_poll_at LIMIT least(greatest(coalesce(p_limit, 40), 1), 100)
      FOR UPDATE OF l SKIP LOCKED
  ), claimed AS (
    UPDATE procure.carrier_labels l SET next_poll_at = now() + interval '10 minutes' FROM due WHERE l.id = due.id RETURNING l.*
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'tenant_id', x.tenant_id, 'provider', x.provider, 'mode', x.mode,
      'secret', CASE WHEN c.secret_id IS NOT NULL THEN spend.read_secret(c.secret_id) END,
      'label', jsonb_build_object('id', x.id, 'tracking_number', x.tracking_number, 'carrier', x.carrier, 'carrier_token', x.carrier_token,
        'provider_label_id', x.provider_label_id, 'created_at', x.created_at, 'tracking_status', x.tracking_status))), '[]'::jsonb)
    INTO v_out
    FROM claimed x JOIN procure.carrier_connections c ON c.tenant_id = x.tenant_id;
  RETURN v_out;
END $$;

CREATE OR REPLACE FUNCTION procure.courier_srv_tracking(p_key text, p_label uuid, p_data jsonb, p_source text DEFAULT 'poll')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF p_source NOT IN ('poll', 'webhook') THEN RAISE EXCEPTION 'Unknown tracking source'; END IF;
  RETURN procure.courier_apply_tracking(p_label, p_data, p_source) - 'events';
END $$;

-- A failed check backs off: 2, 4, 8 ... hours, at most a day
CREATE OR REPLACE FUNCTION procure.courier_srv_error(p_key text, p_label uuid, p_error text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  UPDATE procure.carrier_labels SET poll_errors = poll_errors + 1, last_error = left(coalesce(p_error, 'Tracking check failed'), 300),
      next_poll_at = now() + least(interval '1 hour' * power(2, least(poll_errors + 1, 5)), interval '24 hours')
    WHERE id = p_label AND status = 'active';
END $$;

-- Shippo webhook: the hook token names the company, the tracking number the label
CREATE OR REPLACE FUNCTION procure.courier_srv_hook(p_key text, p_hook text, p_tracking text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c procure.carrier_connections; l procure.carrier_labels;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF coalesce(p_hook, '') !~ '^[0-9a-f]{48}$' THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '28000'; END IF;
  SELECT * INTO c FROM procure.carrier_connections WHERE hook_hash = encode(extensions.digest(p_hook, 'sha256'), 'hex');
  IF NOT FOUND THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '28000'; END IF;
  SELECT * INTO l FROM procure.carrier_labels WHERE tenant_id = c.tenant_id AND provider = c.provider AND tracking_number = p_tracking AND status = 'active'
    ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('id', l.id, 'tenant_id', l.tenant_id, 'provider', l.provider, 'mode', l.mode,
    'secret', CASE WHEN c.secret_id IS NOT NULL THEN spend.read_secret(c.secret_id) END,
    'label', jsonb_build_object('id', l.id, 'tracking_number', l.tracking_number, 'carrier', l.carrier, 'carrier_token', l.carrier_token,
      'provider_label_id', l.provider_label_id, 'created_at', l.created_at, 'tracking_status', l.tracking_status));
END $$;

-- pg_cron: wake the poll route only when something is due
CREATE OR REPLACE FUNCTION procure.courier_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM procure.carrier_labels WHERE status = 'active' AND next_poll_at <= now() AND tracking_status NOT IN ('delivered', 'returned')
      AND created_at > now() - interval '45 days'
  ) THEN RETURN false; END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/inventory/courier-poll',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END $$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION procure.courier_name(text), procure.courier_status_label(text), procure.courier_label_row(uuid),
  procure.carrier_connection(uuid), procure.save_carrier_connection(uuid, jsonb), procure.remove_carrier_connection(uuid),
  procure.courier_panel(uuid, uuid), procure.courier_notify_customer(uuid, text), procure.courier_apply_tracking(uuid, jsonb, text),
  procure.courier_server_context(text, uuid, uuid), procure.courier_record_label(text, uuid, uuid, jsonb),
  procure.courier_label_context(text, uuid, uuid), procure.courier_record_cancel(text, uuid, uuid, jsonb),
  procure.courier_record_tracking(text, uuid, uuid, jsonb), procure.courier_srv_due(text, int), procure.courier_srv_tracking(text, uuid, jsonb, text),
  procure.courier_srv_error(text, uuid, text), procure.courier_srv_hook(text, text, text), procure.courier_kick() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION procure.carrier_connection(uuid), procure.save_carrier_connection(uuid, jsonb), procure.remove_carrier_connection(uuid),
  procure.courier_panel(uuid, uuid), procure.courier_server_context(text, uuid, uuid), procure.courier_record_label(text, uuid, uuid, jsonb),
  procure.courier_label_context(text, uuid, uuid), procure.courier_record_cancel(text, uuid, uuid, jsonb),
  procure.courier_record_tracking(text, uuid, uuid, jsonb) TO authenticated;
-- the background ones answer only the server key, so the anon role (used by the cron and webhook routes) may call them
GRANT EXECUTE ON FUNCTION procure.courier_srv_due(text, int), procure.courier_srv_tracking(text, uuid, jsonb, text),
  procure.courier_srv_error(text, uuid, text), procure.courier_srv_hook(text, text, text) TO anon, authenticated;

-- ---------------------------------------------------------------- schedule
DO $$
BEGIN
  PERFORM cron.unschedule('procure-courier-tracking') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'procure-courier-tracking');
  PERFORM cron.schedule('procure-courier-tracking', '*/15 * * * *', 'SELECT procure.courier_kick()');
END $$;
