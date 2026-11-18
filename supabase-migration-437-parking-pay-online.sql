-- 437: Parking, pay online when booking
--   After an online booking the driver can pay by card straight away: the booking gets an invoice and an
--   online payment link (the same Stripe checkout every Get-ly invoice uses). When that invoice is paid,
--   the booking is marked paid. Paying at the counter later settles the same invoice, never a second one.
-- Additive only.

CREATE OR REPLACE FUNCTION commerce.pk_public_pay(p_tenant uuid, p_code text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b commerce.pk_bookings; inv uuid; tok text;
BEGIN
  SELECT * INTO b FROM commerce.pk_bookings WHERE tenant_id = p_tenant AND code = upper(btrim(p_code)) AND source = 'online' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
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
END $$;

-- Whether the public booking page should offer "pay now"
CREATE OR REPLACE FUNCTION commerce.pk_public_can_pay(p_tenant uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM accounting.settings s JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
                 WHERE s.tenant_id = p_tenant AND a.is_cash AND a.is_active);
$$;

-- An invoice paid in full marks its parking booking paid
CREATE OR REPLACE FUNCTION commerce.pk_invoice_paid() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.status = 'paid' AND OLD.status IS DISTINCT FROM 'paid' THEN
    UPDATE commerce.pk_bookings SET paid = true WHERE invoice_id = NEW.id AND tenant_id = NEW.tenant_id AND NOT paid;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS pk_invoice_paid ON accounting.invoices;
-- Any update: the status is set by the invoice's own triggers, not always in the UPDATE's column list
CREATE TRIGGER pk_invoice_paid AFTER UPDATE ON accounting.invoices
  FOR EACH ROW WHEN (NEW.status = 'paid' AND OLD.status IS DISTINCT FROM 'paid') EXECUTE FUNCTION commerce.pk_invoice_paid();

-- Counter payment: settle the booking's existing invoice if it has one, else bill as before
CREATE OR REPLACE FUNCTION commerce.pk_booking_pay(p_tenant uuid, p_booking uuid, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b commerce.pk_bookings; bill jsonb; i accounting.invoices; due numeric;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm first'; END IF;
  SELECT * INTO b FROM commerce.pk_bookings WHERE id = p_booking AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking not found'; END IF;
  IF b.paid THEN RAISE EXCEPTION 'Already paid'; END IF;
  IF b.status = 'cancelled' THEN RAISE EXCEPTION 'This booking is cancelled'; END IF;
  IF b.invoice_id IS NOT NULL THEN
    SELECT * INTO i FROM accounting.invoices WHERE id = b.invoice_id;
    due := i.amount - i.amount_paid - i.amount_credited;
    IF due > 0 THEN
      PERFORM accounting.record_payment(p_tenant, i.id, NULL, commerce.account_for(p_tenant, coalesce(p_method, 'card')), current_date, due,
        'Parking booking ' || b.code, NULL);
    END IF;
    UPDATE commerce.pk_bookings SET paid = true WHERE id = b.id RETURNING * INTO b;
  ELSE
    bill := commerce.ind3_bill(p_tenant, commerce.ind3_customer(p_tenant, b.name, b.phone, b.email),
      jsonb_build_array(jsonb_build_object('description', 'Parking booking ' || b.code || ' (' || b.plate || ')', 'quantity', 1, 'unit_price', b.price)),
      'Parking booking ' || b.code, coalesce(p_method, 'card'), NULL);
    UPDATE commerce.pk_bookings SET paid = true, invoice_id = (bill->>'invoice_id')::uuid WHERE id = b.id RETURNING * INTO b;
  END IF;
  RETURN to_jsonb(b);
END $$;

REVOKE ALL ON FUNCTION commerce.pk_public_pay(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION commerce.pk_public_can_pay(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION commerce.pk_invoice_paid() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.pk_public_pay(uuid, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.pk_public_can_pay(uuid) TO anon, authenticated;

UPDATE accounting.industry_packs SET version = version + 1, updated_at = now(),
  pack = pack || jsonb_build_object('coming', jsonb_build_array(
    'Ready-made adapters for each make of ANPR camera, barrier and pay machine (devices connect through Get-ly''s device link, set up by your installer)'))
WHERE code = 'parking';

NOTIFY pgrst, 'reload schema';
