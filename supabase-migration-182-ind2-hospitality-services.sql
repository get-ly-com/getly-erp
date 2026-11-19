-- 182: Hospitality (rooms, channel manager, guest folio), gym door check-in, workshop vehicle history.
-- Additive only. Builds on scheduler (front desk roles), billing.subscriptions (memberships),
-- field.jobs (workshop jobs) and accounting invoices/payments (check-out settles through the ledger).

-- =====================================================================================
-- 1. HOSPITALITY: rooms, rate plans, channels, reservations, folio
-- =====================================================================================

CREATE TABLE IF NOT EXISTS scheduler.hotel_rooms (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number text NOT NULL,
  room_type text NOT NULL,
  floor text,
  max_guests int NOT NULL DEFAULT 2 CHECK (max_guests BETWEEN 1 AND 50),
  is_active boolean NOT NULL DEFAULT true,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE IF NOT EXISTS scheduler.hotel_rate_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  room_type text NOT NULL,
  nightly_rate numeric(14,2) NOT NULL CHECK (nightly_rate >= 0),
  includes text,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name, room_type)
);

CREATE TABLE IF NOT EXISTS scheduler.hotel_channels (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('booking_com', 'expedia', 'airbnb', 'other')),
  name text NOT NULL,
  property_id text,
  -- Secret in the inbound webhook address. Only owners/admins ever see it.
  inbound_token text NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(24), 'hex'),
  is_active boolean NOT NULL DEFAULT true,
  last_inbound_at timestamptz,
  inbound_count int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, kind, name)
);

CREATE TABLE IF NOT EXISTS scheduler.hotel_reservations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  room_type text NOT NULL,
  room_id uuid REFERENCES scheduler.hotel_rooms(id),
  rate_plan_id uuid REFERENCES scheduler.hotel_rate_plans(id),
  guest_name text NOT NULL,
  guest_email text,
  guest_phone text,
  adults int NOT NULL DEFAULT 1 CHECK (adults BETWEEN 1 AND 50),
  check_in date NOT NULL,
  check_out date NOT NULL,
  nightly_rate numeric(14,2) NOT NULL DEFAULT 0 CHECK (nightly_rate >= 0),
  deposit_due numeric(14,2) NOT NULL DEFAULT 0 CHECK (deposit_due >= 0),
  status text NOT NULL DEFAULT 'booked' CHECK (status IN ('booked', 'checked_in', 'checked_out', 'cancelled', 'no_show')),
  channel_id uuid REFERENCES scheduler.hotel_channels(id),
  external_ref text,
  source text NOT NULL DEFAULT 'desk',
  customer_id uuid REFERENCES accounting.customers(id),
  invoice_id uuid REFERENCES accounting.invoices(id),
  notes text,
  checked_in_at timestamptz,
  checked_out_at timestamptz,
  cancelled_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (check_out > check_in),
  UNIQUE (tenant_id, number)
);
CREATE UNIQUE INDEX IF NOT EXISTS hotel_reservations_external ON scheduler.hotel_reservations (tenant_id, channel_id, external_ref) WHERE external_ref IS NOT NULL;
CREATE INDEX IF NOT EXISTS hotel_reservations_dates ON scheduler.hotel_reservations (tenant_id, check_in, check_out);

-- The database itself refuses two live stays in one room on overlapping nights
ALTER TABLE scheduler.hotel_reservations DROP CONSTRAINT IF EXISTS hotel_no_double_booking;
ALTER TABLE scheduler.hotel_reservations ADD CONSTRAINT hotel_no_double_booking
  EXCLUDE USING gist (room_id extensions.gist_uuid_ops WITH =, daterange(check_in, check_out, '[)') WITH &&)
  WHERE (room_id IS NOT NULL AND status IN ('booked', 'checked_in'));

CREATE TABLE IF NOT EXISTS scheduler.hotel_folio_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reservation_id uuid NOT NULL REFERENCES scheduler.hotel_reservations(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('room', 'extra')),
  night date,
  description text NOT NULL,
  quantity numeric(12,2) NOT NULL DEFAULT 1 CHECK (quantity > 0),
  unit_price numeric(14,2) NOT NULL CHECK (unit_price >= 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS hotel_folio_one_night ON scheduler.hotel_folio_lines (reservation_id, night) WHERE kind = 'room';

CREATE TABLE IF NOT EXISTS scheduler.hotel_folio_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reservation_id uuid NOT NULL REFERENCES scheduler.hotel_reservations(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('deposit', 'payment')),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  reference text,
  paid_on date NOT NULL DEFAULT current_date,
  ledger_payment_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Availability waiting to be sent to each channel (sent once the channel's partner keys exist)
CREATE TABLE IF NOT EXISTS scheduler.hotel_channel_queue (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id uuid NOT NULL REFERENCES scheduler.hotel_channels(id) ON DELETE CASCADE,
  room_type text NOT NULL,
  day date NOT NULL,
  rooms_free int NOT NULL,
  status text NOT NULL DEFAULT 'waiting_for_keys' CHECK (status IN ('waiting_for_keys', 'sent', 'failed')),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (channel_id, room_type, day)
);

CREATE TABLE IF NOT EXISTS scheduler.hotel_inbound_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  channel_id uuid REFERENCES scheduler.hotel_channels(id) ON DELETE CASCADE,
  via text NOT NULL,
  external_ref text,
  outcome text NOT NULL,
  message text,
  reservation_id uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE scheduler.hotel_rooms ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_rate_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_channels ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_reservations ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_folio_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_folio_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_channel_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_inbound_log ENABLE ROW LEVEL SECURITY;
-- No policies: every read and write goes through the functions below
REVOKE ALL ON scheduler.hotel_rooms, scheduler.hotel_rate_plans, scheduler.hotel_channels, scheduler.hotel_reservations,
  scheduler.hotel_folio_lines, scheduler.hotel_folio_payments, scheduler.hotel_channel_queue, scheduler.hotel_inbound_log
  FROM PUBLIC, anon, authenticated;

-- Rooms of a type still free on one night (unassigned stays of that type count against it)
CREATE OR REPLACE FUNCTION scheduler.hotel_free(p_tenant uuid, p_type text, p_day date)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (SELECT count(*) FROM scheduler.hotel_rooms r WHERE r.tenant_id = p_tenant AND r.room_type = p_type AND r.is_active)::int
       - (SELECT count(*) FROM scheduler.hotel_reservations v
            WHERE v.tenant_id = p_tenant AND v.room_type = p_type AND v.status IN ('booked', 'checked_in')
              AND v.check_in <= p_day AND v.check_out > p_day)::int;
$$;

-- Queue fresh availability for every active channel over the affected nights
CREATE OR REPLACE FUNCTION scheduler.hotel_queue_availability(p_tenant uuid, p_type text, p_from date, p_to date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_type IS NULL OR p_from IS NULL OR p_to IS NULL OR p_to <= p_from THEN RETURN; END IF;
  INSERT INTO scheduler.hotel_channel_queue (tenant_id, channel_id, room_type, day, rooms_free)
    SELECT p_tenant, c.id, p_type, d::date, greatest(scheduler.hotel_free(p_tenant, p_type, d::date), 0)
    FROM scheduler.hotel_channels c, generate_series(p_from, least(p_to, p_from + 400) - 1, interval '1 day') d
    WHERE c.tenant_id = p_tenant AND c.is_active
  ON CONFLICT (channel_id, room_type, day) DO UPDATE
    SET rooms_free = excluded.rooms_free, status = 'waiting_for_keys', updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_after_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.hotel_queue_availability(NEW.tenant_id, NEW.room_type, NEW.check_in, NEW.check_out);
  IF TG_OP = 'UPDATE' AND (OLD.room_type, OLD.check_in, OLD.check_out) IS DISTINCT FROM (NEW.room_type, NEW.check_in, NEW.check_out) THEN
    PERFORM scheduler.hotel_queue_availability(OLD.tenant_id, OLD.room_type, OLD.check_in, OLD.check_out);
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS hotel_after_change ON scheduler.hotel_reservations;
CREATE TRIGGER hotel_after_change AFTER INSERT OR UPDATE ON scheduler.hotel_reservations
  FOR EACH ROW EXECUTE FUNCTION scheduler.hotel_after_change();

CREATE OR REPLACE FUNCTION scheduler.hotel_res_json(v scheduler.hotel_reservations)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(v) - 'created_by'
    || jsonb_build_object(
      'nights', v.check_out - v.check_in,
      'room_number', (SELECT r.number FROM scheduler.hotel_rooms r WHERE r.id = v.room_id),
      'rate_plan', (SELECT p.name FROM scheduler.hotel_rate_plans p WHERE p.id = v.rate_plan_id),
      'channel', (SELECT c.name FROM scheduler.hotel_channels c WHERE c.id = v.channel_id),
      'invoice_number', (SELECT i.invoice_number FROM accounting.invoices i WHERE i.id = v.invoice_id),
      'paid', coalesce((SELECT sum(amount) FROM scheduler.hotel_folio_payments p WHERE p.reservation_id = v.id), 0));
$$;

-- Pick a free room of the type for those nights, or NULL
CREATE OR REPLACE FUNCTION scheduler.hotel_pick_room(p_tenant uuid, p_type text, p_in date, p_out date, p_skip uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT r.id FROM scheduler.hotel_rooms r
  WHERE r.tenant_id = p_tenant AND r.room_type = p_type AND r.is_active
    AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_reservations v
      WHERE v.room_id = r.id AND v.status IN ('booked', 'checked_in') AND v.id IS DISTINCT FROM p_skip
        AND daterange(v.check_in, v.check_out, '[)') && daterange(p_in, p_out, '[)'))
  ORDER BY r.number LIMIT 1;
$$;

-- Front desk overview: rooms, plans, channels, stays in a window and the nightly grid
CREATE OR REPLACE FUNCTION scheduler.hotel_overview(p_tenant uuid, p_from date, p_days int DEFAULT 14)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  days int := least(greatest(coalesce(p_days, 14), 1), 62);
  upto date := p_from + days;
  manager boolean;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  manager := scheduler.is_manager(p_tenant);
  RETURN jsonb_build_object(
    'from', p_from, 'days', days, 'today', (now() AT TIME ZONE scheduler.tz(p_tenant))::date,
    'rooms', coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.room_type, r.number) FROM scheduler.hotel_rooms r WHERE r.tenant_id = p_tenant), '[]'),
    'rate_plans', coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.room_type, p.name) FROM scheduler.hotel_rate_plans p WHERE p.tenant_id = p_tenant), '[]'),
    'channels', coalesce((SELECT jsonb_agg((to_jsonb(c) - 'inbound_token') || jsonb_build_object(
        'inbound_token', CASE WHEN manager THEN c.inbound_token END,
        'queued', (SELECT count(*) FROM scheduler.hotel_channel_queue q WHERE q.channel_id = c.id AND q.status = 'waiting_for_keys' AND q.day >= current_date))
      ORDER BY c.name) FROM scheduler.hotel_channels c WHERE c.tenant_id = p_tenant), '[]'),
    'reservations', coalesce((SELECT jsonb_agg(scheduler.hotel_res_json(v) ORDER BY v.check_in, v.number)
      FROM scheduler.hotel_reservations v
      WHERE v.tenant_id = p_tenant AND ((v.check_in < upto AND v.check_out > p_from) OR v.status = 'checked_in')), '[]'),
    'availability', coalesce((SELECT jsonb_agg(jsonb_build_object('room_type', t.room_type, 'nights',
        (SELECT jsonb_agg(scheduler.hotel_free(p_tenant, t.room_type, d::date) ORDER BY d) FROM generate_series(p_from, upto - 1, interval '1 day') d)))
      FROM (SELECT DISTINCT room_type FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active) t), '[]'),
    'recent_inbound', CASE WHEN manager THEN coalesce((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.created_at DESC)
      FROM (SELECT * FROM scheduler.hotel_inbound_log WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 20) l), '[]') ELSE '[]' END
  );
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_room(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r scheduler.hotel_rooms;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'number'), '') = '' THEN RAISE EXCEPTION 'Give the room a number or name'; END IF;
  IF coalesce(btrim(p_data->>'room_type'), '') = '' THEN RAISE EXCEPTION 'Choose a room type, like Double or Suite'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO scheduler.hotel_rooms (tenant_id, number, room_type, floor, max_guests, notes)
      VALUES (p_tenant, btrim(p_data->>'number'), btrim(p_data->>'room_type'), nullif(btrim(p_data->>'floor'), ''),
        coalesce((p_data->>'max_guests')::int, 2), nullif(btrim(p_data->>'notes'), ''))
      RETURNING * INTO r;
  ELSE
    UPDATE scheduler.hotel_rooms SET number = btrim(p_data->>'number'), room_type = btrim(p_data->>'room_type'),
        floor = nullif(btrim(p_data->>'floor'), ''), max_guests = coalesce((p_data->>'max_guests')::int, max_guests),
        is_active = coalesce((p_data->>'is_active')::boolean, is_active), notes = nullif(btrim(p_data->>'notes'), '')
      WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF NOT FOUND THEN RAISE EXCEPTION 'Room not found'; END IF;
  END IF;
  RETURN to_jsonb(r);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_rate_plan(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.hotel_rate_plans;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the rate plan a name, like Room only'; END IF;
  IF coalesce(btrim(p_data->>'room_type'), '') = '' THEN RAISE EXCEPTION 'Choose the room type this rate is for'; END IF;
  IF coalesce((p_data->>'nightly_rate')::numeric, -1) < 0 THEN RAISE EXCEPTION 'Enter the price per night'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO scheduler.hotel_rate_plans (tenant_id, name, room_type, nightly_rate, includes)
      VALUES (p_tenant, btrim(p_data->>'name'), btrim(p_data->>'room_type'), round((p_data->>'nightly_rate')::numeric, 2), nullif(btrim(p_data->>'includes'), ''))
      RETURNING * INTO p;
  ELSE
    UPDATE scheduler.hotel_rate_plans SET name = btrim(p_data->>'name'), room_type = btrim(p_data->>'room_type'),
        nightly_rate = round((p_data->>'nightly_rate')::numeric, 2), includes = nullif(btrim(p_data->>'includes'), ''),
        is_active = coalesce((p_data->>'is_active')::boolean, is_active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO p;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rate plan not found'; END IF;
  END IF;
  RETURN to_jsonb(p);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_channel(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.hotel_channels;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF p_id IS NULL THEN
    INSERT INTO scheduler.hotel_channels (tenant_id, kind, name, property_id)
      VALUES (p_tenant, coalesce(p_data->>'kind', 'other'), coalesce(nullif(btrim(p_data->>'name'), ''), 'Channel'), nullif(btrim(p_data->>'property_id'), ''))
      RETURNING * INTO c;
  ELSE
    UPDATE scheduler.hotel_channels SET name = coalesce(nullif(btrim(p_data->>'name'), ''), name),
        property_id = nullif(btrim(p_data->>'property_id'), ''), is_active = coalesce((p_data->>'is_active')::boolean, is_active),
        inbound_token = CASE WHEN (p_data->>'new_token')::boolean THEN encode(extensions.gen_random_bytes(24), 'hex') ELSE inbound_token END
      WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO c;
    IF NOT FOUND THEN RAISE EXCEPTION 'Channel not found'; END IF;
  END IF;
  -- Fill the queue for the next 90 nights so it is ready the day keys arrive
  PERFORM scheduler.hotel_queue_availability(p_tenant, t.room_type, current_date, current_date + 90)
    FROM (SELECT DISTINCT room_type FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active) t;
  RETURN to_jsonb(c);
END $$;

-- Shared by the desk, CSV import and the webhook. p_actor NULL means a channel did it.
CREATE OR REPLACE FUNCTION scheduler.hotel_write_reservation(p_tenant uuid, p_id uuid, p_data jsonb, p_channel uuid, p_actor uuid)
RETURNS scheduler.hotel_reservations LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v scheduler.hotel_reservations;
  prev scheduler.hotel_reservations;
  plan scheduler.hotel_rate_plans;
  ci date := (p_data->>'check_in')::date;
  co date := (p_data->>'check_out')::date;
  rtype text := nullif(btrim(p_data->>'room_type'), '');
  room uuid := nullif(p_data->>'room_id', '')::uuid;
  rate numeric;
  next_no int;
BEGIN
  IF ci IS NULL OR co IS NULL THEN RAISE EXCEPTION 'Enter the arrival and departure dates'; END IF;
  IF co <= ci THEN RAISE EXCEPTION 'Departure must be after arrival'; END IF;
  IF co - ci > 365 THEN RAISE EXCEPTION 'A stay can be at most a year'; END IF;
  IF coalesce(btrim(p_data->>'guest_name'), '') = '' THEN RAISE EXCEPTION 'Enter the guest''s name'; END IF;

  IF p_id IS NOT NULL THEN
    SELECT * INTO prev FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
    IF prev.status IN ('checked_out', 'cancelled', 'no_show') THEN RAISE EXCEPTION 'This stay is closed and can''t be changed'; END IF;
  END IF;

  IF room IS NOT NULL THEN
    SELECT room_type INTO rtype FROM scheduler.hotel_rooms WHERE id = room AND tenant_id = p_tenant AND is_active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Room not found'; END IF;
  END IF;
  IF nullif(p_data->>'rate_plan_id', '') IS NOT NULL THEN
    SELECT * INTO plan FROM scheduler.hotel_rate_plans WHERE id = (p_data->>'rate_plan_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Rate plan not found'; END IF;
    rtype := coalesce(rtype, plan.room_type);
  END IF;
  IF rtype IS NULL THEN RAISE EXCEPTION 'Choose a room or a room type'; END IF;
  rate := coalesce(nullif(p_data->>'nightly_rate', '')::numeric, plan.nightly_rate, prev.nightly_rate,
    (SELECT p.nightly_rate FROM scheduler.hotel_rate_plans p WHERE p.tenant_id = p_tenant AND p.room_type = rtype AND p.is_active ORDER BY p.nightly_rate LIMIT 1), 0);

  -- One booking at a time per company, so two desks (or a desk and a channel) can't take the last room together
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':hotel', 0));

  IF room IS NULL AND prev.room_id IS NOT NULL AND prev.room_type = rtype THEN room := prev.room_id; END IF;
  IF room IS NOT NULL AND EXISTS (SELECT 1 FROM scheduler.hotel_reservations x WHERE x.room_id = room AND x.status IN ('booked', 'checked_in')
       AND x.id IS DISTINCT FROM p_id AND daterange(x.check_in, x.check_out, '[)') && daterange(ci, co, '[)')) THEN
    IF p_actor IS NOT NULL AND nullif(p_data->>'room_id', '') IS NOT NULL THEN
      RAISE EXCEPTION 'That room is already taken on some of those nights';
    END IF;
    room := NULL;
  END IF;
  IF room IS NULL THEN
    room := scheduler.hotel_pick_room(p_tenant, rtype, ci, co, p_id);
    IF room IS NULL AND p_actor IS NOT NULL AND NOT coalesce((p_data->>'allow_unassigned')::boolean, false) THEN
      RAISE EXCEPTION 'No % room is free for all of those nights', rtype;
    END IF;
  END IF;

  IF p_id IS NULL THEN
    SELECT coalesce(max(number), 0) + 1 INTO next_no FROM scheduler.hotel_reservations WHERE tenant_id = p_tenant;
    INSERT INTO scheduler.hotel_reservations (tenant_id, number, room_type, room_id, rate_plan_id, guest_name, guest_email, guest_phone,
        adults, check_in, check_out, nightly_rate, deposit_due, channel_id, external_ref, source, notes, created_by)
      VALUES (p_tenant, next_no, rtype, room, plan.id, btrim(p_data->>'guest_name'), nullif(btrim(p_data->>'guest_email'), ''),
        nullif(btrim(p_data->>'guest_phone'), ''), coalesce(nullif(p_data->>'adults', '')::int, 1), ci, co, round(rate, 2),
        round(coalesce(nullif(p_data->>'deposit_due', '')::numeric, 0), 2), p_channel, nullif(btrim(p_data->>'external_ref'), ''),
        CASE WHEN p_channel IS NULL THEN coalesce(nullif(p_data->>'source', ''), 'desk') ELSE 'channel' END,
        nullif(btrim(p_data->>'notes'), ''), p_actor)
      RETURNING * INTO v;
  ELSE
    IF prev.status = 'checked_in' AND (ci <> prev.check_in OR co <> prev.check_out) THEN
      RAISE EXCEPTION 'The guest is already in, so the dates can''t move here. Check out early or add extra nights as charges.';
    END IF;
    UPDATE scheduler.hotel_reservations SET room_type = rtype, room_id = room, rate_plan_id = coalesce(plan.id, rate_plan_id),
        guest_name = btrim(p_data->>'guest_name'), guest_email = nullif(btrim(p_data->>'guest_email'), ''),
        guest_phone = nullif(btrim(p_data->>'guest_phone'), ''), adults = coalesce(nullif(p_data->>'adults', '')::int, adults),
        check_in = ci, check_out = co, nightly_rate = round(rate, 2),
        deposit_due = round(coalesce(nullif(p_data->>'deposit_due', '')::numeric, deposit_due), 2),
        notes = coalesce(nullif(btrim(p_data->>'notes'), ''), notes), updated_at = now()
      WHERE id = p_id RETURNING * INTO v;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_reservation(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  RETURN scheduler.hotel_res_json(scheduler.hotel_write_reservation(p_tenant, p_id, p_data, NULL, auth.uid()));
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_set_status(p_tenant uuid, p_id uuid, p_status text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v scheduler.hotel_reservations;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_status NOT IN ('cancelled', 'no_show') THEN RAISE EXCEPTION 'Use check-in and check-out for those'; END IF;
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  IF v.status <> 'booked' THEN RAISE EXCEPTION 'Only a booking that hasn''t arrived can be cancelled or marked no-show'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.hotel_folio_payments WHERE reservation_id = v.id) THEN
    RAISE EXCEPTION 'This booking has a deposit. Remove or refund it first, so the money is accounted for.';
  END IF;
  UPDATE scheduler.hotel_reservations SET status = p_status, cancelled_at = now(), updated_at = now() WHERE id = v.id RETURNING * INTO v;
  RETURN scheduler.hotel_res_json(v);
END $$;

-- Check-in: needs a room, posts one room charge per night onto the folio
CREATE OR REPLACE FUNCTION scheduler.hotel_check_in(p_tenant uuid, p_id uuid, p_room uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v scheduler.hotel_reservations;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  IF v.status <> 'booked' THEN RAISE EXCEPTION 'Only a booked stay can be checked in'; END IF;
  IF p_room IS NOT NULL AND p_room IS DISTINCT FROM v.room_id THEN
    v := scheduler.hotel_write_reservation(p_tenant, v.id, jsonb_build_object('room_id', p_room, 'check_in', v.check_in, 'check_out', v.check_out,
      'guest_name', v.guest_name, 'guest_email', v.guest_email, 'guest_phone', v.guest_phone, 'nightly_rate', v.nightly_rate), NULL, auth.uid());
  END IF;
  IF v.room_id IS NULL THEN RAISE EXCEPTION 'Choose a room for the guest first'; END IF;
  INSERT INTO scheduler.hotel_folio_lines (tenant_id, reservation_id, kind, night, description, quantity, unit_price, created_by)
    SELECT p_tenant, v.id, 'room', d::date,
      left('Room ' || (SELECT number FROM scheduler.hotel_rooms WHERE id = v.room_id) || ', night of ' || to_char(d, 'DD Mon YYYY'), 300),
      1, v.nightly_rate, auth.uid()
    FROM generate_series(v.check_in, v.check_out - 1, interval '1 day') d
  ON CONFLICT DO NOTHING;
  UPDATE scheduler.hotel_reservations SET status = 'checked_in', checked_in_at = now(), updated_at = now() WHERE id = v.id RETURNING * INTO v;
  RETURN scheduler.hotel_folio(p_tenant, v.id);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_folio(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v scheduler.hotel_reservations;
  charges numeric;
  paid numeric;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  SELECT coalesce(sum(round(quantity * unit_price, 2)), 0) INTO charges FROM scheduler.hotel_folio_lines WHERE reservation_id = v.id;
  SELECT coalesce(sum(amount), 0) INTO paid FROM scheduler.hotel_folio_payments WHERE reservation_id = v.id;
  RETURN jsonb_build_object(
    'reservation', scheduler.hotel_res_json(v),
    'lines', coalesce((SELECT jsonb_agg(to_jsonb(l) - 'created_by' || jsonb_build_object('total', round(l.quantity * l.unit_price, 2))
       ORDER BY l.kind DESC, l.night, l.created_at) FROM scheduler.hotel_folio_lines l WHERE l.reservation_id = v.id), '[]'),
    'payments', coalesce((SELECT jsonb_agg(to_jsonb(p) - 'created_by' || jsonb_build_object('account', a.name) ORDER BY p.created_at)
       FROM scheduler.hotel_folio_payments p JOIN accounting.accounts a ON a.id = p.account_id WHERE p.reservation_id = v.id), '[]'),
    'charges', charges,
    'expected', CASE WHEN v.status = 'booked' THEN round(v.nightly_rate * (v.check_out - v.check_in), 2) ELSE charges END,
    'paid', paid,
    'balance', charges - paid,
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'code', a.code) ORDER BY a.code)
       FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'rooms_free', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'number', r.number) ORDER BY r.number)
       FROM scheduler.hotel_rooms r WHERE r.tenant_id = p_tenant AND r.room_type = v.room_type AND r.is_active
         AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_reservations x WHERE x.room_id = r.id AND x.id <> v.id AND x.status IN ('booked', 'checked_in')
           AND daterange(x.check_in, x.check_out, '[)') && daterange(v.check_in, v.check_out, '[)'))), '[]'),
    'currency', accounting.base_currency(p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_add_extra(p_tenant uuid, p_id uuid, p_description text, p_quantity numeric, p_unit_price numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v scheduler.hotel_reservations;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  IF v.status <> 'checked_in' THEN RAISE EXCEPTION 'Extras go on the folio while the guest is checked in'; END IF;
  IF coalesce(btrim(p_description), '') = '' THEN RAISE EXCEPTION 'Say what the charge is for, like Minibar or Laundry'; END IF;
  IF coalesce(p_quantity, 0) <= 0 THEN RAISE EXCEPTION 'Enter a quantity'; END IF;
  IF coalesce(p_unit_price, -1) < 0 THEN RAISE EXCEPTION 'Enter a price'; END IF;
  INSERT INTO scheduler.hotel_folio_lines (tenant_id, reservation_id, kind, description, quantity, unit_price, created_by)
    VALUES (p_tenant, v.id, 'extra', left(btrim(p_description), 300), round(p_quantity, 2), round(p_unit_price, 2), auth.uid());
  RETURN scheduler.hotel_folio(p_tenant, v.id);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_remove_line(p_tenant uuid, p_line uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l scheduler.hotel_folio_lines; st text;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO l FROM scheduler.hotel_folio_lines WHERE id = p_line AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Charge not found'; END IF;
  SELECT status INTO st FROM scheduler.hotel_reservations WHERE id = l.reservation_id FOR UPDATE;
  IF st <> 'checked_in' THEN RAISE EXCEPTION 'This folio is closed'; END IF;
  IF l.kind = 'room' THEN
    PERFORM scheduler.require_manager(p_tenant); -- waiving a night is a manager decision
  END IF;
  DELETE FROM scheduler.hotel_folio_lines WHERE id = l.id;
  RETURN scheduler.hotel_folio(p_tenant, l.reservation_id);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_add_payment(p_tenant uuid, p_id uuid, p_kind text, p_amount numeric, p_account uuid, p_reference text, p_date date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v scheduler.hotel_reservations;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  IF v.status NOT IN ('booked', 'checked_in') THEN RAISE EXCEPTION 'This stay is closed'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the cash or bank account the money went into';
  END IF;
  INSERT INTO scheduler.hotel_folio_payments (tenant_id, reservation_id, kind, amount, account_id, reference, paid_on, created_by)
    VALUES (p_tenant, v.id, CASE WHEN p_kind = 'deposit' OR v.status = 'booked' THEN 'deposit' ELSE 'payment' END,
      round(p_amount, 2), p_account, nullif(btrim(p_reference), ''), coalesce(p_date, current_date), auth.uid());
  RETURN scheduler.hotel_folio(p_tenant, v.id);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_remove_payment(p_tenant uuid, p_payment uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.hotel_folio_payments; st text;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  SELECT * INTO p FROM scheduler.hotel_folio_payments WHERE id = p_payment AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  SELECT status INTO st FROM scheduler.hotel_reservations WHERE id = p.reservation_id FOR UPDATE;
  IF st NOT IN ('booked', 'checked_in') OR p.ledger_payment_id IS NOT NULL THEN RAISE EXCEPTION 'This payment is already in the books'; END IF;
  DELETE FROM scheduler.hotel_folio_payments WHERE id = p.id;
  RETURN scheduler.hotel_folio(p_tenant, p.reservation_id);
END $$;

-- Check-out: one invoice for every folio line, each folio payment recorded against it in the ledger.
-- p_confirm must be true (the screen asks first). With money still owed, p_on_account must be true.
CREATE OR REPLACE FUNCTION scheduler.hotel_check_out(p_tenant uuid, p_id uuid, p_confirm boolean, p_on_account boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v scheduler.hotel_reservations;
  cust uuid;
  inv uuid;
  total numeric;
  paid numeric;
  pay record;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the check-out first'; END IF;
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  IF v.status <> 'checked_in' THEN RAISE EXCEPTION 'Only a guest who is checked in can check out'; END IF;
  SELECT coalesce(sum(round(quantity * unit_price, 2)), 0) INTO total FROM scheduler.hotel_folio_lines WHERE reservation_id = v.id;
  SELECT coalesce(sum(amount), 0) INTO paid FROM scheduler.hotel_folio_payments WHERE reservation_id = v.id;
  IF total <= 0 THEN RAISE EXCEPTION 'The folio has no charges'; END IF;
  IF paid > total THEN RAISE EXCEPTION 'The guest has paid % more than the bill. Remove the extra payment or add the missing charge first.', paid - total; END IF;
  IF paid < total AND NOT coalesce(p_on_account, false) THEN
    RAISE EXCEPTION 'There is still % to pay. Take the payment, or choose to bill it to the guest''s account.', total - paid;
  END IF;

  -- The guest as a customer: reuse one with the same email, else the same name, else add them
  SELECT id INTO cust FROM accounting.customers
    WHERE tenant_id = p_tenant AND is_active AND v.guest_email IS NOT NULL AND lower(email) = lower(v.guest_email) LIMIT 1;
  IF cust IS NULL THEN
    SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND lower(name) = lower(v.guest_name) AND email IS NOT DISTINCT FROM v.guest_email LIMIT 1;
  END IF;
  IF cust IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone) VALUES (p_tenant, v.guest_name, v.guest_email, v.guest_phone) RETURNING id INTO cust;
  END IF;

  inv := accounting.issue_invoice_from_lines(p_tenant, cust, current_date, current_date, NULL, NULL, NULL,
    (SELECT jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unit_price', l.unit_price) ORDER BY l.kind DESC, l.night, l.created_at)
       FROM scheduler.hotel_folio_lines l WHERE l.reservation_id = v.id),
    left('Stay #' || v.number || ': ' || v.guest_name || ', ' || to_char(v.check_in, 'DD Mon') || ' to ' || to_char(v.check_out, 'DD Mon YYYY'), 500),
    true);

  FOR pay IN SELECT * FROM scheduler.hotel_folio_payments WHERE reservation_id = v.id ORDER BY created_at LOOP
    UPDATE scheduler.hotel_folio_payments
      SET ledger_payment_id = accounting.record_payment(p_tenant, inv, NULL, pay.account_id, current_date,
        pay.amount, coalesce(pay.reference, initcap(pay.kind) || ' for stay #' || v.number), NULL)
      WHERE id = pay.id;
  END LOOP;

  UPDATE scheduler.hotel_reservations SET status = 'checked_out', checked_out_at = now(), customer_id = cust, invoice_id = inv, updated_at = now()
    WHERE id = v.id;
  RETURN scheduler.hotel_folio(p_tenant, v.id);
END $$;

-- Inbound bookings from a channel (webhook body or one CSV row). Idempotent on the channel's reference.
CREATE OR REPLACE FUNCTION scheduler.hotel_take_inbound(p_tenant uuid, p_channel uuid, p_row jsonb, p_via text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ref text := nullif(btrim(coalesce(p_row->>'external_ref', p_row->>'reservation_id', p_row->>'id')), '');
  state text := lower(coalesce(p_row->>'status', 'new'));
  existing scheduler.hotel_reservations;
  v scheduler.hotel_reservations;
  outcome text;
  msg text;
BEGIN
  IF ref IS NULL THEN
    INSERT INTO scheduler.hotel_inbound_log (tenant_id, channel_id, via, outcome, message) VALUES (p_tenant, p_channel, p_via, 'failed', 'No reservation number');
    RETURN jsonb_build_object('outcome', 'failed', 'message', 'Each booking needs the channel''s reservation number');
  END IF;
  SELECT * INTO existing FROM scheduler.hotel_reservations WHERE tenant_id = p_tenant AND channel_id = p_channel AND external_ref = ref FOR UPDATE;
  BEGIN
    IF state IN ('cancelled', 'canceled', 'cancel') THEN
      IF existing.id IS NULL THEN outcome := 'ignored'; msg := 'Cancellation for a booking we never had';
      ELSIF existing.status = 'booked' THEN
        UPDATE scheduler.hotel_reservations SET status = 'cancelled', cancelled_at = now(), updated_at = now() WHERE id = existing.id RETURNING * INTO v;
        outcome := 'cancelled';
      ELSE v := existing; outcome := 'ignored'; msg := 'Already ' || existing.status;
      END IF;
    ELSIF existing.id IS NOT NULL THEN
      IF existing.status = 'booked' AND (existing.check_in, existing.check_out, existing.room_type, existing.guest_name)
           IS DISTINCT FROM ((p_row->>'check_in')::date, (p_row->>'check_out')::date, coalesce(nullif(p_row->>'room_type', ''), existing.room_type), coalesce(nullif(p_row->>'guest_name', ''), existing.guest_name)) THEN
        v := scheduler.hotel_write_reservation(p_tenant, existing.id,
          jsonb_build_object('room_type', coalesce(nullif(p_row->>'room_type', ''), existing.room_type)) || (p_row - 'room_id' - 'rate_plan_id' - 'room_type')
            || jsonb_build_object('guest_name', coalesce(nullif(p_row->>'guest_name', ''), existing.guest_name)), p_channel, NULL);
        outcome := 'updated';
      ELSE v := existing; outcome := 'duplicate'; msg := 'Already have this booking';
      END IF;
    ELSE
      v := scheduler.hotel_write_reservation(p_tenant, NULL, (p_row - 'room_id' - 'rate_plan_id') || jsonb_build_object('external_ref', ref), p_channel, NULL);
      outcome := 'created';
    END IF;
    IF v.id IS NOT NULL AND v.room_id IS NULL AND v.status = 'booked' THEN msg := 'No free room of that type: assign one by hand (possible overbooking)'; END IF;
  EXCEPTION WHEN raise_exception OR invalid_datetime_format OR invalid_text_representation OR datetime_field_overflow OR check_violation OR exclusion_violation OR not_null_violation THEN
    outcome := 'failed'; msg := SQLERRM; v := NULL;
  END;
  INSERT INTO scheduler.hotel_inbound_log (tenant_id, channel_id, via, external_ref, outcome, message, reservation_id)
    VALUES (p_tenant, p_channel, p_via, ref, outcome, left(msg, 500), v.id);
  UPDATE scheduler.hotel_channels SET last_inbound_at = now(), inbound_count = inbound_count + 1 WHERE id = p_channel;
  RETURN jsonb_build_object('reference', ref, 'outcome', outcome, 'message', msg, 'reservation', v.number, 'room_assigned', v.room_id IS NOT NULL);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_import(p_tenant uuid, p_channel uuid, p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; results jsonb := '[]';
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_channels WHERE id = p_channel AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Channel not found'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no bookings'; END IF;
  IF jsonb_array_length(p_rows) > 1000 THEN RAISE EXCEPTION 'Import at most 1,000 bookings at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    results := results || scheduler.hotel_take_inbound(p_tenant, p_channel, r, 'csv');
  END LOOP;
  RETURN results;
END $$;

-- Reached by the public webhook route with the anon key. The token is the only key.
CREATE OR REPLACE FUNCTION marketing.hotel_channel_inbound(p_token text, p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.hotel_channels; r jsonb; results jsonb := '[]';
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{48}$' THEN RAISE EXCEPTION 'Unknown channel' USING ERRCODE = '28000'; END IF;
  SELECT * INTO c FROM scheduler.hotel_channels WHERE inbound_token = p_token AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown channel' USING ERRCODE = '28000'; END IF;
  IF jsonb_typeof(p_payload) = 'array' THEN
    IF jsonb_array_length(p_payload) > 200 THEN RAISE EXCEPTION 'Send at most 200 bookings at a time'; END IF;
    FOR r IN SELECT * FROM jsonb_array_elements(p_payload) LOOP
      results := results || scheduler.hotel_take_inbound(c.tenant_id, c.id, r, 'webhook');
    END LOOP;
  ELSIF jsonb_typeof(p_payload) = 'object' THEN
    results := results || scheduler.hotel_take_inbound(c.tenant_id, c.id, coalesce(p_payload->'reservation', p_payload), 'webhook');
  ELSE
    RAISE EXCEPTION 'Send a booking as JSON';
  END IF;
  RETURN jsonb_build_object('received', jsonb_array_length(results), 'results', results);
END $$;

-- =====================================================================================
-- 2. GYM DOOR CHECK-IN (members = customers with a billing subscription)
-- =====================================================================================

CREATE TABLE IF NOT EXISTS billing.door_passes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  code text NOT NULL DEFAULT upper(encode(extensions.gen_random_bytes(6), 'hex')),
  pin_hash text,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, customer_id),
  UNIQUE (tenant_id, code),
  UNIQUE (tenant_id, pin_hash)
);

CREATE TABLE IF NOT EXISTS billing.door_visits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id uuid REFERENCES accounting.customers(id) ON DELETE SET NULL,
  subscription_id uuid REFERENCES billing.subscriptions(id) ON DELETE SET NULL,
  method text NOT NULL CHECK (method IN ('qr', 'pin', 'desk')),
  allowed boolean NOT NULL,
  reason text,
  checked_by uuid,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS door_visits_recent ON billing.door_visits (tenant_id, at DESC);
CREATE INDEX IF NOT EXISTS door_visits_customer ON billing.door_visits (customer_id, at DESC);

ALTER TABLE billing.door_passes ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.door_visits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON billing.door_passes, billing.door_visits FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION billing.door_role(p_tenant uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
$$;

CREATE OR REPLACE FUNCTION billing.door_require_staff(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := billing.door_role(p_tenant);
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, r <> 'viewer', 'Viewers can look but not make changes');
END $$;

-- Can this customer come in today? Returns the deciding subscription and a plain reason.
CREATE OR REPLACE FUNCTION billing.door_decide(p_tenant uuid, p_customer uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s billing.subscriptions; overdue numeric; plan_name text;
BEGIN
  SELECT * INTO s FROM billing.subscriptions
    WHERE tenant_id = p_tenant AND customer_id = p_customer AND status IN ('active', 'trial')
      AND start_date <= current_date AND (end_date IS NULL OR end_date >= current_date)
    ORDER BY (status = 'active') DESC, start_date DESC LIMIT 1;
  IF s.id IS NULL THEN
    SELECT * INTO s FROM billing.subscriptions WHERE tenant_id = p_tenant AND customer_id = p_customer ORDER BY start_date DESC LIMIT 1;
    RETURN jsonb_build_object('allowed', false, 'subscription_id', s.id,
      'reason', CASE WHEN s.id IS NULL THEN 'No membership on file'
        WHEN s.status = 'paused' THEN 'Membership is paused'
        WHEN s.status = 'cancelled' OR s.end_date < current_date THEN 'Membership has ended'
        WHEN s.start_date > current_date THEN 'Membership starts on ' || to_char(s.start_date, 'DD Mon YYYY')
        ELSE 'Membership is not active' END);
  END IF;
  SELECT coalesce(sum(i.amount - i.amount_paid - i.amount_credited), 0) INTO overdue
    FROM billing.subscription_invoices si JOIN accounting.invoices i ON i.id = si.invoice_id
    WHERE si.subscription_id = s.id AND i.status IN ('sent', 'partial') AND i.due_date < current_date;
  SELECT string_agg(p.name, ', ') INTO plan_name FROM billing.subscription_lines l JOIN billing.plans p ON p.id = l.plan_id WHERE l.subscription_id = s.id;
  IF overdue > 0 THEN
    RETURN jsonb_build_object('allowed', false, 'subscription_id', s.id, 'plan', plan_name, 'overdue', overdue,
      'reason', 'Payment overdue: ' || overdue || ' to pay at the desk');
  END IF;
  RETURN jsonb_build_object('allowed', true, 'subscription_id', s.id, 'plan', plan_name, 'status', s.status, 'ends', s.end_date,
    'reason', CASE WHEN s.status = 'trial' THEN 'Trial membership' ELSE 'Membership active' END);
END $$;

CREATE OR REPLACE FUNCTION billing.door_check_in(p_tenant uuid, p_code text DEFAULT NULL, p_pin text DEFAULT NULL, p_customer uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pass billing.door_passes;
  how text;
  d jsonb;
  who text;
  last_visit timestamptz;
  v_code text := upper(regexp_replace(coalesce(p_code, ''), '^.*[:/]', ''));
BEGIN
  PERFORM billing.door_require_staff(p_tenant);
  IF p_customer IS NOT NULL THEN
    how := 'desk';
    SELECT * INTO pass FROM billing.door_passes WHERE tenant_id = p_tenant AND customer_id = p_customer;
    IF NOT FOUND THEN pass.customer_id := p_customer; pass.is_active := true; END IF;
  ELSIF v_code <> '' THEN
    how := 'qr';
    SELECT * INTO pass FROM billing.door_passes WHERE tenant_id = p_tenant AND code = v_code;
  ELSIF coalesce(p_pin, '') ~ '^\d{4,8}$' THEN
    how := 'pin';
    SELECT * INTO pass FROM billing.door_passes WHERE tenant_id = p_tenant
      AND pin_hash = encode(extensions.digest(p_tenant::text || ':' || p_pin, 'sha256'), 'hex');
  ELSE
    RAISE EXCEPTION 'Scan a member card or type a PIN';
  END IF;

  IF pass.customer_id IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = pass.customer_id AND tenant_id = p_tenant) THEN
    INSERT INTO billing.door_visits (tenant_id, method, allowed, reason, checked_by) VALUES (p_tenant, how, false, 'Card or PIN not recognised', auth.uid());
    RETURN jsonb_build_object('allowed', false, 'reason', 'Card or PIN not recognised');
  END IF;
  SELECT name INTO who FROM accounting.customers WHERE id = pass.customer_id;
  SELECT max(at) INTO last_visit FROM billing.door_visits WHERE customer_id = pass.customer_id AND allowed;
  IF NOT pass.is_active THEN
    d := jsonb_build_object('allowed', false, 'reason', 'This card has been switched off');
  ELSE
    d := billing.door_decide(p_tenant, pass.customer_id);
  END IF;
  INSERT INTO billing.door_visits (tenant_id, customer_id, subscription_id, method, allowed, reason, checked_by)
    VALUES (p_tenant, pass.customer_id, nullif(d->>'subscription_id', '')::uuid, how, (d->>'allowed')::boolean, d->>'reason', auth.uid());
  RETURN d || jsonb_build_object('name', who, 'customer_id', pass.customer_id, 'last_visit', last_visit,
    'visits_30d', (SELECT count(*) FROM billing.door_visits WHERE customer_id = pass.customer_id AND allowed AND at > now() - interval '30 days'));
END $$;

CREATE OR REPLACE FUNCTION billing.door_issue_pass(p_tenant uuid, p_customer uuid, p_pin text DEFAULT NULL, p_new_code boolean DEFAULT false, p_active boolean DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pass billing.door_passes; h text;
BEGIN
  PERFORM billing.door_require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Member not found'; END IF;
  IF p_pin IS NOT NULL AND p_pin <> '' THEN
    IF p_pin !~ '^\d{4,8}$' THEN RAISE EXCEPTION 'A PIN is 4 to 8 digits'; END IF;
    h := encode(extensions.digest(p_tenant::text || ':' || p_pin, 'sha256'), 'hex');
    IF EXISTS (SELECT 1 FROM billing.door_passes WHERE tenant_id = p_tenant AND pin_hash = h AND customer_id <> p_customer) THEN
      RAISE EXCEPTION 'Another member already uses that PIN. Pick a different one.';
    END IF;
  END IF;
  INSERT INTO billing.door_passes (tenant_id, customer_id, pin_hash) VALUES (p_tenant, p_customer, h)
  ON CONFLICT (tenant_id, customer_id) DO UPDATE SET
    pin_hash = coalesce(excluded.pin_hash, billing.door_passes.pin_hash),
    code = CASE WHEN p_new_code THEN upper(encode(extensions.gen_random_bytes(6), 'hex')) ELSE billing.door_passes.code END,
    is_active = coalesce(p_active, billing.door_passes.is_active)
  RETURNING * INTO pass;
  RETURN jsonb_build_object('customer_id', pass.customer_id, 'code', pass.code, 'has_pin', pass.pin_hash IS NOT NULL, 'is_active', pass.is_active);
END $$;

CREATE OR REPLACE FUNCTION billing.door_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF billing.door_role(p_tenant) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'today_in', (SELECT count(DISTINCT customer_id) FROM billing.door_visits WHERE tenant_id = p_tenant AND allowed AND at >= date_trunc('day', now())),
    'today_denied', (SELECT count(*) FROM billing.door_visits WHERE tenant_id = p_tenant AND NOT allowed AND at >= date_trunc('day', now())),
    'visits', coalesce((SELECT jsonb_agg(jsonb_build_object('at', v.at, 'name', c.name, 'allowed', v.allowed, 'reason', v.reason, 'method', v.method) ORDER BY v.at DESC)
      FROM (SELECT * FROM billing.door_visits WHERE tenant_id = p_tenant ORDER BY at DESC LIMIT 100) v LEFT JOIN accounting.customers c ON c.id = v.customer_id), '[]'),
    'members', coalesce((SELECT jsonb_agg(jsonb_build_object('customer_id', c.id, 'name', c.name, 'email', c.email,
        'code', p.code, 'has_pin', p.pin_hash IS NOT NULL, 'pass_active', p.is_active,
        'door', billing.door_decide(p_tenant, c.id),
        'last_visit', (SELECT max(at) FROM billing.door_visits WHERE customer_id = c.id AND allowed)) ORDER BY c.name)
      FROM accounting.customers c LEFT JOIN billing.door_passes p ON p.customer_id = c.id
      WHERE c.tenant_id = p_tenant AND EXISTS (SELECT 1 FROM billing.subscriptions s WHERE s.customer_id = c.id AND s.tenant_id = p_tenant)), '[]')
  );
END $$;

-- =====================================================================================
-- 3. WORKSHOP VEHICLES (history by plate, linked to field jobs)
-- =====================================================================================

CREATE TABLE IF NOT EXISTS field.workshop_vehicles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plate text NOT NULL,
  vin text,
  make text,
  model text,
  year int CHECK (year IS NULL OR year BETWEEN 1900 AND 2100),
  colour text,
  customer_id uuid REFERENCES accounting.customers(id) ON DELETE SET NULL,
  owner_name text,
  owner_phone text,
  odometer_km int CHECK (odometer_km IS NULL OR odometer_km >= 0),
  service_every_km int CHECK (service_every_km IS NULL OR service_every_km > 0),
  service_every_months int CHECK (service_every_months IS NULL OR service_every_months BETWEEN 1 AND 60),
  last_service_on date,
  last_service_km int,
  next_service_on date,
  next_service_km int,
  reminded_at timestamptz,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, plate)
);
CREATE UNIQUE INDEX IF NOT EXISTS workshop_vehicles_vin ON field.workshop_vehicles (tenant_id, vin) WHERE vin IS NOT NULL;

CREATE TABLE IF NOT EXISTS field.workshop_readings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id uuid NOT NULL REFERENCES field.workshop_vehicles(id) ON DELETE CASCADE,
  job_id uuid REFERENCES field.jobs(id) ON DELETE SET NULL,
  odometer_km int NOT NULL CHECK (odometer_km >= 0),
  read_on date NOT NULL DEFAULT current_date,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE field.jobs ADD COLUMN IF NOT EXISTS workshop_vehicle_id uuid REFERENCES field.workshop_vehicles(id) ON DELETE SET NULL;
ALTER TABLE field.jobs ADD COLUMN IF NOT EXISTS odometer_km int CHECK (odometer_km IS NULL OR odometer_km >= 0);
CREATE INDEX IF NOT EXISTS jobs_workshop_vehicle ON field.jobs (workshop_vehicle_id) WHERE workshop_vehicle_id IS NOT NULL;

ALTER TABLE field.workshop_vehicles ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.workshop_readings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON field.workshop_vehicles, field.workshop_readings FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION field.workshop_plate_key(p text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g')) $$;

-- Work out the next service from the last one and the intervals
CREATE OR REPLACE FUNCTION field.workshop_plan_next(p_vehicle uuid)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  UPDATE field.workshop_vehicles SET
    next_service_on = CASE WHEN service_every_months IS NOT NULL AND last_service_on IS NOT NULL
      THEN (last_service_on + make_interval(months => service_every_months))::date END,
    next_service_km = CASE WHEN service_every_km IS NOT NULL AND last_service_km IS NOT NULL THEN last_service_km + service_every_km END,
    updated_at = now()
  WHERE id = p_vehicle;
$$;

CREATE OR REPLACE FUNCTION field.workshop_vehicle_json(v field.workshop_vehicles)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(v) || jsonb_build_object(
    'customer_name', (SELECT c.name FROM accounting.customers c WHERE c.id = v.customer_id),
    'customer_email', (SELECT c.email FROM accounting.customers c WHERE c.id = v.customer_id),
    'customer_phone', coalesce(v.owner_phone, (SELECT c.phone FROM accounting.customers c WHERE c.id = v.customer_id)),
    'jobs', (SELECT count(*) FROM field.jobs j WHERE j.workshop_vehicle_id = v.id),
    'last_job_at', (SELECT max(coalesce(j.completed_at, j.created_at)) FROM field.jobs j WHERE j.workshop_vehicle_id = v.id),
    'service_due', coalesce((v.next_service_on IS NOT NULL AND v.next_service_on <= current_date + 30)
      OR (v.next_service_km IS NOT NULL AND v.odometer_km IS NOT NULL AND v.odometer_km >= v.next_service_km - 500), false));
$$;

CREATE OR REPLACE FUNCTION field.workshop_save_vehicle(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v field.workshop_vehicles;
  v_plate text := field.workshop_plate_key(p_data->>'plate');
  v_vin text := nullif(field.workshop_plate_key(p_data->>'vin'), '');
  cust uuid := nullif(p_data->>'customer_id', '')::uuid;
  km int := nullif(p_data->>'odometer_km', '')::int;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF v_plate = '' THEN RAISE EXCEPTION 'Enter the number plate'; END IF;
  IF v_vin IS NOT NULL AND length(v_vin) NOT BETWEEN 11 AND 17 THEN RAISE EXCEPTION 'A VIN is 11 to 17 letters and numbers'; END IF;
  IF cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.workshop_vehicles (tenant_id, plate, vin, make, model, year, colour, customer_id, owner_name, owner_phone, odometer_km,
        service_every_km, service_every_months, last_service_on, last_service_km, notes)
      VALUES (p_tenant, v_plate, v_vin, nullif(btrim(p_data->>'make'), ''), nullif(btrim(p_data->>'model'), ''), nullif(p_data->>'year', '')::int,
        nullif(btrim(p_data->>'colour'), ''), cust, nullif(btrim(p_data->>'owner_name'), ''), nullif(btrim(p_data->>'owner_phone'), ''), km,
        nullif(p_data->>'service_every_km', '')::int, nullif(p_data->>'service_every_months', '')::int,
        nullif(p_data->>'last_service_on', '')::date, nullif(p_data->>'last_service_km', '')::int, nullif(btrim(p_data->>'notes'), ''))
      RETURNING * INTO v;
  ELSE
    UPDATE field.workshop_vehicles SET plate = v_plate, vin = v_vin, make = nullif(btrim(p_data->>'make'), ''), model = nullif(btrim(p_data->>'model'), ''),
        year = nullif(p_data->>'year', '')::int, colour = nullif(btrim(p_data->>'colour'), ''), customer_id = cust,
        owner_name = nullif(btrim(p_data->>'owner_name'), ''), owner_phone = nullif(btrim(p_data->>'owner_phone'), ''),
        odometer_km = greatest(coalesce(km, odometer_km), odometer_km),
        service_every_km = nullif(p_data->>'service_every_km', '')::int, service_every_months = nullif(p_data->>'service_every_months', '')::int,
        last_service_on = coalesce(nullif(p_data->>'last_service_on', '')::date, last_service_on),
        last_service_km = coalesce(nullif(p_data->>'last_service_km', '')::int, last_service_km),
        notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
      WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO v;
    IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  END IF;
  IF km IS NOT NULL THEN
    INSERT INTO field.workshop_readings (tenant_id, vehicle_id, odometer_km, created_by) VALUES (p_tenant, v.id, km, auth.uid());
  END IF;
  PERFORM field.workshop_plan_next(v.id);
  SELECT * INTO v FROM field.workshop_vehicles WHERE id = v.id;
  RETURN field.workshop_vehicle_json(v);
END $$;

CREATE OR REPLACE FUNCTION field.workshop_list_vehicles(p_tenant uuid, p_search text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE q text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  PERFORM field.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(x.j ORDER BY x.plate) FROM (SELECT field.workshop_vehicle_json(v) j, v.plate FROM field.workshop_vehicles v
    LEFT JOIN accounting.customers c ON c.id = v.customer_id
    WHERE v.tenant_id = p_tenant AND (q IS NULL OR v.plate LIKE '%' || field.workshop_plate_key(q) || '%' OR v.vin LIKE '%' || field.workshop_plate_key(q) || '%'
      OR c.name ILIKE '%' || q || '%' OR v.owner_name ILIKE '%' || q || '%' OR (coalesce(v.make, '') || ' ' || coalesce(v.model, '')) ILIKE '%' || q || '%')
    ORDER BY v.plate LIMIT 500) x), '[]');
END $$;

CREATE OR REPLACE FUNCTION field.workshop_vehicle_history(p_tenant uuid, p_vehicle uuid DEFAULT NULL, p_plate text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.workshop_vehicles;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO v FROM field.workshop_vehicles WHERE tenant_id = p_tenant AND (id = p_vehicle OR (p_vehicle IS NULL AND plate = field.workshop_plate_key(p_plate)));
  IF NOT FOUND THEN RAISE EXCEPTION 'No vehicle with that plate yet'; END IF;
  RETURN jsonb_build_object(
    'vehicle', field.workshop_vehicle_json(v),
    'jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'number', j.number, 'title', j.title, 'status', j.status,
        'created_at', j.created_at, 'completed_at', j.completed_at, 'odometer_km', j.odometer_km, 'work_summary', j.work_summary,
        'labour_minutes', j.labour_minutes, 'technician', (SELECT t.display_name FROM field.technicians t WHERE t.id = j.technician_id),
        'invoice_id', j.invoice_id, 'invoice_number', i.invoice_number, 'invoice_amount', i.amount, 'invoice_status', i.status,
        'parts', coalesce((SELECT jsonb_agg(jsonb_build_object('name', it.name, 'sku', it.sku, 'quantity', p.quantity, 'unit_price', p.unit_price) ORDER BY p.created_at)
          FROM field.job_parts p LEFT JOIN inventory.items it ON it.id = p.item_id WHERE p.job_id = j.id), '[]'))
      ORDER BY coalesce(j.completed_at, j.created_at) DESC)
      FROM field.jobs j LEFT JOIN accounting.invoices i ON i.id = j.invoice_id WHERE j.workshop_vehicle_id = v.id AND j.tenant_id = p_tenant), '[]'),
    'readings', coalesce((SELECT jsonb_agg(jsonb_build_object('odometer_km', r.odometer_km, 'read_on', r.read_on, 'job_id', r.job_id) ORDER BY r.read_on DESC, r.created_at DESC)
      FROM field.workshop_readings r WHERE r.vehicle_id = v.id), '[]'),
    'spent', coalesce((SELECT sum(i.amount) FROM field.jobs j JOIN accounting.invoices i ON i.id = j.invoice_id WHERE j.workshop_vehicle_id = v.id AND i.status <> 'void'), 0),
    'open_jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'number', j.number, 'title', j.title) ORDER BY j.number DESC)
      FROM field.jobs j WHERE j.tenant_id = p_tenant AND j.workshop_vehicle_id IS NULL AND j.status NOT IN ('completed', 'cancelled')), '[]')
  );
END $$;

-- Put a job on a vehicle (and the odometer reading taken when it came in)
CREATE OR REPLACE FUNCTION field.workshop_link_job(p_tenant uuid, p_job uuid, p_vehicle uuid, p_odometer int DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.workshop_vehicles; j field.jobs;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO j FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF p_vehicle IS NOT NULL THEN
    SELECT * INTO v FROM field.workshop_vehicles WHERE id = p_vehicle AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  END IF;
  IF p_odometer IS NOT NULL AND p_odometer < 0 THEN RAISE EXCEPTION 'Enter the odometer reading'; END IF;
  IF p_odometer IS NOT NULL AND v.odometer_km IS NOT NULL AND p_odometer < v.odometer_km THEN
    RAISE EXCEPTION 'That is lower than the last reading (% km). Check the odometer.', v.odometer_km;
  END IF;
  UPDATE field.jobs SET workshop_vehicle_id = p_vehicle, odometer_km = coalesce(p_odometer, odometer_km), updated_at = now() WHERE id = j.id;
  IF p_vehicle IS NOT NULL AND p_odometer IS NOT NULL THEN
    UPDATE field.workshop_vehicles SET odometer_km = p_odometer, updated_at = now() WHERE id = p_vehicle;
    INSERT INTO field.workshop_readings (tenant_id, vehicle_id, job_id, odometer_km, created_by) VALUES (p_tenant, p_vehicle, j.id, p_odometer, auth.uid());
  END IF;
  IF p_vehicle IS NOT NULL AND j.status = 'completed' THEN
    UPDATE field.workshop_vehicles SET last_service_on = greatest(coalesce(last_service_on, j.completed_at::date), j.completed_at::date),
      last_service_km = coalesce(p_odometer, j.odometer_km, last_service_km) WHERE id = p_vehicle;
    PERFORM field.workshop_plan_next(p_vehicle);
  END IF;
  RETURN jsonb_build_object('job_id', j.id, 'vehicle_id', p_vehicle);
END $$;

-- When a workshop job is completed, the vehicle's last service and next due move on
CREATE OR REPLACE FUNCTION field.workshop_on_job_done()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.workshop_vehicle_id IS NOT NULL AND NEW.status = 'completed' AND OLD.status IS DISTINCT FROM 'completed' THEN
    UPDATE field.workshop_vehicles SET last_service_on = coalesce(NEW.completed_at, now())::date,
      last_service_km = coalesce(NEW.odometer_km, odometer_km, last_service_km), reminded_at = NULL
      WHERE id = NEW.workshop_vehicle_id;
    PERFORM field.workshop_plan_next(NEW.workshop_vehicle_id);
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS zz_workshop_service ON field.jobs;
CREATE TRIGGER zz_workshop_service AFTER UPDATE OF status ON field.jobs FOR EACH ROW EXECUTE FUNCTION field.workshop_on_job_done();

CREATE OR REPLACE FUNCTION field.workshop_reminded(p_tenant uuid, p_vehicle uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.workshop_vehicles;
BEGIN
  PERFORM field.require_editor(p_tenant);
  UPDATE field.workshop_vehicles SET reminded_at = now() WHERE id = p_vehicle AND tenant_id = p_tenant RETURNING * INTO v;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  RETURN field.workshop_vehicle_json(v);
END $$;

-- =====================================================================================
-- Grants
-- =====================================================================================
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'scheduler.hotel_free(uuid,text,date)', 'scheduler.hotel_queue_availability(uuid,text,date,date)', 'scheduler.hotel_after_change()',
    'scheduler.hotel_res_json(scheduler.hotel_reservations)', 'scheduler.hotel_pick_room(uuid,text,date,date,uuid)',
    'scheduler.hotel_write_reservation(uuid,uuid,jsonb,uuid,uuid)', 'scheduler.hotel_take_inbound(uuid,uuid,jsonb,text)',
    'billing.door_role(uuid)', 'billing.door_require_staff(uuid)', 'billing.door_decide(uuid,uuid)',
    'field.workshop_plan_next(uuid)', 'field.workshop_vehicle_json(field.workshop_vehicles)', 'field.workshop_on_job_done()',
    'scheduler.hotel_overview(uuid,date,int)', 'scheduler.hotel_save_room(uuid,uuid,jsonb)', 'scheduler.hotel_save_rate_plan(uuid,uuid,jsonb)',
    'scheduler.hotel_save_channel(uuid,uuid,jsonb)', 'scheduler.hotel_save_reservation(uuid,uuid,jsonb)', 'scheduler.hotel_set_status(uuid,uuid,text)',
    'scheduler.hotel_check_in(uuid,uuid,uuid)', 'scheduler.hotel_folio(uuid,uuid)', 'scheduler.hotel_add_extra(uuid,uuid,text,numeric,numeric)',
    'scheduler.hotel_remove_line(uuid,uuid)', 'scheduler.hotel_add_payment(uuid,uuid,text,numeric,uuid,text,date)',
    'scheduler.hotel_remove_payment(uuid,uuid)', 'scheduler.hotel_check_out(uuid,uuid,boolean,boolean)', 'scheduler.hotel_import(uuid,uuid,jsonb)',
    'marketing.hotel_channel_inbound(text,jsonb)',
    'billing.door_check_in(uuid,text,text,uuid)', 'billing.door_issue_pass(uuid,uuid,text,boolean,boolean)', 'billing.door_overview(uuid)',
    'field.workshop_save_vehicle(uuid,uuid,jsonb)', 'field.workshop_list_vehicles(uuid,text)', 'field.workshop_vehicle_history(uuid,uuid,text)',
    'field.workshop_link_job(uuid,uuid,uuid,int)', 'field.workshop_reminded(uuid,uuid)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'scheduler.hotel_overview(uuid,date,int)', 'scheduler.hotel_save_room(uuid,uuid,jsonb)', 'scheduler.hotel_save_rate_plan(uuid,uuid,jsonb)',
    'scheduler.hotel_save_channel(uuid,uuid,jsonb)', 'scheduler.hotel_save_reservation(uuid,uuid,jsonb)', 'scheduler.hotel_set_status(uuid,uuid,text)',
    'scheduler.hotel_check_in(uuid,uuid,uuid)', 'scheduler.hotel_folio(uuid,uuid)', 'scheduler.hotel_add_extra(uuid,uuid,text,numeric,numeric)',
    'scheduler.hotel_remove_line(uuid,uuid)', 'scheduler.hotel_add_payment(uuid,uuid,text,numeric,uuid,text,date)',
    'scheduler.hotel_remove_payment(uuid,uuid)', 'scheduler.hotel_check_out(uuid,uuid,boolean,boolean)', 'scheduler.hotel_import(uuid,uuid,jsonb)',
    'billing.door_check_in(uuid,text,text,uuid)', 'billing.door_issue_pass(uuid,uuid,text,boolean,boolean)', 'billing.door_overview(uuid)',
    'field.workshop_save_vehicle(uuid,uuid,jsonb)', 'field.workshop_list_vehicles(uuid,text)', 'field.workshop_vehicle_history(uuid,uuid,text)',
    'field.workshop_link_job(uuid,uuid,uuid,int)', 'field.workshop_reminded(uuid,uuid)'
  ] LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION marketing.hotel_channel_inbound(text, jsonb) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
