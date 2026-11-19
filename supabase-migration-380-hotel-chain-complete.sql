-- 380: Hotel chain, the rest of the pack.
--   1. Channels tied to one property: availability for that channel is counted at that property only,
--      and bookings coming in on it are put in a room at that property.
--   2. Moving a stay to another property (logged).
--   3. Seasonal and day-of-week rate rules, and yield rules that raise prices as a property fills.
--   4. Group and block bookings: rooms held per property, picked up by name, released on a date.
--   5. Loyalty points and tiers on the shared guest profile.
--   6. Central reservations: search every property at once, quote and book.
--   7. Property profit and loss (each property is linked to a cost centre).
-- Additive. Tables are reached only through the functions (RLS on, no direct grants), like the rest of the hotel module.

-- =====================================================================================
-- Tables
-- =====================================================================================
ALTER TABLE scheduler.hotel_channels ADD COLUMN IF NOT EXISTS hotel_property uuid REFERENCES scheduler.hotel_properties(id) ON DELETE SET NULL;
ALTER TABLE scheduler.hotel_properties ADD COLUMN IF NOT EXISTS cost_center_id uuid REFERENCES accounting.cost_centers(id);

CREATE TABLE IF NOT EXISTS scheduler.hotel_stay_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reservation_id uuid NOT NULL REFERENCES scheduler.hotel_reservations(id) ON DELETE CASCADE,
  from_property uuid REFERENCES scheduler.hotel_properties(id),
  to_property uuid NOT NULL REFERENCES scheduler.hotel_properties(id),
  from_room uuid, to_room uuid,
  old_rate numeric(14,2), new_rate numeric(14,2),
  reason text,
  moved_by uuid,
  moved_at timestamptz NOT NULL DEFAULT now()
);

-- Rate rules: a season (date range) and/or days of the week change a plan's nightly price
CREATE TABLE IF NOT EXISTS scheduler.hotel_rate_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  rate_plan_id uuid REFERENCES scheduler.hotel_rate_plans(id) ON DELETE CASCADE,  -- NULL: every plan
  property_id uuid REFERENCES scheduler.hotel_properties(id) ON DELETE CASCADE,  -- NULL: every property
  starts_on date, ends_on date,                                                   -- NULL: all year
  weekdays int[],                                                                 -- ISO 1=Mon..7=Sun, NULL: every day
  adjust text NOT NULL DEFAULT 'pct' CHECK (adjust IN ('pct', 'amount', 'set')),
  value numeric(14,2) NOT NULL,
  priority int NOT NULL DEFAULT 100,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on),
  CHECK (weekdays IS NULL OR weekdays <@ ARRAY[1,2,3,4,5,6,7])
);

-- Yield: when a property's rooms of a type are at least this full on a night, add this percentage
CREATE TABLE IF NOT EXISTS scheduler.hotel_yield_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  property_id uuid REFERENCES scheduler.hotel_properties(id) ON DELETE CASCADE,
  room_type text,
  occupancy_from numeric(5,2) NOT NULL CHECK (occupancy_from > 0 AND occupancy_from <= 100),
  adjust_pct numeric(7,2) NOT NULL CHECK (adjust_pct > -100),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS scheduler.hotel_groups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  contact_name text, contact_email text, contact_phone text,
  release_on date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'released', 'cancelled')),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS scheduler.hotel_group_blocks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  group_id uuid NOT NULL REFERENCES scheduler.hotel_groups(id) ON DELETE CASCADE,
  property_id uuid NOT NULL REFERENCES scheduler.hotel_properties(id),
  room_type text NOT NULL,
  check_in date NOT NULL, check_out date NOT NULL,
  rooms int NOT NULL CHECK (rooms > 0),
  nightly_rate numeric(14,2) NOT NULL CHECK (nightly_rate >= 0),
  CHECK (check_out > check_in)
);
ALTER TABLE scheduler.hotel_reservations ADD COLUMN IF NOT EXISTS group_block_id uuid REFERENCES scheduler.hotel_group_blocks(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS hotel_reservations_block ON scheduler.hotel_reservations (group_block_id) WHERE group_block_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS scheduler.hotel_loyalty_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  is_active boolean NOT NULL DEFAULT true,
  points_per_unit numeric(10,4) NOT NULL DEFAULT 1 CHECK (points_per_unit >= 0),
  point_value numeric(10,4) NOT NULL DEFAULT 0.01 CHECK (point_value >= 0),
  tiers jsonb NOT NULL DEFAULT '[{"name":"Member","min":0},{"name":"Silver","min":1000},{"name":"Gold","min":5000},{"name":"Platinum","min":15000}]',
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS scheduler.hotel_loyalty_ledger (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  guest_id uuid NOT NULL REFERENCES scheduler.hotel_guests(id) ON DELETE CASCADE,
  reservation_id uuid REFERENCES scheduler.hotel_reservations(id) ON DELETE SET NULL,
  kind text NOT NULL CHECK (kind IN ('earn', 'redeem', 'adjust')),
  points int NOT NULL,
  note text,
  by_user uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS hotel_loyalty_one_earn ON scheduler.hotel_loyalty_ledger (reservation_id) WHERE kind = 'earn';
CREATE INDEX IF NOT EXISTS hotel_loyalty_guest ON scheduler.hotel_loyalty_ledger (guest_id);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['scheduler.hotel_stay_moves','scheduler.hotel_rate_rules','scheduler.hotel_yield_rules','scheduler.hotel_groups',
    'scheduler.hotel_group_blocks','scheduler.hotel_loyalty_settings','scheduler.hotel_loyalty_ledger'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_members_read ON %s', t);
    EXECUTE format('CREATE POLICY tenant_members_read ON %s FOR SELECT TO authenticated USING (scheduler.is_member(tenant_id))', t);
  END LOOP;
END $$;

-- =====================================================================================
-- Availability per property, with group holds
-- =====================================================================================
-- Rooms still held for active groups (block rooms not yet picked up) on a night
CREATE OR REPLACE FUNCTION scheduler.hotel_held(p_tenant uuid, p_type text, p_day date, p_property uuid, p_skip_block uuid DEFAULT NULL)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(greatest(b.rooms - (SELECT count(*) FROM scheduler.hotel_reservations v
      WHERE v.group_block_id = b.id AND v.status IN ('booked', 'checked_in', 'checked_out')
        AND v.check_in <= p_day AND v.check_out > p_day), 0)), 0)::int
  FROM scheduler.hotel_group_blocks b JOIN scheduler.hotel_groups g ON g.id = b.group_id
  WHERE b.tenant_id = p_tenant AND b.room_type = p_type AND (p_property IS NULL OR b.property_id = p_property)
    AND g.status = 'active' AND (g.release_on IS NULL OR g.release_on >= current_date)
    AND b.check_in <= p_day AND b.check_out > p_day AND b.id IS DISTINCT FROM p_skip_block;
$$;

-- Free rooms of a type on a night at one property (NULL property: the whole chain), after group holds
CREATE OR REPLACE FUNCTION scheduler.hotel_free_at(p_tenant uuid, p_type text, p_day date, p_property uuid, p_skip_res uuid DEFAULT NULL, p_skip_block uuid DEFAULT NULL)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (SELECT count(*) FROM scheduler.hotel_rooms r WHERE r.tenant_id = p_tenant AND r.room_type = p_type AND r.is_active
            AND (p_property IS NULL OR r.property_id = p_property))::int
       - (SELECT count(*) FROM scheduler.hotel_reservations v
            WHERE v.tenant_id = p_tenant AND v.room_type = p_type AND v.status IN ('booked', 'checked_in')
              AND (p_property IS NULL OR v.property_id = p_property) AND v.id IS DISTINCT FROM p_skip_res
              AND v.check_in <= p_day AND v.check_out > p_day)::int
       - scheduler.hotel_held(p_tenant, p_type, p_day, p_property, p_skip_block);
$$;

-- Channel queue: a channel tied to a property gets that property's count; others keep the chain-wide count
CREATE OR REPLACE FUNCTION scheduler.hotel_queue_availability(p_tenant uuid, p_type text, p_from date, p_to date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_type IS NULL OR p_from IS NULL OR p_to IS NULL OR p_to <= p_from THEN RETURN; END IF;
  INSERT INTO scheduler.hotel_channel_queue (tenant_id, channel_id, room_type, day, rooms_free)
    SELECT p_tenant, c.id, p_type, d::date, greatest(scheduler.hotel_free_at(p_tenant, p_type, d::date, c.hotel_property), 0)
    FROM scheduler.hotel_channels c, generate_series(p_from, least(p_to, p_from + 400) - 1, interval '1 day') d
    WHERE c.tenant_id = p_tenant AND c.is_active
  ON CONFLICT (channel_id, room_type, day) DO UPDATE
    SET rooms_free = excluded.rooms_free, status = 'waiting_for_keys', updated_at = now();
END $$;

-- Stamp: property from the room, shared guest profile. A move between properties is allowed only through hotel_move_stay.
CREATE OR REPLACE FUNCTION scheduler.hotel_chain_stamp()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE room_prop uuid;
BEGIN
  IF NEW.room_id IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.room_id IS DISTINCT FROM OLD.room_id) THEN
    SELECT property_id INTO room_prop FROM scheduler.hotel_rooms WHERE id = NEW.room_id;
    IF TG_OP = 'UPDATE' AND OLD.property_id IS NOT NULL AND room_prop IS DISTINCT FROM OLD.property_id
       AND coalesce(current_setting('getly.hotel_move', true), '') <> 'on' THEN
      RAISE EXCEPTION 'That room is in a different property. Use Move to another property.';
    END IF;
    NEW.property_id := coalesce(room_prop, NEW.property_id);
  END IF;
  IF NEW.guest_id IS NULL OR (TG_OP = 'UPDATE' AND (NEW.guest_email IS DISTINCT FROM OLD.guest_email OR NEW.guest_phone IS DISTINCT FROM OLD.guest_phone)) THEN
    NEW.guest_id := scheduler.hotel_guest_for(NEW.tenant_id, NEW.guest_name, NEW.guest_email, NEW.guest_phone);
  END IF;
  RETURN NEW;
END $$;

-- Runs after the stamp. (1) A booking from a property's channel lands at that property.
-- (2) Group pickups are tagged with their block. (3) Nobody else can take rooms a group is holding.
CREATE OR REPLACE FUNCTION scheduler.hotel_property_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE ch_prop uuid; blk uuid := nullif(current_setting('getly.hotel_block', true), '')::uuid; d date; room uuid;
BEGIN
  IF TG_OP = 'INSERT' AND blk IS NOT NULL THEN NEW.group_block_id := blk; END IF;
  IF NEW.status NOT IN ('booked', 'checked_in') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND (NEW.room_id, NEW.room_type, NEW.check_in, NEW.check_out, NEW.property_id, NEW.status)
       IS NOT DISTINCT FROM (OLD.room_id, OLD.room_type, OLD.check_in, OLD.check_out, OLD.property_id, OLD.status) THEN
    RETURN NEW;
  END IF;
  IF NEW.channel_id IS NOT NULL THEN
    SELECT hotel_property INTO ch_prop FROM scheduler.hotel_channels WHERE id = NEW.channel_id;
    IF ch_prop IS NOT NULL AND NEW.property_id IS DISTINCT FROM ch_prop THEN
      SELECT r.id INTO room FROM scheduler.hotel_rooms r
        WHERE r.tenant_id = NEW.tenant_id AND r.property_id = ch_prop AND r.room_type = NEW.room_type AND r.is_active
          AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_reservations v WHERE v.room_id = r.id AND v.status IN ('booked', 'checked_in')
            AND v.id IS DISTINCT FROM NEW.id AND daterange(v.check_in, v.check_out, '[)') && daterange(NEW.check_in, NEW.check_out, '[)'))
        ORDER BY r.number LIMIT 1;
      NEW.room_id := room;
      NEW.property_id := ch_prop;
    END IF;
  END IF;
  -- Group holds: only bookings outside the block are checked, and only nights that change
  IF NEW.status = 'booked' AND NEW.property_id IS NOT NULL THEN
    FOR d IN SELECT g::date FROM generate_series(NEW.check_in, NEW.check_out - 1, interval '1 day') g LOOP
      IF TG_OP = 'UPDATE' AND d >= OLD.check_in AND d < OLD.check_out AND OLD.property_id IS NOT DISTINCT FROM NEW.property_id
         AND OLD.room_type = NEW.room_type THEN CONTINUE; END IF;
      IF scheduler.hotel_free_at(NEW.tenant_id, NEW.room_type, d, NEW.property_id, NEW.id, NEW.group_block_id) < 1 THEN
        -- A channel booking is still taken (channels can overbook) but left without a room for the desk to sort out
        IF NEW.channel_id IS NOT NULL AND TG_OP = 'INSERT' THEN NEW.room_id := NULL; EXIT; END IF;
        RAISE EXCEPTION 'No % room is free at this property on % (rooms are taken or held for a group)', NEW.room_type, to_char(d, 'DD Mon YYYY');
      END IF;
    END LOOP;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_hotel_property_guard ON scheduler.hotel_reservations;
CREATE TRIGGER b_hotel_property_guard BEFORE INSERT OR UPDATE ON scheduler.hotel_reservations
  FOR EACH ROW EXECUTE FUNCTION scheduler.hotel_property_guard();

CREATE OR REPLACE FUNCTION scheduler.hotel_set_channel_property(p_tenant uuid, p_channel uuid, p_property uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF p_property IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = p_property AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Property not found';
  END IF;
  UPDATE scheduler.hotel_channels SET hotel_property = p_property WHERE id = p_channel AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Channel not found'; END IF;
  PERFORM scheduler.hotel_queue_availability(p_tenant, t.room_type, current_date, current_date + 90)
    FROM (SELECT DISTINCT room_type FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active) t;
END $$;

-- =====================================================================================
-- Prices: rules and yield
-- =====================================================================================
CREATE OR REPLACE FUNCTION scheduler.hotel_night_price(p_tenant uuid, p_plan uuid, p_property uuid, p_day date)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE price numeric; r record; rtype text; total int; sold int; occ numeric; y numeric;
BEGIN
  SELECT room_type INTO rtype FROM scheduler.hotel_rate_plans WHERE id = p_plan;
  price := CASE WHEN p_property IS NULL THEN (SELECT nightly_rate FROM scheduler.hotel_rate_plans WHERE id = p_plan)
                ELSE scheduler.hotel_rate_at(p_plan, p_property) END;
  FOR r IN SELECT * FROM scheduler.hotel_rate_rules x
      WHERE x.tenant_id = p_tenant AND x.is_active
        AND (x.rate_plan_id IS NULL OR x.rate_plan_id = p_plan)
        AND (x.property_id IS NULL OR x.property_id IS NOT DISTINCT FROM p_property)
        AND (x.starts_on IS NULL OR p_day >= x.starts_on) AND (x.ends_on IS NULL OR p_day <= x.ends_on)
        AND (x.weekdays IS NULL OR extract(isodow FROM p_day)::int = ANY (x.weekdays))
      ORDER BY x.priority, x.created_at LOOP
    price := CASE r.adjust WHEN 'set' THEN r.value WHEN 'amount' THEN price + r.value ELSE price * (1 + r.value / 100) END;
  END LOOP;
  -- Yield on how full the property already is for that room type that night
  SELECT count(*) INTO total FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND room_type = rtype AND is_active
    AND (p_property IS NULL OR property_id = p_property);
  IF total > 0 THEN
    sold := total - scheduler.hotel_free_at(p_tenant, rtype, p_day, p_property);
    occ := 100.0 * sold / total;
    SELECT y2.adjust_pct INTO y FROM scheduler.hotel_yield_rules y2
      WHERE y2.tenant_id = p_tenant AND y2.is_active AND (y2.property_id IS NULL OR y2.property_id IS NOT DISTINCT FROM p_property)
        AND (y2.room_type IS NULL OR y2.room_type = rtype) AND occ >= y2.occupancy_from
      ORDER BY y2.occupancy_from DESC LIMIT 1;
    IF y IS NOT NULL THEN price := price * (1 + y / 100); END IF;
  END IF;
  RETURN round(greatest(price, 0), 2);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_quote(p_tenant uuid, p_property uuid, p_plan uuid, p_in date, p_out date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE nights jsonb; total numeric; n int;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_in IS NULL OR p_out IS NULL OR p_out <= p_in THEN RAISE EXCEPTION 'Enter the arrival and a later departure date'; END IF;
  IF p_out - p_in > 60 THEN RAISE EXCEPTION 'Quote up to 60 nights at a time'; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_rate_plans WHERE id = p_plan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Rate plan not found'; END IF;
  SELECT jsonb_agg(jsonb_build_object('night', d::date, 'price', scheduler.hotel_night_price(p_tenant, p_plan, p_property, d::date)) ORDER BY d)
    INTO nights FROM generate_series(p_in, p_out - 1, interval '1 day') d;
  SELECT sum((x->>'price')::numeric), count(*) INTO total, n FROM jsonb_array_elements(nights) x;
  RETURN jsonb_build_object('rate_plan_id', p_plan, 'property_id', p_property, 'nights', nights, 'total', total, 'average', round(total / n, 2));
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_pricing(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'rules', coalesce((SELECT jsonb_agg(to_jsonb(r) || jsonb_build_object('plan', (SELECT name FROM scheduler.hotel_rate_plans WHERE id = r.rate_plan_id),
        'property', (SELECT name FROM scheduler.hotel_properties WHERE id = r.property_id)) ORDER BY r.priority, r.name)
      FROM scheduler.hotel_rate_rules r WHERE r.tenant_id = p_tenant), '[]'),
    'yield', coalesce((SELECT jsonb_agg(to_jsonb(y) || jsonb_build_object('property', (SELECT name FROM scheduler.hotel_properties WHERE id = y.property_id)) ORDER BY y.occupancy_from)
      FROM scheduler.hotel_yield_rules y WHERE y.tenant_id = p_tenant), '[]'),
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'room_type', p.room_type, 'nightly_rate', p.nightly_rate, 'property_id', p.property_id) ORDER BY p.room_type, p.name)
      FROM scheduler.hotel_rate_plans p WHERE p.tenant_id = p_tenant AND p.is_active), '[]'),
    'properties', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'code', code, 'cost_center_id', cost_center_id) ORDER BY name)
      FROM scheduler.hotel_properties WHERE tenant_id = p_tenant AND is_active), '[]'),
    'room_types', coalesce((SELECT jsonb_agg(DISTINCT room_type) FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND is_active), '[]'));
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_rate_rule(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; plan uuid := nullif(p_data->>'rate_plan_id', '')::uuid; prop uuid := nullif(p_data->>'property_id', '')::uuid;
  wd int[]; adj text := coalesce(nullif(p_data->>'adjust', ''), 'pct'); val numeric := nullif(p_data->>'value', '')::numeric;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the rule, for example Summer or Weekends'; END IF;
  IF val IS NULL THEN RAISE EXCEPTION 'Enter the change'; END IF;
  IF adj NOT IN ('pct', 'amount', 'set') THEN RAISE EXCEPTION 'Choose how the price changes'; END IF;
  IF adj = 'set' AND val < 0 THEN RAISE EXCEPTION 'A set price can''t be below zero'; END IF;
  IF adj = 'pct' AND val <= -100 THEN RAISE EXCEPTION 'A discount must be less than 100%%'; END IF;
  IF plan IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_rate_plans WHERE id = plan AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Rate plan not found'; END IF;
  IF prop IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = prop AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Property not found'; END IF;
  IF jsonb_typeof(p_data->'weekdays') = 'array' AND jsonb_array_length(p_data->'weekdays') > 0 THEN
    SELECT array_agg(x::int ORDER BY x::int) INTO wd FROM jsonb_array_elements_text(p_data->'weekdays') x;
    IF NOT wd <@ ARRAY[1,2,3,4,5,6,7] THEN RAISE EXCEPTION 'Days of the week are 1 (Monday) to 7 (Sunday)'; END IF;
  END IF;
  IF nullif(p_data->>'starts_on', '') IS NOT NULL AND nullif(p_data->>'ends_on', '') IS NOT NULL AND (p_data->>'ends_on')::date < (p_data->>'starts_on')::date THEN
    RAISE EXCEPTION 'The season ends before it starts';
  END IF;
  IF v IS NULL THEN
    INSERT INTO scheduler.hotel_rate_rules (tenant_id, name, value) VALUES (p_tenant, btrim(p_data->>'name'), val) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.hotel_rate_rules WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Rule not found';
  END IF;
  UPDATE scheduler.hotel_rate_rules SET name = btrim(p_data->>'name'), rate_plan_id = plan, property_id = prop,
    starts_on = nullif(p_data->>'starts_on', '')::date, ends_on = nullif(p_data->>'ends_on', '')::date, weekdays = wd,
    adjust = adj, value = val, priority = coalesce(nullif(p_data->>'priority', '')::int, 100), is_active = coalesce((p_data->>'is_active')::boolean, true)
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_save_yield_rule(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; prop uuid := nullif(p_data->>'property_id', '')::uuid;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF nullif(p_data->>'occupancy_from', '') IS NULL OR nullif(p_data->>'adjust_pct', '') IS NULL THEN RAISE EXCEPTION 'Enter how full and the price change'; END IF;
  IF prop IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = prop AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Property not found'; END IF;
  IF v IS NULL THEN
    INSERT INTO scheduler.hotel_yield_rules (tenant_id, occupancy_from, adjust_pct) VALUES (p_tenant, (p_data->>'occupancy_from')::numeric, (p_data->>'adjust_pct')::numeric) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.hotel_yield_rules WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Rule not found';
  END IF;
  UPDATE scheduler.hotel_yield_rules SET property_id = prop, room_type = nullif(btrim(p_data->>'room_type'), ''),
    occupancy_from = (p_data->>'occupancy_from')::numeric, adjust_pct = (p_data->>'adjust_pct')::numeric,
    is_active = coalesce((p_data->>'is_active')::boolean, true)
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_remove_price_rule(p_tenant uuid, p_kind text, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF p_kind = 'yield' THEN DELETE FROM scheduler.hotel_yield_rules WHERE id = p_id AND tenant_id = p_tenant;
  ELSE DELETE FROM scheduler.hotel_rate_rules WHERE id = p_id AND tenant_id = p_tenant; END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule not found'; END IF;
END $$;

-- =====================================================================================
-- Central reservations: search all properties, book with the quoted price
-- =====================================================================================
CREATE OR REPLACE FUNCTION scheduler.hotel_cro_search(p_tenant uuid, p_in date, p_out date, p_room_type text DEFAULT NULL, p_city text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE out jsonb := '[]'; pr record; t record; free int; best jsonb; q jsonb; pl record;
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_in IS NULL OR p_out IS NULL OR p_out <= p_in THEN RAISE EXCEPTION 'Enter the arrival and a later departure date'; END IF;
  IF p_out - p_in > 60 THEN RAISE EXCEPTION 'Search up to 60 nights at a time'; END IF;
  FOR pr IN SELECT * FROM scheduler.hotel_properties WHERE tenant_id = p_tenant AND is_active
      AND (nullif(btrim(p_city), '') IS NULL OR city ILIKE '%' || btrim(p_city) || '%') ORDER BY name LOOP
    FOR t IN SELECT DISTINCT room_type FROM scheduler.hotel_rooms WHERE tenant_id = p_tenant AND property_id = pr.id AND is_active
        AND (nullif(btrim(p_room_type), '') IS NULL OR room_type = btrim(p_room_type)) ORDER BY 1 LOOP
      SELECT min(scheduler.hotel_free_at(p_tenant, t.room_type, d::date, pr.id)) INTO free FROM generate_series(p_in, p_out - 1, interval '1 day') d;
      best := NULL;
      FOR pl IN SELECT p.* FROM scheduler.hotel_rate_plans p WHERE p.tenant_id = p_tenant AND p.room_type = t.room_type AND scheduler.hotel_plan_allowed(p, pr.id) LOOP
        q := scheduler.hotel_quote(p_tenant, pr.id, pl.id, p_in, p_out) || jsonb_build_object('plan', pl.name);
        IF best IS NULL OR (q->>'total')::numeric < (best->>'total')::numeric THEN best := q; END IF;
      END LOOP;
      out := out || jsonb_build_object('property_id', pr.id, 'property', pr.name, 'city', pr.city, 'room_type', t.room_type,
        'free', greatest(free, 0), 'best', best,
        'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name)) FROM scheduler.hotel_rate_plans p
          WHERE p.tenant_id = p_tenant AND p.room_type = t.room_type AND scheduler.hotel_plan_allowed(p, pr.id)), '[]'));
    END LOOP;
  END LOOP;
  RETURN jsonb_build_object('check_in', p_in, 'check_out', p_out, 'nights', p_out - p_in, 'currency', accounting.base_currency(p_tenant), 'results', out);
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_cro_book(p_tenant uuid, p_property uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d jsonb := coalesce(p_data, '{}'); plan uuid := nullif(d->>'rate_plan_id', '')::uuid; ci date := (d->>'check_in')::date; co date := (d->>'check_out')::date;
  q jsonb; saved jsonb;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_property IS NULL THEN RAISE EXCEPTION 'Choose the property'; END IF;
  IF plan IS NULL THEN
    SELECT p.id INTO plan FROM scheduler.hotel_rate_plans p WHERE p.tenant_id = p_tenant AND p.room_type = d->>'room_type' AND scheduler.hotel_plan_allowed(p, p_property)
      ORDER BY scheduler.hotel_rate_at(p.id, p_property) LIMIT 1;
  END IF;
  IF plan IS NOT NULL AND nullif(d->>'nightly_rate', '') IS NULL THEN
    q := scheduler.hotel_quote(p_tenant, p_property, plan, ci, co);
    d := d || jsonb_build_object('rate_plan_id', plan, 'nightly_rate', q->>'average', 'source', coalesce(nullif(d->>'source', ''), 'central'));
  END IF;
  saved := scheduler.hotel_chain_save_reservation(p_tenant, NULL, p_property, d);
  RETURN saved || jsonb_build_object('quote', q);
END $$;

-- =====================================================================================
-- Moving a stay to another property
-- =====================================================================================
CREATE OR REPLACE FUNCTION scheduler.hotel_move_stay(p_tenant uuid, p_reservation uuid, p_property uuid, p_room_type text DEFAULT NULL,
  p_reprice boolean DEFAULT false, p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v scheduler.hotel_reservations; rtype text; room uuid; plan uuid; newrate numeric; q jsonb;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = p_property AND tenant_id = p_tenant AND is_active) THEN RAISE EXCEPTION 'Property not found'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':hotel', 0));
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_reservation AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  IF v.status NOT IN ('booked', 'checked_in') THEN RAISE EXCEPTION 'Only a booked or in-house stay can be moved'; END IF;
  IF v.property_id = p_property THEN RAISE EXCEPTION 'The stay is already at that property'; END IF;
  rtype := coalesce(nullif(btrim(p_room_type), ''), v.room_type);
  SELECT r.id INTO room FROM scheduler.hotel_rooms r
    WHERE r.tenant_id = p_tenant AND r.property_id = p_property AND r.room_type = rtype AND r.is_active
      AND NOT EXISTS (SELECT 1 FROM scheduler.hotel_reservations x WHERE x.room_id = r.id AND x.status IN ('booked', 'checked_in') AND x.id <> v.id
        AND daterange(x.check_in, x.check_out, '[)') && daterange(greatest(v.check_in, CASE WHEN v.status = 'checked_in' THEN current_date ELSE v.check_in END), v.check_out, '[)'))
    ORDER BY r.number LIMIT 1;
  IF room IS NULL THEN RAISE EXCEPTION 'No % room is free at that property for the rest of this stay', rtype; END IF;
  newrate := v.nightly_rate;
  IF coalesce(p_reprice, false) AND v.status = 'booked' THEN
    SELECT p.id INTO plan FROM scheduler.hotel_rate_plans p WHERE p.tenant_id = p_tenant AND p.room_type = rtype AND scheduler.hotel_plan_allowed(p, p_property)
      ORDER BY (p.id = v.rate_plan_id) DESC, scheduler.hotel_rate_at(p.id, p_property) LIMIT 1;
    IF plan IS NOT NULL THEN q := scheduler.hotel_quote(p_tenant, p_property, plan, v.check_in, v.check_out); newrate := (q->>'average')::numeric; END IF;
  END IF;
  PERFORM set_config('getly.hotel_move', 'on', true);
  UPDATE scheduler.hotel_reservations SET room_id = room, room_type = rtype, property_id = p_property, nightly_rate = newrate,
    rate_plan_id = coalesce(plan, rate_plan_id), updated_at = now() WHERE id = v.id;
  PERFORM set_config('getly.hotel_move', '', true);
  INSERT INTO scheduler.hotel_stay_moves (tenant_id, reservation_id, from_property, to_property, from_room, to_room, old_rate, new_rate, reason, moved_by)
    VALUES (p_tenant, v.id, v.property_id, p_property, v.room_id, room, v.nightly_rate, newrate, nullif(btrim(p_reason), ''), auth.uid());
  RETURN scheduler.hotel_res_json((SELECT x FROM scheduler.hotel_reservations x WHERE x.id = v.id))
    || jsonb_build_object('moved_from', (SELECT name FROM scheduler.hotel_properties WHERE id = v.property_id));
END $$;

-- =====================================================================================
-- Groups and blocks
-- =====================================================================================
CREATE OR REPLACE FUNCTION scheduler.hotel_groups_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(g) || jsonb_build_object(
      'released', g.status <> 'active' OR (g.release_on IS NOT NULL AND g.release_on < current_date),
      'blocks', coalesce((SELECT jsonb_agg(to_jsonb(b) || jsonb_build_object('property', p.name,
          'picked_up', (SELECT count(*) FROM scheduler.hotel_reservations v WHERE v.group_block_id = b.id AND v.status IN ('booked', 'checked_in', 'checked_out')))
        ORDER BY b.check_in, p.name) FROM scheduler.hotel_group_blocks b JOIN scheduler.hotel_properties p ON p.id = b.property_id WHERE b.group_id = g.id), '[]'),
      'stays', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'number', v.number, 'guest_name', v.guest_name, 'status', v.status,
          'property', (SELECT name FROM scheduler.hotel_properties WHERE id = v.property_id), 'check_in', v.check_in, 'check_out', v.check_out, 'block_id', v.group_block_id) ORDER BY v.check_in)
        FROM scheduler.hotel_reservations v JOIN scheduler.hotel_group_blocks b ON b.id = v.group_block_id WHERE b.group_id = g.id), '[]'))
    ORDER BY g.created_at DESC) FROM scheduler.hotel_groups g WHERE g.tenant_id = p_tenant), '[]');
END $$;

-- p_data: {name, contact_*, release_on, notes, blocks:[{property_id, room_type, check_in, check_out, rooms, nightly_rate}]}
-- Blocks are only added on a new group here; add more with hotel_group_add_block.
CREATE OR REPLACE FUNCTION scheduler.hotel_group_add_block(p_tenant uuid, p_group uuid, p_block jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b uuid; prop uuid := nullif(p_block->>'property_id', '')::uuid; rtype text := nullif(btrim(p_block->>'room_type'), '');
  ci date := (p_block->>'check_in')::date; co date := (p_block->>'check_out')::date; n int := nullif(p_block->>'rooms', '')::int;
  rate numeric := nullif(p_block->>'nightly_rate', '')::numeric; d date; free int; plan uuid;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_groups WHERE id = p_group AND tenant_id = p_tenant AND status = 'active') THEN RAISE EXCEPTION 'Active group not found'; END IF;
  IF prop IS NULL OR NOT EXISTS (SELECT 1 FROM scheduler.hotel_properties WHERE id = prop AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the property for each block'; END IF;
  IF rtype IS NULL THEN RAISE EXCEPTION 'Choose the room type for each block'; END IF;
  IF ci IS NULL OR co IS NULL OR co <= ci THEN RAISE EXCEPTION 'Enter the arrival and a later departure date for each block'; END IF;
  IF n IS NULL OR n < 1 THEN RAISE EXCEPTION 'Enter how many rooms to hold'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':hotel', 0));
  FOR d IN SELECT g::date FROM generate_series(ci, co - 1, interval '1 day') g LOOP
    free := scheduler.hotel_free_at(p_tenant, rtype, d, prop);
    IF free < n THEN RAISE EXCEPTION 'Only % % rooms are free at this property on %', greatest(free, 0), rtype, to_char(d, 'DD Mon YYYY'); END IF;
  END LOOP;
  IF rate IS NULL THEN
    SELECT p.id INTO plan FROM scheduler.hotel_rate_plans p WHERE p.tenant_id = p_tenant AND p.room_type = rtype AND scheduler.hotel_plan_allowed(p, prop)
      ORDER BY scheduler.hotel_rate_at(p.id, prop) LIMIT 1;
    rate := coalesce(scheduler.hotel_rate_at(plan, prop), 0);
  END IF;
  INSERT INTO scheduler.hotel_group_blocks (tenant_id, group_id, property_id, room_type, check_in, check_out, rooms, nightly_rate)
    VALUES (p_tenant, p_group, prop, rtype, ci, co, n, round(rate, 2)) RETURNING id INTO b;
  PERFORM scheduler.hotel_queue_availability(p_tenant, rtype, ci, co);
  RETURN b;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_group_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE g uuid := p_id; b jsonb;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the group, for example the company or event'; END IF;
  IF g IS NULL THEN
    INSERT INTO scheduler.hotel_groups (tenant_id, name, created_by) VALUES (p_tenant, btrim(p_data->>'name'), auth.uid()) RETURNING id INTO g;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.hotel_groups WHERE id = g AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Group not found';
  END IF;
  UPDATE scheduler.hotel_groups SET name = btrim(p_data->>'name'), contact_name = nullif(btrim(p_data->>'contact_name'), ''),
    contact_email = nullif(lower(btrim(p_data->>'contact_email')), ''), contact_phone = nullif(btrim(p_data->>'contact_phone'), ''),
    release_on = nullif(p_data->>'release_on', '')::date, notes = nullif(btrim(p_data->>'notes'), '')
  WHERE id = g;
  IF p_id IS NULL AND jsonb_typeof(p_data->'blocks') = 'array' THEN
    FOR b IN SELECT * FROM jsonb_array_elements(p_data->'blocks') LOOP
      PERFORM scheduler.hotel_group_add_block(p_tenant, g, b);
    END LOOP;
  END IF;
  RETURN g;
END $$;

-- Book one named guest into a block (room from the held rooms, at the group price)
CREATE OR REPLACE FUNCTION scheduler.hotel_group_pickup(p_tenant uuid, p_block uuid, p_guest jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b scheduler.hotel_group_blocks; g scheduler.hotel_groups; picked int; saved jsonb;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO b FROM scheduler.hotel_group_blocks WHERE id = p_block AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Block not found'; END IF;
  SELECT * INTO g FROM scheduler.hotel_groups WHERE id = b.group_id;
  IF g.status <> 'active' OR (g.release_on IS NOT NULL AND g.release_on < current_date) THEN RAISE EXCEPTION 'This group''s rooms have been released'; END IF;
  SELECT count(*) INTO picked FROM scheduler.hotel_reservations WHERE group_block_id = b.id AND status IN ('booked', 'checked_in', 'checked_out');
  IF picked >= b.rooms THEN RAISE EXCEPTION 'All % rooms in this block are already taken', b.rooms; END IF;
  PERFORM set_config('getly.hotel_block', b.id::text, true);
  saved := scheduler.hotel_chain_save_reservation(p_tenant, NULL, b.property_id, jsonb_build_object(
    'guest_name', p_guest->>'guest_name', 'guest_email', p_guest->>'guest_email', 'guest_phone', p_guest->>'guest_phone',
    'adults', coalesce(nullif(p_guest->>'adults', ''), '1'), 'room_type', b.room_type, 'check_in', b.check_in, 'check_out', b.check_out,
    'nightly_rate', b.nightly_rate, 'source', 'group', 'notes', 'Group: ' || g.name));
  PERFORM set_config('getly.hotel_block', '', true);
  RETURN saved;
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_group_set_status(p_tenant uuid, p_group uuid, p_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b record;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  IF p_status NOT IN ('released', 'cancelled', 'active') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE scheduler.hotel_groups SET status = p_status WHERE id = p_group AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
  FOR b IN SELECT * FROM scheduler.hotel_group_blocks WHERE group_id = p_group LOOP
    PERFORM scheduler.hotel_queue_availability(p_tenant, b.room_type, b.check_in, b.check_out);
  END LOOP;
END $$;

-- =====================================================================================
-- Loyalty
-- =====================================================================================
CREATE OR REPLACE FUNCTION scheduler.hotel_loyalty_tier(p_tenant uuid, p_lifetime int)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT t->>'name' FROM scheduler.hotel_loyalty_settings s, jsonb_array_elements(s.tiers) t
    WHERE s.tenant_id = p_tenant AND (t->>'min')::int <= coalesce(p_lifetime, 0) ORDER BY (t->>'min')::int DESC LIMIT 1), 'Member');
$$;

-- Points are earned when a stay is checked out, on what the guest was billed before tax
CREATE OR REPLACE FUNCTION scheduler.hotel_loyalty_earn()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hotel_loyalty_settings; spend numeric; pts int;
BEGIN
  IF NEW.status <> 'checked_out' OR OLD.status = 'checked_out' OR NEW.guest_id IS NULL THEN RETURN NULL; END IF;
  SELECT * INTO s FROM scheduler.hotel_loyalty_settings WHERE tenant_id = NEW.tenant_id;
  IF NOT FOUND OR NOT s.is_active THEN RETURN NULL; END IF;
  spend := coalesce((SELECT subtotal * coalesce(exchange_rate, 1) FROM accounting.invoices WHERE id = NEW.invoice_id),
    (SELECT sum(quantity * unit_price) FROM scheduler.hotel_folio_lines WHERE reservation_id = NEW.id), 0);
  pts := floor(spend * s.points_per_unit)::int;
  IF pts > 0 THEN
    INSERT INTO scheduler.hotel_loyalty_ledger (tenant_id, guest_id, reservation_id, kind, points, note)
      VALUES (NEW.tenant_id, NEW.guest_id, NEW.id, 'earn', pts, 'Stay #' || NEW.number) ON CONFLICT DO NOTHING;
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS hotel_loyalty_earn ON scheduler.hotel_reservations;
CREATE TRIGGER hotel_loyalty_earn AFTER UPDATE OF status ON scheduler.hotel_reservations
  FOR EACH ROW EXECUTE FUNCTION scheduler.hotel_loyalty_earn();

CREATE OR REPLACE FUNCTION scheduler.hotel_loyalty(p_tenant uuid, p_search text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s scheduler.hotel_loyalty_settings; q text := nullif(btrim(coalesce(p_search, '')), '');
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO s FROM scheduler.hotel_loyalty_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'settings', jsonb_build_object('is_active', coalesce(s.is_active, false), 'configured', s.tenant_id IS NOT NULL,
      'points_per_unit', coalesce(s.points_per_unit, 1), 'point_value', coalesce(s.point_value, 0.01),
      'tiers', coalesce(s.tiers, '[{"name":"Member","min":0},{"name":"Silver","min":1000},{"name":"Gold","min":5000},{"name":"Platinum","min":15000}]'::jsonb)),
    'members', coalesce((SELECT jsonb_agg(x ORDER BY (x->>'lifetime')::int DESC) FROM (
      SELECT jsonb_build_object('guest_id', g.id, 'name', g.name, 'email', g.email, 'is_vip', g.is_vip,
        'balance', coalesce(sum(l.points), 0), 'lifetime', coalesce(sum(l.points) FILTER (WHERE l.kind = 'earn'), 0),
        'tier', scheduler.hotel_loyalty_tier(p_tenant, coalesce(sum(l.points) FILTER (WHERE l.kind = 'earn'), 0)::int),
        'last', max(l.created_at)) AS x
      FROM scheduler.hotel_guests g JOIN scheduler.hotel_loyalty_ledger l ON l.guest_id = g.id
      WHERE g.tenant_id = p_tenant AND (q IS NULL OR g.name ILIKE '%' || q || '%' OR g.email ILIKE '%' || q || '%')
      GROUP BY g.id LIMIT 500) m), '[]'),
    'recent', coalesce((SELECT jsonb_agg(to_jsonb(l) || jsonb_build_object('guest', (SELECT name FROM scheduler.hotel_guests WHERE id = l.guest_id)) ORDER BY l.created_at DESC)
      FROM (SELECT * FROM scheduler.hotel_loyalty_ledger WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) l), '[]'));
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_loyalty_settings_save(p_tenant uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE tiers jsonb := coalesce(p_data->'tiers', '[{"name":"Member","min":0},{"name":"Silver","min":1000},{"name":"Gold","min":5000},{"name":"Platinum","min":15000}]');
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF jsonb_typeof(tiers) <> 'array' OR jsonb_array_length(tiers) = 0 THEN RAISE EXCEPTION 'Add at least one tier'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(tiers) t WHERE coalesce(btrim(t->>'name'), '') = '' OR (t->>'min') IS NULL OR (t->>'min')::int < 0) THEN
    RAISE EXCEPTION 'Each tier needs a name and the points it starts at';
  END IF;
  INSERT INTO scheduler.hotel_loyalty_settings (tenant_id, is_active, points_per_unit, point_value, tiers)
    VALUES (p_tenant, coalesce((p_data->>'is_active')::boolean, true), coalesce(nullif(p_data->>'points_per_unit', '')::numeric, 1),
      coalesce(nullif(p_data->>'point_value', '')::numeric, 0.01), tiers)
  ON CONFLICT (tenant_id) DO UPDATE SET is_active = excluded.is_active, points_per_unit = excluded.points_per_unit,
    point_value = excluded.point_value, tiers = excluded.tiers, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION scheduler.hotel_loyalty_adjust(p_tenant uuid, p_guest uuid, p_points int, p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.hotel_guests WHERE id = p_guest AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Guest not found'; END IF;
  IF coalesce(p_points, 0) = 0 THEN RAISE EXCEPTION 'Enter the points to add or take off'; END IF;
  IF coalesce(btrim(p_note), '') = '' THEN RAISE EXCEPTION 'Say why the points are changing'; END IF;
  IF p_points < 0 AND (SELECT coalesce(sum(points), 0) FROM scheduler.hotel_loyalty_ledger WHERE guest_id = p_guest) + p_points < 0 THEN
    RAISE EXCEPTION 'The guest doesn''t have that many points';
  END IF;
  INSERT INTO scheduler.hotel_loyalty_ledger (tenant_id, guest_id, kind, points, note, by_user) VALUES (p_tenant, p_guest, 'adjust', p_points, btrim(p_note), auth.uid());
END $$;

-- Spend points on a booking before arrival: lowers the nightly price by the points' value
CREATE OR REPLACE FUNCTION scheduler.hotel_loyalty_redeem(p_tenant uuid, p_reservation uuid, p_points int)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v scheduler.hotel_reservations; s scheduler.hotel_loyalty_settings; bal int; nights int; worth numeric; pts int; newrate numeric;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO s FROM scheduler.hotel_loyalty_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND OR NOT s.is_active OR s.point_value <= 0 THEN RAISE EXCEPTION 'Turn on loyalty and set what a point is worth first'; END IF;
  SELECT * INTO v FROM scheduler.hotel_reservations WHERE id = p_reservation AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found'; END IF;
  IF v.status <> 'booked' THEN RAISE EXCEPTION 'Points can be used on a booking before the guest checks in'; END IF;
  IF v.guest_id IS NULL THEN RAISE EXCEPTION 'This booking has no guest profile'; END IF;
  IF coalesce(p_points, 0) <= 0 THEN RAISE EXCEPTION 'Enter the points to use'; END IF;
  SELECT coalesce(sum(points), 0) INTO bal FROM scheduler.hotel_loyalty_ledger WHERE guest_id = v.guest_id;
  IF p_points > bal THEN RAISE EXCEPTION 'The guest has % points', bal; END IF;
  nights := v.check_out - v.check_in;
  -- Never take the stay below zero: cap the points at the stay's value
  pts := least(p_points, floor(v.nightly_rate * nights / s.point_value)::int);
  IF pts <= 0 THEN RAISE EXCEPTION 'This stay has nothing left to pay with points'; END IF;
  worth := round(pts * s.point_value, 2);
  newrate := greatest(round(v.nightly_rate - worth / nights, 2), 0);
  UPDATE scheduler.hotel_reservations SET nightly_rate = newrate, notes = left(coalesce(notes || E'\n', '') || format('%s points used (%s off)', pts, worth), 2000), updated_at = now()
    WHERE id = v.id;
  INSERT INTO scheduler.hotel_loyalty_ledger (tenant_id, guest_id, reservation_id, kind, points, note, by_user)
    VALUES (p_tenant, v.guest_id, v.id, 'redeem', -pts, 'Used on stay #' || v.number, auth.uid());
  RETURN jsonb_build_object('points_used', pts, 'value', worth, 'nightly_rate', newrate, 'balance', bal - pts);
END $$;

-- =====================================================================================
-- Property profit and loss
-- =====================================================================================
CREATE OR REPLACE FUNCTION scheduler.hotel_property_cost_center(p_tenant uuid, p_property uuid, p_cost_center uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pr scheduler.hotel_properties; cc uuid := p_cost_center;
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pr FROM scheduler.hotel_properties WHERE id = p_property AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Property not found'; END IF;
  IF cc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = cc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Cost centre not found'; END IF;
  IF cc IS NULL THEN
    SELECT id INTO cc FROM accounting.cost_centers WHERE tenant_id = p_tenant AND code = 'H-' || pr.code;
    IF cc IS NULL THEN
      INSERT INTO accounting.cost_centers (tenant_id, code, name, is_active) VALUES (p_tenant, 'H-' || pr.code, pr.name, true) RETURNING id INTO cc;
    END IF;
  END IF;
  UPDATE scheduler.hotel_properties SET cost_center_id = cc WHERE id = pr.id;
  RETURN cc;
END $$;

-- Room and folio income from stays billed in the period (by the stay's property), plus any income and costs
-- posted in the books against the property's cost centre (bills, payroll, journals).
CREATE OR REPLACE FUNCTION scheduler.hotel_property_pnl(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE rows jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a start date on or before the end date'; END IF;
  WITH props AS (
    SELECT p.id, p.code, p.name, p.cost_center_id FROM scheduler.hotel_properties p WHERE p.tenant_id = p_tenant
  ), stays AS (
    SELECT v.property_id, sum(round(i.subtotal * coalesce(i.exchange_rate, 1), 2)) AS income, count(*) AS n
    FROM scheduler.hotel_reservations v JOIN accounting.invoices i ON i.id = v.invoice_id
    WHERE v.tenant_id = p_tenant AND i.status <> 'void' AND coalesce(i.invoice_date, i.created_at::date) BETWEEN p_from AND p_to
    GROUP BY v.property_id
  ), books AS (
    SELECT l.cost_center_id, a.type, a.code, a.name, sum(l.debit - l.credit) AS net
    FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id = p_tenant AND l.cost_center_id IS NOT NULL AND a.type IN ('revenue', 'expense') AND e.entry_date BETWEEN p_from AND p_to
    GROUP BY l.cost_center_id, a.type, a.code, a.name
  )
  SELECT jsonb_agg(jsonb_build_object('property_id', p.id, 'code', p.code, 'name', p.name, 'cost_center_id', p.cost_center_id,
      'stays', coalesce(s.n, 0), 'stay_income', coalesce(s.income, 0),
      'other_income', coalesce((SELECT -sum(net) FROM books b WHERE b.cost_center_id = p.cost_center_id AND b.type = 'revenue'), 0),
      'costs', coalesce((SELECT sum(net) FROM books b WHERE b.cost_center_id = p.cost_center_id AND b.type = 'expense'), 0),
      'cost_lines', coalesce((SELECT jsonb_agg(jsonb_build_object('account', b.code || ' ' || b.name, 'amount', b.net) ORDER BY b.code)
        FROM books b WHERE b.cost_center_id = p.cost_center_id AND b.type = 'expense'), '[]')) ORDER BY p.name)
  INTO rows FROM props p LEFT JOIN stays s ON s.property_id = p.id;
  rows := coalesce((SELECT jsonb_agg(x || jsonb_build_object('profit', (x->>'stay_income')::numeric + (x->>'other_income')::numeric - (x->>'costs')::numeric))
    FROM jsonb_array_elements(coalesce(rows, '[]')) x), '[]');
  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'currency', accounting.base_currency(p_tenant), 'properties', rows,
    'total', jsonb_build_object(
      'stay_income', (SELECT coalesce(sum((x->>'stay_income')::numeric), 0) FROM jsonb_array_elements(rows) x),
      'other_income', (SELECT coalesce(sum((x->>'other_income')::numeric), 0) FROM jsonb_array_elements(rows) x),
      'costs', (SELECT coalesce(sum((x->>'costs')::numeric), 0) FROM jsonb_array_elements(rows) x),
      'profit', (SELECT coalesce(sum((x->>'profit')::numeric), 0) FROM jsonb_array_elements(rows) x)),
    'cost_centers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', code || ' ' || name) ORDER BY code) FROM accounting.cost_centers WHERE tenant_id = p_tenant AND is_active), '[]'));
END $$;

-- Channels and moves for the chain tools screen
CREATE OR REPLACE FUNCTION scheduler.hotel_chain_tools(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT scheduler.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN jsonb_build_object(
    'channels', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'kind', c.kind, 'is_active', c.is_active, 'hotel_property', c.hotel_property,
        'property', (SELECT name FROM scheduler.hotel_properties WHERE id = c.hotel_property),
        'queued', (SELECT count(*) FROM scheduler.hotel_channel_queue q WHERE q.channel_id = c.id AND q.status = 'waiting_for_keys' AND q.day >= current_date)) ORDER BY c.name)
      FROM scheduler.hotel_channels c WHERE c.tenant_id = p_tenant), '[]'),
    'moves', coalesce((SELECT jsonb_agg(to_jsonb(m) || jsonb_build_object('number', v.number, 'guest_name', v.guest_name,
        'from', (SELECT name FROM scheduler.hotel_properties WHERE id = m.from_property), 'to', (SELECT name FROM scheduler.hotel_properties WHERE id = m.to_property)) ORDER BY m.moved_at DESC)
      FROM (SELECT * FROM scheduler.hotel_stay_moves WHERE tenant_id = p_tenant ORDER BY moved_at DESC LIMIT 50) m JOIN scheduler.hotel_reservations v ON v.id = m.reservation_id), '[]'),
    'upcoming', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'number', v.number, 'guest_name', v.guest_name, 'status', v.status, 'room_type', v.room_type,
        'check_in', v.check_in, 'check_out', v.check_out, 'nightly_rate', v.nightly_rate, 'property_id', v.property_id, 'guest_id', v.guest_id,
        'property', (SELECT name FROM scheduler.hotel_properties WHERE id = v.property_id)) ORDER BY v.check_in)
      FROM (SELECT * FROM scheduler.hotel_reservations WHERE tenant_id = p_tenant AND status IN ('booked', 'checked_in') ORDER BY check_in LIMIT 300) v), '[]'));
END $$;

-- Grants: new functions callable by signed-in users (each checks the role itself)
DO $$ DECLARE f text; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'scheduler' AND p.proname IN ('hotel_held','hotel_free_at','hotel_set_channel_property','hotel_night_price','hotel_quote','hotel_pricing',
      'hotel_save_rate_rule','hotel_save_yield_rule','hotel_remove_price_rule','hotel_cro_search','hotel_cro_book','hotel_move_stay','hotel_groups_list',
      'hotel_group_add_block','hotel_group_save','hotel_group_pickup','hotel_group_set_status','hotel_loyalty_tier','hotel_loyalty','hotel_loyalty_settings_save',
      'hotel_loyalty_adjust','hotel_loyalty_redeem','hotel_property_cost_center','hotel_property_pnl','hotel_chain_tools')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'scheduler' AND p.proname IN ('hotel_property_guard','hotel_loyalty_earn','hotel_chain_stamp')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
