-- 474: online car-park bookings.
-- Paying now needs the 64-character secret returned when the booking is made, not the
-- 6-character booking code (which could be guessed). Online bookings are also limited
-- per visitor (IP), not only per company.
ALTER TABLE commerce.pk_bookings
  ADD COLUMN IF NOT EXISTS pay_secret text,
  ADD COLUMN IF NOT EXISTS booked_ip_hash text;
CREATE INDEX IF NOT EXISTS pk_bookings_ip_recent ON commerce.pk_bookings (booked_ip_hash, created_at) WHERE booked_ip_hash IS NOT NULL;

CREATE OR REPLACE FUNCTION commerce.pk_visitor_hash()
 RETURNS text LANGUAGE sql STABLE SET search_path TO ''
AS $$
  SELECT encode(extensions.digest(coalesce(
    nullif(split_part(coalesce(current_setting('request.headers', true)::json->>'x-forwarded-for', ''), ',', 1), ''),
    current_setting('request.headers', true)::json->>'x-real-ip', 'unknown'), 'sha256'), 'hex');
$$;

CREATE OR REPLACE FUNCTION commerce.pk_public_book(p_tenant uuid, p_lot uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE b commerce.pk_bookings; v_ip text := commerce.pk_visitor_hash(); v_secret text := encode(extensions.gen_random_bytes(32), 'hex');
BEGIN
  IF (SELECT count(*) FROM commerce.pk_bookings WHERE tenant_id = p_tenant AND source = 'online' AND created_at > now() - interval '1 minute') >= 20 THEN
    RAISE EXCEPTION 'Too many bookings right now. Please try again in a minute.';
  END IF;
  IF (SELECT count(*) FROM commerce.pk_bookings WHERE booked_ip_hash = v_ip AND created_at > now() - interval '1 hour') >= 5 THEN
    RAISE EXCEPTION 'You have made several bookings already. Please try again later or call the car park.';
  END IF;
  b := commerce.pk_book_core(p_tenant, p_lot, p_data, 'online');
  UPDATE commerce.pk_bookings SET pay_secret = v_secret, booked_ip_hash = v_ip WHERE id = b.id;
  RETURN jsonb_build_object('code', b.code, 'secret', v_secret, 'plate', b.plate, 'starts_at', b.starts_at, 'ends_at', b.ends_at, 'price', b.price,
    'lot', (SELECT name FROM commerce.pk_lots WHERE id = b.lot_id));
END $function$;

CREATE OR REPLACE FUNCTION commerce.pk_public_pay(p_tenant uuid, p_code text, p_secret text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE b commerce.pk_bookings; inv uuid; tok text;
BEGIN
  SELECT * INTO b FROM commerce.pk_bookings WHERE tenant_id = p_tenant AND code = upper(btrim(p_code)) AND source = 'online' FOR UPDATE;
  IF NOT FOUND OR b.pay_secret IS NULL OR p_secret IS NULL OR b.pay_secret <> p_secret THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF b.paid THEN RAISE EXCEPTION 'This booking is already paid'; END IF;
  IF b.status <> 'booked' THEN RAISE EXCEPTION 'This booking can no longer be paid online'; END IF;
  IF coalesce(b.price, 0) <= 0 THEN RAISE EXCEPTION 'Nothing to pay'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.settings s JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
                 WHERE s.tenant_id = p_tenant AND a.is_cash AND a.is_active) THEN
    RAISE EXCEPTION 'This car park does not take card payments online. Pay when you arrive.';
  END IF;
  inv := b.invoice_id;
  IF inv IS NULL THEN
    inv := accounting.issue_invoice_from_lines(p_tenant, commerce.ind3_customer(p_tenant, b.name, b.phone, b.email), current_date, b.starts_at::date,
      NULL, NULL, NULL, jsonb_build_array(jsonb_build_object('description', 'Parking booking ' || b.code || ' (' || b.plate || ')', 'quantity', 1, 'unit_price', b.price)),
      'Parking booking ' || b.code, true);
    UPDATE commerce.pk_bookings SET invoice_id = inv WHERE id = b.id;
  END IF;
  SELECT token INTO tok FROM accounting.payment_links WHERE invoice_id = inv;
  IF tok IS NULL THEN
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token) VALUES (p_tenant, inv, encode(extensions.gen_random_bytes(32), 'hex'))
    ON CONFLICT (invoice_id) DO NOTHING;
    SELECT token INTO tok FROM accounting.payment_links WHERE invoice_id = inv;
  END IF;
  RETURN jsonb_build_object('token', tok);
END $function$;

DROP FUNCTION IF EXISTS commerce.pk_public_pay(uuid, text);
REVOKE EXECUTE ON FUNCTION commerce.pk_visitor_hash() FROM anon, public;
GRANT EXECUTE ON FUNCTION commerce.pk_public_pay(uuid, text, text) TO anon, authenticated;
