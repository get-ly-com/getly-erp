-- 6972: Shop tracking a shopper can trust.
-- Before: a shipment had a tracking number and one status (booked/delivered/returned/cancelled) changed by hand,
-- with no history, no expected date and no link to the courier's own tracking page.
-- Now:
--   * couriers get a tracking link pattern (https://..{awb}..) and a usual delivery time in days
--   * shipments get a stage (booked > picked up > in transit > out for delivery > delivered, or failed),
--     an expected date and a reason when delivery failed
--   * every stage change is kept in commerce.shipment_events (the timeline the shopper sees)
--   * owners move a shipment along by hand (shipment_update) or by pasting the courier's status file (shipment_import_events)
--   * the public tracking page (order_track_json) shows the timeline, expected date and courier link
--   * the shipping screen (courier_data) shows stage, expected date and which shipments are late
-- shipments.status keeps its meaning for COD remittance and returns; the stage sits beside it.
-- Not in this migration: emails/WhatsApp on each stage and courier webhooks (next step).

-- ---------------------------------------------------------------------------------------------- columns
ALTER TABLE commerce.couriers
  ADD COLUMN IF NOT EXISTS tracking_url TEXT,
  ADD COLUMN IF NOT EXISTS default_days INT NOT NULL DEFAULT 3;

DO $$ BEGIN
  ALTER TABLE commerce.couriers ADD CONSTRAINT couriers_tracking_url_ok
    CHECK (tracking_url IS NULL OR (char_length(tracking_url) <= 300 AND tracking_url ~ '^https://[^\s<>"]+$' AND position('{awb}' IN tracking_url) > 0));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE commerce.couriers ADD CONSTRAINT couriers_default_days_ok CHECK (default_days BETWEEN 0 AND 60);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

ALTER TABLE commerce.shipments
  ADD COLUMN IF NOT EXISTS stage TEXT NOT NULL DEFAULT 'booked',
  ADD COLUMN IF NOT EXISTS expected_date DATE,
  ADD COLUMN IF NOT EXISTS fail_reason TEXT,
  ADD COLUMN IF NOT EXISTS stage_at TIMESTAMPTZ;

DO $$ BEGIN
  ALTER TABLE commerce.shipments ADD CONSTRAINT shipments_stage_ok
    CHECK (stage IN ('booked', 'picked_up', 'in_transit', 'out_for_delivery', 'failed', 'delivered', 'returned', 'cancelled'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE commerce.shipments ADD CONSTRAINT shipments_fail_reason_len CHECK (fail_reason IS NULL OR char_length(fail_reason) <= 200);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Existing rows: the stage follows the old status.
UPDATE commerce.shipments SET stage = status, stage_at = coalesce(delivered_at, created_at)
  WHERE stage = 'booked' AND status <> 'booked';
UPDATE commerce.shipments SET stage_at = created_at WHERE stage_at IS NULL;

-- ---------------------------------------------------------------------------------------------- timeline
CREATE TABLE IF NOT EXISTS commerce.shipment_events (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL,
  shipment_id UUID NOT NULL REFERENCES commerce.shipments(id) ON DELETE CASCADE,
  stage       TEXT NOT NULL CHECK (stage IN ('booked', 'picked_up', 'in_transit', 'out_for_delivery', 'failed', 'delivered', 'returned', 'cancelled')),
  note        TEXT CHECK (note IS NULL OR char_length(note) <= 200),
  location    TEXT CHECK (location IS NULL OR char_length(location) <= 80),
  happened_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  source      TEXT NOT NULL DEFAULT 'owner' CHECK (source IN ('owner', 'import', 'system')),
  created_by  UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS shipment_events_shipment_idx ON commerce.shipment_events (shipment_id, happened_at);
CREATE INDEX IF NOT EXISTS shipment_events_tenant_idx ON commerce.shipment_events (tenant_id, created_at DESC);
-- The same courier update imported twice must not add the same line twice.
CREATE UNIQUE INDEX IF NOT EXISTS shipment_events_no_dupes ON commerce.shipment_events (shipment_id, stage, happened_at);

ALTER TABLE commerce.shipment_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON commerce.shipment_events;
CREATE POLICY tenant_rows ON commerce.shipment_events FOR SELECT
  USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON commerce.shipment_events;
CREATE POLICY access_view ON commerce.shipment_events AS RESTRICTIVE FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('commerce.view')));
REVOKE ALL ON commerce.shipment_events FROM anon, authenticated;
GRANT SELECT ON commerce.shipment_events TO authenticated;

-- Existing shipments get their first line so no timeline starts empty.
INSERT INTO commerce.shipment_events (tenant_id, shipment_id, stage, happened_at, source)
  SELECT s.tenant_id, s.id, 'booked', s.created_at, 'system' FROM commerce.shipments s
  WHERE NOT EXISTS (SELECT 1 FROM commerce.shipment_events e WHERE e.shipment_id = s.id)
  ON CONFLICT DO NOTHING;
INSERT INTO commerce.shipment_events (tenant_id, shipment_id, stage, happened_at, source)
  SELECT s.tenant_id, s.id, s.stage, s.stage_at, 'system' FROM commerce.shipments s
  WHERE s.stage <> 'booked'
  ON CONFLICT DO NOTHING;

-- Existing open shipments get an expected date from their courier's usual time.
UPDATE commerce.shipments s SET expected_date = (s.created_at AT TIME ZONE 'UTC')::date + c.default_days
  FROM commerce.couriers c WHERE c.id = s.courier_id AND s.expected_date IS NULL;

-- ---------------------------------------------------------------------------------------------- booking and status changes write the timeline
-- New shipment: first line "booked" and an expected date from the courier's usual time.
CREATE OR REPLACE FUNCTION commerce.shipment_on_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NEW.expected_date IS NULL THEN
    UPDATE commerce.shipments s SET expected_date = current_date + c.default_days, stage_at = coalesce(s.stage_at, now())
      FROM commerce.couriers c WHERE s.id = NEW.id AND c.id = NEW.courier_id;
  END IF;
  INSERT INTO commerce.shipment_events (tenant_id, shipment_id, stage, source, created_by)
    VALUES (NEW.tenant_id, NEW.id, 'booked', 'system', NEW.created_by) ON CONFLICT DO NOTHING;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS shipment_timeline_insert ON commerce.shipments;
CREATE TRIGGER shipment_timeline_insert AFTER INSERT ON commerce.shipments
  FOR EACH ROW EXECUTE FUNCTION commerce.shipment_on_insert();

-- The old buttons (delivered / returned / cancelled through shipment_action, COD collection) change status;
-- keep the stage and timeline in step with them.
CREATE OR REPLACE FUNCTION commerce.shipment_on_status()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('delivered', 'returned', 'cancelled') AND NEW.stage <> NEW.status THEN
    UPDATE commerce.shipments SET stage = NEW.status, stage_at = now(), fail_reason = NULL WHERE id = NEW.id;
    INSERT INTO commerce.shipment_events (tenant_id, shipment_id, stage, happened_at, source, created_by)
      VALUES (NEW.tenant_id, NEW.id, NEW.status, coalesce(NEW.delivered_at, now()), 'system', auth.uid()) ON CONFLICT DO NOTHING;
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS shipment_timeline_status ON commerce.shipments;
CREATE TRIGGER shipment_timeline_status AFTER UPDATE OF status ON commerce.shipments
  FOR EACH ROW EXECUTE FUNCTION commerce.shipment_on_status();

-- ---------------------------------------------------------------------------------------------- moving a shipment along
-- Shared by the owner's buttons and the file import. Caller has already checked the tenant.
CREATE OR REPLACE FUNCTION commerce.shipment_apply_stage(
  p_tenant UUID, p_id UUID, p_stage TEXT, p_note TEXT, p_location TEXT, p_at TIMESTAMPTZ, p_source TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s commerce.shipments; v_at TIMESTAMPTZ := coalesce(p_at, now());
  v_note TEXT := nullif(left(btrim(coalesce(p_note, '')), 200), '');
  v_loc TEXT := nullif(left(btrim(coalesce(p_location, '')), 80), '');
BEGIN
  IF p_stage NOT IN ('picked_up', 'in_transit', 'out_for_delivery', 'failed', 'delivered') THEN
    RAISE EXCEPTION 'Choose picked up, in transit, out for delivery, failed or delivered';
  END IF;
  IF v_at > now() + interval '1 hour' OR v_at < now() - interval '180 days' THEN RAISE EXCEPTION 'That date and time can''t be right'; END IF;
  SELECT * INTO s FROM commerce.shipments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shipment not found'; END IF;
  IF s.status <> 'booked' THEN
    -- A courier file sent again after delivery is not a problem; a person pressing a button on a closed shipment is.
    IF p_source = 'import' THEN RETURN 'duplicate'; END IF;
    RAISE EXCEPTION 'This shipment is already %', s.status;
  END IF;
  IF p_stage = 'failed' AND v_note IS NULL THEN RAISE EXCEPTION 'Say why the delivery failed'; END IF;

  IF p_stage = 'delivered' THEN
    -- The existing path marks it delivered and collects COD into the books; the status trigger writes the
    -- "delivered" line. Then give that line the courier's time, note and place.
    PERFORM commerce.shipment_action(p_tenant, p_id, 'delivered');
    UPDATE commerce.shipment_events SET happened_at = least(v_at, now()), note = v_note, location = v_loc, source = p_source
      WHERE id = (SELECT id FROM commerce.shipment_events WHERE shipment_id = p_id AND stage = 'delivered' ORDER BY created_at DESC LIMIT 1);
    RETURN 'ok';
  END IF;

  INSERT INTO commerce.shipment_events (tenant_id, shipment_id, stage, note, location, happened_at, source, created_by)
    VALUES (p_tenant, p_id, p_stage, v_note, v_loc, v_at, p_source, auth.uid())
    ON CONFLICT (shipment_id, stage, happened_at) DO NOTHING;
  IF NOT FOUND THEN RETURN 'duplicate'; END IF;

  IF v_at >= coalesce(s.stage_at, '-infinity'::timestamptz) THEN
    -- An older update arriving late is kept in the timeline but does not move the stage back.
    UPDATE commerce.shipments SET stage = p_stage, stage_at = v_at,
      fail_reason = CASE WHEN p_stage = 'failed' THEN v_note END
      WHERE id = p_id;
  END IF;
  RETURN 'ok';
END $$;
REVOKE ALL ON FUNCTION commerce.shipment_apply_stage(UUID, UUID, TEXT, TEXT, TEXT, TIMESTAMPTZ, TEXT) FROM PUBLIC, anon, authenticated;

-- Owner: move one shipment to the next stage. p_data: { note, location, at }.
CREATE OR REPLACE FUNCTION commerce.shipment_update(p_tenant UUID, p_id UUID, p_stage TEXT, p_data JSONB DEFAULT '{}'::jsonb)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_at TIMESTAMPTZ;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.shipment_update', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_member(p_tenant);
  BEGIN v_at := nullif(p_data->>'at', '')::timestamptz;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'That date and time can''t be read'; END;
  RETURN commerce.shipment_apply_stage(p_tenant, p_id, p_stage, p_data->>'note', p_data->>'location', v_at, 'owner');
END $$;

-- Owner: change the date the shopper is told to expect.
CREATE OR REPLACE FUNCTION commerce.shipment_set_expected(p_tenant UUID, p_id UUID, p_date DATE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.shipment_set_expected', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_member(p_tenant);
  IF p_date IS NOT NULL AND (p_date < current_date - 30 OR p_date > current_date + 120) THEN RAISE EXCEPTION 'Pick a date within the next 4 months'; END IF;
  UPDATE commerce.shipments SET expected_date = p_date WHERE id = p_id AND tenant_id = p_tenant AND status = 'booked';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only an open shipment can change its date'; END IF;
END $$;

-- Owner: paste the courier's status file. p_rows: [{ awb, stage, note, location, at }], up to 2,000 rows.
-- Stage words from couriers vary, so common ones are mapped. Returns counts and the rows that did not match.
CREATE OR REPLACE FUNCTION commerce.shipment_import_events(p_tenant UUID, p_courier UUID, p_rows JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r JSONB; v_ship UUID; v_stage TEXT; v_word TEXT; v_at TIMESTAMPTZ; v_res TEXT; v_i INT := 0;
  v_ok INT := 0; v_dupe INT := 0; v_bad JSONB := '[]'::jsonb;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.shipment_import_events', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.couriers WHERE id = p_courier AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose a courier'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  IF jsonb_array_length(p_rows) > 2000 THEN RAISE EXCEPTION 'Up to 2,000 rows at a time'; END IF;

  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    v_i := v_i + 1;
    v_word := lower(regexp_replace(btrim(coalesce(r->>'stage', '')), '[\s_-]+', ' ', 'g'));
    v_stage := CASE
      WHEN v_word IN ('picked up', 'pickup', 'collected', 'picked') THEN 'picked_up'
      WHEN v_word IN ('in transit', 'transit', 'shipped', 'at hub', 'arrived at hub', 'departed hub', 'in progress') THEN 'in_transit'
      WHEN v_word IN ('out for delivery', 'ofd', 'with courier', 'on the way') THEN 'out_for_delivery'
      WHEN v_word IN ('failed', 'failed delivery', 'delivery failed', 'undelivered', 'attempted', 'not delivered', 'customer not available') THEN 'failed'
      WHEN v_word IN ('delivered', 'pod', 'completed') THEN 'delivered'
    END;
    SELECT id INTO v_ship FROM commerce.shipments
      WHERE tenant_id = p_tenant AND courier_id = p_courier AND upper(awb) = upper(btrim(coalesce(r->>'awb', ''))) LIMIT 1;
    BEGIN
      v_at := nullif(r->>'at', '')::timestamptz;
      IF v_ship IS NULL THEN RAISE EXCEPTION 'Tracking number not found'; END IF;
      IF v_stage IS NULL THEN RAISE EXCEPTION 'Unknown status "%"', left(coalesce(r->>'stage', ''), 40); END IF;
      v_res := commerce.shipment_apply_stage(p_tenant, v_ship, v_stage,
        coalesce(r->>'note', CASE WHEN v_stage = 'failed' THEN initcap(v_word) END), r->>'location', v_at, 'import');
      IF v_res = 'duplicate' THEN v_dupe := v_dupe + 1; ELSE v_ok := v_ok + 1; END IF;
    EXCEPTION WHEN others THEN
      IF jsonb_array_length(v_bad) < 200 THEN
        v_bad := v_bad || jsonb_build_object('row', v_i, 'awb', left(coalesce(r->>'awb', ''), 40), 'problem', left(SQLERRM, 120));
      END IF;
    END;
  END LOOP;
  RETURN jsonb_build_object('updated', v_ok, 'already_had', v_dupe, 'problems', v_bad);
END $$;

REVOKE ALL ON FUNCTION commerce.shipment_on_insert() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.shipment_on_status() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.shipment_update(UUID, UUID, TEXT, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.shipment_set_expected(UUID, UUID, DATE) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.shipment_import_events(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.shipment_update(UUID, UUID, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.shipment_set_expected(UUID, UUID, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.shipment_import_events(UUID, UUID, JSONB) TO authenticated;

-- ---------------------------------------------------------------------------------------------- couriers: link pattern and usual days
CREATE OR REPLACE FUNCTION commerce.save_courier(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE v UUID; v_name TEXT := btrim(coalesce(p_data->>'name', '')); v_prefix TEXT := upper(coalesce(nullif(btrim(p_data->>'awb_prefix'), ''), 'AWB'));
  v_url TEXT := nullif(btrim(coalesce(p_data->>'tracking_url', '')), ''); v_days INT;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.save_courier', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_member(p_tenant);
  IF v_name = '' OR char_length(v_name) > 80 THEN RAISE EXCEPTION 'Enter the courier''s name'; END IF;
  IF v_prefix !~ '^[A-Z0-9]{1,8}$' THEN RAISE EXCEPTION 'The tracking prefix can be up to 8 letters or numbers'; END IF;
  IF v_url IS NOT NULL AND (char_length(v_url) > 300 OR v_url !~ '^https://[^\s<>"]+$' OR position('{awb}' IN v_url) = 0) THEN
    RAISE EXCEPTION 'The tracking link must start with https:// and contain {awb} where the tracking number goes';
  END IF;
  v_days := coalesce(commerce.to_int(p_data->'default_days', 'usual delivery days'), 3);
  IF v_days < 0 OR v_days > 60 THEN RAISE EXCEPTION 'Usual delivery days must be from 0 to 60'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.couriers (tenant_id, name, account_number, awb_prefix, tracking_url, default_days)
      VALUES (p_tenant, v_name, left(nullif(btrim(p_data->>'account_number'), ''), 60), v_prefix, v_url, v_days)
      ON CONFLICT (tenant_id, name) DO NOTHING RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'You already have a courier called %', v_name; END IF;
  ELSE
    UPDATE commerce.couriers SET name = v_name, account_number = left(nullif(btrim(p_data->>'account_number'), ''), 60), awb_prefix = v_prefix,
      tracking_url = CASE WHEN p_data ? 'tracking_url' THEN v_url ELSE tracking_url END,
      default_days = CASE WHEN p_data ? 'default_days' THEN v_days ELSE default_days END,
      is_active = coalesce((p_data->>'is_active')::boolean, is_active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Courier not found'; END IF;
  END IF;
  RETURN v;
END;
$function$;

-- ---------------------------------------------------------------------------------------------- shipping screen
CREATE OR REPLACE FUNCTION commerce.courier_data(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  RETURN jsonb_build_object(
    'currency', (commerce.settings_or_default(p_tenant)).currency,
    'shop_name', coalesce((SELECT name FROM public.tenants WHERE id = p_tenant), 'Shop'),
    'couriers', coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.name) FROM commerce.couriers c WHERE c.tenant_id = p_tenant), '[]'),
    'shipments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'awb', s.awb, 'courier_id', s.courier_id, 'courier', c.name,
        'cod_amount', s.cod_amount, 'weight_kg', s.weight_kg, 'pieces', s.pieces, 'status', s.status, 'remitted', s.remitted,
        'courier_fee', s.courier_fee, 'created_at', s.created_at, 'delivered_at', s.delivered_at,
        'stage', s.stage, 'stage_at', s.stage_at, 'expected_date', s.expected_date, 'fail_reason', s.fail_reason,
        'late', s.status = 'booked' AND s.expected_date < current_date,
        'tracking_link', CASE WHEN c.tracking_url IS NOT NULL THEN replace(c.tracking_url, '{awb}', replace(s.awb, ' ', '%20')) END,
        'events', (SELECT coalesce(jsonb_agg(jsonb_build_object('stage', e.stage, 'note', e.note, 'location', e.location,
            'at', e.happened_at, 'source', e.source) ORDER BY e.happened_at, e.created_at), '[]') FROM commerce.shipment_events e WHERE e.shipment_id = s.id),
        'order_id', o.id, 'number', o.number, 'customer_name', o.customer_name, 'phone', o.phone, 'address_line1', o.address_line1,
        'address_line2', o.address_line2, 'city', o.city, 'postcode', o.postcode, 'country', o.country, 'total', o.total,
        'items', (SELECT string_agg(l.quantity || ' x ' || l.name, ', ' ORDER BY l.position) FROM commerce.order_lines l WHERE l.order_id = o.id))
        ORDER BY s.created_at DESC)
      FROM (SELECT * FROM commerce.shipments WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 300) s
      JOIN commerce.couriers c ON c.id = s.courier_id JOIN commerce.orders o ON o.id = s.order_id), '[]'),
    'late_count', (SELECT count(*) FROM commerce.shipments WHERE tenant_id = p_tenant AND status = 'booked' AND expected_date < current_date),
    'failed_count', (SELECT count(*) FROM commerce.shipments WHERE tenant_id = p_tenant AND status = 'booked' AND stage = 'failed'),
    'to_ship', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'number', o.number, 'customer_name', o.customer_name, 'city', o.city,
        'payment_method', o.payment_method, 'total', o.total,
        'balance', coalesce((SELECT i.amount - i.amount_paid - i.amount_credited FROM accounting.invoices i WHERE i.id = o.invoice_id), 0))
        ORDER BY o.number DESC)
      FROM commerce.orders o WHERE o.tenant_id = p_tenant AND o.channel = 'online' AND o.status IN ('new', 'paid', 'packed')
        AND NOT EXISTS (SELECT 1 FROM commerce.shipments s WHERE s.order_id = o.id AND s.status IN ('booked', 'delivered'))), '[]'),
    'remittances', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'courier', c.name, 'reference', r.reference, 'remit_date', r.remit_date,
        'status', r.status, 'lines', (SELECT count(*) FROM commerce.cod_remittance_lines x WHERE x.remittance_id = r.id),
        'paid', (SELECT coalesce(sum(paid), 0) FROM commerce.cod_remittance_lines x WHERE x.remittance_id = r.id),
        'problems', (SELECT count(*) FROM commerce.cod_remittance_lines x WHERE x.remittance_id = r.id AND x.flag <> 'ok')) ORDER BY r.created_at DESC)
      FROM commerce.cod_remittances r JOIN commerce.couriers c ON c.id = r.courier_id WHERE r.tenant_id = p_tenant), '[]'),
    'cod_outstanding', (SELECT coalesce(sum(cod_amount - remitted - courier_fee), 0) FROM commerce.shipments
      WHERE tenant_id = p_tenant AND status = 'delivered' AND cod_amount > 0));
END;
$function$;

-- ---------------------------------------------------------------------------------------------- public tracking page
-- Adds stage, expected date, courier link and the timeline to each shipment. Nothing about the shopper is added;
-- notes are what the shop or courier wrote about the parcel. Who made each change is not shown.
CREATE OR REPLACE FUNCTION commerce.order_track_json(p_order uuid)
 RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
  SELECT json_build_object(
    'shop', coalesce(s.shop_name, 'Shop'), 'slug', s.slug, 'logo_url', s.logo_url, 'brand_color', s.brand_color, 'contact_email', s.contact_email,
    'number', o.number, 'created_at', o.created_at, 'status', o.status, 'channel', o.channel,
    'paid_at', o.paid_at, 'packed_at', o.packed_at, 'shipped_at', o.shipped_at, 'cancelled_at', o.cancelled_at,
    'payment_method', o.payment_method, 'currency', o.currency, 'subtotal', o.subtotal, 'discount', o.discount,
    'shipping', o.shipping, 'tax', o.tax, 'total', o.total, 'refunded', o.refunded,
    'to_pay', CASE WHEN o.status IN ('cancelled', 'refunded') THEN 0 ELSE greatest(o.total - o.paid_amount, 0) END,
    'pickup', cc.id IS NOT NULL OR coalesce(o.note, '') LIKE 'PICKUP:%',
    'collect', CASE WHEN cc.id IS NOT NULL THEN json_build_object('token', cc.token, 'status', cc.status, 'store', cc.store_name,
      'slot_start', cc.slot_start, 'slot_end', cc.slot_end) END,
    'city', o.city, 'country', o.country, 'tracking', o.tracking,
    'shipments', (SELECT coalesce(json_agg(json_build_object('courier', co.name, 'awb', sh.awb, 'status', sh.status,
        'created_at', sh.created_at, 'delivered_at', sh.delivered_at,
        'stage', sh.stage, 'expected_date', sh.expected_date,
        'fail_reason', CASE WHEN sh.stage = 'failed' THEN sh.fail_reason END,
        'tracking_link', CASE WHEN co.tracking_url IS NOT NULL THEN replace(co.tracking_url, '{awb}', replace(sh.awb, ' ', '%20')) END,
        'events', (SELECT coalesce(json_agg(json_build_object('stage', e.stage, 'note', e.note, 'location', e.location, 'at', e.happened_at)
            ORDER BY e.happened_at, e.created_at), '[]'::json) FROM commerce.shipment_events e WHERE e.shipment_id = sh.id))
        ORDER BY sh.created_at), '[]'::json)
      FROM commerce.shipments sh LEFT JOIN commerce.couriers co ON co.id = sh.courier_id
      WHERE sh.order_id = o.id AND sh.status <> 'cancelled'),
    'bank_details', CASE WHEN o.payment_method = 'bank_transfer' AND o.paid_at IS NULL AND o.status NOT IN ('cancelled', 'refunded') THEN s.bank_details END,
    'pay_token', CASE WHEN o.payment_method = 'card_online' AND o.paid_at IS NULL AND o.status NOT IN ('cancelled', 'refunded')
      THEN (SELECT pl.token FROM accounting.payment_links pl WHERE pl.invoice_id = o.invoice_id) END,
    'items', (SELECT coalesce(json_agg(json_build_object('name', l.name, 'quantity', l.quantity, 'returned', l.returned, 'total', l.total)
      ORDER BY l.position), '[]'::json) FROM commerce.order_lines l WHERE l.order_id = o.id))
  FROM commerce.orders o
  LEFT JOIN commerce.settings s ON s.tenant_id = o.tenant_id
  LEFT JOIN commerce.cc_orders cc ON cc.order_id = o.id
  WHERE o.id = p_order;
$function$;
REVOKE ALL ON FUNCTION commerce.order_track_json(uuid) FROM PUBLIC, anon, authenticated;

-- Lines written in the same instant keep the order they were made in.
ALTER TABLE commerce.shipment_events ALTER COLUMN created_at SET DEFAULT clock_timestamp();
