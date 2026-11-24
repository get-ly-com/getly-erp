-- 760: Clinic insurance — payers, patient policies (member IDs), manual eligibility checks,
-- and claims with procedure + diagnosis codes and a submit / paid / denied / remittance trail.
-- Extends scheduler.clinic_claims (no duplicate claims table). No live clearinghouse.

CREATE TABLE IF NOT EXISTS scheduler.clinic_payers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  payer_code TEXT,
  kind TEXT NOT NULL DEFAULT 'private' CHECK (kind IN ('private', 'government', 'employer', 'tpa', 'other')),
  phone TEXT, email TEXT, claims_address TEXT,
  submit_within_days INT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS scheduler.clinic_policies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  patient_id UUID NOT NULL REFERENCES scheduler.clinic_patients(id) ON DELETE CASCADE,
  payer_id UUID NOT NULL REFERENCES scheduler.clinic_payers(id) ON DELETE RESTRICT,
  member_id TEXT NOT NULL,
  group_number TEXT, plan_name TEXT,
  holder_name TEXT, relationship TEXT NOT NULL DEFAULT 'self' CHECK (relationship IN ('self', 'spouse', 'child', 'other')),
  valid_from DATE, valid_to DATE,
  copay NUMERIC(12,2), coinsurance_pct NUMERIC(5,2),
  is_primary BOOLEAN NOT NULL DEFAULT true,
  created_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now(), updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS clinic_policies_patient ON scheduler.clinic_policies (tenant_id, patient_id);

CREATE TABLE IF NOT EXISTS scheduler.clinic_eligibility (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  policy_id UUID NOT NULL REFERENCES scheduler.clinic_policies(id) ON DELETE CASCADE,
  checked_on DATE NOT NULL DEFAULT current_date,
  method TEXT NOT NULL DEFAULT 'phone' CHECK (method IN ('phone', 'portal', 'email', 'card', 'other')),
  result TEXT NOT NULL CHECK (result IN ('eligible', 'not_eligible', 'pending')),
  reference TEXT, spoke_to TEXT,
  deductible_left NUMERIC(12,2), notes TEXT,
  checked_by UUID, created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS clinic_eligibility_policy ON scheduler.clinic_eligibility (policy_id, checked_on DESC);

ALTER TABLE scheduler.clinic_claims
  ADD COLUMN IF NOT EXISTS payer_id UUID REFERENCES scheduler.clinic_payers(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS policy_id UUID REFERENCES scheduler.clinic_policies(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS service_date DATE,
  ADD COLUMN IF NOT EXISTS diagnosis_codes TEXT[] NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS procedures JSONB NOT NULL DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS submitted_on DATE,
  ADD COLUMN IF NOT EXISTS decided_on DATE,
  ADD COLUMN IF NOT EXISTS amount_paid NUMERIC(12,2),
  ADD COLUMN IF NOT EXISTS denial_reason TEXT,
  ADD COLUMN IF NOT EXISTS remittance_ref TEXT,
  ADD COLUMN IF NOT EXISTS paid_on DATE;

ALTER TABLE scheduler.clinic_payers ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.clinic_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.clinic_eligibility ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.clinic_payers, scheduler.clinic_policies, scheduler.clinic_eligibility FROM anon, authenticated;

-- Everything the insurance desk needs in one read
CREATE OR REPLACE FUNCTION scheduler.clinic_insurance(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE l TEXT;
BEGIN
  l := scheduler.clinic_require(p_tenant, 'read');
  RETURN jsonb_build_object(
    'can_write', l <> 'read',
    'currency', (SELECT i.currency FROM accounting.invoices i WHERE i.tenant_id = p_tenant ORDER BY i.created_at DESC LIMIT 1),
    'payers', coalesce((SELECT jsonb_agg(to_jsonb(y) || jsonb_build_object(
        'policies', (SELECT count(*) FROM scheduler.clinic_policies o WHERE o.payer_id = y.id),
        'open_claims', (SELECT count(*) FROM scheduler.clinic_claims c WHERE c.payer_id = y.id AND c.status IN ('submitted', 'approved', 'part_paid')),
        'outstanding', (SELECT coalesce(sum(c.amount_claimed - coalesce(c.amount_paid, 0)), 0) FROM scheduler.clinic_claims c WHERE c.payer_id = y.id AND c.status IN ('submitted', 'approved', 'part_paid'))
      ) ORDER BY y.name) FROM scheduler.clinic_payers y WHERE y.tenant_id = p_tenant), '[]'::jsonb),
    'patients', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name) ORDER BY p.name) FROM scheduler.clinic_patients p WHERE p.tenant_id = p_tenant AND NOT p.archived), '[]'::jsonb),
    'policies', coalesce((SELECT jsonb_agg(to_jsonb(o) || jsonb_build_object('patient', p.name, 'payer', y.name,
        'last_check', (SELECT to_jsonb(e) FROM scheduler.clinic_eligibility e WHERE e.policy_id = o.id ORDER BY e.checked_on DESC, e.created_at DESC LIMIT 1),
        'checks', (SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY e.checked_on DESC, e.created_at DESC), '[]'::jsonb) FROM scheduler.clinic_eligibility e WHERE e.policy_id = o.id)
      ) ORDER BY p.name) FROM scheduler.clinic_policies o JOIN scheduler.clinic_patients p ON p.id = o.patient_id JOIN scheduler.clinic_payers y ON y.id = o.payer_id WHERE o.tenant_id = p_tenant), '[]'::jsonb),
    'claims', coalesce((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object('patient', p.name, 'payer', y.name, 'member_id', o.member_id,
        'invoice_number', i.invoice_number, 'invoice_amount', i.amount, 'invoice_status', i.status) ORDER BY c.created_at DESC)
      FROM scheduler.clinic_claims c JOIN scheduler.clinic_patients p ON p.id = c.patient_id
      LEFT JOIN scheduler.clinic_payers y ON y.id = c.payer_id LEFT JOIN scheduler.clinic_policies o ON o.id = c.policy_id
      LEFT JOIN accounting.invoices i ON i.id = c.invoice_id WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'customer', i.customer_name, 'amount', i.amount, 'status', i.status, 'date', i.invoice_date) ORDER BY i.created_at DESC)
      FROM (SELECT * FROM accounting.invoices WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 200) i), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_payer_save(p_tenant UUID, p_payer JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_payer ->> 'id', '')::uuid; v_name TEXT := scheduler.clinic_txt(p_payer, 'name', 200);
  v_kind TEXT := coalesce(nullif(p_payer ->> 'kind', ''), 'private');
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'manage');
  IF v_name IS NULL THEN RAISE EXCEPTION 'Name the insurer'; END IF;
  IF v_kind NOT IN ('private', 'government', 'employer', 'tpa', 'other') THEN RAISE EXCEPTION 'Choose the insurer type'; END IF;
  IF EXISTS (SELECT 1 FROM scheduler.clinic_payers WHERE tenant_id = p_tenant AND lower(name) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN RAISE EXCEPTION 'That insurer is already on the list'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_payers (tenant_id, name) VALUES (p_tenant, v_name) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_payers WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.clinic_payers SET name = v_name, kind = v_kind, payer_code = scheduler.clinic_txt(p_payer, 'payer_code', 40),
    phone = scheduler.clinic_txt(p_payer, 'phone', 40), email = scheduler.clinic_txt(p_payer, 'email', 200),
    claims_address = scheduler.clinic_txt(p_payer, 'claims_address', 500),
    submit_within_days = nullif(p_payer ->> 'submit_within_days', '')::int,
    is_active = coalesce(nullif(p_payer ->> 'is_active', '')::boolean, true), notes = scheduler.clinic_txt(p_payer, 'notes', 2000)
  WHERE id = v_id;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION scheduler.clinic_policy_save(p_tenant UUID, p_policy JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_id UUID := nullif(p_policy ->> 'id', '')::uuid; v_payer UUID := nullif(p_policy ->> 'payer_id', '')::uuid;
  v_member TEXT := scheduler.clinic_txt(p_policy, 'member_id', 80); v_rel TEXT := coalesce(nullif(p_policy ->> 'relationship', ''), 'self');
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_policy ->> 'patient_id', '')::uuid);
  IF v_payer IS NULL OR NOT EXISTS (SELECT 1 FROM scheduler.clinic_payers WHERE id = v_payer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the insurer'; END IF;
  IF v_member IS NULL THEN RAISE EXCEPTION 'Enter the member ID'; END IF;
  IF v_rel NOT IN ('self', 'spouse', 'child', 'other') THEN RAISE EXCEPTION 'Choose the relationship to the policy holder'; END IF;
  IF nullif(p_policy ->> 'valid_to', '')::date < nullif(p_policy ->> 'valid_from', '')::date THEN RAISE EXCEPTION 'The policy ends before it starts'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_policies (tenant_id, patient_id, payer_id, member_id, created_by) VALUES (p_tenant, p.id, v_payer, v_member, auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_policies WHERE id = v_id AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found';
  END IF;
  UPDATE scheduler.clinic_policies SET patient_id = p.id, payer_id = v_payer, member_id = v_member,
    group_number = scheduler.clinic_txt(p_policy, 'group_number', 80), plan_name = scheduler.clinic_txt(p_policy, 'plan_name', 200),
    holder_name = scheduler.clinic_txt(p_policy, 'holder_name', 200), relationship = v_rel,
    valid_from = nullif(p_policy ->> 'valid_from', '')::date, valid_to = nullif(p_policy ->> 'valid_to', '')::date,
    copay = round(nullif(p_policy ->> 'copay', '')::numeric, 2), coinsurance_pct = nullif(p_policy ->> 'coinsurance_pct', '')::numeric,
    is_primary = coalesce(nullif(p_policy ->> 'is_primary', '')::boolean, true), updated_at = now()
  WHERE id = v_id;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'policy saved');
  RETURN v_id;
END $$;

-- A manual eligibility check: who was called, what they said, the reference given
CREATE OR REPLACE FUNCTION scheduler.clinic_eligibility_save(p_tenant UUID, p_check JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o scheduler.clinic_policies; v_id UUID; v_res TEXT := p_check ->> 'result'; v_method TEXT := coalesce(nullif(p_check ->> 'method', ''), 'phone');
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT * INTO o FROM scheduler.clinic_policies WHERE id = nullif(p_check ->> 'policy_id', '')::uuid AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_res IS NULL OR v_res NOT IN ('eligible', 'not_eligible', 'pending') THEN RAISE EXCEPTION 'Choose what the insurer said'; END IF;
  IF v_method NOT IN ('phone', 'portal', 'email', 'card', 'other') THEN RAISE EXCEPTION 'Choose how you checked'; END IF;
  INSERT INTO scheduler.clinic_eligibility (tenant_id, policy_id, checked_on, method, result, reference, spoke_to, deductible_left, notes, checked_by)
  VALUES (p_tenant, o.id, coalesce(nullif(p_check ->> 'checked_on', '')::date, current_date), v_method, v_res,
    scheduler.clinic_txt(p_check, 'reference', 80), scheduler.clinic_txt(p_check, 'spoke_to', 120),
    round(nullif(p_check ->> 'deductible_left', '')::numeric, 2), scheduler.clinic_txt(p_check, 'notes', 2000), auth.uid())
  RETURNING id INTO v_id;
  PERFORM scheduler.clinic_log(p_tenant, o.patient_id, 'eligibility ' || v_res);
  RETURN v_id;
END $$;

-- Full claim: payer, policy, codes, procedures (code, description, qty, charge), linked invoice
CREATE OR REPLACE FUNCTION scheduler.clinic_claim_file(p_tenant UUID, p_claim JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p scheduler.clinic_patients; v_id UUID := nullif(p_claim ->> 'id', '')::uuid; v_inv UUID := nullif(p_claim ->> 'invoice_id', '')::uuid;
  v_payer UUID := nullif(p_claim ->> 'payer_id', '')::uuid; v_policy UUID := nullif(p_claim ->> 'policy_id', '')::uuid;
  v_procs JSONB := '[]'::jsonb; v_dx TEXT[]; r JSONB; v_total NUMERIC := 0; v_insurer TEXT;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  p := scheduler.clinic_patient_of(p_tenant, nullif(p_claim ->> 'patient_id', '')::uuid);
  IF v_policy IS NOT NULL THEN
    SELECT payer_id INTO v_payer FROM scheduler.clinic_policies WHERE id = v_policy AND patient_id = p.id;
    IF v_payer IS NULL THEN RAISE EXCEPTION 'That policy is not this patient''s'; END IF;
  END IF;
  SELECT name INTO v_insurer FROM scheduler.clinic_payers WHERE id = v_payer AND tenant_id = p_tenant;
  IF v_insurer IS NULL THEN RAISE EXCEPTION 'Choose the insurer'; END IF;
  IF v_inv IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.invoices WHERE id = v_inv AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT coalesce(array_agg(DISTINCT upper(btrim(x))) FILTER (WHERE btrim(x) <> ''), '{}') INTO v_dx
    FROM jsonb_array_elements_text(coalesce(p_claim -> 'diagnosis_codes', '[]'::jsonb)) x;
  IF cardinality(v_dx) = 0 THEN RAISE EXCEPTION 'Add at least one diagnosis code'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_claim -> 'procedures', '[]'::jsonb)) LOOP
    IF coalesce(btrim(r ->> 'code'), '') = '' THEN CONTINUE; END IF;
    v_procs := v_procs || jsonb_build_array(jsonb_build_object('code', upper(left(btrim(r ->> 'code'), 20)), 'description', left(coalesce(r ->> 'description', ''), 200),
      'quantity', greatest(coalesce(nullif(r ->> 'quantity', '')::numeric, 1), 0), 'charge', round(coalesce(nullif(r ->> 'charge', '')::numeric, 0), 2)));
    v_total := v_total + greatest(coalesce(nullif(r ->> 'quantity', '')::numeric, 1), 0) * round(coalesce(nullif(r ->> 'charge', '')::numeric, 0), 2);
  END LOOP;
  IF jsonb_array_length(v_procs) = 0 THEN RAISE EXCEPTION 'Add at least one procedure code'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO scheduler.clinic_claims (tenant_id, patient_id, insurer, status, created_by) VALUES (p_tenant, p.id, v_insurer, 'draft', auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM scheduler.clinic_claims WHERE id = v_id AND tenant_id = p_tenant AND status = 'draft') THEN
    RAISE EXCEPTION 'Only a draft claim can be changed';
  END IF;
  UPDATE scheduler.clinic_claims SET patient_id = p.id, insurer = v_insurer, payer_id = v_payer, policy_id = v_policy,
    policy_number = (SELECT member_id FROM scheduler.clinic_policies WHERE id = v_policy),
    claim_reference = scheduler.clinic_txt(p_claim, 'claim_reference', 80), invoice_id = v_inv,
    service_date = nullif(p_claim ->> 'service_date', '')::date, diagnosis_codes = v_dx, procedures = v_procs,
    amount_claimed = v_total, notes = scheduler.clinic_txt(p_claim, 'notes', 2000), updated_at = now()
  WHERE id = v_id;
  PERFORM scheduler.clinic_log(p_tenant, p.id, 'claim filed');
  RETURN v_id;
END $$;

-- Move a claim along: submitted, approved, paid / part_paid (remittance), rejected (denied)
CREATE OR REPLACE FUNCTION scheduler.clinic_claim_status(p_tenant UUID, p_claim UUID, p_status TEXT, p_data JSONB DEFAULT '{}'::jsonb)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.clinic_claims; v_paid NUMERIC;
BEGIN
  PERFORM scheduler.clinic_require(p_tenant, 'write');
  SELECT * INTO c FROM scheduler.clinic_claims WHERE id = p_claim AND tenant_id = p_tenant FOR UPDATE;
  IF c.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_status = 'submitted' THEN
    IF c.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft claim can be submitted'; END IF;
    IF cardinality(c.diagnosis_codes) = 0 OR jsonb_array_length(c.procedures) = 0 THEN RAISE EXCEPTION 'Add the diagnosis and procedure codes first'; END IF;
    UPDATE scheduler.clinic_claims SET status = 'submitted', submitted_on = coalesce(nullif(p_data ->> 'date', '')::date, current_date),
      claim_reference = coalesce(scheduler.clinic_txt(p_data, 'claim_reference', 80), claim_reference), updated_at = now() WHERE id = c.id;
  ELSIF p_status = 'approved' THEN
    IF c.status <> 'submitted' THEN RAISE EXCEPTION 'Only a submitted claim can be approved'; END IF;
    UPDATE scheduler.clinic_claims SET status = 'approved', decided_on = coalesce(nullif(p_data ->> 'date', '')::date, current_date),
      amount_approved = round(coalesce(nullif(p_data ->> 'amount_approved', '')::numeric, c.amount_claimed), 2), updated_at = now() WHERE id = c.id;
  ELSIF p_status IN ('paid', 'part_paid') THEN
    IF c.status NOT IN ('submitted', 'approved', 'part_paid') THEN RAISE EXCEPTION 'Only a submitted or approved claim can be paid'; END IF;
    v_paid := round(nullif(p_data ->> 'amount_paid', '')::numeric, 2);
    IF v_paid IS NULL OR v_paid <= 0 THEN RAISE EXCEPTION 'Enter the amount the insurer paid'; END IF;
    IF scheduler.clinic_txt(p_data, 'remittance_ref', 80) IS NULL THEN RAISE EXCEPTION 'Enter the remittance advice reference'; END IF;
    v_paid := coalesce(c.amount_paid, 0) + v_paid;
    UPDATE scheduler.clinic_claims SET amount_paid = v_paid,
      status = CASE WHEN v_paid >= coalesce(c.amount_approved, c.amount_claimed) THEN 'paid' ELSE 'part_paid' END,
      amount_approved = coalesce(c.amount_approved, c.amount_claimed),
      paid_on = coalesce(nullif(p_data ->> 'date', '')::date, current_date), decided_on = coalesce(c.decided_on, current_date),
      remittance_ref = scheduler.clinic_txt(p_data, 'remittance_ref', 80), updated_at = now() WHERE id = c.id;
  ELSIF p_status = 'rejected' THEN
    IF c.status NOT IN ('submitted', 'approved') THEN RAISE EXCEPTION 'Only a submitted claim can be denied'; END IF;
    IF scheduler.clinic_txt(p_data, 'denial_reason', 500) IS NULL THEN RAISE EXCEPTION 'Enter the denial reason'; END IF;
    UPDATE scheduler.clinic_claims SET status = 'rejected', decided_on = coalesce(nullif(p_data ->> 'date', '')::date, current_date),
      denial_reason = scheduler.clinic_txt(p_data, 'denial_reason', 500), amount_approved = 0, updated_at = now() WHERE id = c.id;
  ELSIF p_status = 'draft' THEN
    IF c.status <> 'rejected' THEN RAISE EXCEPTION 'Only a denied claim can be reopened'; END IF;
    UPDATE scheduler.clinic_claims SET status = 'draft', submitted_on = NULL, decided_on = NULL, amount_approved = NULL, updated_at = now() WHERE id = c.id;
  ELSE RAISE EXCEPTION 'Choose a claim status';
  END IF;
  PERFORM scheduler.clinic_log(p_tenant, c.patient_id, 'claim ' || p_status);
END $$;

REVOKE ALL ON FUNCTION scheduler.clinic_insurance(UUID), scheduler.clinic_payer_save(UUID, JSONB), scheduler.clinic_policy_save(UUID, JSONB),
  scheduler.clinic_eligibility_save(UUID, JSONB), scheduler.clinic_claim_file(UUID, JSONB), scheduler.clinic_claim_status(UUID, UUID, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.clinic_insurance(UUID), scheduler.clinic_payer_save(UUID, JSONB), scheduler.clinic_policy_save(UUID, JSONB),
  scheduler.clinic_eligibility_save(UUID, JSONB), scheduler.clinic_claim_file(UUID, JSONB), scheduler.clinic_claim_status(UUID, UUID, TEXT, JSONB) TO authenticated;
