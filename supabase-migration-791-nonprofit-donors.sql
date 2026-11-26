-- 791: Nonprofit donor management on top of accounting.funds (migration-era funds.tsx).
-- Donor 360, pledges and recurring gifts, gifts with numbered donation receipts, UK Gift Aid declarations.
-- A gift can be posted to the books: an invoice tagged to the fund's cost center, settled at once with
-- record_payment into the chosen bank account, so fund_report picks it up as fund income.
CREATE TABLE IF NOT EXISTS accounting.donors (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  contact_id uuid REFERENCES crm.contacts(id) ON DELETE SET NULL,
  customer_id uuid REFERENCES accounting.customers(id),
  kind text NOT NULL DEFAULT 'individual' CHECK (kind IN ('individual','organisation','trust','church','company')),
  title text, name text NOT NULL, email text, phone text,
  house text, address text, postcode text,
  uk_taxpayer boolean NOT NULL DEFAULT false,
  communication text NOT NULL DEFAULT 'email' CHECK (communication IN ('email','post','phone','none')),
  notes text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS donors_tenant_idx ON accounting.donors (tenant_id, name);
CREATE INDEX IF NOT EXISTS donors_contact_idx ON accounting.donors (contact_id);
CREATE INDEX IF NOT EXISTS donors_customer_idx ON accounting.donors (customer_id);

CREATE TABLE IF NOT EXISTS accounting.gift_aid_declarations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  donor_id uuid NOT NULL REFERENCES accounting.donors(id) ON DELETE CASCADE,
  declared_on date NOT NULL,
  method text NOT NULL DEFAULT 'written' CHECK (method IN ('written','online','oral')),
  covers_past_years boolean NOT NULL DEFAULT true,  -- the standard wording: past 4 years and all future gifts
  valid_from date NOT NULL,
  cancelled_on date,
  wording text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS gad_donor_idx ON accounting.gift_aid_declarations (tenant_id, donor_id);

CREATE TABLE IF NOT EXISTS accounting.donor_pledges (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  donor_id uuid NOT NULL REFERENCES accounting.donors(id) ON DELETE CASCADE,
  fund_id uuid REFERENCES accounting.funds(id),
  frequency text NOT NULL DEFAULT 'once' CHECK (frequency IN ('once','monthly','quarterly','annually')),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  total_pledged numeric(14,2),
  pledged_on date NOT NULL,
  next_due date,
  ends_on date,
  method text NOT NULL DEFAULT 'direct_debit' CHECK (method IN ('cash','cheque','card','bank_transfer','direct_debit','standing_order','payroll')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','fulfilled','cancelled')),
  notes text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS pledges_donor_idx ON accounting.donor_pledges (tenant_id, donor_id);
CREATE INDEX IF NOT EXISTS pledges_fund_idx ON accounting.donor_pledges (fund_id);

CREATE TABLE IF NOT EXISTS accounting.donor_gifts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  donor_id uuid NOT NULL REFERENCES accounting.donors(id),
  pledge_id uuid REFERENCES accounting.donor_pledges(id) ON DELETE SET NULL,
  fund_id uuid REFERENCES accounting.funds(id),
  received_on date NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  method text NOT NULL DEFAULT 'bank_transfer' CHECK (method IN ('cash','cheque','card','bank_transfer','direct_debit','standing_order','payroll')),
  reference text,
  gift_aid_eligible boolean NOT NULL DEFAULT false,
  gift_aid_amount numeric(14,2) NOT NULL DEFAULT 0,
  gift_aid_claimed_on date,
  receipt_no int NOT NULL,
  invoice_id uuid REFERENCES accounting.invoices(id),
  payment_id uuid,
  notes text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, receipt_no)
);
CREATE INDEX IF NOT EXISTS gifts_donor_idx ON accounting.donor_gifts (tenant_id, donor_id, received_on);
CREATE INDEX IF NOT EXISTS gifts_pledge_idx ON accounting.donor_gifts (pledge_id);
CREATE INDEX IF NOT EXISTS gifts_fund_idx ON accounting.donor_gifts (fund_id);
CREATE INDEX IF NOT EXISTS gifts_invoice_idx ON accounting.donor_gifts (invoice_id);

ALTER TABLE accounting.donors ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.gift_aid_declarations ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.donor_pledges ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.donor_gifts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.donors, accounting.gift_aid_declarations, accounting.donor_pledges, accounting.donor_gifts FROM anon, authenticated;

-- Is a gift on this date covered by a live Gift Aid declaration?
CREATE OR REPLACE FUNCTION accounting.gift_aid_covered(p_donor uuid, p_on date)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM accounting.donors d JOIN accounting.gift_aid_declarations g ON g.donor_id = d.id
    WHERE d.id = p_donor AND d.uk_taxpayer AND g.valid_from <= p_on AND (g.cancelled_on IS NULL OR g.cancelled_on > p_on));
$$;

CREATE OR REPLACE FUNCTION accounting.donors_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE y date := date_trunc('year', current_date)::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'donors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'kind', d.kind, 'email', d.email, 'postcode', d.postcode, 'uk_taxpayer', d.uk_taxpayer,
        'gift_aid', accounting.gift_aid_covered(d.id, current_date),
        'given_total', coalesce((SELECT sum(amount) FROM accounting.donor_gifts g WHERE g.donor_id = d.id), 0),
        'given_year', coalesce((SELECT sum(amount) FROM accounting.donor_gifts g WHERE g.donor_id = d.id AND g.received_on >= y), 0),
        'last_gift', (SELECT max(received_on) FROM accounting.donor_gifts g WHERE g.donor_id = d.id),
        'recurring', EXISTS (SELECT 1 FROM accounting.donor_pledges p WHERE p.donor_id = d.id AND p.status = 'active' AND p.frequency <> 'once')) ORDER BY d.name)
      FROM accounting.donors d WHERE d.tenant_id = p_tenant), '[]'::jsonb),
    'due', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'donor', d.name, 'donor_id', d.id, 'amount', p.amount, 'frequency', p.frequency, 'next_due', p.next_due, 'fund', f.name, 'method', p.method) ORDER BY p.next_due)
      FROM accounting.donor_pledges p JOIN accounting.donors d ON d.id = p.donor_id LEFT JOIN accounting.funds f ON f.id = p.fund_id
      WHERE p.tenant_id = p_tenant AND p.status = 'active' AND p.next_due <= current_date + 7), '[]'::jsonb),
    'year', jsonb_build_object('given', coalesce((SELECT sum(amount) FROM accounting.donor_gifts WHERE tenant_id = p_tenant AND received_on >= y), 0),
      'gift_aid_unclaimed', coalesce((SELECT sum(gift_aid_amount) FROM accounting.donor_gifts WHERE tenant_id = p_tenant AND gift_aid_eligible AND gift_aid_claimed_on IS NULL), 0),
      'pledged_outstanding', coalesce((SELECT sum(greatest(coalesce(p.total_pledged, p.amount) - coalesce((SELECT sum(amount) FROM accounting.donor_gifts g WHERE g.pledge_id = p.id), 0), 0))
        FROM accounting.donor_pledges p WHERE p.tenant_id = p_tenant AND p.status = 'active' AND p.frequency = 'once'), 0)),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', code || ' ' || name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION accounting.donor_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; v_contact uuid := nullif(p_data->>'contact_id','')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_data->>'name'),'') = '' THEN RAISE EXCEPTION 'Enter the donor''s name'; END IF;
  IF v_contact IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.contacts WHERE id = v_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contact not found'; END IF;
  IF v IS NULL THEN
    INSERT INTO accounting.donors (tenant_id, name, created_by) VALUES (p_tenant, trim(p_data->>'name'), auth.uid()) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM accounting.donors WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Donor not found';
  END IF;
  UPDATE accounting.donors SET contact_id = v_contact, kind = coalesce(nullif(p_data->>'kind',''), 'individual'), title = nullif(trim(p_data->>'title'),''),
    name = trim(p_data->>'name'), email = nullif(lower(trim(p_data->>'email')),''), phone = nullif(trim(p_data->>'phone'),''),
    house = nullif(trim(p_data->>'house'),''), address = nullif(trim(p_data->>'address'),''), postcode = nullif(upper(trim(p_data->>'postcode')),''),
    uk_taxpayer = coalesce((p_data->>'uk_taxpayer')::boolean, false), communication = coalesce(nullif(p_data->>'communication',''), 'email'),
    notes = nullif(trim(left(p_data->>'notes', 2000)),'')
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION accounting.donor_360(p_tenant uuid, p_donor uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d accounting.donors;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM accounting.donors WHERE id = p_donor AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Donor not found'; END IF;
  RETURN jsonb_build_object('donor', to_jsonb(d) - 'tenant_id', 'gift_aid_now', accounting.gift_aid_covered(d.id, current_date),
    'declarations', coalesce((SELECT jsonb_agg(to_jsonb(g) - 'tenant_id' ORDER BY g.declared_on DESC) FROM accounting.gift_aid_declarations g WHERE g.donor_id = d.id), '[]'::jsonb),
    'pledges', coalesce((SELECT jsonb_agg((to_jsonb(p) - 'tenant_id') || jsonb_build_object('fund', f.name, 'paid', coalesce((SELECT sum(amount) FROM accounting.donor_gifts x WHERE x.pledge_id = p.id), 0)) ORDER BY p.pledged_on DESC)
      FROM accounting.donor_pledges p LEFT JOIN accounting.funds f ON f.id = p.fund_id WHERE p.donor_id = d.id), '[]'::jsonb),
    'gifts', coalesce((SELECT jsonb_agg((to_jsonb(g) - 'tenant_id') || jsonb_build_object('fund', f.name, 'invoice_number', i.invoice_number) ORDER BY g.received_on DESC, g.receipt_no DESC)
      FROM accounting.donor_gifts g LEFT JOIN accounting.funds f ON f.id = g.fund_id LEFT JOIN accounting.invoices i ON i.id = g.invoice_id WHERE g.donor_id = d.id), '[]'::jsonb),
    'totals', jsonb_build_object('given', coalesce((SELECT sum(amount) FROM accounting.donor_gifts WHERE donor_id = d.id), 0),
      'gift_aid', coalesce((SELECT sum(gift_aid_amount) FROM accounting.donor_gifts WHERE donor_id = d.id), 0),
      'first_gift', (SELECT min(received_on) FROM accounting.donor_gifts WHERE donor_id = d.id),
      'gifts', (SELECT count(*) FROM accounting.donor_gifts WHERE donor_id = d.id)));
END $$;

CREATE OR REPLACE FUNCTION accounting.gift_aid_declare(p_tenant uuid, p_donor uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; d_on date := coalesce(nullif(p_data->>'declared_on','')::date, current_date); past boolean := coalesce((p_data->>'covers_past_years')::boolean, true);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.donors WHERE id = p_donor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Donor not found'; END IF;
  IF d_on > current_date THEN RAISE EXCEPTION 'A declaration cannot be dated in the future'; END IF;
  INSERT INTO accounting.gift_aid_declarations (tenant_id, donor_id, declared_on, method, covers_past_years, valid_from, wording, created_by)
  VALUES (p_tenant, p_donor, d_on, coalesce(nullif(p_data->>'method',''), 'written'), past,
    CASE WHEN past THEN (d_on - interval '4 years')::date ELSE d_on END,
    coalesce(nullif(trim(p_data->>'wording'),''), 'I want to Gift Aid my donation and any donations I make in the future or have made in the past 4 years. I am a UK taxpayer and understand that if I pay less Income Tax and/or Capital Gains Tax than the amount of Gift Aid claimed on all my donations in that tax year it is my responsibility to pay any difference.'),
    auth.uid()) RETURNING id INTO v;
  UPDATE accounting.donors SET uk_taxpayer = true WHERE id = p_donor;
  -- gifts already received in the covered window become eligible
  UPDATE accounting.donor_gifts SET gift_aid_eligible = true, gift_aid_amount = round(amount * 0.25, 2)
  WHERE donor_id = p_donor AND NOT gift_aid_eligible AND gift_aid_claimed_on IS NULL AND received_on >= CASE WHEN past THEN (d_on - interval '4 years')::date ELSE d_on END;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION accounting.gift_aid_cancel(p_tenant uuid, p_declaration uuid, p_on date DEFAULT CURRENT_DATE)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.gift_aid_declarations SET cancelled_on = coalesce(p_on, current_date) WHERE id = p_declaration AND tenant_id = p_tenant AND cancelled_on IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Live declaration not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION accounting.donor_pledge_save(p_tenant uuid, p_donor uuid, p_data jsonb, p_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; v_fund uuid := nullif(p_data->>'fund_id','')::uuid; v_on date := coalesce(nullif(p_data->>'pledged_on','')::date, current_date);
  freq text := coalesce(nullif(p_data->>'frequency',''), 'once'); amt numeric := round(nullif(p_data->>'amount','')::numeric, 2);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.donors WHERE id = p_donor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Donor not found'; END IF;
  IF v_fund IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = v_fund AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Fund not found'; END IF;
  IF amt IS NULL OR amt <= 0 THEN RAISE EXCEPTION 'Enter the amount pledged'; END IF;
  IF v IS NULL THEN
    INSERT INTO accounting.donor_pledges (tenant_id, donor_id, amount, pledged_on, created_by) VALUES (p_tenant, p_donor, amt, v_on, auth.uid()) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM accounting.donor_pledges WHERE id = v AND tenant_id = p_tenant AND donor_id = p_donor) THEN RAISE EXCEPTION 'Pledge not found';
  END IF;
  UPDATE accounting.donor_pledges SET fund_id = v_fund, frequency = freq, amount = amt, pledged_on = v_on,
    total_pledged = CASE WHEN freq = 'once' THEN amt ELSE round(nullif(p_data->>'total_pledged','')::numeric, 2) END,
    next_due = coalesce(nullif(p_data->>'next_due','')::date, v_on), ends_on = nullif(p_data->>'ends_on','')::date,
    method = coalesce(nullif(p_data->>'method',''), 'direct_debit'), notes = nullif(trim(left(p_data->>'notes', 1000)),'')
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION accounting.donor_pledge_cancel(p_tenant uuid, p_pledge uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.donor_pledges SET status = 'cancelled', next_due = NULL WHERE id = p_pledge AND tenant_id = p_tenant AND status = 'active';
  IF NOT FOUND THEN RAISE EXCEPTION 'Active pledge not found'; END IF;
END $$;

-- Record a gift. With p_data.account_id it is also posted: invoice on the fund's cost center + payment.
CREATE OR REPLACE FUNCTION accounting.donor_gift_record(p_tenant uuid, p_donor uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d accounting.donors; p accounting.donor_pledges; v uuid; v_no int; amt numeric := round(nullif(p_data->>'amount','')::numeric, 2);
  v_on date := coalesce(nullif(p_data->>'received_on','')::date, current_date); v_fund uuid := nullif(p_data->>'fund_id','')::uuid;
  v_acct uuid := nullif(p_data->>'account_id','')::uuid; v_cc uuid; v_fund_name text; v_inv uuid; v_pay uuid; ga boolean; v_paid numeric;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO d FROM accounting.donors WHERE id = p_donor AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Donor not found'; END IF;
  IF amt IS NULL OR amt <= 0 THEN RAISE EXCEPTION 'Enter the amount given'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'A gift cannot be received in the future'; END IF;
  IF nullif(p_data->>'pledge_id','') IS NOT NULL THEN
    SELECT * INTO p FROM accounting.donor_pledges WHERE id = (p_data->>'pledge_id')::uuid AND tenant_id = p_tenant AND donor_id = p_donor FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pledge not found'; END IF;
    v_fund := coalesce(v_fund, p.fund_id);
  END IF;
  IF v_fund IS NOT NULL THEN
    SELECT cost_center_id, name INTO v_cc, v_fund_name FROM accounting.funds WHERE id = v_fund AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Fund not found'; END IF;
  END IF;
  ga := coalesce((p_data->>'gift_aid')::boolean, true) AND accounting.gift_aid_covered(d.id, v_on);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 79101));
  SELECT coalesce(max(receipt_no), 0) + 1 INTO v_no FROM accounting.donor_gifts WHERE tenant_id = p_tenant;
  INSERT INTO accounting.donor_gifts (tenant_id, donor_id, pledge_id, fund_id, received_on, amount, method, reference, gift_aid_eligible, gift_aid_amount, receipt_no, notes, created_by)
  VALUES (p_tenant, d.id, p.id, v_fund, v_on, amt, coalesce(nullif(p_data->>'method',''), 'bank_transfer'), nullif(trim(p_data->>'reference'),''), ga,
    CASE WHEN ga THEN round(amt * 0.25, 2) ELSE 0 END, v_no, nullif(trim(left(p_data->>'notes', 1000)),''), auth.uid())
  RETURNING id INTO v;
  IF v_acct IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_acct AND tenant_id = p_tenant AND is_cash) THEN RAISE EXCEPTION 'Pick the bank account the gift went into'; END IF;
    IF d.customer_id IS NULL THEN
      IF d.contact_id IS NOT NULL THEN d.customer_id := accounting.ensure_customer(p_tenant, d.contact_id);
      ELSE
        INSERT INTO accounting.customers (tenant_id, name, email, phone, address) VALUES (p_tenant, d.name, d.email, d.phone, concat_ws(', ', d.house, d.address, d.postcode))
        RETURNING id INTO d.customer_id;
      END IF;
      UPDATE accounting.donors SET customer_id = d.customer_id WHERE id = d.id;
    END IF;
    v_inv := accounting.issue_invoice_from_lines(p_tenant, d.customer_id, v_on, v_on, NULL, NULL, v_cc,
      jsonb_build_array(jsonb_build_object('description', format('Donation, receipt %s%s', v_no, coalesce(' to ' || v_fund_name, '')), 'quantity', 1, 'unit_price', amt)),
      format('Donation receipt %s', v_no), true);
    v_pay := accounting.record_payment(p_tenant, v_inv, NULL, v_acct, v_on, amt, coalesce(nullif(trim(p_data->>'reference'),''), 'Donation ' || v_no));
    UPDATE accounting.donor_gifts SET invoice_id = v_inv, payment_id = v_pay WHERE id = v;
  END IF;
  IF p.id IS NOT NULL THEN
    SELECT coalesce(sum(amount), 0) INTO v_paid FROM accounting.donor_gifts WHERE pledge_id = p.id;
    IF p.frequency = 'once' THEN
      UPDATE accounting.donor_pledges SET status = CASE WHEN v_paid >= coalesce(total_pledged, amount) THEN 'fulfilled' ELSE status END,
        next_due = CASE WHEN v_paid >= coalesce(total_pledged, amount) THEN NULL ELSE next_due END WHERE id = p.id;
    ELSE
      UPDATE accounting.donor_pledges SET next_due = (coalesce(next_due, v_on) + CASE frequency WHEN 'monthly' THEN interval '1 month' WHEN 'quarterly' THEN interval '3 months' ELSE interval '1 year' END)::date
      WHERE id = p.id;
      UPDATE accounting.donor_pledges SET status = 'fulfilled', next_due = NULL
      WHERE id = p.id AND ((ends_on IS NOT NULL AND next_due > ends_on) OR (total_pledged IS NOT NULL AND v_paid >= total_pledged));
    END IF;
  END IF;
  RETURN jsonb_build_object('id', v, 'receipt_no', v_no, 'gift_aid', ga, 'invoice_id', v_inv);
END $$;

-- Printable donation receipt
CREATE OR REPLACE FUNCTION accounting.donor_receipt(p_tenant uuid, p_gift uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT jsonb_build_object('receipt_no', g.receipt_no, 'received_on', g.received_on, 'amount', g.amount, 'method', g.method, 'reference', g.reference,
    'gift_aid_eligible', g.gift_aid_eligible, 'gift_aid_amount', g.gift_aid_amount, 'fund', f.name, 'fund_kind', f.kind, 'fund_purpose', f.purpose,
    'donor', jsonb_build_object('name', concat_ws(' ', d.title, d.name), 'house', d.house, 'address', d.address, 'postcode', d.postcode, 'email', d.email),
    'organisation', (SELECT name FROM public.tenants WHERE id = p_tenant), 'currency', accounting.base_currency(p_tenant))
  INTO r FROM accounting.donor_gifts g JOIN accounting.donors d ON d.id = g.donor_id LEFT JOIN accounting.funds f ON f.id = g.fund_id
  WHERE g.id = p_gift AND g.tenant_id = p_tenant;
  IF r IS NULL THEN RAISE EXCEPTION 'Gift not found'; END IF;
  RETURN r;
END $$;

-- Gift Aid claim schedule (HMRC Charities Online layout): unclaimed eligible gifts; optionally mark them claimed.
CREATE OR REPLACE FUNCTION accounting.gift_aid_claim(p_tenant uuid, p_mark boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
  IF p_mark THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('gift_id', g.id, 'title', d.title, 'name', d.name, 'house', d.house, 'postcode', d.postcode, 'received_on', g.received_on, 'amount', g.amount, 'gift_aid', g.gift_aid_amount) ORDER BY g.received_on), '[]'::jsonb)
  INTO r FROM accounting.donor_gifts g JOIN accounting.donors d ON d.id = g.donor_id
  WHERE g.tenant_id = p_tenant AND g.gift_aid_eligible AND g.gift_aid_claimed_on IS NULL;
  IF p_mark THEN
    UPDATE accounting.donor_gifts SET gift_aid_claimed_on = current_date WHERE tenant_id = p_tenant AND gift_aid_eligible AND gift_aid_claimed_on IS NULL;
  END IF;
  RETURN r;
END $$;

REVOKE ALL ON FUNCTION accounting.gift_aid_covered(uuid, date), accounting.donors_overview(uuid), accounting.donor_save(uuid, jsonb, uuid), accounting.donor_360(uuid, uuid),
  accounting.gift_aid_declare(uuid, uuid, jsonb), accounting.gift_aid_cancel(uuid, uuid, date), accounting.donor_pledge_save(uuid, uuid, jsonb, uuid),
  accounting.donor_pledge_cancel(uuid, uuid), accounting.donor_gift_record(uuid, uuid, jsonb), accounting.donor_receipt(uuid, uuid), accounting.gift_aid_claim(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.donors_overview(uuid), accounting.donor_save(uuid, jsonb, uuid), accounting.donor_360(uuid, uuid),
  accounting.gift_aid_declare(uuid, uuid, jsonb), accounting.gift_aid_cancel(uuid, uuid, date), accounting.donor_pledge_save(uuid, uuid, jsonb, uuid),
  accounting.donor_pledge_cancel(uuid, uuid), accounting.donor_gift_record(uuid, uuid, jsonb), accounting.donor_receipt(uuid, uuid), accounting.gift_aid_claim(uuid, boolean) TO authenticated;
