-- 363: Parking, the rest of the pack
--   Time-of-day tariffs, maximum stay with overstay charges, lost tickets, partner shop validation (billed to the partner),
--   pre-booking by staff and online (public booking page), and devices: ANPR cameras / barriers and pay-on-foot kiosks
--   talk to Get-ly through a device key (camera reads a plate in or out, the barrier opens when nothing is owed,
--   a kiosk takes the fee). Device makers' own protocols still need a small adapter on site.

ALTER TABLE commerce.pk_lots ADD COLUMN IF NOT EXISTS tz text NOT NULL DEFAULT 'UTC';
ALTER TABLE commerce.pk_lots ADD COLUMN IF NOT EXISTS lost_ticket_fee numeric(12,2) CHECK (lost_ticket_fee IS NULL OR lost_ticket_fee >= 0);
ALTER TABLE commerce.pk_lots ADD COLUMN IF NOT EXISTS max_stay_minutes int CHECK (max_stay_minutes IS NULL OR max_stay_minutes > 0);
ALTER TABLE commerce.pk_lots ADD COLUMN IF NOT EXISTS overstay_fee_per_hour numeric(12,2) CHECK (overstay_fee_per_hour IS NULL OR overstay_fee_per_hour >= 0);
ALTER TABLE commerce.pk_lots ADD COLUMN IF NOT EXISTS booking_enabled boolean NOT NULL DEFAULT false;
ALTER TABLE commerce.pk_lots ADD COLUMN IF NOT EXISTS booking_spaces int CHECK (booking_spaces IS NULL OR booking_spaces >= 0);
ALTER TABLE commerce.pk_tickets ADD COLUMN IF NOT EXISTS booking_id uuid;
ALTER TABLE commerce.pk_tickets ADD COLUMN IF NOT EXISTS lost boolean NOT NULL DEFAULT false;
ALTER TABLE commerce.pk_tickets ADD COLUMN IF NOT EXISTS discount numeric(12,2) NOT NULL DEFAULT 0;
ALTER TABLE commerce.pk_tickets ADD COLUMN IF NOT EXISTS paid_at timestamptz;
ALTER TABLE commerce.pk_tickets ADD COLUMN IF NOT EXISTS paid_via text;

CREATE TABLE IF NOT EXISTS commerce.pk_tariff_bands (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lot_id uuid NOT NULL REFERENCES commerce.pk_lots(id) ON DELETE CASCADE,
  days int[] NOT NULL DEFAULT '{1,2,3,4,5,6,7}',
  starts time NOT NULL,
  ends time NOT NULL,
  hourly_rate numeric(12,2) NOT NULL CHECK (hourly_rate >= 0),
  label text,
  CHECK (ends > starts OR ends = '00:00')
);

CREATE TABLE IF NOT EXISTS commerce.pk_partners (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  customer_id uuid REFERENCES accounting.customers(id),
  free_minutes int NOT NULL DEFAULT 0 CHECK (free_minutes >= 0),
  discount_pct numeric(5,2) NOT NULL DEFAULT 0 CHECK (discount_pct BETWEEN 0 AND 100),
  code text NOT NULL,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);

CREATE TABLE IF NOT EXISTS commerce.pk_validations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ticket_id uuid NOT NULL REFERENCES commerce.pk_tickets(id) ON DELETE CASCADE,
  partner_id uuid NOT NULL REFERENCES commerce.pk_partners(id),
  value numeric(12,2),
  invoice_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (ticket_id, partner_id)
);

CREATE TABLE IF NOT EXISTS commerce.pk_bookings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lot_id uuid NOT NULL REFERENCES commerce.pk_lots(id),
  code text NOT NULL,
  plate text NOT NULL,
  name text NOT NULL,
  phone text, email text,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  price numeric(12,2) NOT NULL,
  status text NOT NULL DEFAULT 'booked' CHECK (status IN ('booked','arrived','done','cancelled','no_show')),
  paid boolean NOT NULL DEFAULT false,
  invoice_id uuid,
  source text NOT NULL DEFAULT 'staff' CHECK (source IN ('staff','online')),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at),
  UNIQUE (tenant_id, code)
);
CREATE INDEX IF NOT EXISTS pk_bookings_window ON commerce.pk_bookings (lot_id, starts_at, ends_at) WHERE status IN ('booked','arrived');

CREATE TABLE IF NOT EXISTS commerce.pk_devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lot_id uuid NOT NULL REFERENCES commerce.pk_lots(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('entry_camera','exit_camera','kiosk')),
  name text NOT NULL,
  token text NOT NULL UNIQUE,
  last_seen_at timestamptz,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS commerce.pk_device_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES commerce.pk_devices(id) ON DELETE CASCADE,
  plate text, code text, action text, opened boolean, message text,
  created_at timestamptz NOT NULL DEFAULT now()
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pk_tariff_bands','pk_partners','pk_validations','pk_bookings','pk_devices','pk_device_events'] LOOP
    EXECUTE format('ALTER TABLE commerce.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON commerce.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON commerce.%I', t);
    EXECUTE format('CREATE POLICY tenant_read ON commerce.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- ============ Fees ============
-- Hourly rate at a moment: the time-of-day band that covers it, else the car park's normal rate
CREATE OR REPLACE FUNCTION commerce.pk_rate_at(l commerce.pk_lots, p_at timestamptz) RETURNS numeric
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT coalesce((SELECT b.hourly_rate FROM commerce.pk_tariff_bands b
    WHERE b.lot_id = l.id AND extract(isodow FROM p_at AT TIME ZONE l.tz)::int = ANY (b.days)
      AND (p_at AT TIME ZONE l.tz)::time >= b.starts AND ((p_at AT TIME ZONE l.tz)::time < b.ends OR b.ends = '00:00')
    ORDER BY b.starts DESC LIMIT 1), l.hourly_rate)
$$;

-- Fee for a stay: each started hour at the rate for that time of day, each 24 hours capped at the daily maximum,
-- plus the overstay charge for every started hour past the maximum stay.
CREATE OR REPLACE FUNCTION commerce.pk_fee_between(l commerce.pk_lots, p_from timestamptz, p_to timestamptz) RETURNS numeric
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE total numeric := 0; blk timestamptz := p_from; blk_end timestamptz; h timestamptz; s numeric; mins int;
BEGIN
  IF p_to <= p_from THEN RETURN 0; END IF;
  mins := ceil(extract(epoch FROM p_to - p_from) / 60)::int;
  WHILE blk < p_to LOOP
    blk_end := least(blk + interval '1 day', p_to); s := 0; h := blk;
    WHILE h < blk_end LOOP
      s := s + commerce.pk_rate_at(l, h); h := h + interval '1 hour';
    END LOOP;
    IF l.daily_max IS NOT NULL THEN s := least(s, l.daily_max); END IF;
    total := total + s; blk := blk + interval '1 day';
  END LOOP;
  IF l.max_stay_minutes IS NOT NULL AND mins > l.max_stay_minutes THEN
    total := total + ceil((mins - l.max_stay_minutes) / 60.0) * coalesce(l.overstay_fee_per_hour, 0);
  END IF;
  RETURN round(total, 2);
END $$;

-- The quote without a login check (used by staff screens, devices and exit)
CREATE OR REPLACE FUNCTION commerce.pk_quote_core(p_tenant uuid, p_code text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t commerce.pk_tickets; l commerce.pk_lots; mins int; pass uuid; bk commerce.pk_bookings; base numeric; fee numeric; free_m int := 0; pct numeric := 0;
  from_at timestamptz; overstay numeric := 0; lost_fee numeric := 0; partners jsonb;
BEGIN
  SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = upper(btrim(p_code));
  IF NOT FOUND THEN RAISE EXCEPTION 'No ticket with that code'; END IF;
  SELECT * INTO l FROM commerce.pk_lots WHERE id = t.lot_id;
  IF t.status = 'out' THEN RETURN to_jsonb(t) || jsonb_build_object('lot', l.name); END IF;
  mins := greatest(0, ceil(extract(epoch FROM now() - t.entered_at) / 60))::int;
  SELECT id INTO pass FROM commerce.pk_passes WHERE tenant_id = p_tenant AND lot_id = t.lot_id AND plate = t.plate AND current_date BETWEEN valid_from AND valid_to LIMIT 1;
  SELECT * INTO bk FROM commerce.pk_bookings WHERE id = t.booking_id;
  SELECT coalesce(sum(p.free_minutes), 0), coalesce(max(p.discount_pct), 0), coalesce(jsonb_agg(p.name), '[]') INTO free_m, pct, partners
    FROM commerce.pk_validations v JOIN commerce.pk_partners p ON p.id = v.partner_id WHERE v.ticket_id = t.id;
  IF pass IS NOT NULL OR mins <= l.grace_minutes THEN
    base := 0; fee := 0;
  ELSE
    base := commerce.pk_fee_between(l, t.entered_at, now());
    -- A paid booking covers its window; only time after it is charged
    from_at := t.entered_at;
    IF bk.id IS NOT NULL AND bk.paid THEN from_at := greatest(t.entered_at, bk.ends_at); END IF;
    from_at := from_at + make_interval(mins => free_m);
    fee := commerce.pk_fee_between(l, from_at, now());
    IF bk.id IS NOT NULL AND bk.paid AND now() <= bk.ends_at THEN fee := 0; END IF;
    fee := round(fee * (100 - pct) / 100, 2);
  END IF;
  IF t.lost THEN lost_fee := coalesce(l.lost_ticket_fee, 0); END IF;
  IF l.max_stay_minutes IS NOT NULL AND mins > l.max_stay_minutes THEN
    overstay := ceil((mins - l.max_stay_minutes) / 60.0) * coalesce(l.overstay_fee_per_hour, 0);
  END IF;
  RETURN to_jsonb(t) || jsonb_build_object('lot', l.name, 'minutes', mins, 'pass_id', pass, 'booking_code', bk.code, 'booking_paid', bk.paid,
    'base_fee', base, 'validated_by', partners, 'discount', greatest(base - fee, 0), 'overstay', overstay, 'lost_fee', lost_fee,
    'fee', fee + lost_fee);
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_quote(p_tenant uuid, p_code text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN commerce.pk_quote_core(p_tenant, p_code);
END $$;

-- ============ Entry and exit (staff, cameras and kiosks share these) ============
CREATE OR REPLACE FUNCTION commerce.pk_enter_core(p_tenant uuid, p_lot uuid, p_plate text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l commerce.pk_lots; t commerce.pk_tickets; pl text := commerce.pk_plate(p_plate); c text; bk uuid;
BEGIN
  SELECT * INTO l FROM commerce.pk_lots WHERE id = p_lot AND tenant_id = p_tenant AND active FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car park not found'; END IF;
  IF pl IS NOT NULL THEN
    SELECT id INTO bk FROM commerce.pk_bookings WHERE lot_id = l.id AND plate = pl AND status = 'booked'
      AND now() BETWEEN starts_at - interval '30 minutes' AND ends_at ORDER BY starts_at LIMIT 1;
  END IF;
  -- Spaces held for bookings count as taken, unless this car is the booking
  IF ((SELECT count(*) FROM commerce.pk_tickets WHERE lot_id = l.id AND status = 'in')
     + (CASE WHEN bk IS NULL THEN (SELECT count(*) FROM commerce.pk_bookings b WHERE b.lot_id = l.id AND b.status = 'booked' AND now() BETWEEN b.starts_at AND b.ends_at) ELSE 0 END)
     >= l.capacity) THEN
    RAISE EXCEPTION '% is full', l.name;
  END IF;
  IF pl IS NOT NULL AND EXISTS (SELECT 1 FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND plate = pl AND status = 'in') THEN
    RAISE EXCEPTION 'Vehicle % is already inside', pl;
  END IF;
  LOOP
    c := 'P' || commerce.ind3_code(7);
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = c);
  END LOOP;
  INSERT INTO commerce.pk_tickets (tenant_id, lot_id, code, plate, booking_id, created_by) VALUES (p_tenant, l.id, c, pl, bk, auth.uid()) RETURNING * INTO t;
  IF bk IS NOT NULL THEN UPDATE commerce.pk_bookings SET status = 'arrived' WHERE id = bk; END IF;
  RETURN to_jsonb(t) || jsonb_build_object('lot', l.name, 'hourly_rate', l.hourly_rate, 'daily_max', l.daily_max, 'booked', bk IS NOT NULL);
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_enter(p_tenant uuid, p_lot uuid, p_plate text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  RETURN commerce.pk_enter_core(p_tenant, p_lot, p_plate);
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_exit_core(p_tenant uuid, p_code text, p_method text, p_via text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q jsonb; t commerce.pk_tickets; bill jsonb; v_fee numeric; n int;
BEGIN
  SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = upper(btrim(p_code)) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No ticket with that code'; END IF;
  IF t.status = 'out' THEN RAISE EXCEPTION 'This ticket has already left'; END IF;
  q := commerce.pk_quote_core(p_tenant, t.code);
  v_fee := (q->>'fee')::numeric;
  IF v_fee > 0 THEN
    bill := commerce.ind3_bill(p_tenant, commerce.ind3_customer(p_tenant, 'Parking customers'),
      jsonb_build_array(jsonb_build_object('description', 'Parking ' || t.code || coalesce(' (' || t.plate || ')', '') || ', ' || (q->>'minutes') || ' minutes at ' || (q->>'lot')
        || CASE WHEN (q->>'lost_fee')::numeric > 0 THEN ', lost ticket' ELSE '' END,
        'quantity', 1, 'unit_price', v_fee)), 'Parking ticket ' || t.code, coalesce(p_method, 'cash'), NULL);
  END IF;
  UPDATE commerce.pk_tickets SET status = 'out', exited_at = now(), minutes = (q->>'minutes')::int, fee = v_fee, discount = coalesce((q->>'discount')::numeric, 0),
    pass_id = (q->>'pass_id')::uuid, invoice_id = (bill->>'invoice_id')::uuid, paid_at = CASE WHEN v_fee > 0 THEN now() END, paid_via = p_via
    WHERE id = t.id RETURNING * INTO t;
  -- Share the discount across the partners who validated, for billing them later
  SELECT count(*) INTO n FROM commerce.pk_validations WHERE ticket_id = t.id;
  IF n > 0 THEN UPDATE commerce.pk_validations SET value = round(t.discount / n, 2) WHERE ticket_id = t.id; END IF;
  IF t.booking_id IS NOT NULL THEN UPDATE commerce.pk_bookings SET status = 'done' WHERE id = t.booking_id; END IF;
  RETURN to_jsonb(t) || jsonb_build_object('invoice_number', bill->>'invoice_number');
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_exit(p_tenant uuid, p_code text, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the exit first'; END IF;
  RETURN commerce.pk_exit_core(p_tenant, p_code, p_method, 'staff');
END $$;

-- Lost ticket: find the car by plate and charge its stay plus the lost-ticket fee.
-- If the plate isn't on record, the lost-ticket fee alone is charged.
CREATE OR REPLACE FUNCTION commerce.pk_lost_ticket(p_tenant uuid, p_lot uuid, p_plate text, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t commerce.pk_tickets; pl text := commerce.pk_plate(p_plate); l commerce.pk_lots; c text;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the charge first'; END IF;
  SELECT * INTO l FROM commerce.pk_lots WHERE id = p_lot AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car park not found'; END IF;
  IF pl IS NULL THEN RAISE EXCEPTION 'Enter the vehicle number'; END IF;
  SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND lot_id = l.id AND plate = pl AND status = 'in' FOR UPDATE;
  IF NOT FOUND THEN
    IF l.lost_ticket_fee IS NULL THEN RAISE EXCEPTION 'No car % inside, and no lost-ticket fee is set for %', pl, l.name; END IF;
    LOOP
      c := 'L' || commerce.ind3_code(7);
      EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = c);
    END LOOP;
    INSERT INTO commerce.pk_tickets (tenant_id, lot_id, code, plate, entered_at, lost, created_by) VALUES (p_tenant, l.id, c, pl, now(), true, auth.uid()) RETURNING * INTO t;
  ELSE
    UPDATE commerce.pk_tickets SET lost = true WHERE id = t.id;
  END IF;
  RETURN commerce.pk_exit_core(p_tenant, t.code, p_method, 'staff');
END $$;

-- ============ Tariffs and rules ============
CREATE OR REPLACE FUNCTION commerce.pk_save_rules(p_tenant uuid, p_lot uuid, p_data jsonb, p_bands jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF nullif(p_data->>'tz', '') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = p_data->>'tz') THEN RAISE EXCEPTION 'Unknown time zone'; END IF;
  UPDATE commerce.pk_lots SET tz = coalesce(nullif(p_data->>'tz', ''), tz), lost_ticket_fee = nullif(p_data->>'lost_ticket_fee', '')::numeric,
    max_stay_minutes = nullif(p_data->>'max_stay_minutes', '')::int, overstay_fee_per_hour = nullif(p_data->>'overstay_fee_per_hour', '')::numeric,
    booking_enabled = coalesce((p_data->>'booking_enabled')::boolean, booking_enabled), booking_spaces = nullif(p_data->>'booking_spaces', '')::int
  WHERE id = p_lot AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car park not found'; END IF;
  IF p_bands IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_bands) b WHERE nullif(b->>'starts', '') IS NULL OR nullif(b->>'ends', '') IS NULL OR nullif(b->>'hourly_rate', '') IS NULL
        OR ((b->>'ends')::time <= (b->>'starts')::time AND (b->>'ends')::time <> '00:00')) THEN
      RAISE EXCEPTION 'Each time band needs a start, an end after it and an hourly rate';
    END IF;
    DELETE FROM commerce.pk_tariff_bands WHERE lot_id = p_lot;
    INSERT INTO commerce.pk_tariff_bands (tenant_id, lot_id, days, starts, ends, hourly_rate, label)
      SELECT p_tenant, p_lot, coalesce((SELECT array_agg(x::int) FROM jsonb_array_elements_text(b->'days') x), '{1,2,3,4,5,6,7}'),
        (b->>'starts')::time, (b->>'ends')::time, (b->>'hourly_rate')::numeric, nullif(btrim(b->>'label'), '')
      FROM jsonb_array_elements(p_bands) b;
  END IF;
END $$;

-- ============ Partner validation ============
CREATE OR REPLACE FUNCTION commerce.pk_save_partner(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved uuid; cust uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the shop''s name'; END IF;
  cust := commerce.ind3_customer(p_tenant, p_data->>'name', p_data->>'phone', p_data->>'email');
  IF p_id IS NULL THEN
    INSERT INTO commerce.pk_partners (tenant_id, name, customer_id, free_minutes, discount_pct, code)
      VALUES (p_tenant, btrim(p_data->>'name'), cust, coalesce(nullif(p_data->>'free_minutes', '')::int, 0), coalesce(nullif(p_data->>'discount_pct', '')::numeric, 0),
        'V' || commerce.ind3_code(5)) RETURNING id INTO saved;
  ELSE
    UPDATE commerce.pk_partners SET name = btrim(p_data->>'name'), free_minutes = coalesce(nullif(p_data->>'free_minutes', '')::int, 0),
      discount_pct = coalesce(nullif(p_data->>'discount_pct', '')::numeric, 0), active = coalesce((p_data->>'active')::boolean, active)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Partner not found'; END IF;
  END IF;
  RETURN saved;
END $$;

-- A partner shop validates a ticket (staff enter the shop's validation code, or the shop's own login does it)
CREATE OR REPLACE FUNCTION commerce.pk_validate(p_tenant uuid, p_ticket_code text, p_partner_code text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t commerce.pk_tickets; p commerce.pk_partners;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = upper(btrim(p_ticket_code));
  IF NOT FOUND THEN RAISE EXCEPTION 'No ticket with that code'; END IF;
  IF t.status = 'out' THEN RAISE EXCEPTION 'This car has already left'; END IF;
  SELECT * INTO p FROM commerce.pk_partners WHERE tenant_id = p_tenant AND code = upper(btrim(p_partner_code)) AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'No partner with that validation code'; END IF;
  INSERT INTO commerce.pk_validations (tenant_id, ticket_id, partner_id, created_by) VALUES (p_tenant, t.id, p.id, auth.uid())
    ON CONFLICT (ticket_id, partner_id) DO NOTHING;
  RETURN commerce.pk_quote_core(p_tenant, t.code);
END $$;

-- Invoice a partner for the parking they gave away
CREATE OR REPLACE FUNCTION commerce.pk_bill_partner(p_tenant uuid, p_partner uuid, p_to date, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.pk_partners; total numeric; cnt int; inv uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the invoice first'; END IF;
  SELECT * INTO p FROM commerce.pk_partners WHERE id = p_partner AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Partner not found'; END IF;
  SELECT coalesce(sum(v.value), 0), count(*) INTO total, cnt FROM commerce.pk_validations v JOIN commerce.pk_tickets t ON t.id = v.ticket_id
    WHERE v.partner_id = p.id AND v.invoice_id IS NULL AND t.status = 'out' AND t.exited_at::date <= coalesce(p_to, current_date) AND coalesce(v.value, 0) > 0;
  IF total <= 0 THEN RAISE EXCEPTION 'Nothing to bill yet'; END IF;
  inv := accounting.issue_invoice_from_lines(p_tenant, p.customer_id, current_date, current_date + 30, NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', 'Validated parking for your customers, ' || cnt || ' tickets to ' || coalesce(p_to, current_date), 'quantity', 1, 'unit_price', total)),
    'Parking validation, ' || p.name, true);
  UPDATE commerce.pk_validations v SET invoice_id = inv FROM commerce.pk_tickets t
    WHERE t.id = v.ticket_id AND v.partner_id = p.id AND v.invoice_id IS NULL AND t.status = 'out' AND t.exited_at::date <= coalesce(p_to, current_date) AND coalesce(v.value, 0) > 0;
  RETURN jsonb_build_object('invoice_id', inv, 'amount', total, 'tickets', cnt);
END $$;

-- ============ Pre-booking ============
CREATE OR REPLACE FUNCTION commerce.pk_book_core(p_tenant uuid, p_lot uuid, p_data jsonb, p_source text) RETURNS commerce.pk_bookings
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l commerce.pk_lots; b commerce.pk_bookings; s timestamptz := nullif(p_data->>'starts_at', '')::timestamptz; e timestamptz := nullif(p_data->>'ends_at', '')::timestamptz;
  pl text := commerce.pk_plate(p_data->>'plate'); c text; held int;
BEGIN
  SELECT * INTO l FROM commerce.pk_lots WHERE id = p_lot AND tenant_id = p_tenant AND active FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car park not found'; END IF;
  IF p_source = 'online' AND NOT l.booking_enabled THEN RAISE EXCEPTION 'This car park does not take online bookings'; END IF;
  IF pl IS NULL THEN RAISE EXCEPTION 'Enter the vehicle number'; END IF;
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter your name'; END IF;
  IF s IS NULL OR e IS NULL OR e <= s THEN RAISE EXCEPTION 'Choose when you arrive and leave'; END IF;
  IF s < now() - interval '15 minutes' THEN RAISE EXCEPTION 'The arrival time has passed'; END IF;
  IF e > s + interval '30 days' THEN RAISE EXCEPTION 'Book up to 30 days at a time'; END IF;
  SELECT count(*) INTO held FROM commerce.pk_bookings WHERE lot_id = l.id AND status IN ('booked','arrived') AND tstzrange(starts_at, ends_at) && tstzrange(s, e);
  IF held >= coalesce(l.booking_spaces, l.capacity) THEN RAISE EXCEPTION 'No spaces left to book at that time'; END IF;
  LOOP
    c := 'B' || commerce.ind3_code(6);
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.pk_bookings WHERE tenant_id = p_tenant AND code = c);
  END LOOP;
  INSERT INTO commerce.pk_bookings (tenant_id, lot_id, code, plate, name, phone, email, starts_at, ends_at, price, source)
    VALUES (p_tenant, l.id, c, pl, btrim(p_data->>'name'), nullif(btrim(p_data->>'phone'), ''), nullif(btrim(p_data->>'email'), ''), s, e,
      commerce.pk_fee_between(l, s, e), p_source)
    RETURNING * INTO b;
  RETURN b;
END $$;

-- Staff booking, optionally paid now
CREATE OR REPLACE FUNCTION commerce.pk_book(p_tenant uuid, p_lot uuid, p_data jsonb, p_method text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b commerce.pk_bookings; bill jsonb;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  b := commerce.pk_book_core(p_tenant, p_lot, p_data, 'staff');
  IF p_method IS NOT NULL AND b.price > 0 THEN
    bill := commerce.ind3_bill(p_tenant, commerce.ind3_customer(p_tenant, b.name, b.phone, b.email),
      jsonb_build_array(jsonb_build_object('description', 'Parking booking ' || b.code || ' (' || b.plate || ')', 'quantity', 1, 'unit_price', b.price)),
      'Parking booking ' || b.code, p_method, NULL);
    UPDATE commerce.pk_bookings SET paid = true, invoice_id = (bill->>'invoice_id')::uuid WHERE id = b.id RETURNING * INTO b;
  END IF;
  RETURN to_jsonb(b);
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_booking_pay(p_tenant uuid, p_booking uuid, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b commerce.pk_bookings; bill jsonb;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm first'; END IF;
  SELECT * INTO b FROM commerce.pk_bookings WHERE id = p_booking AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF b.paid THEN RAISE EXCEPTION 'Already paid'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is cancelled'; END IF;
  bill := commerce.ind3_bill(p_tenant, commerce.ind3_customer(p_tenant, b.name, b.phone, b.email),
    jsonb_build_array(jsonb_build_object('description', 'Parking booking ' || b.code || ' (' || b.plate || ')', 'quantity', 1, 'unit_price', b.price)),
    'Parking booking ' || b.code, coalesce(p_method, 'card'), NULL);
  UPDATE commerce.pk_bookings SET paid = true, invoice_id = (bill->>'invoice_id')::uuid WHERE id = b.id RETURNING * INTO b;
  RETURN to_jsonb(b);
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_booking_cancel(p_tenant uuid, p_booking uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  UPDATE commerce.pk_bookings SET status = 'cancelled' WHERE id = p_booking AND tenant_id = p_tenant AND status = 'booked';
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found or already used'; END IF;
END $$;

-- Public booking page (no login). Pay on arrival; staff mark it paid.
CREATE OR REPLACE FUNCTION commerce.pk_public_lots(p_tenant uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('company', (SELECT name FROM public.tenants WHERE id = p_tenant), 'currency', accounting.base_currency(p_tenant),
    'lots', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'hourly_rate', l.hourly_rate, 'daily_max', l.daily_max,
       'bands', coalesce((SELECT jsonb_agg(jsonb_build_object('days', b.days, 'starts', b.starts, 'ends', b.ends, 'hourly_rate', b.hourly_rate, 'label', b.label))
         FROM commerce.pk_tariff_bands b WHERE b.lot_id = l.id), '[]')) ORDER BY l.name)
     FROM commerce.pk_lots l WHERE l.tenant_id = p_tenant AND l.active AND l.booking_enabled), '[]'))
$$;

CREATE OR REPLACE FUNCTION commerce.pk_public_quote(p_tenant uuid, p_lot uuid, p_from timestamptz, p_to timestamptz) RETURNS numeric
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE l commerce.pk_lots;
BEGIN
  SELECT * INTO l FROM commerce.pk_lots WHERE id = p_lot AND tenant_id = p_tenant AND active AND booking_enabled;
  IF NOT FOUND THEN RAISE EXCEPTION 'This car park does not take online bookings'; END IF;
  IF p_to <= p_from OR p_to > p_from + interval '30 days' THEN RAISE EXCEPTION 'Check the times'; END IF;
  RETURN commerce.pk_fee_between(l, p_from, p_to);
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_public_book(p_tenant uuid, p_lot uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b commerce.pk_bookings;
BEGIN
  -- Simple flood guard: at most 20 online bookings a minute per company
  IF (SELECT count(*) FROM commerce.pk_bookings WHERE tenant_id = p_tenant AND source = 'online' AND created_at > now() - interval '1 minute') >= 20 THEN
    RAISE EXCEPTION 'Too many bookings right now. Please try again in a minute.';
  END IF;
  b := commerce.pk_book_core(p_tenant, p_lot, p_data, 'online');
  RETURN jsonb_build_object('code', b.code, 'plate', b.plate, 'starts_at', b.starts_at, 'ends_at', b.ends_at, 'price', b.price,
    'lot', (SELECT name FROM commerce.pk_lots WHERE id = b.lot_id));
END $$;

-- ============ Devices: ANPR cameras, barriers and pay-on-foot kiosks ============
CREATE OR REPLACE FUNCTION commerce.pk_add_device(p_tenant uuid, p_lot uuid, p_kind text, p_name text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d commerce.pk_devices;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.pk_lots WHERE id = p_lot AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Car park not found'; END IF;
  IF p_kind NOT IN ('entry_camera','exit_camera','kiosk') THEN RAISE EXCEPTION 'Choose entry camera, exit camera or kiosk'; END IF;
  INSERT INTO commerce.pk_devices (tenant_id, lot_id, kind, name, token)
    VALUES (p_tenant, p_lot, p_kind, coalesce(nullif(btrim(p_name), ''), initcap(replace(p_kind, '_', ' '))), encode(extensions.gen_random_bytes(24), 'hex'))
    RETURNING * INTO d;
  RETURN to_jsonb(d);
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_remove_device(p_tenant uuid, p_device uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  UPDATE commerce.pk_devices SET active = false WHERE id = p_device AND tenant_id = p_tenant;
END $$;

-- Called by a camera / barrier controller or kiosk with its device key (no login).
-- p_event: {plate} for cameras; {code} or {plate} with {action: 'quote' | 'pay', reference} for kiosks.
-- Returns {open: true/false, message, fee}. The barrier should open only when open is true.
CREATE OR REPLACE FUNCTION commerce.pk_device_event(p_token text, p_event jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE dv commerce.pk_devices; pl text := commerce.pk_plate(p_event->>'plate'); t commerce.pk_tickets; q jsonb; res jsonb; act text := coalesce(p_event->>'action', 'read');
BEGIN
  SELECT * INTO dv FROM commerce.pk_devices WHERE token = p_token AND active AND length(p_token) >= 32;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown device'; END IF;
  UPDATE commerce.pk_devices SET last_seen_at = now() WHERE id = dv.id;
  -- Devices have no login. Postings they cause (a kiosk payment) are made in the name of the company's owner,
  -- for this transaction only, so the books' own permission checks still run.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', (SELECT m.user_id FROM public.tenant_members m
    WHERE m.tenant_id = dv.tenant_id AND m.role = 'owner' ORDER BY m.user_id LIMIT 1), 'role', 'authenticated')::text, true);
  BEGIN
    IF dv.kind = 'entry_camera' THEN
      q := commerce.pk_enter_core(dv.tenant_id, dv.lot_id, pl);
      res := jsonb_build_object('open', true, 'message', 'Welcome', 'code', q->>'code');
    ELSE
      IF nullif(p_event->>'code', '') IS NOT NULL THEN
        SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = dv.tenant_id AND code = upper(btrim(p_event->>'code')) AND status = 'in';
      ELSE
        SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = dv.tenant_id AND lot_id = dv.lot_id AND plate = pl AND status = 'in';
      END IF;
      IF t.id IS NULL THEN
        res := jsonb_build_object('open', false, 'message', 'Ticket not found. Please call for help.');
      ELSE
        q := commerce.pk_quote_core(dv.tenant_id, t.code);
        IF dv.kind = 'kiosk' AND act = 'pay' THEN
          q := commerce.pk_exit_core(dv.tenant_id, t.code, 'card', 'kiosk');
          res := jsonb_build_object('open', false, 'paid', true, 'message', 'Paid, thank you. Please leave within 15 minutes.', 'fee', q->>'fee');
          -- the ticket is closed; the exit camera opens for this plate for 15 minutes
        ELSIF (q->>'fee')::numeric = 0 THEN
          q := commerce.pk_exit_core(dv.tenant_id, t.code, NULL, dv.kind);
          res := jsonb_build_object('open', dv.kind = 'exit_camera', 'message', 'Nothing to pay. Goodbye.', 'fee', 0);
        ELSE
          res := jsonb_build_object('open', false, 'message', 'Please pay at the machine', 'fee', q->>'fee', 'code', t.code);
        END IF;
      END IF;
      -- Paid at a kiosk in the last 15 minutes: let it out
      IF dv.kind = 'exit_camera' AND t.id IS NULL AND pl IS NOT NULL AND EXISTS (SELECT 1 FROM commerce.pk_tickets
          WHERE tenant_id = dv.tenant_id AND lot_id = dv.lot_id AND plate = pl AND status = 'out' AND paid_via = 'kiosk' AND exited_at > now() - interval '15 minutes') THEN
        res := jsonb_build_object('open', true, 'message', 'Paid. Goodbye.');
      END IF;
    END IF;
  EXCEPTION WHEN raise_exception THEN
    res := jsonb_build_object('open', false, 'message', SQLERRM);
  END;
  INSERT INTO commerce.pk_device_events (tenant_id, device_id, plate, code, action, opened, message)
    VALUES (dv.tenant_id, dv.id, pl, coalesce(res->>'code', t.code), act, coalesce((res->>'open')::boolean, false), res->>'message');
  RETURN res;
END $$;

-- ============ Screen data ============
CREATE OR REPLACE FUNCTION commerce.pk_tools(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  RETURN jsonb_build_object('can_manage', r IN ('owner','admin'), 'currency', commerce.ind3_currency(p_tenant), 'tenant_id', p_tenant,
    'lots', coalesce((SELECT jsonb_agg(to_jsonb(l) || jsonb_build_object('value', l.id, 'label', l.name,
        'bands', coalesce((SELECT jsonb_agg(to_jsonb(b) ORDER BY b.starts) FROM commerce.pk_tariff_bands b WHERE b.lot_id = l.id), '[]')) ORDER BY l.name)
      FROM commerce.pk_lots l WHERE l.tenant_id = p_tenant AND l.active), '[]'),
    'partners', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('value', p.id, 'label', p.name,
        'unbilled', (SELECT coalesce(sum(v.value), 0) FROM commerce.pk_validations v WHERE v.partner_id = p.id AND v.invoice_id IS NULL),
        'this_month', (SELECT count(*) FROM commerce.pk_validations v WHERE v.partner_id = p.id AND v.created_at >= date_trunc('month', now()))) ORDER BY p.name)
      FROM commerce.pk_partners p WHERE p.tenant_id = p_tenant), '[]'),
    'bookings', coalesce((SELECT jsonb_agg(to_jsonb(b) || jsonb_build_object('lot', l.name) ORDER BY b.starts_at)
      FROM commerce.pk_bookings b JOIN commerce.pk_lots l ON l.id = b.lot_id WHERE b.tenant_id = p_tenant AND b.ends_at >= now() - interval '1 day' AND b.status <> 'cancelled'), '[]'),
    'devices', coalesce((SELECT jsonb_agg(to_jsonb(d) - 'token' || jsonb_build_object('lot', l.name, 'token_hint', right(d.token, 4)) ORDER BY l.name, d.kind)
      FROM commerce.pk_devices d JOIN commerce.pk_lots l ON l.id = d.lot_id WHERE d.tenant_id = p_tenant AND d.active), '[]'),
    'events', coalesce((SELECT jsonb_agg(to_jsonb(e) || jsonb_build_object('device', d.name) ORDER BY e.created_at DESC)
      FROM (SELECT * FROM commerce.pk_device_events WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 50) e JOIN commerce.pk_devices d ON d.id = e.device_id), '[]'));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['commerce.pk_rate_at(commerce.pk_lots,timestamptz)','commerce.pk_fee_between(commerce.pk_lots,timestamptz,timestamptz)',
    'commerce.pk_quote_core(uuid,text)','commerce.pk_enter_core(uuid,uuid,text)','commerce.pk_exit_core(uuid,text,text,text)',
    'commerce.pk_book_core(uuid,uuid,jsonb,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['commerce.pk_quote(uuid,text)','commerce.pk_enter(uuid,uuid,text)','commerce.pk_exit(uuid,text,text,boolean)',
    'commerce.pk_lost_ticket(uuid,uuid,text,text,boolean)','commerce.pk_save_rules(uuid,uuid,jsonb,jsonb)','commerce.pk_save_partner(uuid,uuid,jsonb)',
    'commerce.pk_validate(uuid,text,text)','commerce.pk_bill_partner(uuid,uuid,date,boolean)','commerce.pk_book(uuid,uuid,jsonb,text)',
    'commerce.pk_booking_pay(uuid,uuid,text,boolean)','commerce.pk_booking_cancel(uuid,uuid)','commerce.pk_add_device(uuid,uuid,text,text)',
    'commerce.pk_remove_device(uuid,uuid)','commerce.pk_tools(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['commerce.pk_public_lots(uuid)','commerce.pk_public_quote(uuid,uuid,timestamptz,timestamptz)','commerce.pk_public_book(uuid,uuid,jsonb)',
    'commerce.pk_device_event(text,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon, authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
