-- Migration 303: Funeral pack, everything that was "coming".
--   1. Pre-need (prepaid) funeral plans: price fixed at purchase, paid in instalments, money held as a liability
--      (not income) until the funeral, then used against the family's invoice; cancelling refunds what is held
--   2. Death registration and permit paperwork per country: a checklist of the papers each country needs,
--      tracked on the case with reference numbers, plus your own paper types; printable
--   3. Online obituary and memorial pages with moderated condolences
--   4. Fleet and venue booking calendar with clash checks
--   5. Cemetery / crematorium plot register: plots, reservations, interments, CSV import
-- Same roles as the funeral cases (commerce.ind3_staff / ind3_manager). RLS on, no policies.

-- ============================================================ 1. pre-need plans
CREATE TABLE IF NOT EXISTS scheduler.fn_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  holder_name text NOT NULL, phone text, email text,
  beneficiary_name text NOT NULL, beneficiary_dob date,
  package_id uuid REFERENCES scheduler.fn_packages(id),
  description text,
  price numeric(12,2) NOT NULL CHECK (price > 0),
  instalments int NOT NULL DEFAULT 1 CHECK (instalments BETWEEN 1 AND 120),
  starts_on date NOT NULL DEFAULT current_date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','used','cancelled')),
  case_id uuid REFERENCES scheduler.fn_cases(id),
  notes text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS scheduler.fn_plan_money (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id uuid NOT NULL REFERENCES scheduler.fn_plans(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('receive','apply','refund')),
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  method text, cash_account_id uuid, entry_id uuid, invoice_id uuid, note text,
  at timestamptz NOT NULL DEFAULT now(), by_user uuid
);
CREATE INDEX IF NOT EXISTS fn_plan_money_idx ON scheduler.fn_plan_money (plan_id, at);
ALTER TABLE scheduler.fn_cases ADD COLUMN IF NOT EXISTS plan_id uuid REFERENCES scheduler.fn_plans(id);
ALTER TABLE scheduler.fn_cases ADD COLUMN IF NOT EXISTS country text;

CREATE OR REPLACE FUNCTION scheduler.fn_plan_held(p_plan uuid) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(CASE kind WHEN 'receive' THEN amount ELSE -amount END), 0) FROM scheduler.fn_plan_money WHERE plan_id = p_plan
$$;

-- Money in or out of a plan, with the journal: received = cash against "customer deposits held" (2350); applied = pays the invoice from that liability
CREATE OR REPLACE FUNCTION scheduler.fn_plan_move(p_tenant uuid, p_plan uuid, p_kind text, p_amount numeric, p_method text, p_note text, p_invoice uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.fn_plans; v_amt numeric := round(p_amount, 2); v_cash uuid; v_liab uuid := accounting.pl_account(p_tenant, '2350'); v_entry uuid; v_id uuid;
BEGIN
  SELECT * INTO p FROM scheduler.fn_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF p_kind IN ('apply','refund') AND v_amt > scheduler.fn_plan_held(p.id) THEN RAISE EXCEPTION 'Only % is held on this plan', scheduler.fn_plan_held(p.id); END IF;
  IF coalesce(p_method, 'cash') NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  v_cash := commerce.account_for(p_tenant, coalesce(p_method, 'cash'));
  IF p_kind = 'receive' THEN
    v_entry := accounting.insert_entry(p_tenant, current_date, left('Pre-need plan ' || p.number || ' payment from ' || p.holder_name, 300), 'manual', p.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', v_amt), jsonb_build_object('account_id', v_liab, 'credit', v_amt)));
  ELSIF p_kind = 'refund' THEN
    v_entry := accounting.insert_entry(p_tenant, current_date, left('Pre-need plan ' || p.number || ' refund to ' || p.holder_name, 300), 'manual', p.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_liab, 'debit', v_amt), jsonb_build_object('account_id', v_cash, 'credit', v_amt)));
  ELSE
    PERFORM accounting.record_payment(p_tenant, p_invoice, NULL, v_cash, current_date, v_amt, left('Paid from pre-need plan ' || p.number, 200), NULL);
    v_entry := accounting.insert_entry(p_tenant, current_date, left('Pre-need plan ' || p.number || ' used for the funeral', 300), 'manual', p.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', v_liab, 'debit', v_amt), jsonb_build_object('account_id', v_cash, 'credit', v_amt)));
  END IF;
  INSERT INTO scheduler.fn_plan_money (tenant_id, plan_id, kind, amount, method, cash_account_id, entry_id, invoice_id, note, by_user)
  VALUES (p_tenant, p.id, p_kind, v_amt, coalesce(p_method, 'cash'), v_cash, v_entry, p_invoice, left(nullif(btrim(p_note), ''), 300), auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_plans(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see funeral plans'; END IF;
  RETURN jsonb_build_object('currency', commerce.ind3_currency(p_tenant), 'can_manage', r IN ('owner','admin'),
    'packages', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name,
        'total', (SELECT coalesce(sum(coalesce(nullif(x ->> 'quantity', '')::numeric, 1) * coalesce(nullif(x ->> 'unit_price', '')::numeric, 0)), 0) FROM jsonb_array_elements(lines) x)) ORDER BY name)
      FROM scheduler.fn_packages WHERE tenant_id = p_tenant AND active), '[]'::jsonb),
    'plans', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('package', k.name, 'held', scheduler.fn_plan_held(p.id),
        'paid', (SELECT coalesce(sum(amount), 0) FROM scheduler.fn_plan_money m WHERE m.plan_id = p.id AND m.kind = 'receive'),
        'instalment', round(p.price / p.instalments, 2),
        -- what should have been paid by today on a monthly schedule from the start date
        'due_by_now', least(p.price, round(p.price / p.instalments, 2) * least(p.instalments, (extract(year FROM age(current_date, p.starts_on)) * 12 + extract(month FROM age(current_date, p.starts_on)))::int + 1)),
        'case_number', (SELECT number FROM scheduler.fn_cases WHERE id = p.case_id),
        'payments', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', m.kind, 'amount', m.amount, 'method', m.method, 'at', m.at, 'note', m.note) ORDER BY m.at)
          FROM scheduler.fn_plan_money m WHERE m.plan_id = p.id), '[]'::jsonb)) ORDER BY p.status, p.number DESC)
      FROM scheduler.fn_plans p LEFT JOIN scheduler.fn_packages k ON k.id = p.package_id WHERE p.tenant_id = p_tenant), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_plan_open(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; num int; pk scheduler.fn_packages; v_price numeric := nullif(p_data ->> 'price', '')::numeric; v_n int := coalesce(nullif(p_data ->> 'instalments', '')::int, 1);
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF coalesce(btrim(p_data ->> 'holder_name'), '') = '' THEN RAISE EXCEPTION 'Enter the name of the person buying the plan'; END IF;
  IF nullif(p_data ->> 'package_id', '') IS NOT NULL THEN
    SELECT * INTO pk FROM scheduler.fn_packages WHERE id = (p_data ->> 'package_id')::uuid AND tenant_id = p_tenant;
    IF pk.id IS NULL THEN RAISE EXCEPTION 'Package not found'; END IF;
  END IF;
  IF v_price IS NULL OR v_price <= 0 THEN RAISE EXCEPTION 'Enter the plan price'; END IF;
  IF v_n < 1 OR v_n > 120 THEN RAISE EXCEPTION 'Instalments must be between 1 and 120'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('fn_plan' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM scheduler.fn_plans WHERE tenant_id = p_tenant;
  INSERT INTO scheduler.fn_plans (tenant_id, number, holder_name, phone, email, beneficiary_name, beneficiary_dob, package_id, description, price, instalments, starts_on, notes, created_by)
  VALUES (p_tenant, num, btrim(p_data ->> 'holder_name'), nullif(btrim(p_data ->> 'phone'), ''), nullif(btrim(p_data ->> 'email'), ''),
    coalesce(nullif(btrim(p_data ->> 'beneficiary_name'), ''), btrim(p_data ->> 'holder_name')), nullif(p_data ->> 'beneficiary_dob', '')::date, pk.id,
    nullif(btrim(p_data ->> 'description'), ''), round(v_price, 2), v_n, coalesce(nullif(p_data ->> 'starts_on', '')::date, current_date), nullif(btrim(p_data ->> 'notes'), ''), auth.uid())
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_plan_pay(p_tenant uuid, p_plan uuid, p_amount numeric, p_method text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.fn_plans; paid numeric;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM scheduler.fn_plans WHERE id = p_plan AND tenant_id = p_tenant;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF p.status <> 'active' THEN RAISE EXCEPTION 'This plan is %', p.status; END IF;
  SELECT coalesce(sum(amount), 0) INTO paid FROM scheduler.fn_plan_money WHERE plan_id = p.id AND kind = 'receive';
  IF paid + round(p_amount, 2) > p.price THEN RAISE EXCEPTION 'That is more than the % still to pay', p.price - paid; END IF;
  PERFORM scheduler.fn_plan_move(p_tenant, p.id, 'receive', p_amount, p_method, 'Instalment');
  RETURN jsonb_build_object('held', scheduler.fn_plan_held(p.id), 'left_to_pay', p.price - paid - round(p_amount, 2));
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_plan_cancel(p_tenant uuid, p_plan uuid, p_refund numeric, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.fn_plans; held numeric; kept numeric;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the cancellation first'; END IF;
  SELECT * INTO p FROM scheduler.fn_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF p.status <> 'active' THEN RAISE EXCEPTION 'This plan is %', p.status; END IF;
  held := scheduler.fn_plan_held(p.id);
  IF coalesce(p_refund, 0) < 0 OR coalesce(p_refund, 0) > held THEN RAISE EXCEPTION 'The refund can be up to %', held; END IF;
  IF coalesce(p_refund, 0) > 0 THEN PERFORM scheduler.fn_plan_move(p_tenant, p.id, 'refund', p_refund, p_method, 'Plan cancelled'); END IF;
  kept := held - coalesce(p_refund, 0);
  IF kept > 0 THEN
    -- a cancellation fee kept by the business becomes income
    INSERT INTO scheduler.fn_plan_money (tenant_id, plan_id, kind, amount, method, entry_id, note, by_user)
    VALUES (p_tenant, p.id, 'apply', kept, NULL, accounting.insert_entry(p_tenant, current_date, left('Pre-need plan ' || p.number || ' cancellation fee kept', 300), 'manual', p.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', accounting.pl_account(p_tenant, '2350'), 'debit', kept), jsonb_build_object('account_id', accounting.pl_account(p_tenant, '4300'), 'credit', kept))),
      'Cancellation fee kept', auth.uid());
  END IF;
  UPDATE scheduler.fn_plans SET status = 'cancelled' WHERE id = p.id;
  RETURN jsonb_build_object('refunded', coalesce(p_refund, 0), 'kept', kept);
END $$;

-- The plan holder has died: open the case from the plan. The plan's package is charged at the price fixed when the plan was bought.
CREATE OR REPLACE FUNCTION scheduler.fn_plan_use(p_tenant uuid, p_plan uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.fn_plans; c jsonb; v_case uuid; t text; pos int := 0; pk scheduler.fn_packages;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO p FROM scheduler.fn_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF p.status <> 'active' THEN RAISE EXCEPTION 'This plan is %', p.status; END IF;
  c := scheduler.fn_case_open(p_tenant, jsonb_build_object('deceased_name', coalesce(nullif(btrim(p_data ->> 'deceased_name'), ''), p.beneficiary_name),
    'date_of_death', p_data ->> 'date_of_death', 'family_contact', coalesce(nullif(btrim(p_data ->> 'family_contact'), ''), p.holder_name),
    'phone', coalesce(nullif(btrim(p_data ->> 'phone'), ''), p.phone), 'email', coalesce(nullif(btrim(p_data ->> 'email'), ''), p.email),
    'service_at', p_data ->> 'service_at', 'venue', p_data ->> 'venue', 'notes', 'From pre-need plan ' || p.number));
  v_case := (c ->> 'id')::uuid;
  INSERT INTO scheduler.fn_case_lines (tenant_id, case_id, description, quantity, unit_price)
  VALUES (p_tenant, v_case, left('Pre-need plan ' || p.number || coalesce(': ' || (SELECT name FROM scheduler.fn_packages WHERE id = p.package_id), '') || coalesce(', ' || p.description, '') || ' (price fixed at purchase)', 300), 1, p.price);
  IF p.package_id IS NOT NULL THEN
    SELECT * INTO pk FROM scheduler.fn_packages WHERE id = p.package_id;
    FOR t IN SELECT jsonb_array_elements_text(pk.checklist) LOOP
      pos := pos + 1;
      INSERT INTO scheduler.fn_tasks (tenant_id, case_id, position, title) VALUES (p_tenant, v_case, pos, t);
    END LOOP;
  END IF;
  UPDATE scheduler.fn_cases SET plan_id = p.id, package_id = p.package_id WHERE id = v_case;
  UPDATE scheduler.fn_plans SET status = 'used', case_id = v_case WHERE id = p.id;
  RETURN scheduler.fn_case_json(p_tenant, v_case);
END $$;

-- Invoicing a case now also uses the money held on its pre-need plan
CREATE OR REPLACE FUNCTION scheduler.fn_case_invoice(p_tenant uuid, p_case uuid, p_deposit numeric, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.fn_cases; cust uuid; bill jsonb; held numeric; dep record; v_left numeric; v_take numeric; v_amt numeric;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the invoice first'; END IF;
  SELECT * INTO c FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Case not found'; END IF;
  IF c.status <> 'open' THEN RAISE EXCEPTION 'This case is already invoiced'; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.fn_case_lines WHERE case_id = c.id AND unit_price > 0) THEN RAISE EXCEPTION 'Add the charges first'; END IF;
  cust := commerce.ind3_customer(p_tenant, c.family_contact, c.phone, c.email);
  bill := commerce.ind3_bill(p_tenant, cust,
    (SELECT jsonb_agg(jsonb_build_object('description', description, 'quantity', quantity, 'unit_price', unit_price) ORDER BY created_at) FROM scheduler.fn_case_lines WHERE case_id = c.id),
    'Funeral arrangements for ' || c.deceased_name || ' (case ' || c.number || ')', NULL, NULL);
  v_amt := (bill ->> 'amount')::numeric;
  IF c.plan_id IS NOT NULL THEN
    held := scheduler.fn_plan_held(c.plan_id);
    v_left := least(held, v_amt);
    FOR dep IN SELECT method, sum(amount) AS amt FROM scheduler.fn_plan_money WHERE plan_id = c.plan_id AND kind = 'receive' GROUP BY method ORDER BY min(at) LOOP
      EXIT WHEN v_left <= 0;
      v_take := least(dep.amt, v_left);
      PERFORM scheduler.fn_plan_move(p_tenant, c.plan_id, 'apply', v_take, dep.method, 'Used on case ' || c.number, (bill ->> 'invoice_id')::uuid);
      v_left := v_left - v_take; v_amt := v_amt - v_take;
    END LOOP;
  END IF;
  IF coalesce(p_deposit, 0) > 0 THEN
    IF round(p_deposit, 2) > v_amt THEN RAISE EXCEPTION 'The deposit is more than the % left to pay', v_amt; END IF;
    PERFORM accounting.record_payment(p_tenant, (bill->>'invoice_id')::uuid, NULL, commerce.account_for(p_tenant, coalesce(p_method, 'cash')), current_date,
      round(p_deposit, 2), 'Deposit, funeral case ' || c.number, NULL);
  END IF;
  UPDATE scheduler.fn_cases SET status = 'invoiced', customer_id = cust, invoice_id = (bill->>'invoice_id')::uuid WHERE id = c.id;
  RETURN scheduler.fn_case_json(p_tenant, c.id);
END $$;

-- ============================================================ 2. registration and permits per country
CREATE TABLE IF NOT EXISTS scheduler.fn_doc_types (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid REFERENCES public.tenants(id) ON DELETE CASCADE,   -- NULL = built in
  country text NOT NULL,                                            -- ISO code, or ANY
  name text NOT NULL,
  authority text,
  guidance text,
  position int NOT NULL DEFAULT 0,
  active boolean NOT NULL DEFAULT true
);
CREATE UNIQUE INDEX IF NOT EXISTS fn_doc_types_uq ON scheduler.fn_doc_types (coalesce(tenant_id, '00000000-0000-0000-0000-000000000000'::uuid), country, lower(name));
CREATE TABLE IF NOT EXISTS scheduler.fn_case_docs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  case_id uuid NOT NULL REFERENCES scheduler.fn_cases(id) ON DELETE CASCADE,
  doc_type_id uuid NOT NULL REFERENCES scheduler.fn_doc_types(id),
  status text NOT NULL DEFAULT 'needed' CHECK (status IN ('needed','applied','received','not_needed')),
  reference text, issued_by text, issued_on date, notes text,
  updated_by uuid, updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (case_id, doc_type_id)
);

-- Built-in checklists. Plain-language names; the business can add its own and switch any off.
INSERT INTO scheduler.fn_doc_types (tenant_id, country, name, authority, guidance, position) VALUES
 (NULL, 'ANY', 'Medical certificate of cause of death', 'Doctor or hospital', 'Signed by the doctor who attended. Needed before the death can be registered.', 1),
 (NULL, 'ANY', 'Death registration / death certificate', 'Civil registry', 'Register the death and order certified copies for the family.', 2),
 (NULL, 'ANY', 'Burial or cremation permit', 'Registrar or local authority', 'Needed before burial or cremation can go ahead.', 3),
 (NULL, 'ANY', 'Cemetery or crematorium booking confirmation', 'Cemetery or crematorium', NULL, 4),
 (NULL, 'GB', 'Medical certificate of cause of death (MCCD)', 'Attending doctor / medical examiner', 'Scrutinised by the medical examiner before registration.', 1),
 (NULL, 'GB', 'Register the death (within 5 days)', 'Register office', 'Family member registers; ask for certified copies.', 2),
 (NULL, 'GB', 'Certificate for burial or cremation (green form)', 'Registrar', 'Given at registration, or by the coroner.', 3),
 (NULL, 'GB', 'Cremation application and medical forms', 'Crematorium / medical referee', 'Only for cremation.', 4),
 (NULL, 'GB', 'Coroner release (if referred)', 'Coroner', NULL, 5),
 (NULL, 'US', 'Death certificate filed with the state', 'State vital records office', 'Usually filed by the funeral director with the medical certifier.', 1),
 (NULL, 'US', 'Burial-transit or disposition permit', 'Local registrar / health department', NULL, 2),
 (NULL, 'US', 'Cremation authorization', 'Next of kin and medical examiner', 'Only for cremation.', 3),
 (NULL, 'US', 'Certified copies of the death certificate', 'State vital records office', NULL, 4),
 (NULL, 'CA', 'Medical certificate of death', 'Physician or coroner', NULL, 1),
 (NULL, 'CA', 'Statement of death and registration', 'Provincial vital statistics', NULL, 2),
 (NULL, 'CA', 'Burial or cremation permit', 'Division registrar', NULL, 3),
 (NULL, 'AU', 'Medical certificate cause of death', 'Doctor', NULL, 1),
 (NULL, 'AU', 'Death registration statement', 'State Births, Deaths and Marriages registry', 'Lodged by the funeral director.', 2),
 (NULL, 'AU', 'Cremation permit (if cremation)', 'Medical referee', NULL, 3),
 (NULL, 'PK', 'Hospital death slip or doctor certificate', 'Hospital / doctor', NULL, 1),
 (NULL, 'PK', 'Death registration certificate', 'Union council / NADRA', 'Needed for the CNIC cancellation and inheritance.', 2),
 (NULL, 'PK', 'Graveyard burial slip', 'Graveyard committee', NULL, 3),
 (NULL, 'IN', 'Medical certificate of cause of death (Form 4/4A)', 'Hospital / doctor', NULL, 1),
 (NULL, 'IN', 'Death report and registration (Form 2)', 'Local registrar (municipality / panchayat)', 'Register within 21 days.', 2),
 (NULL, 'IN', 'Cremation or burial ground receipt', 'Cremation ground / cemetery', NULL, 3),
 (NULL, 'AE', 'Death notification', 'Hospital or police', NULL, 1),
 (NULL, 'AE', 'Death certificate', 'Health authority (MOHAP / DHA / DOH)', NULL, 2),
 (NULL, 'AE', 'Burial permit', 'Municipality', NULL, 3),
 (NULL, 'AE', 'Embassy clearance and cancellation of residence (expatriates)', 'Embassy / immigration', 'Needed to repatriate the body.', 4),
 (NULL, 'SA', 'Death notification', 'Hospital or police', NULL, 1),
 (NULL, 'SA', 'Death certificate', 'Civil Affairs (Absher)', NULL, 2),
 (NULL, 'SA', 'Burial permit', 'Municipality', NULL, 3),
 (NULL, 'NG', 'Medical certificate of cause of death', 'Hospital / doctor', NULL, 1),
 (NULL, 'NG', 'Death registration certificate', 'National Population Commission', NULL, 2),
 (NULL, 'NG', 'Burial permit', 'Local government', NULL, 3),
 (NULL, 'ZA', 'Notice of death (BI-1663)', 'Doctor / Home Affairs', NULL, 1),
 (NULL, 'ZA', 'Death certificate and burial order', 'Department of Home Affairs', NULL, 2),
 (NULL, 'ZA', 'Cremation application (if cremation)', 'Crematorium / medical referee', NULL, 3)
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION scheduler.fn_country(p_tenant uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT upper(country) FROM core.tenant_countries WHERE tenant_id = p_tenant ORDER BY is_home DESC, added_at LIMIT 1), 'ANY')
$$;

CREATE OR REPLACE FUNCTION scheduler.fn_docs(p_tenant uuid, p_case uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.fn_cases; v_country text; r text := commerce.ind3_reader(p_tenant);
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see funeral cases'; END IF;
  SELECT * INTO c FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Case not found'; END IF;
  v_country := coalesce(c.country, scheduler.fn_country(p_tenant));
  IF NOT EXISTS (SELECT 1 FROM scheduler.fn_doc_types WHERE country = v_country AND (tenant_id IS NULL OR tenant_id = p_tenant)) THEN v_country := 'ANY'; END IF;
  RETURN jsonb_build_object('country', v_country, 'case', jsonb_build_object('number', c.number, 'deceased_name', c.deceased_name, 'date_of_death', c.date_of_death),
    'countries', (SELECT jsonb_agg(DISTINCT country) FROM scheduler.fn_doc_types WHERE tenant_id IS NULL OR tenant_id = p_tenant),
    'docs', coalesce((SELECT jsonb_agg(jsonb_build_object('doc_type_id', t.id, 'name', t.name, 'authority', t.authority, 'guidance', t.guidance, 'own', t.tenant_id IS NOT NULL,
        'status', coalesce(d.status, 'needed'), 'reference', d.reference, 'issued_by', d.issued_by, 'issued_on', d.issued_on, 'notes', d.notes, 'updated_at', d.updated_at)
        ORDER BY t.tenant_id NULLS FIRST, t.position, t.name)
      FROM scheduler.fn_doc_types t LEFT JOIN scheduler.fn_case_docs d ON d.doc_type_id = t.id AND d.case_id = c.id
      WHERE t.active AND (t.tenant_id IS NULL OR t.tenant_id = p_tenant) AND (t.country = v_country OR (t.tenant_id = p_tenant AND t.country = 'ANY'))), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_doc_save(p_tenant uuid, p_case uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_type uuid := nullif(p_data ->> 'doc_type_id', '')::uuid; v_status text := coalesce(nullif(p_data ->> 'status', ''), 'needed');
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Case not found'; END IF;
  IF p_data ? 'country' THEN
    UPDATE scheduler.fn_cases SET country = nullif(upper(btrim(p_data ->> 'country')), '') WHERE id = p_case;
    RETURN scheduler.fn_docs(p_tenant, p_case);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.fn_doc_types WHERE id = v_type AND (tenant_id IS NULL OR tenant_id = p_tenant)) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status NOT IN ('needed','applied','received','not_needed') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF v_status = 'received' AND coalesce(btrim(p_data ->> 'reference'), '') = '' THEN RAISE EXCEPTION 'Enter the reference or certificate number'; END IF;
  INSERT INTO scheduler.fn_case_docs (tenant_id, case_id, doc_type_id, status, reference, issued_by, issued_on, notes, updated_by)
  VALUES (p_tenant, p_case, v_type, v_status, nullif(btrim(p_data ->> 'reference'), ''), nullif(btrim(p_data ->> 'issued_by'), ''), nullif(p_data ->> 'issued_on', '')::date,
    nullif(btrim(p_data ->> 'notes'), ''), auth.uid())
  ON CONFLICT (case_id, doc_type_id) DO UPDATE SET status = EXCLUDED.status, reference = EXCLUDED.reference, issued_by = EXCLUDED.issued_by,
    issued_on = EXCLUDED.issued_on, notes = EXCLUDED.notes, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN scheduler.fn_docs(p_tenant, p_case);
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_doc_type_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_data ->> 'name'), '') = '' THEN RAISE EXCEPTION 'Name the paper'; END IF;
  INSERT INTO scheduler.fn_doc_types (tenant_id, country, name, authority, guidance, position)
  VALUES (p_tenant, coalesce(nullif(upper(btrim(p_data ->> 'country')), ''), 'ANY'), btrim(p_data ->> 'name'), nullif(btrim(p_data ->> 'authority'), ''),
    nullif(btrim(p_data ->> 'guidance'), ''), 100)
  RETURNING id INTO v;
  RETURN v;
END $$;

-- ============================================================ 3. memorial pages
CREATE TABLE IF NOT EXISTS scheduler.fn_memorials (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  case_id uuid NOT NULL UNIQUE REFERENCES scheduler.fn_cases(id) ON DELETE CASCADE,
  slug text NOT NULL UNIQUE,
  published boolean NOT NULL DEFAULT false,
  full_name text NOT NULL, born_on date, died_on date, photo_url text,
  story text, service_details text, donations text,
  allow_condolences boolean NOT NULL DEFAULT true,
  updated_by uuid, updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS scheduler.fn_condolences (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  memorial_id uuid NOT NULL REFERENCES scheduler.fn_memorials(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 100),
  message text NOT NULL CHECK (length(message) BETWEEN 1 AND 2000),
  approved boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS fn_condolences_idx ON scheduler.fn_condolences (memorial_id, created_at);

CREATE OR REPLACE FUNCTION scheduler.fn_memorial(p_tenant uuid, p_case uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant); m scheduler.fn_memorials;
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see funeral cases'; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Case not found'; END IF;
  SELECT * INTO m FROM scheduler.fn_memorials WHERE case_id = p_case;
  RETURN jsonb_build_object('memorial', to_jsonb(m),
    'condolences', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC) FROM scheduler.fn_condolences x WHERE x.memorial_id = m.id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_memorial_save(p_tenant uuid, p_case uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.fn_cases; v_slug text; v_photo text := nullif(btrim(p_data ->> 'photo_url'), '');
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO c FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Case not found'; END IF;
  IF v_photo IS NOT NULL AND v_photo !~* '^https://' THEN RAISE EXCEPTION 'The photo link must start with https://'; END IF;
  v_slug := trim(BOTH '-' FROM regexp_replace(lower(c.deceased_name), '[^a-z0-9]+', '-', 'g')) || '-' || lower(commerce.ind3_code(6));
  INSERT INTO scheduler.fn_memorials (tenant_id, case_id, slug, published, full_name, born_on, died_on, photo_url, story, service_details, donations, allow_condolences, updated_by)
  VALUES (p_tenant, c.id, v_slug, coalesce((p_data ->> 'published')::boolean, false), coalesce(nullif(btrim(p_data ->> 'full_name'), ''), c.deceased_name),
    nullif(p_data ->> 'born_on', '')::date, coalesce(nullif(p_data ->> 'died_on', '')::date, c.date_of_death), v_photo, left(nullif(btrim(p_data ->> 'story'), ''), 20000),
    left(nullif(btrim(p_data ->> 'service_details'), ''), 3000), left(nullif(btrim(p_data ->> 'donations'), ''), 2000), coalesce((p_data ->> 'allow_condolences')::boolean, true), auth.uid())
  ON CONFLICT (case_id) DO UPDATE SET published = EXCLUDED.published, full_name = EXCLUDED.full_name, born_on = EXCLUDED.born_on, died_on = EXCLUDED.died_on,
    photo_url = EXCLUDED.photo_url, story = EXCLUDED.story, service_details = EXCLUDED.service_details, donations = EXCLUDED.donations,
    allow_condolences = EXCLUDED.allow_condolences, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN scheduler.fn_memorial(p_tenant, p_case);
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_condolence_moderate(p_tenant uuid, p_id uuid, p_approve boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF coalesce(p_approve, false) THEN
    UPDATE scheduler.fn_condolences SET approved = true WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    DELETE FROM scheduler.fn_condolences WHERE id = p_id AND tenant_id = p_tenant;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION public.funeral_memorial(p_slug text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE m scheduler.fn_memorials;
BEGIN
  SELECT * INTO m FROM scheduler.fn_memorials WHERE slug = p_slug AND published;
  IF m.id IS NULL THEN RAISE EXCEPTION 'This page isn’t available'; END IF;
  RETURN jsonb_build_object('home', (SELECT name FROM public.tenants WHERE id = m.tenant_id), 'full_name', m.full_name, 'born_on', m.born_on, 'died_on', m.died_on,
    'photo_url', m.photo_url, 'story', m.story, 'service_details', m.service_details, 'donations', m.donations, 'allow_condolences', m.allow_condolences,
    'condolences', coalesce((SELECT jsonb_agg(jsonb_build_object('name', name, 'message', message, 'at', created_at) ORDER BY created_at DESC)
      FROM scheduler.fn_condolences WHERE memorial_id = m.id AND approved), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION public.funeral_condolence(p_slug text, p_name text, p_message text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE m scheduler.fn_memorials;
BEGIN
  SELECT * INTO m FROM scheduler.fn_memorials WHERE slug = p_slug AND published;
  IF m.id IS NULL THEN RAISE EXCEPTION 'This page isn’t available'; END IF;
  IF NOT m.allow_condolences THEN RAISE EXCEPTION 'Messages are turned off for this page'; END IF;
  IF coalesce(btrim(p_name), '') = '' OR coalesce(btrim(p_message), '') = '' THEN RAISE EXCEPTION 'Write your name and a message'; END IF;
  IF (SELECT count(*) FROM scheduler.fn_condolences WHERE memorial_id = m.id AND created_at > now() - interval '1 hour') >= 100 THEN
    RAISE EXCEPTION 'Many messages have been sent just now. Please try again later.';
  END IF;
  INSERT INTO scheduler.fn_condolences (tenant_id, memorial_id, name, message) VALUES (m.tenant_id, m.id, left(btrim(p_name), 100), left(btrim(p_message), 2000));
  RETURN jsonb_build_object('received', true);
END $$;

-- ============================================================ 4. fleet and venue calendar
CREATE TABLE IF NOT EXISTS scheduler.fn_resources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL, kind text NOT NULL DEFAULT 'vehicle' CHECK (kind IN ('vehicle','venue','room','other')),
  active boolean NOT NULL DEFAULT true, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS scheduler.fn_bookings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  resource_id uuid NOT NULL REFERENCES scheduler.fn_resources(id) ON DELETE CASCADE,
  case_id uuid REFERENCES scheduler.fn_cases(id) ON DELETE SET NULL,
  title text NOT NULL, starts_at timestamptz NOT NULL, ends_at timestamptz NOT NULL, note text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at)
);
CREATE INDEX IF NOT EXISTS fn_bookings_idx ON scheduler.fn_bookings (tenant_id, starts_at);

CREATE OR REPLACE FUNCTION scheduler.fn_calendar(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant); f date := coalesce(p_from, current_date); t date := coalesce(p_to, coalesce(p_from, current_date) + 6);
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see funeral cases'; END IF;
  RETURN jsonb_build_object('can_manage', r IN ('owner','admin'), 'from', f, 'to', t,
    'resources', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.kind, x.name) FROM scheduler.fn_resources x WHERE x.tenant_id = p_tenant), '[]'::jsonb),
    'cases', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'number', number, 'deceased_name', deceased_name) ORDER BY number DESC)
      FROM scheduler.fn_cases WHERE tenant_id = p_tenant AND status <> 'closed'), '[]'::jsonb),
    'bookings', coalesce((SELECT jsonb_agg(to_jsonb(b) || jsonb_build_object('resource', x.name, 'kind', x.kind, 'case_number', c.number, 'deceased_name', c.deceased_name) ORDER BY b.starts_at)
      FROM scheduler.fn_bookings b JOIN scheduler.fn_resources x ON x.id = b.resource_id LEFT JOIN scheduler.fn_cases c ON c.id = b.case_id
      WHERE b.tenant_id = p_tenant AND b.starts_at < (t + 1)::timestamptz AND b.ends_at > f::timestamptz), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_resource_save(p_tenant uuid, p_id uuid, p_name text, p_kind text, p_active boolean DEFAULT true) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Name it, like Hearse 1 or Chapel'; END IF;
  IF p_kind NOT IN ('vehicle','venue','room','other') THEN RAISE EXCEPTION 'Choose vehicle, venue, room or other'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO scheduler.fn_resources (tenant_id, name, kind) VALUES (p_tenant, btrim(p_name), p_kind) RETURNING id INTO v;
  ELSE
    UPDATE scheduler.fn_resources SET name = btrim(p_name), kind = p_kind, active = coalesce(p_active, true) WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_booking_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x scheduler.fn_resources; v uuid; v_from timestamptz := nullif(p_data ->> 'starts_at', '')::timestamptz; v_to timestamptz := nullif(p_data ->> 'ends_at', '')::timestamptz;
  v_case uuid := nullif(p_data ->> 'case_id', '')::uuid; v_clash text;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO x FROM scheduler.fn_resources WHERE id = nullif(p_data ->> 'resource_id', '')::uuid AND tenant_id = p_tenant;
  IF x.id IS NULL OR NOT x.active THEN RAISE EXCEPTION 'Choose a vehicle or venue'; END IF;
  IF v_from IS NULL OR v_to IS NULL OR v_to <= v_from THEN RAISE EXCEPTION 'The booking must end after it starts'; END IF;
  IF v_to - v_from > interval '7 days' THEN RAISE EXCEPTION 'A booking can be at most 7 days'; END IF;
  IF v_case IS NOT NULL AND NOT EXISTS (SELECT 1 FROM scheduler.fn_cases WHERE id = v_case AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Case not found'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('fn_booking' || x.id::text));
  SELECT b.title || ' (' || to_char(b.starts_at, 'DD Mon HH24:MI') || ' to ' || to_char(b.ends_at, 'HH24:MI') || ')' INTO v_clash
    FROM scheduler.fn_bookings b WHERE b.resource_id = x.id AND tstzrange(b.starts_at, b.ends_at) && tstzrange(v_from, v_to)
      AND b.id IS DISTINCT FROM nullif(p_data ->> 'id', '')::uuid LIMIT 1;
  IF v_clash IS NOT NULL THEN RAISE EXCEPTION '% is already booked: %', x.name, v_clash; END IF;
  IF nullif(p_data ->> 'id', '') IS NULL THEN
    INSERT INTO scheduler.fn_bookings (tenant_id, resource_id, case_id, title, starts_at, ends_at, note, created_by)
    VALUES (p_tenant, x.id, v_case, coalesce(nullif(btrim(p_data ->> 'title'), ''), (SELECT 'Case ' || number || ': ' || deceased_name FROM scheduler.fn_cases WHERE id = v_case), x.name),
      v_from, v_to, nullif(btrim(p_data ->> 'note'), ''), auth.uid()) RETURNING id INTO v;
  ELSE
    UPDATE scheduler.fn_bookings SET resource_id = x.id, case_id = v_case, title = coalesce(nullif(btrim(p_data ->> 'title'), ''), title), starts_at = v_from, ends_at = v_to,
      note = nullif(btrim(p_data ->> 'note'), '') WHERE id = (p_data ->> 'id')::uuid AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_booking_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  DELETE FROM scheduler.fn_bookings WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- ============================================================ 5. plot register
CREATE TABLE IF NOT EXISTS scheduler.fn_plots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  site text NOT NULL,
  section text, row_label text, plot_no text NOT NULL,
  kind text NOT NULL DEFAULT 'grave' CHECK (kind IN ('grave','niche','cremation','vault')),
  capacity int NOT NULL DEFAULT 1 CHECK (capacity BETWEEN 1 AND 20),
  price numeric(12,2) NOT NULL DEFAULT 0 CHECK (price >= 0),
  status text NOT NULL DEFAULT 'available' CHECK (status IN ('available','reserved','occupied','closed')),
  holder_name text, holder_phone text, reserved_case_id uuid REFERENCES scheduler.fn_cases(id) ON DELETE SET NULL,
  notes text, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS fn_plots_uq ON scheduler.fn_plots (tenant_id, lower(site), lower(coalesce(section, '')), lower(coalesce(row_label, '')), lower(plot_no));
CREATE TABLE IF NOT EXISTS scheduler.fn_interments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plot_id uuid NOT NULL REFERENCES scheduler.fn_plots(id) ON DELETE CASCADE,
  case_id uuid REFERENCES scheduler.fn_cases(id) ON DELETE SET NULL,
  name text NOT NULL, interred_on date NOT NULL, kind text NOT NULL DEFAULT 'burial' CHECK (kind IN ('burial','ashes')),
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION scheduler.fn_plots(p_tenant uuid, p_search text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant); q text := nullif(lower(btrim(p_search)), '');
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see the plot register'; END IF;
  RETURN jsonb_build_object('can_manage', r IN ('owner','admin'), 'currency', commerce.ind3_currency(p_tenant),
    'counts', (SELECT jsonb_object_agg(status, n) FROM (SELECT status, count(*) n FROM scheduler.fn_plots WHERE tenant_id = p_tenant GROUP BY status) z),
    'cases', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'number', number, 'deceased_name', deceased_name) ORDER BY number DESC)
      FROM scheduler.fn_cases WHERE tenant_id = p_tenant AND status <> 'closed'), '[]'::jsonb),
    'plots', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('case_number', c.number,
        'interments', coalesce((SELECT jsonb_agg(jsonb_build_object('name', i.name, 'interred_on', i.interred_on, 'kind', i.kind) ORDER BY i.interred_on) FROM scheduler.fn_interments i WHERE i.plot_id = p.id), '[]'::jsonb))
        ORDER BY p.site, p.section, p.row_label, p.plot_no)
      FROM (SELECT * FROM scheduler.fn_plots x WHERE x.tenant_id = p_tenant AND (q IS NULL OR lower(concat_ws(' ', x.site, x.section, x.row_label, x.plot_no, x.holder_name)) LIKE '%' || q || '%'
          OR EXISTS (SELECT 1 FROM scheduler.fn_interments i WHERE i.plot_id = x.id AND lower(i.name) LIKE '%' || q || '%'))
        ORDER BY x.site, x.section, x.row_label, x.plot_no LIMIT 1000) p LEFT JOIN scheduler.fn_cases c ON c.id = p.reserved_case_id), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_plot_save(p_tenant uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_data ->> 'site'), '') = '' OR coalesce(btrim(p_data ->> 'plot_no'), '') = '' THEN RAISE EXCEPTION 'Enter the cemetery or crematorium and the plot number'; END IF;
  IF nullif(p_data ->> 'id', '') IS NULL THEN
    INSERT INTO scheduler.fn_plots (tenant_id, site, section, row_label, plot_no, kind, capacity, price, notes)
    VALUES (p_tenant, btrim(p_data ->> 'site'), nullif(btrim(p_data ->> 'section'), ''), nullif(btrim(p_data ->> 'row_label'), ''), btrim(p_data ->> 'plot_no'),
      coalesce(nullif(p_data ->> 'kind', ''), 'grave'), coalesce(nullif(p_data ->> 'capacity', '')::int, 1), coalesce(nullif(p_data ->> 'price', '')::numeric, 0), nullif(btrim(p_data ->> 'notes'), ''))
    RETURNING id INTO v;
  ELSE
    UPDATE scheduler.fn_plots SET site = btrim(p_data ->> 'site'), section = nullif(btrim(p_data ->> 'section'), ''), row_label = nullif(btrim(p_data ->> 'row_label'), ''),
      plot_no = btrim(p_data ->> 'plot_no'), kind = coalesce(nullif(p_data ->> 'kind', ''), kind), capacity = coalesce(nullif(p_data ->> 'capacity', '')::int, capacity),
      price = coalesce(nullif(p_data ->> 'price', '')::numeric, price), notes = nullif(btrim(p_data ->> 'notes'), ''),
      status = CASE WHEN p_data ->> 'status' IN ('available','closed') AND status IN ('available','closed') THEN p_data ->> 'status' ELSE status END
    WHERE id = (p_data ->> 'id')::uuid AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v;
EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'That plot is already in the register';
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_plots_import(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; n int := 0; bad int := 0;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Send at most 5000 plots at a time'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    BEGIN PERFORM scheduler.fn_plot_save(p_tenant, x - 'id'); n := n + 1; EXCEPTION WHEN others THEN bad := bad + 1; END;
  END LOOP;
  RETURN jsonb_build_object('added', n, 'skipped', bad);
END $$;

-- Reserve a plot for a holder or a case. When the case is still open and the plot has a price, the plot is added to the family's bill.
CREATE OR REPLACE FUNCTION scheduler.fn_plot_reserve(p_tenant uuid, p_plot uuid, p_holder text, p_phone text, p_case uuid, p_release boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.fn_plots; c scheduler.fn_cases; charged boolean := false;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO p FROM scheduler.fn_plots WHERE id = p_plot AND tenant_id = p_tenant FOR UPDATE;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Plot not found'; END IF;
  IF coalesce(p_release, false) THEN
    IF p.status <> 'reserved' THEN RAISE EXCEPTION 'Only a reserved plot can be released'; END IF;
    UPDATE scheduler.fn_plots SET status = 'available', holder_name = NULL, holder_phone = NULL, reserved_case_id = NULL WHERE id = p.id;
    RETURN jsonb_build_object('released', true);
  END IF;
  IF p.status <> 'available' THEN RAISE EXCEPTION 'This plot is %', p.status; END IF;
  IF p_case IS NOT NULL THEN
    SELECT * INTO c FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant;
    IF c.id IS NULL THEN RAISE EXCEPTION 'Case not found'; END IF;
  END IF;
  IF coalesce(btrim(p_holder), '') = '' AND c.id IS NULL THEN RAISE EXCEPTION 'Enter who holds the plot, or choose a case'; END IF;
  UPDATE scheduler.fn_plots SET status = 'reserved', holder_name = coalesce(nullif(btrim(p_holder), ''), c.family_contact), holder_phone = coalesce(nullif(btrim(p_phone), ''), c.phone),
    reserved_case_id = c.id WHERE id = p.id;
  IF c.id IS NOT NULL AND c.status = 'open' AND p.price > 0 THEN
    INSERT INTO scheduler.fn_case_lines (tenant_id, case_id, description, quantity, unit_price)
    VALUES (p_tenant, c.id, left(initcap(p.kind) || ' ' || concat_ws(' / ', p.site, p.section, p.row_label, p.plot_no), 300), 1, p.price);
    charged := true;
  END IF;
  RETURN jsonb_build_object('reserved', true, 'charged', charged);
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_interment_add(p_tenant uuid, p_plot uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.fn_plots; v_case uuid := nullif(p_data ->> 'case_id', '')::uuid; v_name text := nullif(btrim(p_data ->> 'name'), ''); n int;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO p FROM scheduler.fn_plots WHERE id = p_plot AND tenant_id = p_tenant FOR UPDATE;
  IF p.id IS NULL THEN RAISE EXCEPTION 'Plot not found'; END IF;
  IF p.status IN ('occupied','closed') THEN RAISE EXCEPTION 'This plot is %', p.status; END IF;
  IF v_case IS NOT NULL THEN
    SELECT coalesce(v_name, deceased_name) INTO v_name FROM scheduler.fn_cases WHERE id = v_case AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Case not found'; END IF;
  END IF;
  IF v_name IS NULL THEN RAISE EXCEPTION 'Enter the name of the person'; END IF;
  INSERT INTO scheduler.fn_interments (tenant_id, plot_id, case_id, name, interred_on, kind, created_by)
  VALUES (p_tenant, p.id, v_case, v_name, coalesce(nullif(p_data ->> 'interred_on', '')::date, current_date), coalesce(nullif(p_data ->> 'kind', ''), CASE WHEN p.kind IN ('niche','cremation') THEN 'ashes' ELSE 'burial' END), auth.uid());
  SELECT count(*) INTO n FROM scheduler.fn_interments WHERE plot_id = p.id;
  UPDATE scheduler.fn_plots SET status = CASE WHEN n >= capacity THEN 'occupied' ELSE 'reserved' END WHERE id = p.id;
  RETURN jsonb_build_object('interments', n, 'capacity', p.capacity);
END $$;

-- ============================================================ RLS and grants
DO $$
DECLARE t text; f record;
BEGIN
  FOREACH t IN ARRAY ARRAY['fn_plans','fn_plan_money','fn_doc_types','fn_case_docs','fn_memorials','fn_condolences','fn_resources','fn_bookings','fn_plots','fn_interments'] LOOP
    EXECUTE format('ALTER TABLE scheduler.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON scheduler.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
  FOR f IN SELECT p.oid::regprocedure AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'scheduler' AND p.proname IN ('fn_plan_held','fn_plan_move','fn_plans','fn_plan_open','fn_plan_pay','fn_plan_cancel','fn_plan_use','fn_case_invoice',
      'fn_country','fn_docs','fn_doc_save','fn_doc_type_save','fn_memorial','fn_memorial_save','fn_condolence_moderate','fn_calendar','fn_resource_save','fn_booking_save',
      'fn_booking_remove','fn_plots','fn_plot_save','fn_plots_import','fn_plot_reserve','fn_interment_add') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.sig);
    IF f.proname NOT IN ('fn_plan_held','fn_plan_move','fn_country') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
  REVOKE ALL ON FUNCTION public.funeral_memorial(text) FROM PUBLIC;
  REVOKE ALL ON FUNCTION public.funeral_condolence(text, text, text) FROM PUBLIC;
  GRANT EXECUTE ON FUNCTION public.funeral_memorial(text) TO anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.funeral_condolence(text, text, text) TO anon, authenticated;
END $$;

NOTIFY pgrst, 'reload schema';
