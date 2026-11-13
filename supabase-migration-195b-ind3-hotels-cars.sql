-- 195b: Hotel chains (many properties on the round-2 hotel module) and car dealers (VIN stock, trade-ins, deal sheets, test drives).
-- Additive only. A hotel with no properties keeps working exactly as before: every new column is optional and
-- the existing hotel functions are not changed. Car sales post through accounting.issue_invoice_from_lines,
-- accounting.record_payment and accounting.insert_entry.

-- =====================================================================================
-- 1. HOTEL CHAINS
-- =====================================================================================

CREATE TABLE IF NOT EXISTS scheduler.hotel_properties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code text NOT NULL,
  name text NOT NULL,
  city text,
  address text,
  phone text,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);

-- One profile per guest across every property (matched on email, then phone)
CREATE TABLE IF NOT EXISTS scheduler.hotel_guests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  email text,
  phone text,
  is_vip boolean NOT NULL DEFAULT false,
  preferences text,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS hotel_guests_email ON scheduler.hotel_guests (tenant_id, lower(email)) WHERE email IS NOT NULL;
CREATE INDEX IF NOT EXISTS hotel_guests_phone ON scheduler.hotel_guests (tenant_id, phone) WHERE phone IS NOT NULL;

-- A central rate plan pushed to a property, optionally at that property's own price
CREATE TABLE IF NOT EXISTS scheduler.hotel_property_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES scheduler.hotel_properties(id) ON DELETE CASCADE,
  rate_plan_id uuid NOT NULL REFERENCES scheduler.hotel_rate_plans(id) ON DELETE CASCADE,
  nightly_rate numeric(14,2) NOT NULL CHECK (nightly_rate >= 0),
  is_active boolean NOT NULL DEFAULT true,
  pushed_by uuid,
  pushed_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (property_id, rate_plan_id)
);

ALTER TABLE scheduler.hotel_rooms ADD COLUMN IF NOT EXISTS property_id uuid REFERENCES scheduler.hotel_properties(id);
ALTER TABLE scheduler.hotel_rate_plans ADD COLUMN IF NOT EXISTS property_id uuid REFERENCES scheduler.hotel_properties(id);
ALTER TABLE scheduler.hotel_reservations ADD COLUMN IF NOT EXISTS property_id uuid REFERENCES scheduler.hotel_properties(id);
ALTER TABLE scheduler.hotel_reservations ADD COLUMN IF NOT EXISTS guest_id uuid REFERENCES scheduler.hotel_guests(id);
CREATE INDEX IF NOT EXISTS hotel_rooms_property ON scheduler.hotel_rooms (tenant_id, property_id);
CREATE INDEX IF NOT EXISTS hotel_reservations_property ON scheduler.hotel_reservations (tenant_id, property_id, check_in);
CREATE INDEX IF NOT EXISTS hotel_reservations_guest ON scheduler.hotel_reservations (guest_id) WHERE guest_id IS NOT NULL;

ALTER TABLE scheduler.hotel_properties ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_guests ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.hotel_property_rates ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.hotel_properties, scheduler.hotel_guests, scheduler.hotel_property_rates FROM PUBLIC, anon, authenticated;

-- Find or add the shared guest profile for a stay's contact details
CREATE OR REPLACE FUNCTION scheduler.hotel_guest_for(p_tenant uuid, p_name text, p_email text, p_phone text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  g uuid;
  em text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  ph text := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), '');
BEGIN
  IF coalesce(btrim(p_name), '') = '' THEN RETURN NULL; END IF;
  IF em IS NOT NULL THEN
    SELECT id INTO g FROM scheduler.hotel_guests WHERE tenant_id = p_tenant AND lower(email) = em;
  END IF;
  IF g IS NULL AND ph IS NOT NULL THEN
    SELECT id INTO g FROM scheduler.hotel_guests WHERE tenant_id = p_tenant AND phone = ph AND (em IS NULL OR email IS NULL) ORDER BY created_at LIMIT 1;
  END IF;
  IF g IS NULL THEN
    INSERT INTO scheduler.hotel_guests (tenant_id, name, email, phone) VALUES (p_tenant, btrim(p_name), em, ph)
      ON CONFLICT (tenant_id, lower(email)) WHERE email IS NOT NULL DO UPDATE SET updated_at = now()
      RETURNING id INTO g;
  ELSE
    UPDATE scheduler.hotel_guests SET email = coalesce(email, em), phone = coalesce(phone, ph), updated_at = now() WHERE id = g;
  END IF;
  RETURN g;
END $$;

-- Every stay (desk, channel or CSV) gets its property from its room and a shared guest profile.
-- A stay that belongs to a property can't be moved into a room of another property.
CREATE OR REPLACE FUNCTION scheduler.hotel_chain_stamp()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE room_prop uuid;
BEGIN
  IF NEW.room_id IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.room_id IS DISTINCT FROM OLD.room_id) THEN
    SELECT property_id INTO room_prop FROM scheduler.hotel_rooms WHERE id = NEW.room_id;
    IF TG_OP = 'UPDATE' AND OLD.property_id IS NOT NULL AND room_prop IS DISTINCT FROM OLD.property_id THEN
      RAISE EXCEPTION 'That room is in a different property. Pick a room in the same property, or cancel and rebook.';
    END IF;
    NEW.property_id := coalesce(room_prop, NEW.property_id);
  END IF;
  IF NEW.guest_id IS NULL OR (TG_OP = 'UPDATE' AND (NEW.guest_email IS DISTINCT FROM OLD.guest_email OR NEW.guest_phone IS DISTINCT FROM OLD.guest_phone)) THEN
    NEW.guest_id := scheduler.hotel_guest_for(NEW.tenant_id, NEW.guest_name, NEW.guest_email, NEW.guest_phone);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS a_hotel_chain_stamp ON scheduler.hotel_reservations;
CREATE TRIGGER a_hotel_chain_stamp BEFORE INSERT OR UPDATE ON scheduler.hotel_reservations
  FOR EACH ROW EXECUTE FUNCTION scheduler.hotel_chain_stamp();

-- Effective nightly price of a plan at a property (its pushed price if any, else the plan's own)
CREATE OR REPLACE FUNCTION scheduler.hotel_rate_at(p_plan uuid, p_property uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(
    (SELECT r.nightly_rate FROM scheduler.hotel_property_rates r WHERE r.rate_plan_id = p_plan AND r.property_id = p_property AND r.is_active),
    (SELECT p.nightly_rate FROM scheduler.hotel_rate_plans p WHERE p.id = p_plan));
$$;

-- Plans a property can sell: its own, plus central ones (no property) that were pushed to it or apply everywhere
CREATE OR REPLACE FUNCTION scheduler.hotel_plan_allowed(p_plan scheduler.hotel_rate_plans, p_property uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p_plan.is_active AND (p_plan.property_id IS NOT DISTINCT FROM p_property OR p_plan.property_id IS NULL)
    AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_property_rates r WHERE r.rate_plan_id = p_plan.id AND r.property_id = p_property AND NOT r.is_active);
$$;

CREATE OR REPLACE FUNCTION scheduler.hotel_chain_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'properties', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object(
        'rooms', (SELECT count(*) FROM scheduler.hotel_rooms r WHERE r.property_id = p.id AND r.is_active)) ORDER BY p.name)
      FROM scheduler.hotel_properties p WHERE p.tenant_id = p_tenant), '[]'),
    'property_rates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'property_id', r.property_id, 'rate_plan_id', r.rate_plan_id,
        'nightly_rate', r.nightly_rate, 'is_active', r.is_active, 'pushed_at', r.pushed_at))
      FROM scheduler.hotel_property_rates r WHERE r.tenant_id = p_tenant), '[]'),
    'unplaced_rooms', (SELECT count(*) FROM scheduler.hotel_rooms r WHERE r.tenant_id = p_tenant AND r.property_id IS NULL AND r.is_active)
  );
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_property(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.hotel_properties;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the property a name'; END IF;
  IF coalesce(btrim(p_data->>'code'), '') = '' THEN RAISE EXCEPTION 'Give the property a short code, like LHR or DXB1'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO scheduler.hotel_properties (tenant_id, code, name, city, address, phone)
      VALUES (p_tenant, upper(btrim(p_data->>'code')), btrim(p_data->>'name'), nullif(btrim(p_data->>'city'), ''),
        nullif(btrim(p_data->>'address'), ''), nullif(btrim(p_data->>'phone'), ''))
      RETURNING * INTO p;
  ELSE
    UPDATE scheduler.hotel_properties SET code = upper(btrim(p_data->>'code')), name = btrim(p_data->>'name'),
        city = nullif(btrim(p_data->>'city'), ''), address = nullif(btrim(p_data->>'address'), ''), phone = nullif(btrim(p_data->>'phone'), ''),
        is_active = coalesce((p_data->>'is_active')::boolean, is_active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO p;
    IF NOT FOUND THEN RAISE EXCEPTION 'Property not found'; END IF;
  END IF;
  RETURN to_jsonb(p);
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'Another property already uses the code %', upper(btrim(p_data->>'code'));
END $$;

-- Save a room through the round-2 function, then place it in a property.
-- A room with stays booked can't change property (its stays would move with it).
CREATE OR REPLACE FUNCTION scheduler.hotel_chain_save_room(p_tenant uuid, p_id uuid, p_property uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved jsonb; old_prop uuid;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF p_property IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = p_property AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Property not found';
  END IF;
  IF p_id IS NOT NULL THEN
    SELECT property_id INTO old_prop FROM scheduler.hotel_rooms WHERE id = p_id AND tenant_id = p_tenant;
    IF old_prop IS DISTINCT FROM p_property AND EXISTS (SELECT 1 FROM scheduler.hotel_reservations
         WHERE room_id = p_id AND status IN ('booked', 'checked_in') AND property_id IS NOT NULL) THEN
      RAISE EXCEPTION 'This room has stays booked at its current property. Move them first.';
    END IF;
  END IF;
  saved := scheduler.hotel_save_room(p_tenant, p_id, p_data);
  UPDATE scheduler.hotel_rooms SET property_id = p_property WHERE id = (saved->>'id')::uuid;
  -- Stays already in this room follow it when it is first placed
  UPDATE scheduler.hotel_reservations SET property_id = p_property
    WHERE room_id = (saved->>'id')::uuid AND property_id IS NULL;
  RETURN saved || jsonb_build_object('property_id', p_property);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_chain_save_rate_plan(p_tenant uuid, p_id uuid, p_property uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved jsonb;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF p_property IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = p_property AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Property not found';
  END IF;
  saved := scheduler.hotel_save_rate_plan(p_tenant, p_id, p_data);
  UPDATE scheduler.hotel_rate_plans SET property_id = p_property WHERE id = (saved->>'id')::uuid;
  RETURN saved || jsonb_build_object('property_id', p_property);
END $$;

-- Push a central rate plan to properties. p_rate NULL keeps each property at the central price.
CREATE OR REPLACE FUNCTION scheduler.hotel_push_rate(p_tenant uuid, p_plan uuid, p_properties uuid[], p_rate numeric DEFAULT NULL, p_active boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE plan scheduler.hotel_rate_plans; n int;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  SELECT * INTO plan FROM scheduler.hotel_rate_plans WHERE id = p_plan AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rate plan not found'; END IF;
  IF plan.property_id IS NOT NULL THEN RAISE EXCEPTION 'Only central rate plans (not tied to one property) can be pushed'; END IF;
  IF coalesce(array_length(p_properties, 1), 0) = 0 THEN RAISE EXCEPTION 'Choose at least one property'; END IF;
  IF p_rate IS NOT NULL AND p_rate < 0 THEN RAISE EXCEPTION 'Enter a price of zero or more'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(p_properties) x LEFT JOIN scheduler.hotel_properties p ON p.id = x AND p.tenant_id = p_tenant WHERE p.id IS NULL) THEN
    RAISE EXCEPTION 'Property not found';
  END IF;
  INSERT INTO scheduler.hotel_property_rates (tenant_id, property_id, rate_plan_id, nightly_rate, is_active, pushed_by)
    SELECT p_tenant, x, plan.id, round(coalesce(p_rate, plan.nightly_rate), 2), coalesce(p_active, true), auth.uid() FROM unnest(p_properties) x
  ON CONFLICT (property_id, rate_plan_id) DO UPDATE
    SET nightly_rate = excluded.nightly_rate, is_active = excluded.is_active, pushed_by = excluded.pushed_by, pushed_at = now();
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('pushed', n, 'plan', plan.name, 'room_type', plan.room_type);
END $$;

-- Book a stay at one property: picks a free room there and the property's price, then uses the round-2 booking path
CREATE OR REPLACE FUNCTION scheduler.hotel_chain_save_reservation(p_tenant uuid, p_id uuid, p_property uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d jsonb := coalesce(p_data, '{}');
  prev scheduler.hotel_reservations;
  plan scheduler.hotel_rate_plans;
  ci date := (d->>'check_in')::date;
  co date := (d->>'check_out')::date;
  rtype text := nullif(btrim(d->>'room_type'), '');
  room uuid := nullif(d->>'room_id', '')::uuid;
  room_prop uuid;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_property IS NULL THEN
    RETURN scheduler.hotel_save_reservation(p_tenant, p_id, d);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = p_property AND tenant_id = p_tenant AND is_active) THEN
    RAISE EXCEPTION 'Property not found';
  END IF;
  IF ci IS NULL OR co IS NULL OR co <= ci THEN RAISE EXCEPTION 'Enter the arrival and a later departure date'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO prev FROM scheduler.hotel_reservations WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
    IF prev.property_id IS NOT NULL AND prev.property_id <> p_property THEN
      RAISE EXCEPTION 'This stay is at another property. Cancel it and book again at the new property.';
    END IF;
  END IF;

  -- Same lock the booking path takes, so the room picked here is still free when it is written
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':hotel', 0));

  IF room IS NOT NULL THEN
    SELECT property_id, room_type INTO room_prop, rtype FROM scheduler.hotel_rooms WHERE id = room AND tenant_id = p_tenant AND is_active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Room not found'; END IF;
    IF room_prop IS DISTINCT FROM p_property THEN RAISE EXCEPTION 'That room is in a different property'; END IF;
  END IF;
  IF nullif(d->>'rate_plan_id', '') IS NOT NULL THEN
    SELECT * INTO plan FROM scheduler.hotel_rate_plans WHERE id = (d->>'rate_plan_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND OR NOT scheduler.hotel_plan_allowed(plan, p_property) THEN RAISE EXCEPTION 'That rate isn''t offered at this property'; END IF;
    rtype := coalesce(rtype, plan.room_type);
  END IF;
  rtype := coalesce(rtype, prev.room_type);
  IF rtype IS NULL THEN RAISE EXCEPTION 'Choose a room or a room type'; END IF;

  IF room IS NULL AND prev.room_id IS NOT NULL AND prev.room_type = rtype
     AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_reservations x WHERE x.room_id = prev.room_id AND x.id <> prev.id AND x.status IN ('booked', 'checked_in')
       AND daterange(x.check_in, x.check_out, '[)') && daterange(ci, co, '[)')) THEN
    room := prev.room_id;
  END IF;
  IF room IS NULL THEN
    SELECT r.id INTO room FROM scheduler.hotel_rooms r
      WHERE r.tenant_id = p_tenant AND r.property_id = p_property AND r.room_type = rtype AND r.is_active
        AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_reservations v WHERE v.room_id = r.id AND v.status IN ('booked', 'checked_in')
          AND v.id IS DISTINCT FROM p_id AND daterange(v.check_in, v.check_out, '[)') && daterange(ci, co, '[)'))
      ORDER BY r.number LIMIT 1;
    IF room IS NULL THEN RAISE EXCEPTION 'No % room is free at this property for all of those nights', rtype; END IF;
  END IF;

  -- The property's own price for the plan (or the cheapest plan it sells for the type)
  IF nullif(d->>'nightly_rate', '') IS NULL THEN
    IF plan.id IS NULL AND prev.id IS NULL THEN
      SELECT p.* INTO plan FROM scheduler.hotel_rate_plans p
        WHERE p.tenant_id = p_tenant AND p.room_type = rtype AND scheduler.hotel_plan_allowed(p, p_property)
        ORDER BY scheduler.hotel_rate_at(p.id, p_property) LIMIT 1;
    END IF;
    IF plan.id IS NOT NULL THEN
      d := d || jsonb_build_object('rate_plan_id', plan.id, 'nightly_rate', scheduler.hotel_rate_at(plan.id, p_property));
    END IF;
  END IF;
  d := d || jsonb_build_object('room_id', room, 'room_type', rtype);
  RETURN scheduler.hotel_save_reservation(p_tenant, p_id, d);
END $$;

-- Occupancy, ADR and RevPAR per property and for the whole chain, over [p_from, p_to)
CREATE OR REPLACE FUNCTION scheduler.hotel_chain_dashboard(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  days int;
  rows jsonb;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from THEN RAISE EXCEPTION 'Choose a start date before the end date'; END IF;
  days := p_to - p_from;
  IF days > 366 THEN RAISE EXCEPTION 'Choose up to a year at a time'; END IF;

  WITH props AS (
    SELECT p.id, p.code, p.name, p.city FROM scheduler.hotel_properties p WHERE p.tenant_id = p_tenant
    UNION ALL
    SELECT NULL, '', 'Not in a property', NULL
      WHERE EXISTS (SELECT 1 FROM scheduler.hotel_rooms r WHERE r.tenant_id = p_tenant AND r.property_id IS NULL)
         OR EXISTS (SELECT 1 FROM scheduler.hotel_reservations v WHERE v.tenant_id = p_tenant AND v.property_id IS NULL
                      AND v.check_in < p_to AND v.check_out > p_from AND v.status IN ('booked', 'checked_in', 'checked_out'))
  ), stays AS (
    SELECT v.property_id,
      greatest(0, least(v.check_out, p_to) - greatest(v.check_in, p_from)) AS nights,
      v.nightly_rate, v.status
    FROM scheduler.hotel_reservations v
    WHERE v.tenant_id = p_tenant AND v.status IN ('booked', 'checked_in', 'checked_out')
      AND v.check_in < p_to AND v.check_out > p_from
  ), per AS (
    SELECT pr.id, pr.code, pr.name, pr.city,
      (SELECT count(*) FROM scheduler.hotel_rooms r WHERE r.tenant_id = p_tenant AND r.is_active AND r.property_id IS NOT DISTINCT FROM pr.id)::int AS rooms,
      coalesce((SELECT sum(s.nights) FROM stays s WHERE s.property_id IS NOT DISTINCT FROM pr.id), 0)::int AS sold,
      coalesce((SELECT sum(s.nights) FROM stays s WHERE s.property_id IS NOT DISTINCT FROM pr.id AND s.status <> 'booked'), 0)::int AS stayed,
      coalesce((SELECT sum(round(s.nights * s.nightly_rate, 2)) FROM stays s WHERE s.property_id IS NOT DISTINCT FROM pr.id), 0) AS revenue,
      (SELECT count(*) FROM scheduler.hotel_reservations v WHERE v.tenant_id = p_tenant AND v.status = 'checked_in' AND v.property_id IS NOT DISTINCT FROM pr.id)::int AS in_house
    FROM props pr
  )
  SELECT jsonb_agg(jsonb_build_object('property_id', id, 'code', code, 'name', name, 'city', city, 'rooms', rooms, 'in_house', in_house,
      'available_nights', rooms * days, 'sold_nights', sold, 'stayed_nights', stayed, 'room_revenue', revenue,
      'occupancy', CASE WHEN rooms * days > 0 THEN round(100.0 * sold / (rooms * days), 1) END,
      'adr', CASE WHEN sold > 0 THEN round(revenue / sold, 2) END,
      'revpar', CASE WHEN rooms * days > 0 THEN round(revenue / (rooms * days), 2) END) ORDER BY id IS NULL, name)
  INTO rows FROM per;

  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'days', days, 'currency', accounting.base_currency(p_tenant),
    'properties', coalesce(rows, '[]'),
    'total', (SELECT jsonb_build_object('rooms', sum((x->>'rooms')::int), 'in_house', sum((x->>'in_house')::int),
        'available_nights', sum((x->>'available_nights')::int), 'sold_nights', sum((x->>'sold_nights')::int),
        'room_revenue', sum((x->>'room_revenue')::numeric),
        'occupancy', CASE WHEN sum((x->>'available_nights')::int) > 0 THEN round(100.0 * sum((x->>'sold_nights')::int) / sum((x->>'available_nights')::int), 1) END,
        'adr', CASE WHEN sum((x->>'sold_nights')::int) > 0 THEN round(sum((x->>'room_revenue')::numeric) / sum((x->>'sold_nights')::int), 2) END,
        'revpar', CASE WHEN sum((x->>'available_nights')::int) > 0 THEN round(sum((x->>'room_revenue')::numeric) / sum((x->>'available_nights')::int), 2) END)
      FROM jsonb_array_elements(coalesce(rows, '[]')) x));
END $$;

-- Guest list (and links any older stays that have no profile yet)
CREATE OR REPLACE FUNCTION scheduler.hotel_guests_list(p_tenant uuid, p_search text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  UPDATE scheduler.hotel_reservations v SET guest_id = scheduler.hotel_guest_for(v.tenant_id, v.guest_name, v.guest_email, v.guest_phone)
    WHERE v.tenant_id = p_tenant AND v.guest_id IS NULL;
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY x->>'last_stay' DESC NULLS LAST, x->>'name') FROM (
    SELECT to_jsonb(g) || jsonb_build_object(
      'stays', count(v.id) FILTER (WHERE v.status IN ('booked', 'checked_in', 'checked_out')),
      'nights', coalesce(sum(v.check_out - v.check_in) FILTER (WHERE v.status IN ('checked_in', 'checked_out')), 0),
      'spend', coalesce(sum(round((v.check_out - v.check_in) * v.nightly_rate, 2)) FILTER (WHERE v.status IN ('checked_in', 'checked_out')), 0),
      'properties', count(DISTINCT v.property_id),
      'last_stay', max(v.check_in)) AS x
    FROM scheduler.hotel_guests g LEFT JOIN scheduler.hotel_reservations v ON v.guest_id = g.id
    WHERE g.tenant_id = p_tenant AND (q IS NULL OR g.name ILIKE '%' || q || '%' OR g.email ILIKE '%' || q || '%' OR g.phone ILIKE '%' || q || '%')
    GROUP BY g.id LIMIT 500) s), '[]');
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_guest_profile(p_tenant uuid, p_guest uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE g scheduler.hotel_guests;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO g FROM scheduler.hotel_guests WHERE id = p_guest AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Guest not found'; END IF;
  RETURN jsonb_build_object('guest', to_jsonb(g),
    'stays', coalesce((SELECT jsonb_agg(scheduler.hotel_res_json(v) || jsonb_build_object('property', p.name) ORDER BY v.check_in DESC)
      FROM scheduler.hotel_reservations v LEFT JOIN scheduler.hotel_properties p ON p.id = v.property_id
      WHERE v.guest_id = g.id AND v.tenant_id = p_tenant), '[]'));
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_guest(p_tenant uuid, p_guest uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g scheduler.hotel_guests;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the guest''s name'; END IF;
  UPDATE scheduler.hotel_guests SET name = btrim(p_data->>'name'), email = nullif(lower(btrim(p_data->>'email')), ''),
      phone = nullif(regexp_replace(coalesce(p_data->>'phone', ''), '[^0-9+]', '', 'g'), ''),
      is_vip = coalesce((p_data->>'is_vip')::boolean, is_vip), preferences = nullif(btrim(p_data->>'preferences'), ''),
      notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
    WHERE id = p_guest AND tenant_id = p_tenant RETURNING * INTO g;
  IF NOT FOUND THEN RAISE EXCEPTION 'Guest not found'; END IF;
  RETURN to_jsonb(g);
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'Another guest profile already has that email';
END $$;

-- =====================================================================================
-- 2. CAR DEALERS
-- =====================================================================================

CREATE TABLE IF NOT EXISTS field.dealer_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  post_stock boolean NOT NULL DEFAULT true,
  stock_account_id uuid REFERENCES accounting.accounts(id),
  cost_account_id uuid REFERENCES accounting.accounts(id),
  test_drive_minutes int NOT NULL DEFAULT 30 CHECK (test_drive_minutes BETWEEN 10 AND 480),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.dealer_vehicles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stock_number int NOT NULL,
  vin text NOT NULL CHECK (length(vin) BETWEEN 11 AND 17),
  registration text,
  make text NOT NULL,
  model text NOT NULL,
  variant text,
  year int CHECK (year IS NULL OR year BETWEEN 1900 AND 2100),
  colour text,
  mileage int CHECK (mileage IS NULL OR mileage >= 0),
  purchase_cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (purchase_cost >= 0),
  purchased_on date,
  bought_from text,
  asking_price numeric(14,2) CHECK (asking_price IS NULL OR asking_price >= 0),
  status text NOT NULL DEFAULT 'in_stock' CHECK (status IN ('incoming', 'in_stock', 'reserved', 'sold')),
  source text NOT NULL DEFAULT 'purchase' CHECK (source IN ('purchase', 'trade_in')),
  trade_in_deal_id uuid,
  sold_deal_id uuid,
  sold_on date,
  workshop_vehicle_id uuid REFERENCES field.workshop_vehicles(id) ON DELETE SET NULL,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, stock_number)
);
-- One live stock record per VIN (a car sold and later traded back in gets a new record)
CREATE UNIQUE INDEX IF NOT EXISTS dealer_vehicles_live_vin ON field.dealer_vehicles (tenant_id, vin) WHERE status <> 'sold';

CREATE TABLE IF NOT EXISTS field.dealer_recon_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id uuid NOT NULL REFERENCES field.dealer_vehicles(id) ON DELETE CASCADE,
  description text NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  spent_on date NOT NULL DEFAULT current_date,
  job_id uuid REFERENCES field.jobs(id) ON DELETE SET NULL,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.dealer_deals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  vehicle_id uuid NOT NULL REFERENCES field.dealer_vehicles(id),
  customer_id uuid REFERENCES accounting.customers(id),
  customer_name text NOT NULL,
  customer_email text,
  customer_phone text,
  sale_price numeric(14,2) NOT NULL CHECK (sale_price > 0),
  trade_in_vehicle_id uuid REFERENCES field.dealer_vehicles(id),
  trade_in_value numeric(14,2) NOT NULL DEFAULT 0 CHECK (trade_in_value >= 0),
  finance_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (finance_amount >= 0),
  finance_company text,
  deposit numeric(14,2) NOT NULL DEFAULT 0 CHECK (deposit >= 0),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'invoiced', 'cancelled')),
  invoice_id uuid REFERENCES accounting.invoices(id),
  stock_entry_id uuid,
  notes text,
  salesperson uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  invoiced_at timestamptz,
  UNIQUE (tenant_id, number)
);
-- A car can be on only one open deal at a time
CREATE UNIQUE INDEX IF NOT EXISTS dealer_deals_one_open ON field.dealer_deals (vehicle_id) WHERE status = 'draft';

CREATE TABLE IF NOT EXISTS field.dealer_deal_addons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  deal_id uuid NOT NULL REFERENCES field.dealer_deals(id) ON DELETE CASCADE,
  description text NOT NULL,
  price numeric(14,2) NOT NULL CHECK (price >= 0),
  cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (cost >= 0),
  position int NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS field.dealer_test_drives (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id uuid NOT NULL REFERENCES field.dealer_vehicles(id) ON DELETE CASCADE,
  customer_name text NOT NULL,
  customer_phone text,
  customer_email text,
  licence_checked boolean NOT NULL DEFAULT false,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'booked' CHECK (status IN ('booked', 'done', 'no_show', 'cancelled')),
  outcome text,
  staff_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at)
);
ALTER TABLE field.dealer_test_drives DROP CONSTRAINT IF EXISTS dealer_no_double_drive;
ALTER TABLE field.dealer_test_drives ADD CONSTRAINT dealer_no_double_drive
  EXCLUDE USING gist (vehicle_id extensions.gist_uuid_ops WITH =, tstzrange(starts_at, ends_at, '[)') WITH &&)
  WHERE (status = 'booked');

ALTER TABLE field.dealer_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.dealer_vehicles ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.dealer_recon_costs ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.dealer_deals ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.dealer_deal_addons ENABLE ROW LEVEL SECURITY;
ALTER TABLE field.dealer_test_drives ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON field.dealer_settings, field.dealer_vehicles, field.dealer_recon_costs, field.dealer_deals,
  field.dealer_deal_addons, field.dealer_test_drives FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION field.dealer_vehicle_json(v field.dealer_vehicles)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH c AS (SELECT coalesce(sum(amount), 0) AS recon FROM field.dealer_recon_costs WHERE vehicle_id = v.id),
  d AS (SELECT * FROM field.dealer_deals WHERE id = v.sold_deal_id),
  a AS (SELECT coalesce(sum(price - cost), 0) AS addon_margin FROM field.dealer_deal_addons WHERE deal_id = v.sold_deal_id)
  SELECT to_jsonb(v) - 'created_by' || jsonb_build_object(
    'recon_cost', c.recon,
    'total_cost', v.purchase_cost + c.recon,
    'days_in_stock', CASE WHEN v.status <> 'incoming' THEN coalesce(v.sold_on, current_date) - coalesce(v.purchased_on, v.created_at::date) END,
    'sale_price', (SELECT sale_price FROM d),
    'sold_to', (SELECT customer_name FROM d),
    'deal_number', (SELECT number FROM d),
    'open_deal_id', (SELECT x.id FROM field.dealer_deals x WHERE x.vehicle_id = v.id AND x.status = 'draft'),
    'vehicle_profit', (SELECT d.sale_price - v.purchase_cost - c.recon FROM d),
    'profit', (SELECT d.sale_price - v.purchase_cost - c.recon + a.addon_margin FROM d),
    'workshop_plate', (SELECT w.plate FROM field.workshop_vehicles w WHERE w.id = v.workshop_vehicle_id))
  FROM c, a;
$$;

CREATE OR REPLACE FUNCTION field.dealer_deal_json(d field.dealer_deals)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH a AS (SELECT coalesce(sum(price), 0) AS price, coalesce(sum(cost), 0) AS cost FROM field.dealer_deal_addons WHERE deal_id = d.id),
  v AS (SELECT * FROM field.dealer_vehicles WHERE id = d.vehicle_id),
  r AS (SELECT coalesce(sum(amount), 0) AS recon FROM field.dealer_recon_costs WHERE vehicle_id = d.vehicle_id)
  SELECT to_jsonb(d) - 'created_by' || jsonb_build_object(
    'vehicle', (SELECT jsonb_build_object('id', v.id, 'stock_number', v.stock_number, 'vin', v.vin, 'make', v.make, 'model', v.model, 'variant', v.variant,
       'year', v.year, 'mileage', v.mileage, 'registration', v.registration, 'asking_price', v.asking_price, 'purchase_cost', v.purchase_cost, 'status', v.status) FROM v),
    'trade_in', (SELECT jsonb_build_object('id', t.id, 'vin', t.vin, 'make', t.make, 'model', t.model, 'year', t.year, 'mileage', t.mileage,
       'registration', t.registration, 'status', t.status) FROM field.dealer_vehicles t WHERE t.id = d.trade_in_vehicle_id),
    'addons', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'description', x.description, 'price', x.price, 'cost', x.cost) ORDER BY x.position)
       FROM field.dealer_deal_addons x WHERE x.deal_id = d.id), '[]'),
    'addons_total', a.price,
    'total', d.sale_price + a.price,
    'invoice_total', d.sale_price + a.price - d.trade_in_value,
    'customer_to_pay', d.sale_price + a.price - d.trade_in_value - d.finance_amount - d.deposit,
    'vehicle_cost', (SELECT v.purchase_cost FROM v) + r.recon,
    'recon_cost', r.recon,
    'profit', d.sale_price - (SELECT v.purchase_cost FROM v) - r.recon + a.price - a.cost,
    'invoice_number', (SELECT i.invoice_number FROM accounting.invoices i WHERE i.id = d.invoice_id),
    'invoice_status', (SELECT i.status FROM accounting.invoices i WHERE i.id = d.invoice_id))
  FROM a, r;
$$;

CREATE OR REPLACE FUNCTION field.dealer_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s field.dealer_settings;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO s FROM field.dealer_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'vehicles', coalesce((SELECT jsonb_agg(field.dealer_vehicle_json(v) ORDER BY v.status = 'sold', v.stock_number DESC)
      FROM field.dealer_vehicles v WHERE v.tenant_id = p_tenant AND (v.status <> 'sold' OR v.sold_on >= current_date - 365)), '[]'),
    'deals', coalesce((SELECT jsonb_agg(field.dealer_deal_json(d) ORDER BY d.number DESC)
      FROM (SELECT * FROM field.dealer_deals WHERE tenant_id = p_tenant ORDER BY number DESC LIMIT 200) d), '[]'),
    'test_drives', coalesce((SELECT jsonb_agg(to_jsonb(t) - 'created_by' || jsonb_build_object(
        'vehicle', v.year || ' ' || v.make || ' ' || v.model, 'stock_number', v.stock_number) ORDER BY t.starts_at)
      FROM field.dealer_test_drives t JOIN field.dealer_vehicles v ON v.id = t.vehicle_id
      WHERE t.tenant_id = p_tenant AND t.starts_at >= current_date - 30), '[]'),
    'settings', jsonb_build_object('post_stock', coalesce(s.post_stock, true),
      'stock_account_id', coalesce(s.stock_account_id, accounting.account_by_code(p_tenant, '1400')),
      'cost_account_id', coalesce(s.cost_account_id, accounting.account_by_code(p_tenant, '5000')),
      'test_drive_minutes', coalesce(s.test_drive_minutes, 30)),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type, 'is_cash', a.is_cash) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND (a.is_cash OR a.type IN ('asset', 'expense'))), '[]'),
    'currency', accounting.base_currency(p_tenant),
    'is_manager', field.is_manager(p_tenant)
  );
END $$;

CREATE OR REPLACE FUNCTION field.dealer_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE st uuid := nullif(p_data->>'stock_account_id', '')::uuid; co uuid := nullif(p_data->>'cost_account_id', '')::uuid;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF st IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = st AND tenant_id = p_tenant AND type = 'asset') THEN
    RAISE EXCEPTION 'Choose an asset account for vehicle stock';
  END IF;
  IF co IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = co AND tenant_id = p_tenant AND type = 'expense') THEN
    RAISE EXCEPTION 'Choose an expense account for the cost of cars sold';
  END IF;
  INSERT INTO field.dealer_settings (tenant_id, post_stock, stock_account_id, cost_account_id, test_drive_minutes)
    VALUES (p_tenant, coalesce((p_data->>'post_stock')::boolean, true), st, co, coalesce(nullif(p_data->>'test_drive_minutes', '')::int, 30))
  ON CONFLICT (tenant_id) DO UPDATE SET post_stock = excluded.post_stock, stock_account_id = excluded.stock_account_id,
    cost_account_id = excluded.cost_account_id, test_drive_minutes = excluded.test_drive_minutes, updated_at = now();
  RETURN field.dealer_overview(p_tenant)->'settings';
END $$;

-- Shared by the stock screen and trade-ins on a deal
CREATE OR REPLACE FUNCTION field.dealer_write_vehicle(p_tenant uuid, p_id uuid, p_data jsonb, p_source text, p_status text)
RETURNS field.dealer_vehicles LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v field.dealer_vehicles;
  v_vin text := field.workshop_plate_key(p_data->>'vin');
  next_no int;
BEGIN
  IF length(v_vin) NOT BETWEEN 11 AND 17 THEN RAISE EXCEPTION 'Enter the VIN (11 to 17 letters and numbers)'; END IF;
  IF coalesce(btrim(p_data->>'make'), '') = '' OR coalesce(btrim(p_data->>'model'), '') = '' THEN RAISE EXCEPTION 'Enter the make and model'; END IF;
  IF coalesce(nullif(p_data->>'purchase_cost', '')::numeric, 0) < 0 THEN RAISE EXCEPTION 'The purchase cost can''t be negative'; END IF;
  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':dealer_stock', 0));
    SELECT coalesce(max(stock_number), 0) + 1 INTO next_no FROM field.dealer_vehicles WHERE tenant_id = p_tenant;
    INSERT INTO field.dealer_vehicles (tenant_id, stock_number, vin, registration, make, model, variant, year, colour, mileage,
        purchase_cost, purchased_on, bought_from, asking_price, status, source, notes, created_by)
      VALUES (p_tenant, next_no, v_vin, nullif(upper(btrim(p_data->>'registration')), ''), btrim(p_data->>'make'), btrim(p_data->>'model'),
        nullif(btrim(p_data->>'variant'), ''), nullif(p_data->>'year', '')::int, nullif(btrim(p_data->>'colour'), ''), nullif(p_data->>'mileage', '')::int,
        round(coalesce(nullif(p_data->>'purchase_cost', '')::numeric, 0), 2),
        CASE WHEN p_status = 'incoming' THEN NULL ELSE coalesce(nullif(p_data->>'purchased_on', '')::date, current_date) END,
        nullif(btrim(p_data->>'bought_from'), ''), round(nullif(p_data->>'asking_price', '')::numeric, 2), p_status, p_source,
        nullif(btrim(p_data->>'notes'), ''), auth.uid())
      RETURNING * INTO v;
  ELSE
    SELECT * INTO v FROM field.dealer_vehicles WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
    IF v.status = 'sold' THEN RAISE EXCEPTION 'This car is sold, so its record is closed'; END IF;
    UPDATE field.dealer_vehicles SET vin = v_vin, registration = nullif(upper(btrim(p_data->>'registration')), ''),
        make = btrim(p_data->>'make'), model = btrim(p_data->>'model'), variant = nullif(btrim(p_data->>'variant'), ''),
        year = nullif(p_data->>'year', '')::int, colour = nullif(btrim(p_data->>'colour'), ''), mileage = nullif(p_data->>'mileage', '')::int,
        -- A trade-in's cost is fixed by its deal
        purchase_cost = CASE WHEN v.source = 'trade_in' AND v.status <> 'incoming' THEN purchase_cost
          ELSE round(coalesce(nullif(p_data->>'purchase_cost', '')::numeric, purchase_cost), 2) END,
        purchased_on = coalesce(nullif(p_data->>'purchased_on', '')::date, purchased_on),
        bought_from = nullif(btrim(p_data->>'bought_from'), ''), asking_price = round(nullif(p_data->>'asking_price', '')::numeric, 2),
        notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
      WHERE id = v.id RETURNING * INTO v;
  END IF;
  RETURN v;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'A car with VIN % is already in stock', v_vin;
END $$;

CREATE OR REPLACE FUNCTION field.dealer_save_vehicle(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  RETURN field.dealer_vehicle_json(field.dealer_write_vehicle(p_tenant, p_id, p_data, 'purchase', 'in_stock'));
END $$;

CREATE OR REPLACE FUNCTION field.dealer_vehicle(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.dealer_vehicles;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  RETURN jsonb_build_object('vehicle', field.dealer_vehicle_json(v),
    'costs', coalesce((SELECT jsonb_agg(to_jsonb(c) - 'created_by' || jsonb_build_object('job_number', j.number, 'job_title', j.title) ORDER BY c.spent_on, c.created_at)
      FROM field.dealer_recon_costs c LEFT JOIN field.jobs j ON j.id = c.job_id WHERE c.vehicle_id = v.id), '[]'),
    'workshop_jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'number', j.number, 'title', j.title, 'status', j.status,
        'costed', EXISTS (SELECT 1 FROM field.dealer_recon_costs c WHERE c.job_id = j.id)) ORDER BY j.number DESC)
      FROM field.jobs j WHERE v.workshop_vehicle_id IS NOT NULL AND j.workshop_vehicle_id = v.workshop_vehicle_id AND j.tenant_id = p_tenant), '[]'),
    'test_drives', coalesce((SELECT jsonb_agg(to_jsonb(t) - 'created_by' ORDER BY t.starts_at DESC) FROM field.dealer_test_drives t WHERE t.vehicle_id = v.id), '[]'));
END $$;

CREATE OR REPLACE FUNCTION field.dealer_add_cost(p_tenant uuid, p_vehicle uuid, p_description text, p_amount numeric, p_date date DEFAULT NULL, p_job uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.dealer_vehicles;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = p_vehicle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  IF v.status = 'sold' THEN RAISE EXCEPTION 'This car is sold. Its costs are closed.'; END IF;
  IF coalesce(btrim(p_description), '') = '' THEN RAISE EXCEPTION 'Say what the work was, like Valet or New tyres'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter what it cost'; END IF;
  IF p_job IS NOT NULL AND NOT EXISTS (SELECT 1 FROM field.jobs WHERE id = p_job AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Job not found'; END IF;
  INSERT INTO field.dealer_recon_costs (tenant_id, vehicle_id, description, amount, spent_on, job_id, created_by)
    VALUES (p_tenant, v.id, left(btrim(p_description), 300), round(p_amount, 2), coalesce(p_date, current_date), p_job, auth.uid());
  RETURN field.dealer_vehicle(p_tenant, v.id);
END $$;

CREATE OR REPLACE FUNCTION field.dealer_remove_cost(p_tenant uuid, p_cost uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c field.dealer_recon_costs;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO c FROM field.dealer_recon_costs WHERE id = p_cost AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cost not found'; END IF;
  IF (SELECT status FROM field.dealer_vehicles WHERE id = c.vehicle_id) = 'sold' THEN RAISE EXCEPTION 'This car is sold. Its costs are closed.'; END IF;
  DELETE FROM field.dealer_recon_costs WHERE id = c.id;
  RETURN field.dealer_vehicle(p_tenant, c.vehicle_id);
END $$;

-- Put the car on the workshop register (found by VIN or plate, else added) so jobs can be booked against it
CREATE OR REPLACE FUNCTION field.dealer_to_workshop(p_tenant uuid, p_vehicle uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.dealer_vehicles; w uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = p_vehicle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  w := v.workshop_vehicle_id;
  IF w IS NULL THEN
    SELECT id INTO w FROM field.workshop_vehicles WHERE tenant_id = p_tenant
      AND (vin = v.vin OR (v.registration IS NOT NULL AND plate = field.workshop_plate_key(v.registration))) LIMIT 1;
  END IF;
  IF w IS NULL THEN
    w := (field.workshop_save_vehicle(p_tenant, NULL, jsonb_build_object('plate', coalesce(v.registration, v.vin), 'vin', v.vin,
      'make', v.make, 'model', v.model, 'year', v.year, 'colour', v.colour, 'odometer_km', v.mileage,
      'notes', 'Dealer stock #' || v.stock_number))->>'id')::uuid;
  END IF;
  UPDATE field.dealer_vehicles SET workshop_vehicle_id = w, updated_at = now() WHERE id = v.id;
  RETURN field.dealer_vehicle(p_tenant, v.id);
END $$;

-- Save the deal sheet (a draft). p_data: vehicle_id, customer_id | customer_name/email/phone, sale_price,
-- trade_in {vin, make, model, year, mileage, registration, value} or null, finance_amount, finance_company, deposit,
-- addons [{description, price, cost}], notes
CREATE OR REPLACE FUNCTION field.dealer_save_deal(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d field.dealer_deals;
  prev field.dealer_deals;
  v field.dealer_vehicles;
  ti jsonb := CASE WHEN jsonb_typeof(p_data->'trade_in') = 'object' AND coalesce(p_data->'trade_in'->>'vin', '') <> '' THEN p_data->'trade_in' END;
  ti_vehicle field.dealer_vehicles;
  cust uuid := nullif(p_data->>'customer_id', '')::uuid;
  cname text := nullif(btrim(p_data->>'customer_name'), '');
  cemail text := nullif(btrim(p_data->>'customer_email'), '');
  cphone text := nullif(btrim(p_data->>'customer_phone'), '');
  price numeric := round(nullif(p_data->>'sale_price', '')::numeric, 2);
  ti_value numeric := round(coalesce(nullif(ti->>'value', '')::numeric, 0), 2);
  fin numeric := round(coalesce(nullif(p_data->>'finance_amount', '')::numeric, 0), 2);
  dep numeric := round(coalesce(nullif(p_data->>'deposit', '')::numeric, 0), 2);
  addons_total numeric;
  next_no int;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO prev FROM field.dealer_deals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
    IF prev.status <> 'draft' THEN RAISE EXCEPTION 'This deal is closed and can''t be changed'; END IF;
  END IF;
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = coalesce(nullif(p_data->>'vehicle_id', '')::uuid, prev.vehicle_id) AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the car being sold'; END IF;
  IF v.status NOT IN ('in_stock', 'reserved') OR (v.status = 'reserved' AND v.id IS DISTINCT FROM prev.vehicle_id) THEN
    RAISE EXCEPTION 'Stock #% isn''t available to sell', v.stock_number;
  END IF;
  IF cust IS NOT NULL THEN
    SELECT name, coalesce(cemail, email), coalesce(cphone, phone) INTO cname, cemail, cphone FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
  END IF;
  IF cname IS NULL THEN RAISE EXCEPTION 'Enter the buyer''s name'; END IF;
  IF coalesce(price, 0) <= 0 THEN RAISE EXCEPTION 'Enter the sale price'; END IF;
  IF ti_value < 0 OR fin < 0 OR dep < 0 THEN RAISE EXCEPTION 'Amounts can''t be negative'; END IF;
  IF ti IS NOT NULL AND ti_value <= 0 THEN RAISE EXCEPTION 'Enter what the trade-in is worth to you'; END IF;
  IF ti IS NOT NULL AND field.workshop_plate_key(ti->>'vin') = v.vin THEN RAISE EXCEPTION 'The trade-in can''t be the car being sold'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(p_data->'addons', '[]')) a
      WHERE coalesce(btrim(a->>'description'), '') = '' OR coalesce(nullif(a->>'price', '')::numeric, -1) < 0 OR coalesce(nullif(a->>'cost', '')::numeric, 0) < 0) THEN
    RAISE EXCEPTION 'Each add-on needs a name and a price of zero or more';
  END IF;
  SELECT coalesce(sum(round(nullif(a->>'price', '')::numeric, 2)), 0) INTO addons_total FROM jsonb_array_elements(coalesce(p_data->'addons', '[]')) a;
  IF price + addons_total - ti_value <= 0 THEN
    RAISE EXCEPTION 'The trade-in is worth more than the sale. Lower its value or raise the price.';
  END IF;
  IF fin + dep > price + addons_total - ti_value THEN
    RAISE EXCEPTION 'Finance and deposit come to more than the buyer owes (%)', price + addons_total - ti_value;
  END IF;

  -- The trade-in car: a stock record waiting to arrive when the deal is invoiced
  IF ti IS NOT NULL THEN
    ti_vehicle := field.dealer_write_vehicle(p_tenant, prev.trade_in_vehicle_id,
      ti || jsonb_build_object('purchase_cost', ti_value, 'bought_from', cname), 'trade_in', 'incoming');
  ELSIF prev.trade_in_vehicle_id IS NOT NULL THEN
    UPDATE field.dealer_deals SET trade_in_vehicle_id = NULL WHERE id = prev.id;
    DELETE FROM field.dealer_vehicles WHERE id = prev.trade_in_vehicle_id AND status = 'incoming';
  END IF;

  IF p_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':dealer_deal', 0));
    SELECT coalesce(max(number), 0) + 1 INTO next_no FROM field.dealer_deals WHERE tenant_id = p_tenant;
    INSERT INTO field.dealer_deals (tenant_id, number, vehicle_id, customer_id, customer_name, customer_email, customer_phone, sale_price,
        trade_in_vehicle_id, trade_in_value, finance_amount, finance_company, deposit, notes, salesperson, created_by)
      VALUES (p_tenant, next_no, v.id, cust, cname, cemail, cphone, price, ti_vehicle.id, ti_value, fin,
        nullif(btrim(p_data->>'finance_company'), ''), dep, nullif(btrim(p_data->>'notes'), ''), auth.uid(), auth.uid())
      RETURNING * INTO d;
  ELSE
    IF prev.vehicle_id <> v.id THEN
      UPDATE field.dealer_vehicles SET status = 'in_stock', updated_at = now() WHERE id = prev.vehicle_id AND status = 'reserved';
    END IF;
    UPDATE field.dealer_deals SET vehicle_id = v.id, customer_id = cust, customer_name = cname, customer_email = cemail, customer_phone = cphone,
        sale_price = price, trade_in_vehicle_id = ti_vehicle.id, trade_in_value = ti_value,
        finance_amount = fin, finance_company = nullif(btrim(p_data->>'finance_company'), ''), deposit = dep,
        notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
      WHERE id = prev.id RETURNING * INTO d;
  END IF;
  IF ti_vehicle.id IS NOT NULL THEN UPDATE field.dealer_vehicles SET trade_in_deal_id = d.id WHERE id = ti_vehicle.id; END IF;

  DELETE FROM field.dealer_deal_addons WHERE deal_id = d.id;
  INSERT INTO field.dealer_deal_addons (tenant_id, deal_id, description, price, cost, position)
    SELECT p_tenant, d.id, left(btrim(a->>'description'), 300), round((a->>'price')::numeric, 2), round(coalesce(nullif(a->>'cost', '')::numeric, 0), 2), n
    FROM jsonb_array_elements(coalesce(p_data->'addons', '[]')) WITH ORDINALITY x(a, n);

  UPDATE field.dealer_vehicles SET status = 'reserved', updated_at = now() WHERE id = v.id;
  RETURN field.dealer_deal_json(d);
END $$;

CREATE OR REPLACE FUNCTION field.dealer_deal(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d field.dealer_deals;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO d FROM field.dealer_deals WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
  RETURN field.dealer_deal_json(d) || jsonb_build_object(
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'code', a.code) ORDER BY a.code)
       FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'currency', accounting.base_currency(p_tenant));
END $$;

CREATE OR REPLACE FUNCTION field.dealer_cancel_deal(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d field.dealer_deals;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO d FROM field.dealer_deals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
  IF d.status <> 'draft' THEN RAISE EXCEPTION 'Only a deal that hasn''t been invoiced can be cancelled. Void the invoice in Accounting instead.'; END IF;
  UPDATE field.dealer_deals SET status = 'cancelled', trade_in_vehicle_id = NULL, updated_at = now() WHERE id = d.id RETURNING * INTO d;
  UPDATE field.dealer_vehicles SET status = 'in_stock', updated_at = now() WHERE id = d.vehicle_id AND status = 'reserved';
  DELETE FROM field.dealer_vehicles WHERE trade_in_deal_id = d.id AND status = 'incoming';
  RETURN field.dealer_deal_json(d);
END $$;

-- Close the deal: one invoice (car, add-ons, less trade-in), the deposit recorded against it, the trade-in taken
-- into stock and the car's cost moved to cost of sales. p_confirm must be true (the screen asks first).
CREATE OR REPLACE FUNCTION field.dealer_invoice_deal(p_tenant uuid, p_id uuid, p_confirm boolean, p_deposit_account uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d field.dealer_deals;
  v field.dealer_vehicles;
  ti field.dealer_vehicles;
  s field.dealer_settings;
  cust uuid;
  inv uuid;
  lines jsonb;
  stock_acct uuid;
  cost_acct uuid;
  revenue_acct uuid;
  entry_lines jsonb := '[]';
  entry uuid;
  w uuid;
  label text;
BEGIN
  PERFORM field.require_editor(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the sale first'; END IF;
  SELECT * INTO d FROM field.dealer_deals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
  IF d.status <> 'draft' THEN RAISE EXCEPTION 'This deal is already %', d.status; END IF;
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = d.vehicle_id FOR UPDATE;
  IF v.status <> 'reserved' THEN RAISE EXCEPTION 'Stock #% isn''t reserved for this deal', v.stock_number; END IF;
  IF d.deposit > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_deposit_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the cash or bank account the deposit went into';
  END IF;
  SELECT * INTO s FROM field.dealer_settings WHERE tenant_id = p_tenant;

  -- The buyer as a customer: the one chosen, else one with the same email, else the same name and no email, else add them
  cust := d.customer_id;
  IF cust IS NULL AND d.customer_email IS NOT NULL THEN
    SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND lower(email) = lower(d.customer_email) LIMIT 1;
  END IF;
  IF cust IS NULL THEN
    SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND lower(name) = lower(d.customer_name) AND email IS NOT DISTINCT FROM d.customer_email LIMIT 1;
  END IF;
  IF cust IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone) VALUES (p_tenant, d.customer_name, d.customer_email, d.customer_phone) RETURNING id INTO cust;
  END IF;

  label := concat_ws(' ', v.year::text, v.make, v.model, v.variant);
  lines := jsonb_build_array(jsonb_build_object('description', left(label || ', VIN ' || v.vin || coalesce(', ' || v.mileage || ' km', ''), 300),
    'quantity', 1, 'unit_price', d.sale_price));
  lines := lines || coalesce((SELECT jsonb_agg(jsonb_build_object('description', a.description, 'quantity', 1, 'unit_price', a.price) ORDER BY a.position)
    FROM field.dealer_deal_addons a WHERE a.deal_id = d.id AND a.price > 0), '[]');
  IF d.trade_in_vehicle_id IS NOT NULL THEN
    SELECT * INTO ti FROM field.dealer_vehicles WHERE id = d.trade_in_vehicle_id FOR UPDATE;
    lines := lines || jsonb_build_array(jsonb_build_object('description',
      left('Less trade-in: ' || concat_ws(' ', ti.year::text, ti.make, ti.model) || ', VIN ' || ti.vin, 300), 'quantity', 1, 'unit_price', -d.trade_in_value));
  END IF;

  inv := accounting.issue_invoice_from_lines(p_tenant, cust, current_date, current_date, NULL, NULL, NULL, lines,
    left('Car sale, deal #' || d.number || ': ' || label || ' to ' || d.customer_name
      || CASE WHEN d.finance_amount > 0 THEN '. Finance ' || d.finance_amount || coalesce(' from ' || d.finance_company, '') ELSE '' END, 500),
    true);

  IF d.deposit > 0 THEN
    PERFORM accounting.record_payment(p_tenant, inv, NULL, p_deposit_account, current_date, d.deposit, 'Deposit, car deal #' || d.number, NULL);
  END IF;

  -- Stock in the books: the trade-in comes in at its value (the invoice took it off sales), the car sold goes out at cost
  IF coalesce(s.post_stock, true) THEN
    stock_acct := coalesce(s.stock_account_id, accounting.account_by_code(p_tenant, '1400'));
    cost_acct := coalesce(s.cost_account_id, accounting.account_by_code(p_tenant, '5000'));
    revenue_acct := accounting.account_by_code(p_tenant, '4000');
    IF ti.id IS NOT NULL THEN
      entry_lines := entry_lines || jsonb_build_array(jsonb_build_object('account_id', stock_acct, 'debit', d.trade_in_value),
        jsonb_build_object('account_id', revenue_acct, 'credit', d.trade_in_value));
    END IF;
    IF v.purchase_cost > 0 THEN
      entry_lines := entry_lines || jsonb_build_array(jsonb_build_object('account_id', cost_acct, 'debit', v.purchase_cost),
        jsonb_build_object('account_id', stock_acct, 'credit', v.purchase_cost));
    END IF;
    entry_lines := (SELECT coalesce(jsonb_agg(x), '[]') FROM jsonb_array_elements(entry_lines) x
      WHERE coalesce((x->>'debit')::numeric, 0) + coalesce((x->>'credit')::numeric, 0) > 0);
    IF jsonb_array_length(entry_lines) >= 2 THEN
      entry := accounting.insert_entry(p_tenant, current_date, left('Car deal #' || d.number || ': stock in and cost of sale', 300),
        'stock_adjustment', d.id, NULL, entry_lines);
    END IF;
  END IF;

  IF ti.id IS NOT NULL THEN
    UPDATE field.dealer_vehicles SET status = 'in_stock', purchase_cost = d.trade_in_value,
      purchased_on = current_date, updated_at = now() WHERE id = ti.id;
  END IF;

  -- The buyer goes on the workshop register so servicing and reminders follow the car
  w := v.workshop_vehicle_id;
  IF w IS NULL THEN
    SELECT id INTO w FROM field.workshop_vehicles WHERE tenant_id = p_tenant
      AND (vin = v.vin OR (v.registration IS NOT NULL AND plate = field.workshop_plate_key(v.registration))) LIMIT 1;
  END IF;
  IF w IS NULL AND v.registration IS NOT NULL THEN
    INSERT INTO field.workshop_vehicles (tenant_id, plate, vin, make, model, year, colour, customer_id, owner_name, owner_phone, odometer_km, notes)
      VALUES (p_tenant, field.workshop_plate_key(v.registration), v.vin, v.make, v.model, v.year, v.colour, cust, d.customer_name, d.customer_phone, v.mileage,
        'Sold on car deal #' || d.number)
      ON CONFLICT DO NOTHING RETURNING id INTO w;
  ELSIF w IS NOT NULL THEN
    UPDATE field.workshop_vehicles SET customer_id = cust, owner_name = d.customer_name, owner_phone = d.customer_phone, updated_at = now() WHERE id = w;
  END IF;

  UPDATE field.dealer_vehicles SET status = 'sold', sold_deal_id = d.id, sold_on = current_date, workshop_vehicle_id = coalesce(w, workshop_vehicle_id), updated_at = now()
    WHERE id = v.id;
  UPDATE field.dealer_deals SET status = 'invoiced', customer_id = cust, invoice_id = inv, stock_entry_id = entry, invoiced_at = now(), updated_at = now()
    WHERE id = d.id RETURNING * INTO d;
  RETURN field.dealer_deal(p_tenant, d.id);
END $$;

CREATE OR REPLACE FUNCTION field.dealer_save_test_drive(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t field.dealer_test_drives;
  v field.dealer_vehicles;
  starts timestamptz := nullif(p_data->>'starts_at', '')::timestamptz;
  mins int := coalesce(nullif(p_data->>'minutes', '')::int, (SELECT test_drive_minutes FROM field.dealer_settings WHERE tenant_id = p_tenant), 30);
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = nullif(p_data->>'vehicle_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose the car'; END IF;
  IF v.status NOT IN ('in_stock', 'reserved') THEN RAISE EXCEPTION 'Stock #% isn''t on the forecourt', v.stock_number; END IF;
  IF coalesce(btrim(p_data->>'customer_name'), '') = '' THEN RAISE EXCEPTION 'Enter the driver''s name'; END IF;
  IF starts IS NULL THEN RAISE EXCEPTION 'Choose when the drive starts'; END IF;
  IF mins NOT BETWEEN 10 AND 480 THEN RAISE EXCEPTION 'A drive is 10 minutes to 8 hours'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO field.dealer_test_drives (tenant_id, vehicle_id, customer_name, customer_phone, customer_email, licence_checked, starts_at, ends_at, staff_id, created_by)
      VALUES (p_tenant, v.id, btrim(p_data->>'customer_name'), nullif(btrim(p_data->>'customer_phone'), ''), nullif(btrim(p_data->>'customer_email'), ''),
        coalesce((p_data->>'licence_checked')::boolean, false), starts, starts + make_interval(mins => mins), auth.uid(), auth.uid())
      RETURNING * INTO t;
  ELSE
    UPDATE field.dealer_test_drives SET vehicle_id = v.id, customer_name = btrim(p_data->>'customer_name'),
        customer_phone = nullif(btrim(p_data->>'customer_phone'), ''), customer_email = nullif(btrim(p_data->>'customer_email'), ''),
        licence_checked = coalesce((p_data->>'licence_checked')::boolean, licence_checked), starts_at = starts, ends_at = starts + make_interval(mins => mins)
      WHERE id = p_id AND tenant_id = p_tenant AND status = 'booked' RETURNING * INTO t;
    IF NOT FOUND THEN RAISE EXCEPTION 'Test drive not found, or it already happened'; END IF;
  END IF;
  RETURN to_jsonb(t) - 'created_by';
EXCEPTION WHEN exclusion_violation THEN
  RAISE EXCEPTION 'That car is already booked for a drive at that time';
END $$;

CREATE OR REPLACE FUNCTION field.dealer_set_test_drive(p_tenant uuid, p_id uuid, p_status text, p_outcome text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t field.dealer_test_drives;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF p_status NOT IN ('done', 'no_show', 'cancelled') THEN RAISE EXCEPTION 'Choose done, no-show or cancelled'; END IF;
  UPDATE field.dealer_test_drives SET status = p_status, outcome = nullif(btrim(p_outcome), '')
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'booked' RETURNING * INTO t;
  IF NOT FOUND THEN RAISE EXCEPTION 'Test drive not found, or it''s already closed'; END IF;
  IF p_status = 'done' AND NOT t.licence_checked THEN
    UPDATE field.dealer_test_drives SET outcome = coalesce(outcome || '. ', '') || 'Licence was not marked as checked' WHERE id = t.id RETURNING * INTO t;
  END IF;
  RETURN to_jsonb(t) - 'created_by';
END $$;

-- =====================================================================================
-- Grants
-- =====================================================================================
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'scheduler.hotel_guest_for(uuid,text,text,text)', 'scheduler.hotel_chain_stamp()', 'scheduler.hotel_rate_at(uuid,uuid)',
    'scheduler.hotel_plan_allowed(scheduler.hotel_rate_plans,uuid)',
    'field.dealer_vehicle_json(field.dealer_vehicles)', 'field.dealer_deal_json(field.dealer_deals)',
    'field.dealer_write_vehicle(uuid,uuid,jsonb,text,text)',
    'scheduler.hotel_chain_list(uuid)', 'scheduler.hotel_save_property(uuid,uuid,jsonb)', 'scheduler.hotel_chain_save_room(uuid,uuid,uuid,jsonb)',
    'scheduler.hotel_chain_save_rate_plan(uuid,uuid,uuid,jsonb)', 'scheduler.hotel_push_rate(uuid,uuid,uuid[],numeric,boolean)',
    'scheduler.hotel_chain_save_reservation(uuid,uuid,uuid,jsonb)', 'scheduler.hotel_chain_dashboard(uuid,date,date)',
    'scheduler.hotel_guests_list(uuid,text)', 'scheduler.hotel_guest_profile(uuid,uuid)', 'scheduler.hotel_save_guest(uuid,uuid,jsonb)',
    'field.dealer_overview(uuid)', 'field.dealer_save_settings(uuid,jsonb)', 'field.dealer_save_vehicle(uuid,uuid,jsonb)',
    'field.dealer_vehicle(uuid,uuid)', 'field.dealer_add_cost(uuid,uuid,text,numeric,date,uuid)', 'field.dealer_remove_cost(uuid,uuid)',
    'field.dealer_to_workshop(uuid,uuid)', 'field.dealer_save_deal(uuid,uuid,jsonb)', 'field.dealer_deal(uuid,uuid)',
    'field.dealer_cancel_deal(uuid,uuid)', 'field.dealer_invoice_deal(uuid,uuid,boolean,uuid)',
    'field.dealer_save_test_drive(uuid,uuid,jsonb)', 'field.dealer_set_test_drive(uuid,uuid,text,text)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'scheduler.hotel_chain_list(uuid)', 'scheduler.hotel_save_property(uuid,uuid,jsonb)', 'scheduler.hotel_chain_save_room(uuid,uuid,uuid,jsonb)',
    'scheduler.hotel_chain_save_rate_plan(uuid,uuid,uuid,jsonb)', 'scheduler.hotel_push_rate(uuid,uuid,uuid[],numeric,boolean)',
    'scheduler.hotel_chain_save_reservation(uuid,uuid,uuid,jsonb)', 'scheduler.hotel_chain_dashboard(uuid,date,date)',
    'scheduler.hotel_guests_list(uuid,text)', 'scheduler.hotel_guest_profile(uuid,uuid)', 'scheduler.hotel_save_guest(uuid,uuid,jsonb)',
    'field.dealer_overview(uuid)', 'field.dealer_save_settings(uuid,jsonb)', 'field.dealer_save_vehicle(uuid,uuid,jsonb)',
    'field.dealer_vehicle(uuid,uuid)', 'field.dealer_add_cost(uuid,uuid,text,numeric,date,uuid)', 'field.dealer_remove_cost(uuid,uuid)',
    'field.dealer_to_workshop(uuid,uuid)', 'field.dealer_save_deal(uuid,uuid,jsonb)', 'field.dealer_deal(uuid,uuid)',
    'field.dealer_cancel_deal(uuid,uuid)', 'field.dealer_invoice_deal(uuid,uuid,boolean,uuid)',
    'field.dealer_save_test_drive(uuid,uuid,jsonb)', 'field.dealer_set_test_drive(uuid,uuid,text,text)'
  ] LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
