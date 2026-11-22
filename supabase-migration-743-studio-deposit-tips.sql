-- 743: Online booking deposits (public.book_slot extended), tips per appointment, and tips
-- flowing into HR commissions (hr.commission_lines gains a "Tip" source paid at 100%).

CREATE OR REPLACE FUNCTION public.booking_page(p_key text)
 RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT json_build_object(
    'company', t.name, 'time_zone', s.time_zone, 'welcome', s.welcome, 'max_days_ahead', s.max_days_ahead,
    'today', to_char(now() AT TIME ZONE s.time_zone, 'YYYY-MM-DD'),
    'currency', (SELECT a.base_currency FROM accounting.settings a WHERE a.tenant_id = s.tenant_id),
    'services', coalesce((
      SELECT json_agg(json_build_object('id', v.id, 'name', v.name, 'description', v.description,
        'duration_minutes', v.duration_minutes, 'price', v.price, 'location_type', v.location_type,
        'capacity', v.capacity, 'questions', v.questions,
        'deposit', CASE WHEN v.deposit_pct > 0 AND coalesce(v.price, 0) > 0 THEN round(v.price * v.deposit_pct / 100, 2) END,
        'late_cancel_hours', CASE WHEN v.late_cancel_fee > 0 THEN v.late_cancel_hours END,
        'late_cancel_fee', nullif(v.late_cancel_fee, 0),
        'staff', coalesce((SELECT json_agg(json_build_object('id', st.id, 'name', st.display_name) ORDER BY st.display_name)
          FROM scheduler.staff st
          JOIN public.tenant_members tm ON tm.tenant_id = st.tenant_id AND tm.user_id = st.user_id
          WHERE st.tenant_id = s.tenant_id AND st.is_bookable
            AND (cardinality(v.staff_ids) = 0 OR st.user_id = ANY (v.staff_ids))
            AND EXISTS (SELECT 1 FROM scheduler.hours h WHERE h.tenant_id = st.tenant_id AND h.user_id = st.user_id)), '[]'::json))
        ORDER BY v.name)
      FROM scheduler.services v WHERE v.tenant_id = s.tenant_id AND v.is_active), '[]'::json))
  FROM scheduler.settings s JOIN public.tenants t ON t.id = s.tenant_id
  WHERE s.booking_key = p_key AND s.booking_enabled AND t.is_active IS NOT FALSE;
$function$;

-- Internal: raise the deposit for a booking and, when card payments are set up, a pay link
CREATE OR REPLACE FUNCTION scheduler.booking_deposit(p_booking UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  b scheduler.bookings;
  svc scheduler.services;
  amt NUMERIC;
  inv UUID;
  tok TEXT;
BEGIN
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking;
  SELECT * INTO svc FROM scheduler.services WHERE id = b.service_id;
  IF coalesce(svc.deposit_pct, 0) <= 0 OR coalesce(svc.price, 0) <= 0 OR b.contact_id IS NULL THEN RETURN NULL; END IF;
  amt := round(svc.price * svc.deposit_pct / 100, 2);
  inv := scheduler.studio_invoice(b.tenant_id, b.contact_id,
    'Deposit (' || trim(to_char(svc.deposit_pct, 'FM990.##')) || '%) for ' || svc.name || ' on '
      || to_char(b.starts_at AT TIME ZONE scheduler.tz(b.tenant_id), 'DD Mon YYYY HH24:MI'),
    amt, 'Online booking deposit from ' || b.customer_name);
  UPDATE scheduler.bookings SET deposit_invoice_id = inv WHERE id = b.id;
  -- Same payment-link mechanism as accounting.payment_link_for, which needs a signed-in member
  IF EXISTS (SELECT 1 FROM accounting.settings s JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
      WHERE s.tenant_id = b.tenant_id AND a.is_cash AND a.is_active) THEN
    UPDATE accounting.invoices SET status = 'sent' WHERE id = inv AND status = 'draft';
    tok := encode(extensions.gen_random_bytes(32), 'hex');
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token) VALUES (b.tenant_id, inv, tok);
  END IF;
  RETURN jsonb_build_object('amount', amt, 'pay_token', tok, 'invoice_id', inv);
END $$;
REVOKE ALL ON FUNCTION scheduler.booking_deposit(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.book_slot(p_key text, p_service uuid, p_staff uuid, p_start timestamp with time zone, p_visitor jsonb)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s scheduler.settings;
  person UUID;
  chosen UUID;
  booking UUID;
  local_day DATE;
  away TEXT;
  places INT;
  address TEXT := lower(btrim(coalesce(p_visitor->>'email', '')));
  camp TEXT := nullif(btrim(coalesce(p_visitor->>'campaign', '')), '');
  dep JSONB;
BEGIN
  SELECT st.* INTO s FROM scheduler.settings st JOIN public.tenants t ON t.id = st.tenant_id
    WHERE st.booking_key = p_key AND st.booking_enabled AND t.is_active IS NOT FALSE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This booking page is not available';
  END IF;
  SELECT capacity INTO places FROM scheduler.services WHERE id = p_service AND tenant_id = s.tenant_id AND is_active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Service not found';
  END IF;
  IF p_staff IS NOT NULL THEN
    SELECT user_id INTO person FROM scheduler.staff WHERE id = p_staff AND tenant_id = s.tenant_id;
    IF person IS NULL THEN
      RAISE EXCEPTION 'Person not found';
    END IF;
  END IF;
  IF p_start IS NULL THEN
    RAISE EXCEPTION 'Choose a time';
  END IF;
  IF address = '' THEN
    RAISE EXCEPTION 'Enter your email';
  END IF;
  IF length(coalesce(camp, '')) > 100 THEN
    RAISE EXCEPTION 'The campaign name is too long';
  END IF;

  -- A spam attack stops here instead of filling the calendar
  IF (SELECT count(*) FROM scheduler.bookings WHERE tenant_id = s.tenant_id AND source = 'public'
      AND created_at > now() - interval '1 day') >= 300 THEN
    RAISE EXCEPTION 'Booking is busy right now. Please try again later.';
  END IF;
  IF (SELECT count(*) FROM scheduler.bookings WHERE tenant_id = s.tenant_id AND status = 'booked'
      AND lower(customer_email) = address AND starts_at > now()) >= 5 THEN
    RAISE EXCEPTION 'You already have 5 upcoming bookings. Cancel one to book another.';
  END IF;

  -- A holiday, or the chosen person's leave, gets a plain reason instead of "no longer free"
  local_day := (p_start AT TIME ZONE s.time_zone)::date;
  away := scheduler.away_reason(s.tenant_id, person, local_day);
  IF away IS NOT NULL AND (person IS NOT NULL OR away LIKE 'The company is closed%') THEN
    RAISE EXCEPTION '%', away;
  END IF;

  -- The time must still be free. With anyone, a group session that already has people fills up
  -- first; otherwise the person with the fewest upcoming bookings gets it.
  SELECT x.slot_staff INTO chosen
    FROM scheduler.free_slots(s.tenant_id, p_service, person, local_day, local_day, true, NULL) x
    WHERE x.slot_start = p_start
    ORDER BY CASE WHEN places > 1 THEN scheduler.seats_taken(scheduler.session_key_of(p_service, x.slot_staff, x.slot_start), NULL) ELSE 0 END DESC,
      (SELECT count(*) FROM scheduler.bookings b WHERE b.staff_id = x.slot_staff AND b.status = 'booked' AND b.starts_at > now()),
      x.slot_staff
    LIMIT 1;
  IF chosen IS NULL THEN
    RAISE EXCEPTION 'That time is no longer free. Please pick another time.';
  END IF;

  booking := scheduler.place_booking(s.tenant_id, p_service, chosen, p_start,
    jsonb_build_object('name', p_visitor->>'name', 'email', address, 'phone', p_visitor->>'phone', 'notes', p_visitor->>'notes',
      'campaign', camp,
      'answers', CASE WHEN jsonb_typeof(p_visitor->'answers') = 'object' THEN p_visitor->'answers' ELSE '{}'::jsonb END),
    NULL, 'public');

  -- Deposit (743): a problem here never stops the booking
  BEGIN
    dep := scheduler.booking_deposit(booking);
  EXCEPTION WHEN OTHERS THEN
    UPDATE scheduler.bookings SET invoice_note = left('No deposit invoice was made: ' || SQLERRM, 300) WHERE id = booking;
    dep := NULL;
  END;

  RETURN (scheduler.visitor_json(booking)::jsonb
    || jsonb_build_object('token', (SELECT token FROM scheduler.booking_tokens WHERE booking_id = booking))
    || CASE WHEN dep IS NOT NULL THEN jsonb_build_object('deposit', dep->'amount', 'deposit_pay_token', dep->'pay_token') ELSE '{}'::jsonb END)::json;
END;
$function$;

-- Tips on an appointment, for the person who gave it
CREATE OR REPLACE FUNCTION scheduler.booking_add_tip(p_tenant UUID, p_booking UUID, p_amount NUMERIC, p_method TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  b scheduler.bookings;
  tid UUID;
BEGIN
  PERFORM scheduler.require_staff(p_tenant);
  SELECT * INTO b FROM scheduler.bookings WHERE id = p_booking AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF b.status <> 'booked' THEN RAISE EXCEPTION 'This booking is cancelled'; END IF;
  IF b.staff_id IS NULL THEN RAISE EXCEPTION 'This booking has nobody to tip'; END IF;
  IF coalesce(p_amount, 0) <= 0 OR p_amount > 100000 THEN RAISE EXCEPTION 'Enter the tip amount'; END IF;
  IF coalesce(p_method, 'card') NOT IN ('cash', 'card', 'online') THEN RAISE EXCEPTION 'Choose cash, card or online'; END IF;
  INSERT INTO scheduler.booking_tips (tenant_id, booking_id, staff_user, amount, method, created_by)
    VALUES (p_tenant, b.id, b.staff_id, round(p_amount, 2), coalesce(p_method, 'card'), auth.uid()) RETURNING id INTO tid;
  RETURN json_build_object('id', tid, 'tips', (SELECT sum(amount) FROM scheduler.booking_tips WHERE booking_id = b.id));
END $$;

-- HR commissions: tips are passed through to the staff member in full
CREATE OR REPLACE FUNCTION hr.commission_lines(p_tenant uuid, p_from date, p_to date)
 RETURNS TABLE(user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  WITH sales AS (
    SELECT o.created_by uid, 'Shop order' src, '#' || o.number ref, o.paid_at::date d, ol.item_id, NULL::uuid service_id, ol.name label, 'products' kind,
      round(ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0), 2) value
    FROM commerce.orders o JOIN commerce.order_lines ol ON ol.order_id = o.id
    WHERE o.tenant_id = p_tenant AND o.status IN ('paid','packed','shipped') AND o.created_by IS NOT NULL
      AND o.paid_at::date BETWEEN p_from AND p_to
    UNION ALL
    SELECT vs.rep_user_id, 'Van sale', inv.invoice_number, inv.invoice_date, nullif(l->>'item_id', '')::uuid, NULL, l->>'description', 'products',
      round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2)
    FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id
    CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) l
    WHERE vs.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND vs.rep_user_id IS NOT NULL
      AND inv.invoice_date BETWEEN p_from AND p_to AND (l->>'unit_price')::numeric > 0
    UNION ALL
    SELECT st.user_id, 'Booking', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, b.service_id, sv.name, 'services', coalesce(sv.price, 0)
    FROM scheduler.bookings b JOIN scheduler.staff st ON st.id = b.staff_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.cancelled_at IS NULL AND coalesce(b.attendance, '') NOT IN ('no_show','noshow')
      AND b.starts_at::date BETWEEN p_from AND p_to AND st.user_id IS NOT NULL
    UNION ALL
    SELECT t.staff_user, 'Tip', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, NULL, 'Tip: ' || sv.name, 'tips', t.amount
    FROM scheduler.booking_tips t JOIN scheduler.bookings b ON b.id = t.booking_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE t.tenant_id = p_tenant AND b.starts_at::date BETWEEN p_from AND p_to
  )
  SELECT s.uid, s.src, s.ref, s.d, s.label, s.kind, s.value,
    CASE WHEN s.kind = 'tips' THEN 100 ELSE r.rate_pct END,
    CASE WHEN s.kind = 'tips' THEN s.value ELSE round(s.value * coalesce(r.rate_pct, 0) / 100, 2) END
  FROM sales s
  LEFT JOIN LATERAL (
    SELECT cr.rate_pct FROM hr.commission_rules cr
    WHERE s.kind <> 'tips' AND cr.tenant_id = p_tenant AND cr.active AND (cr.user_id IS NULL OR cr.user_id = s.uid)
      AND (cr.applies_to = 'all' OR cr.applies_to = s.kind
           OR (cr.applies_to = 'item' AND cr.item_id = s.item_id) OR (cr.applies_to = 'service' AND cr.service_id = s.service_id))
    ORDER BY (cr.user_id IS NOT NULL) DESC, CASE WHEN cr.applies_to IN ('item','service') THEN 0 WHEN cr.applies_to = 'all' THEN 2 ELSE 1 END, cr.created_at
    LIMIT 1
  ) r ON true
  WHERE s.value <> 0;
$function$;

-- Staff earnings from appointments: service sales, commission and tips
CREATE OR REPLACE FUNCTION scheduler.studio_staff_earnings(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM scheduler.require_manager(p_tenant);
  RETURN json_build_object(
    'staff', coalesce((SELECT json_agg(x ORDER BY x.name) FROM (
      SELECT l.user_id, coalesce(st.display_name, 'Unknown') name,
        count(*) FILTER (WHERE l.kind = 'services') appointments,
        coalesce(sum(l.sale) FILTER (WHERE l.kind = 'services'), 0) service_sales,
        coalesce(sum(l.commission) FILTER (WHERE l.kind = 'services'), 0) commission,
        coalesce(sum(l.commission) FILTER (WHERE l.kind = 'tips'), 0) tips,
        coalesce(sum(l.commission) FILTER (WHERE l.kind IN ('services', 'tips')), 0) total
      FROM hr.commission_lines(p_tenant, p_from, p_to) l
      LEFT JOIN scheduler.staff st ON st.tenant_id = p_tenant AND st.user_id = l.user_id
      WHERE l.kind IN ('services', 'tips') GROUP BY l.user_id, st.display_name) x), '[]'),
    'lines', coalesce((SELECT json_agg(l ORDER BY l.happened_on DESC) FROM (
      SELECT l.*, st.display_name staff_name FROM hr.commission_lines(p_tenant, p_from, p_to) l
      LEFT JOIN scheduler.staff st ON st.tenant_id = p_tenant AND st.user_id = l.user_id
      WHERE l.kind IN ('services', 'tips') LIMIT 500) l), '[]'),
    'rules', coalesce((SELECT json_agg(json_build_object('id', r.id, 'user_id', r.user_id, 'applies_to', r.applies_to,
        'service_id', r.service_id, 'rate_pct', r.rate_pct, 'active', r.active)) FROM hr.commission_rules r
      WHERE r.tenant_id = p_tenant AND r.applies_to IN ('services', 'service', 'all')), '[]')
  );
END $$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY['scheduler.booking_add_tip(uuid,uuid,numeric,text)','scheduler.studio_staff_earnings(uuid,date,date)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;
