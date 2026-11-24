-- 741: Studio class timetable, member booking with credits, waitlist, late-cancel and no-show fees.

-- Internal: give one credit-bearing place on a class to a contact. Returns the booking id.
CREATE OR REPLACE FUNCTION scheduler.studio_place(p_tenant UUID, p_class UUID, p_contact UUID, p_membership UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c scheduler.studio_classes;
  svc scheduler.services;
  m scheduler.studio_memberships;
  ct crm.contacts;
  booking UUID;
  inv accounting.invoices;
BEGIN
  SELECT * INTO c FROM scheduler.studio_classes WHERE id = p_class AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Class not found'; END IF;
  IF c.status <> 'scheduled' THEN RAISE EXCEPTION 'This class is cancelled'; END IF;
  SELECT * INTO svc FROM scheduler.services WHERE id = c.service_id;
  SELECT * INTO ct FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Member not found'; END IF;

  IF p_membership IS NOT NULL THEN
    SELECT * INTO m FROM scheduler.studio_memberships WHERE id = p_membership AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND OR m.contact_id <> p_contact THEN RAISE EXCEPTION 'That membership belongs to someone else'; END IF;
    IF m.status = 'frozen' THEN RAISE EXCEPTION 'This membership is frozen until %', to_char(m.frozen_until, 'DD Mon YYYY'); END IF;
    IF m.status <> 'active' THEN RAISE EXCEPTION 'This membership is %', m.status; END IF;
    IF m.expires_on IS NOT NULL AND m.expires_on < (c.starts_at AT TIME ZONE scheduler.tz(p_tenant))::date THEN
      RAISE EXCEPTION 'This pack expires before the class'; END IF;
    IF m.credits_left IS NOT NULL AND m.credits_left < svc.credits_per_booking THEN
      RAISE EXCEPTION 'No class credits left on this membership (% left, % needed)', m.credits_left, svc.credits_per_booking; END IF;
  END IF;

  booking := scheduler.place_booking(p_tenant, c.service_id, c.staff_id, c.starts_at,
    jsonb_build_object('name', ct.name, 'email', coalesce(ct.email, ''), 'phone', coalesce(to_jsonb(ct)->>'phone', ''),
      'notes', CASE WHEN c.room IS NOT NULL THEN 'Room: ' || c.room END, 'override_away', 'true'),
    p_contact, 'staff');

  IF p_membership IS NOT NULL THEN
    UPDATE scheduler.bookings SET membership_id = m.id WHERE id = booking;
    IF m.credits_left IS NOT NULL AND svc.credits_per_booking > 0 THEN
      UPDATE scheduler.studio_memberships SET credits_left = credits_left - svc.credits_per_booking WHERE id = m.id;
      INSERT INTO scheduler.studio_credit_moves (tenant_id, membership_id, booking_id, change, reason, created_by)
        VALUES (p_tenant, m.id, booking, -svc.credits_per_booking, 'Booked ' || svc.name, auth.uid());
    END IF;
    -- Covered by the membership: the pay-per-class draft invoice is not needed
    SELECT i.* INTO inv FROM accounting.invoices i JOIN scheduler.bookings b ON b.invoice_id = i.id WHERE b.id = booking;
    IF inv.status = 'draft' THEN
      UPDATE scheduler.bookings SET invoice_id = NULL, invoice_note = 'Covered by membership' WHERE id = booking;
      DELETE FROM accounting.invoices WHERE id = inv.id AND status = 'draft';
    END IF;
  END IF;
  RETURN booking;
END $$;

-- Internal: the class a booking belongs to
CREATE OR REPLACE FUNCTION scheduler.studio_class_of(p_booking UUID)
RETURNS UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT c.id FROM scheduler.bookings b JOIN scheduler.studio_classes c
    ON c.service_id = b.service_id AND c.staff_id = b.staff_id AND c.starts_at = b.starts_at
  WHERE b.id = p_booking;
$$;

-- Internal: hand freed places to the waitlist, first come first served
CREATE OR REPLACE FUNCTION scheduler.studio_promote(p_tenant UUID, p_class UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c scheduler.studio_classes;
  cap INT;
  w scheduler.studio_waitlist;
  booking UUID;
  moved INT := 0;
BEGIN
  SELECT * INTO c FROM scheduler.studio_classes WHERE id = p_class;
  IF c.status <> 'scheduled' OR c.starts_at < now() THEN RETURN 0; END IF;
  SELECT capacity INTO cap FROM scheduler.services WHERE id = c.service_id;
  FOR w IN SELECT * FROM scheduler.studio_waitlist WHERE class_id = p_class AND status = 'waiting' ORDER BY created_at LOOP
    EXIT WHEN scheduler.seats_taken(scheduler.session_key_of(c.service_id, c.staff_id, c.starts_at), NULL) >= cap;
    BEGIN
      booking := scheduler.studio_place(p_tenant, p_class, w.contact_id, w.membership_id);
      UPDATE scheduler.studio_waitlist SET status = 'promoted', booking_id = booking WHERE id = w.id;
      moved := moved + 1;
    EXCEPTION WHEN OTHERS THEN
      -- No credits left or similar: they lose their turn, the next person gets the place
      UPDATE scheduler.studio_waitlist SET status = 'removed' WHERE id = w.id;
    END;
  END LOOP;
  RETURN moved;
END $$;

-- Internal: charge a fee for a booking once
CREATE OR REPLACE FUNCTION scheduler.studio_charge_fee(p_booking UUID, p_kind TEXT, p_amount NUMERIC)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  b scheduler.bookings;
  svc_name TEXT;
  inv UUID;
BEGIN
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking;
  IF coalesce(p_amount, 0) <= 0 OR b.contact_id IS NULL
     OR EXISTS (SELECT 1 FROM scheduler.studio_fees WHERE booking_id = p_booking AND kind = p_kind) THEN
    RETURN NULL;
  END IF;
  SELECT name INTO svc_name FROM scheduler.services WHERE id = b.service_id;
  inv := scheduler.studio_invoice(b.tenant_id, b.contact_id,
    CASE p_kind WHEN 'no_show' THEN 'No-show fee: ' ELSE 'Late cancellation fee: ' END || svc_name || ' on '
      || to_char(b.starts_at AT TIME ZONE scheduler.tz(b.tenant_id), 'DD Mon YYYY HH24:MI'),
    p_amount, 'Studio fee for ' || b.customer_name);
  INSERT INTO scheduler.studio_fees (tenant_id, booking_id, kind, amount, invoice_id) VALUES (b.tenant_id, b.id, p_kind, p_amount, inv);
  RETURN inv;
END $$;

REVOKE ALL ON FUNCTION scheduler.studio_place(UUID, UUID, UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scheduler.studio_class_of(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scheduler.studio_promote(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scheduler.studio_charge_fee(UUID, TEXT, NUMERIC) FROM PUBLIC, anon, authenticated;

-- The week's timetable
CREATE OR REPLACE FUNCTION scheduler.studio_timetable(p_tenant UUID, p_from DATE, p_days INT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  zone TEXT;
  r TEXT := scheduler.role_of(p_tenant);
  start_day DATE;
BEGIN
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  zone := scheduler.tz(p_tenant);
  start_day := coalesce(p_from, (now() AT TIME ZONE zone)::date);
  RETURN json_build_object(
    'can_edit', r <> 'viewer',
    'time_zone', zone,
    'from', start_day,
    'services', coalesce((SELECT json_agg(json_build_object('id', id, 'name', name, 'capacity', capacity, 'price', price,
        'duration_minutes', duration_minutes, 'late_cancel_hours', late_cancel_hours, 'late_cancel_fee', late_cancel_fee,
        'no_show_fee', no_show_fee, 'credits_per_booking', credits_per_booking, 'deposit_pct', deposit_pct) ORDER BY name)
      FROM scheduler.services WHERE tenant_id = p_tenant AND is_active AND capacity > 1), '[]'),
    'staff', coalesce((SELECT json_agg(json_build_object('user_id', user_id, 'name', display_name) ORDER BY display_name)
      FROM scheduler.staff WHERE tenant_id = p_tenant AND is_bookable), '[]'),
    'classes', coalesce((SELECT json_agg(x ORDER BY x.starts_at) FROM (
      SELECT c.id, c.service_id, sv.name service, c.staff_id, st.display_name staff_name, c.starts_at,
        c.starts_at + sv.duration_minutes * interval '1 minute' ends_at, c.room, c.status, sv.capacity,
        scheduler.seats_taken(scheduler.session_key_of(c.service_id, c.staff_id, c.starts_at), NULL) taken,
        (SELECT count(*) FROM scheduler.studio_waitlist w WHERE w.class_id = c.id AND w.status = 'waiting') waiting
      FROM scheduler.studio_classes c JOIN scheduler.services sv ON sv.id = c.service_id
      LEFT JOIN scheduler.staff st ON st.tenant_id = c.tenant_id AND st.user_id = c.staff_id
      WHERE c.tenant_id = p_tenant AND c.starts_at >= (start_day::timestamp AT TIME ZONE zone)
        AND c.starts_at < ((start_day + greatest(1, least(coalesce(p_days, 7), 42)))::timestamp AT TIME ZONE zone)) x), '[]')
  );
END $$;

-- Add a class, optionally repeating weekly
CREATE OR REPLACE FUNCTION scheduler.studio_save_class(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  svc scheduler.services;
  who UUID := nullif(p_data->>'staff_id', '')::uuid;
  starts TIMESTAMPTZ := nullif(p_data->>'starts_at', '')::timestamptz;
  weeks INT := coalesce(nullif(p_data->>'repeat_weeks', '')::int, 1);
  room_name TEXT := nullif(btrim(coalesce(p_data->>'room', '')), '');
  made INT := 0;
  i INT;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO svc FROM scheduler.services WHERE id = nullif(p_data->>'service_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a class type'; END IF;
  IF svc.capacity < 2 THEN RAISE EXCEPTION 'A class needs a service with more than one place. Raise its capacity in Services.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.staff WHERE tenant_id = p_tenant AND user_id = who) THEN RAISE EXCEPTION 'Choose the instructor'; END IF;
  IF starts IS NULL THEN RAISE EXCEPTION 'Choose a date and time'; END IF;
  IF weeks < 1 OR weeks > 26 THEN RAISE EXCEPTION 'Repeat for 1 to 26 weeks'; END IF;
  IF length(coalesce(room_name, '')) > 120 THEN RAISE EXCEPTION 'The room name is too long'; END IF;
  FOR i IN 0 .. weeks - 1 LOOP
    INSERT INTO scheduler.studio_classes (tenant_id, service_id, staff_id, starts_at, room, created_by)
      VALUES (p_tenant, svc.id, who, starts + i * interval '7 days', room_name, auth.uid())
      ON CONFLICT (service_id, staff_id, starts_at) DO NOTHING;
    IF FOUND THEN made := made + 1; END IF;
  END LOOP;
  RETURN json_build_object('created', made);
END $$;

-- Book a member onto a class, or onto the waitlist when it is full
CREATE OR REPLACE FUNCTION scheduler.studio_book(p_tenant UUID, p_class UUID, p_contact UUID, p_membership UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c scheduler.studio_classes;
  cap INT;
  plan UUID := p_membership;
  booking UUID;
  pos INT;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO c FROM scheduler.studio_classes WHERE id = p_class AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Class not found'; END IF;
  IF c.status <> 'scheduled' THEN RAISE EXCEPTION 'This class is cancelled'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Member not found'; END IF;
  -- No membership chosen: use their active one (unlimited first, then the one with most credits)
  IF plan IS NULL THEN
    SELECT m.id INTO plan FROM scheduler.studio_memberships m
      WHERE m.tenant_id = p_tenant AND m.contact_id = p_contact AND m.status = 'active'
        AND (m.expires_on IS NULL OR m.expires_on >= current_date) AND (m.credits_left IS NULL OR m.credits_left > 0)
      ORDER BY (m.credits_left IS NULL) DESC, m.credits_left DESC LIMIT 1;
  END IF;
  SELECT capacity INTO cap FROM scheduler.services WHERE id = c.service_id;
  IF scheduler.seats_taken(scheduler.session_key_of(c.service_id, c.staff_id, c.starts_at), NULL) >= cap THEN
    IF EXISTS (SELECT 1 FROM scheduler.bookings b WHERE b.session_key = scheduler.session_key_of(c.service_id, c.staff_id, c.starts_at)
        AND b.status = 'booked' AND b.contact_id = p_contact) THEN
      RAISE EXCEPTION 'Already booked on this class';
    END IF;
    INSERT INTO scheduler.studio_waitlist (tenant_id, class_id, contact_id, membership_id) VALUES (p_tenant, c.id, p_contact, plan)
      ON CONFLICT DO NOTHING;
    SELECT count(*) INTO pos FROM scheduler.studio_waitlist WHERE class_id = c.id AND status = 'waiting'
      AND created_at <= (SELECT created_at FROM scheduler.studio_waitlist WHERE class_id = c.id AND contact_id = p_contact AND status = 'waiting');
    RETURN json_build_object('waitlisted', true, 'position', pos);
  END IF;
  booking := scheduler.studio_place(p_tenant, c.id, p_contact, plan);
  RETURN json_build_object('waitlisted', false, 'booking_id', booking, 'membership_id', plan,
    'credits_left', (SELECT credits_left FROM scheduler.studio_memberships WHERE id = plan));
END $$;

-- Cancel a member's place: late cancels forfeit the credit and may carry a fee; the waitlist moves up
CREATE OR REPLACE FUNCTION scheduler.studio_cancel_booking(p_tenant UUID, p_booking UUID, p_reason TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  b scheduler.bookings;
  svc scheduler.services;
  late BOOLEAN;
  fee_invoice UUID;
  refunded INT := 0;
  cls UUID;
  promoted INT := 0;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  SELECT * INTO svc FROM scheduler.services WHERE id = b.service_id;
  late := b.starts_at - now() < svc.late_cancel_hours * interval '1 hour';
  cls := scheduler.studio_class_of(b.id);
  PERFORM scheduler.do_cancel(b.id, coalesce(nullif(btrim(coalesce(p_reason, '')), ''), CASE WHEN late THEN 'Late cancellation' END), false);
  IF late THEN
    fee_invoice := scheduler.studio_charge_fee(b.id, 'late_cancel', svc.late_cancel_fee);
  ELSIF b.membership_id IS NOT NULL THEN
    SELECT -change INTO refunded FROM scheduler.studio_credit_moves WHERE booking_id = b.id AND change < 0 LIMIT 1;
    IF coalesce(refunded, 0) > 0 THEN
      UPDATE scheduler.studio_memberships SET credits_left = credits_left + refunded WHERE id = b.membership_id AND credits_left IS NOT NULL;
      INSERT INTO scheduler.studio_credit_moves (tenant_id, membership_id, booking_id, change, reason, created_by)
        VALUES (p_tenant, b.membership_id, b.id, refunded, 'Cancelled in time: ' || svc.name, auth.uid());
    END IF;
  END IF;
  IF cls IS NOT NULL THEN promoted := scheduler.studio_promote(p_tenant, cls); END IF;
  RETURN json_build_object('late', late, 'fee_invoice_id', fee_invoice, 'credits_back', coalesce(refunded, 0), 'promoted', promoted);
END $$;

-- Mark a no-show and charge the no-show fee
CREATE OR REPLACE FUNCTION scheduler.studio_no_show(p_tenant UUID, p_booking UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  fee NUMERIC;
  inv UUID;
BEGIN
  PERFORM scheduler.mark_attendance(p_tenant, p_booking, 'no_show');
  SELECT sv.no_show_fee INTO fee FROM scheduler.bookings b JOIN scheduler.services sv ON sv.id = b.service_id WHERE b.id = p_booking;
  inv := scheduler.studio_charge_fee(p_booking, 'no_show', fee);
  RETURN json_build_object('fee', CASE WHEN inv IS NULL THEN 0 ELSE fee END, 'fee_invoice_id', inv);
END $$;

-- Cancel a whole class: everyone gets their credit back, the waitlist is cleared
CREATE OR REPLACE FUNCTION scheduler.studio_cancel_class(p_tenant UUID, p_class UUID, p_reason TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c scheduler.studio_classes;
  b scheduler.bookings;
  n INT := 0;
  back INT;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO c FROM scheduler.studio_classes WHERE id = p_class AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Class not found'; END IF;
  IF c.status = 'cancelled' THEN RAISE EXCEPTION 'This class is already cancelled'; END IF;
  UPDATE scheduler.studio_classes SET status = 'cancelled' WHERE id = c.id;
  FOR b IN SELECT * FROM scheduler.bookings WHERE session_key = scheduler.session_key_of(c.service_id, c.staff_id, c.starts_at) AND status = 'booked' LOOP
    PERFORM scheduler.do_cancel(b.id, coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'Class cancelled by the studio'), false);
    SELECT -change INTO back FROM scheduler.studio_credit_moves WHERE booking_id = b.id AND change < 0 LIMIT 1;
    IF b.membership_id IS NOT NULL AND coalesce(back, 0) > 0 THEN
      UPDATE scheduler.studio_memberships SET credits_left = credits_left + back WHERE id = b.membership_id AND credits_left IS NOT NULL;
      INSERT INTO scheduler.studio_credit_moves (tenant_id, membership_id, booking_id, change, reason, created_by)
        VALUES (p_tenant, b.membership_id, b.id, back, 'Class cancelled by the studio', auth.uid());
    END IF;
    n := n + 1;
  END LOOP;
  UPDATE scheduler.studio_waitlist SET status = 'removed' WHERE class_id = c.id AND status = 'waiting';
  RETURN json_build_object('cancelled_bookings', n);
END $$;

-- Who is on a class
CREATE OR REPLACE FUNCTION scheduler.studio_roster(p_tenant UUID, p_class UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c scheduler.studio_classes;
BEGIN
  IF scheduler.role_of(p_tenant) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO c FROM scheduler.studio_classes WHERE id = p_class AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Class not found'; END IF;
  RETURN json_build_object(
    'class', (SELECT row_to_json(x) FROM (SELECT c.id, c.starts_at, c.room, c.status, c.staff_id, sv.name service, sv.capacity, sv.no_show_fee,
      sv.late_cancel_fee, sv.late_cancel_hours, c.starts_at <= now() started FROM scheduler.services sv WHERE sv.id = c.service_id) x),
    'bookings', coalesce((SELECT json_agg(json_build_object('id', b.id, 'name', b.customer_name, 'email', b.customer_email,
        'contact_id', b.contact_id, 'status', b.status, 'attendance', b.attendance, 'plan', p.name, 'credits_left', m.credits_left,
        'fees', (SELECT coalesce(sum(f.amount), 0) FROM scheduler.studio_fees f WHERE f.booking_id = b.id),
        'tips', (SELECT coalesce(sum(t.amount), 0) FROM scheduler.booking_tips t WHERE t.booking_id = b.id),
        'invoice_note', b.invoice_note) ORDER BY b.status, b.created_at)
      FROM scheduler.bookings b LEFT JOIN scheduler.studio_memberships m ON m.id = b.membership_id
      LEFT JOIN scheduler.studio_plans p ON p.id = m.plan_id
      WHERE b.tenant_id = p_tenant AND b.session_key = scheduler.session_key_of(c.service_id, c.staff_id, c.starts_at)), '[]'),
    'waitlist', coalesce((SELECT json_agg(json_build_object('id', w.id, 'name', ct.name, 'status', w.status, 'added', w.created_at) ORDER BY w.created_at)
      FROM scheduler.studio_waitlist w JOIN crm.contacts ct ON ct.id = w.contact_id WHERE w.class_id = c.id AND w.status = 'waiting'), '[]')
  );
END $$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['studio_timetable(uuid,date,integer)','studio_save_class(uuid,jsonb)','studio_book(uuid,uuid,uuid,uuid)',
    'studio_cancel_booking(uuid,uuid,text)','studio_no_show(uuid,uuid)','studio_cancel_class(uuid,uuid,text)','studio_roster(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION scheduler.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION scheduler.%s TO authenticated', f);
  END LOOP;
END $$;
