-- 835: Record of processing activities (GDPR art. 30) and DPIAs (art. 35) in Governance (/saas/governance/processing)
-- Round 4 builder 820. Number 820 was already taken (supabase-migration-820-new-screens-revoke-public.sql), so this uses
-- the next free number above 834.
-- * Activities: name, purpose, owner, controller or processor role, lawful basis (the six in art. 6), special category data
--   and its art. 9 condition, criminal offence data, data subjects and data categories, recipients, processors or vendors,
--   international transfers with their safeguard (adequacy, SCCs, BCRs, derogation), the system it lives in, a security
--   measures summary, a link to the retention schedule (grc.retention_schedule), a DPIA screening checklist (the EDPB nine
--   criteria; two or more usually means a DPIA is needed), status, last reviewed and next review (12 months on by default).
-- * DPIAs: the linked activity, description, necessity, proportionality, risks (likelihood, severity, mitigation, residual
--   risk), the DPO's advice, sign-off person and date, outcome (proceed, proceed with changes, consult the regulator) and next
--   review. A high residual risk can only be signed off as "consult the regulator" (art. 36).
-- * Starter: six common activities (payroll, recruitment, customer CRM, marketing email, CCTV, website analytics), linked to
--   the matching retention starter rows when they exist. A starting point, not legal advice. Already loaded ones are skipped.
-- Gates: owners, admins and anyone the Access Brain gives governance.manage manage everything. Members read the register of
-- activities only; DPIAs and their risks are hidden from them (row level security and the list RPC).

-- ============================================================ tables
CREATE TABLE grc.processing_activities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  purpose TEXT NOT NULL DEFAULT '' CHECK (length(purpose) <= 4000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  role TEXT NOT NULL DEFAULT 'controller' CHECK (role IN ('controller', 'joint_controller', 'processor')),
  controller_name TEXT NOT NULL DEFAULT '' CHECK (length(controller_name) <= 200),
  lawful_basis TEXT NOT NULL DEFAULT 'contract' CHECK (lawful_basis IN ('consent', 'contract', 'legal_obligation', 'vital_interests', 'public_task', 'legitimate_interests')),
  basis_note TEXT NOT NULL DEFAULT '' CHECK (length(basis_note) <= 2000),
  special_category BOOLEAN NOT NULL DEFAULT false,
  special_condition TEXT CHECK (special_condition IS NULL OR special_condition IN ('explicit_consent', 'employment', 'vital_interests', 'not_for_profit',
    'made_public', 'legal_claims', 'substantial_public_interest', 'health_care', 'public_health', 'archiving_research')),
  criminal_data BOOLEAN NOT NULL DEFAULT false,
  data_subjects TEXT[] NOT NULL DEFAULT '{}' CHECK (data_subjects <@ ARRAY['staff', 'customers', 'candidates', 'suppliers', 'children', 'prospects', 'website_visitors', 'public', 'other']::text[]),
  data_categories TEXT[] NOT NULL DEFAULT '{}' CHECK (data_categories <@ ARRAY['identity', 'contact', 'financial', 'employment', 'health', 'biometric', 'location',
    'online_identifiers', 'images', 'communications', 'criminal', 'other']::text[]),
  recipients TEXT NOT NULL DEFAULT '' CHECK (length(recipients) <= 2000),
  processors TEXT NOT NULL DEFAULT '' CHECK (length(processors) <= 2000),
  transfers JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(transfers) = 'array' AND jsonb_array_length(transfers) <= 20),
  system_name TEXT NOT NULL DEFAULT '' CHECK (length(system_name) <= 200),
  security_measures TEXT NOT NULL DEFAULT '' CHECK (length(security_measures) <= 4000),
  retention_id UUID REFERENCES grc.retention_schedule(id) ON DELETE SET NULL,
  retention_note TEXT NOT NULL DEFAULT '' CHECK (length(retention_note) <= 1000),
  dpia_screening TEXT[] NOT NULL DEFAULT '{}' CHECK (dpia_screening <@ ARRAY['evaluation_scoring', 'automated_decisions', 'systematic_monitoring', 'sensitive_data',
    'large_scale', 'matching_datasets', 'vulnerable_subjects', 'innovative_tech', 'prevents_rights']::text[]),
  dpia_required BOOLEAN NOT NULL DEFAULT false,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('draft', 'active', 'under_review', 'retired')),
  starter_key TEXT CHECK (starter_key IS NULL OR length(starter_key) <= 60),
  last_reviewed_on DATE,
  review_on DATE,
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 4000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (special_category OR special_condition IS NULL)
);
CREATE INDEX processing_activities_tenant ON grc.processing_activities (tenant_id, review_on);
CREATE INDEX processing_activities_owner ON grc.processing_activities (owner_id);
CREATE INDEX processing_activities_retention ON grc.processing_activities (retention_id);
CREATE UNIQUE INDEX processing_activities_starter ON grc.processing_activities (tenant_id, starter_key) WHERE starter_key IS NOT NULL;

CREATE TABLE grc.dpias (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  activity_id UUID NOT NULL REFERENCES grc.processing_activities(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  description TEXT NOT NULL DEFAULT '' CHECK (length(description) <= 8000),
  necessity TEXT NOT NULL DEFAULT '' CHECK (length(necessity) <= 8000),
  proportionality TEXT NOT NULL DEFAULT '' CHECK (length(proportionality) <= 8000),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'in_review', 'signed_off')),
  dpo_advice TEXT NOT NULL DEFAULT '' CHECK (length(dpo_advice) <= 8000),
  dpo_advice_on DATE,
  signoff_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  signoff_on DATE,
  outcome TEXT CHECK (outcome IS NULL OR outcome IN ('proceed', 'proceed_with_changes', 'consult_regulator')),
  outcome_note TEXT NOT NULL DEFAULT '' CHECK (length(outcome_note) <= 4000),
  next_review_on DATE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (status <> 'signed_off' OR (outcome IS NOT NULL AND signoff_on IS NOT NULL))
);
CREATE INDEX dpias_tenant ON grc.dpias (tenant_id, next_review_on);
CREATE INDEX dpias_activity ON grc.dpias (activity_id);
CREATE INDEX dpias_signoff ON grc.dpias (signoff_by);

CREATE TABLE grc.dpia_risks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  dpia_id UUID NOT NULL REFERENCES grc.dpias(id) ON DELETE CASCADE,
  position INT NOT NULL DEFAULT 0,
  risk TEXT NOT NULL CHECK (length(btrim(risk)) BETWEEN 1 AND 2000),
  likelihood TEXT NOT NULL DEFAULT 'possible' CHECK (likelihood IN ('remote', 'possible', 'probable')),
  severity TEXT NOT NULL DEFAULT 'significant' CHECK (severity IN ('minimal', 'significant', 'severe')),
  mitigation TEXT NOT NULL DEFAULT '' CHECK (length(mitigation) <= 4000),
  residual TEXT NOT NULL DEFAULT 'medium' CHECK (residual IN ('low', 'medium', 'high')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX dpia_risks_dpia ON grc.dpia_risks (dpia_id, position);
CREATE INDEX dpia_risks_tenant ON grc.dpia_risks (tenant_id);

-- Owners, admins, or anyone the Access Brain allows governance.manage (and never someone it denies)
CREATE FUNCTION grc.processing_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'governance.manage') <> 'deny'
    AND (grc.is_manager(p_tenant) OR access.gate(p_tenant, 'governance.manage') = 'allow');
$$;

-- A JSON array of strings as a clean, de-duplicated text array (null or not an array gives an empty one)
CREATE FUNCTION grc.processing_list(p JSONB)
RETURNS TEXT[]
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p IS NULL OR jsonb_typeof(p) <> 'array' THEN '{}'::text[]
    ELSE coalesce((SELECT array_agg(DISTINCT btrim(x)) FROM jsonb_array_elements_text(p) x WHERE btrim(x) <> ''), '{}'::text[]) END;
$$;

-- ============================================================ row level security
ALTER TABLE grc.processing_activities ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.processing_activities FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
ALTER TABLE grc.dpias ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON grc.dpias FOR SELECT TO authenticated USING (grc.processing_manager(tenant_id));
ALTER TABLE grc.dpia_risks ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON grc.dpia_risks FOR SELECT TO authenticated USING (grc.processing_manager(tenant_id));
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['processing_activities', 'dpias', 'dpia_risks'] LOOP
    EXECUTE format('REVOKE ALL ON grc.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON grc.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;

-- ============================================================ list
CREATE FUNCTION grc.processing(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_mgr := grc.processing_manager(p_tenant);
  RETURN json_build_object(
    'activities', coalesce((
      SELECT json_agg(json_build_object(
        'id', a.id, 'name', a.name, 'purpose', a.purpose, 'owner_id', a.owner_id, 'owner', grc.person_name(a.owner_id),
        'role', a.role, 'controller_name', a.controller_name, 'lawful_basis', a.lawful_basis, 'basis_note', a.basis_note,
        'special_category', a.special_category, 'special_condition', a.special_condition, 'criminal_data', a.criminal_data,
        'data_subjects', a.data_subjects, 'data_categories', a.data_categories, 'recipients', a.recipients, 'processors', a.processors,
        'transfers', a.transfers, 'system_name', a.system_name, 'security_measures', a.security_measures,
        'retention_id', a.retention_id, 'retention_note', a.retention_note,
        'retention', CASE WHEN r.id IS NULL THEN NULL ELSE json_build_object('record_type', r.record_type, 'period_value', r.period_value,
          'period_unit', r.period_unit, 'trigger_event', r.trigger_event, 'end_action', r.end_action, 'legal_hold', r.legal_hold) END,
        'dpia_screening', a.dpia_screening, 'dpia_required', a.dpia_required, 'status', a.status, 'starter_key', a.starter_key,
        'last_reviewed_on', a.last_reviewed_on, 'review_on', a.review_on, 'notes', a.notes, 'updated_at', a.updated_at,
        'dpia_count', (SELECT count(*) FROM grc.dpias d WHERE d.activity_id = a.id),
        'dpia_signed', EXISTS (SELECT 1 FROM grc.dpias d WHERE d.activity_id = a.id AND d.status = 'signed_off'),
        'dpia_status', (SELECT d.status FROM grc.dpias d WHERE d.activity_id = a.id ORDER BY d.updated_at DESC LIMIT 1))
        ORDER BY lower(a.name))
      FROM grc.processing_activities a LEFT JOIN grc.retention_schedule r ON r.id = a.retention_id
      WHERE a.tenant_id = p_tenant), '[]'::json),
    'dpias', CASE WHEN v_mgr THEN coalesce((
      SELECT json_agg(json_build_object(
        'id', d.id, 'activity_id', d.activity_id, 'activity', a.name, 'title', d.title, 'description', d.description,
        'necessity', d.necessity, 'proportionality', d.proportionality, 'status', d.status, 'dpo_advice', d.dpo_advice,
        'dpo_advice_on', d.dpo_advice_on, 'signoff_by_id', d.signoff_by, 'signoff_by', grc.person_name(d.signoff_by),
        'signoff_on', d.signoff_on, 'outcome', d.outcome, 'outcome_note', d.outcome_note, 'next_review_on', d.next_review_on,
        'updated_at', d.updated_at,
        'risks', coalesce((SELECT json_agg(json_build_object('id', k.id, 'risk', k.risk, 'likelihood', k.likelihood, 'severity', k.severity,
          'mitigation', k.mitigation, 'residual', k.residual) ORDER BY k.position, k.created_at) FROM grc.dpia_risks k WHERE k.dpia_id = d.id), '[]'::json))
        ORDER BY d.updated_at DESC)
      FROM grc.dpias d JOIN grc.processing_activities a ON a.id = d.activity_id WHERE d.tenant_id = p_tenant), '[]'::json) ELSE '[]'::json END,
    'retention', coalesce((
      SELECT json_agg(json_build_object('id', s.id, 'record_type', s.record_type, 'period_value', s.period_value, 'period_unit', s.period_unit,
        'trigger_event', s.trigger_event) ORDER BY lower(s.record_type))
      FROM grc.retention_schedule s WHERE s.tenant_id = p_tenant), '[]'::json),
    'stats', json_build_object(
      'activities', (SELECT count(*) FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND a.status <> 'retired'),
      'special', (SELECT count(*) FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND a.status <> 'retired' AND (a.special_category OR a.criminal_data)),
      'transfers', (SELECT count(*) FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND a.status <> 'retired' AND jsonb_array_length(a.transfers) > 0),
      'dpia_outstanding', (SELECT count(*) FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND a.status <> 'retired' AND a.dpia_required
        AND NOT EXISTS (SELECT 1 FROM grc.dpias d WHERE d.activity_id = a.id AND d.status = 'signed_off')),
      'review_due', (SELECT count(*) FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND a.status <> 'retired'
        AND (a.review_on IS NULL OR a.review_on <= current_date)),
      'no_retention', (SELECT count(*) FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND a.status <> 'retired' AND a.retention_id IS NULL)),
    'people', grc.people(p_tenant),
    'can_manage', v_mgr);
END;
$$;

-- ============================================================ activities
CREATE FUNCTION grc.save_processing_activity(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_role TEXT := coalesce(nullif(p_data->>'role', ''), 'controller');
  v_basis TEXT := nullif(p_data->>'lawful_basis', '');
  v_special BOOLEAN := coalesce(p_data->>'special_category', 'false') = 'true';
  v_condition TEXT := nullif(p_data->>'special_condition', '');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'active');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_retention UUID := grc.uuid_or_null(p_data->>'retention_id');
  v_reviewed DATE := grc.date_or_null(p_data->>'last_reviewed_on');
  v_review DATE := grc.date_or_null(p_data->>'review_on');
  v_subjects TEXT[] := grc.processing_list(p_data->'data_subjects');
  v_categories TEXT[] := grc.processing_list(p_data->'data_categories');
  v_screening TEXT[] := grc.processing_list(p_data->'dpia_screening');
  v_dpia BOOLEAN;
  v_transfers JSONB := '[]'::jsonb;
  t JSONB;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Name the activity, in up to 200 characters'; END IF;
  IF v_role NOT IN ('controller', 'joint_controller', 'processor') THEN RAISE EXCEPTION 'Choose controller, joint controller or processor'; END IF;
  IF v_basis IS NULL OR v_basis NOT IN ('consent', 'contract', 'legal_obligation', 'vital_interests', 'public_task', 'legitimate_interests') THEN
    RAISE EXCEPTION 'Choose the lawful basis';
  END IF;
  IF NOT v_special THEN v_condition := NULL; END IF;
  IF v_special AND (v_condition IS NULL OR v_condition NOT IN ('explicit_consent', 'employment', 'vital_interests', 'not_for_profit', 'made_public',
    'legal_claims', 'substantial_public_interest', 'health_care', 'public_health', 'archiving_research')) THEN
    RAISE EXCEPTION 'Choose the article 9 condition for the special category data';
  END IF;
  IF v_status NOT IN ('draft', 'active', 'under_review', 'retired') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF NOT v_subjects <@ ARRAY['staff', 'customers', 'candidates', 'suppliers', 'children', 'prospects', 'website_visitors', 'public', 'other']::text[] THEN
    RAISE EXCEPTION 'Choose data subjects from the list';
  END IF;
  IF NOT v_categories <@ ARRAY['identity', 'contact', 'financial', 'employment', 'health', 'biometric', 'location', 'online_identifiers', 'images',
    'communications', 'criminal', 'other']::text[] THEN
    RAISE EXCEPTION 'Choose data categories from the list';
  END IF;
  IF NOT v_screening <@ ARRAY['evaluation_scoring', 'automated_decisions', 'systematic_monitoring', 'sensitive_data', 'large_scale', 'matching_datasets',
    'vulnerable_subjects', 'innovative_tech', 'prevents_rights']::text[] THEN
    RAISE EXCEPTION 'Choose screening questions from the list';
  END IF;
  IF cardinality(v_subjects) = 0 THEN RAISE EXCEPTION 'Choose whose data it is'; END IF;
  -- Two or more screening criteria usually means a DPIA is needed (EDPB guidelines), unless the manager says otherwise
  v_dpia := CASE WHEN p_data ? 'dpia_required' AND nullif(p_data->>'dpia_required', '') IS NOT NULL THEN p_data->>'dpia_required' = 'true'
    ELSE cardinality(v_screening) >= 2 END;
  IF p_data ? 'transfers' AND jsonb_typeof(p_data->'transfers') = 'array' THEN
    IF jsonb_array_length(p_data->'transfers') > 20 THEN RAISE EXCEPTION 'Add up to 20 transfers'; END IF;
    FOR t IN SELECT value FROM jsonb_array_elements(p_data->'transfers') LOOP
      CONTINUE WHEN btrim(coalesce(t->>'country', '')) = '' AND btrim(coalesce(t->>'recipient', '')) = '';
      IF length(btrim(coalesce(t->>'country', ''))) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Name the country for each transfer'; END IF;
      IF length(coalesce(t->>'recipient', '')) > 200 THEN RAISE EXCEPTION 'The transfer recipient can be up to 200 characters'; END IF;
      IF coalesce(t->>'safeguard', '') NOT IN ('adequacy', 'sccs', 'bcrs', 'derogation', 'other') THEN
        RAISE EXCEPTION 'Choose the safeguard for the transfer to %', btrim(t->>'country');
      END IF;
      v_transfers := v_transfers || jsonb_build_array(jsonb_build_object('country', btrim(t->>'country'), 'recipient', btrim(coalesce(t->>'recipient', '')),
        'safeguard', t->>'safeguard'));
    END LOOP;
  END IF;
  IF v_retention IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.retention_schedule WHERE id = v_retention AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a record type from your retention schedule';
  END IF;
  IF length(coalesce(p_data->>'purpose', '')) > 4000 THEN RAISE EXCEPTION 'The purpose can be up to 4,000 characters'; END IF;
  IF length(coalesce(p_data->>'controller_name', '')) > 200 THEN RAISE EXCEPTION 'The controller name can be up to 200 characters'; END IF;
  IF length(coalesce(p_data->>'basis_note', '')) > 2000 THEN RAISE EXCEPTION 'The basis note can be up to 2,000 characters'; END IF;
  IF length(coalesce(p_data->>'recipients', '')) > 2000 THEN RAISE EXCEPTION 'Recipients can be up to 2,000 characters'; END IF;
  IF length(coalesce(p_data->>'processors', '')) > 2000 THEN RAISE EXCEPTION 'Processors can be up to 2,000 characters'; END IF;
  IF length(coalesce(p_data->>'system_name', '')) > 200 THEN RAISE EXCEPTION 'The system name can be up to 200 characters'; END IF;
  IF length(coalesce(p_data->>'security_measures', '')) > 4000 THEN RAISE EXCEPTION 'Security measures can be up to 4,000 characters'; END IF;
  IF length(coalesce(p_data->>'retention_note', '')) > 1000 THEN RAISE EXCEPTION 'The retention note can be up to 1,000 characters'; END IF;
  IF length(coalesce(p_data->>'notes', '')) > 4000 THEN RAISE EXCEPTION 'Notes can be up to 4,000 characters'; END IF;
  IF v_role <> 'controller' AND btrim(coalesce(p_data->>'controller_name', '')) = '' THEN
    RAISE EXCEPTION 'Name the controller you act for or with';
  END IF;
  IF v_reviewed > current_date THEN RAISE EXCEPTION 'Last reviewed can''t be in the future'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.processing_activities (tenant_id, name, purpose, owner_id, role, controller_name, lawful_basis, basis_note, special_category,
      special_condition, criminal_data, data_subjects, data_categories, recipients, processors, transfers, system_name, security_measures,
      retention_id, retention_note, dpia_screening, dpia_required, status, last_reviewed_on, review_on, notes, created_by)
    VALUES (p_tenant, v_name, btrim(coalesce(p_data->>'purpose', '')), coalesce(v_owner, auth.uid()), v_role, btrim(coalesce(p_data->>'controller_name', '')),
      v_basis, btrim(coalesce(p_data->>'basis_note', '')), v_special, v_condition, coalesce(p_data->>'criminal_data', 'false') = 'true',
      v_subjects, v_categories, btrim(coalesce(p_data->>'recipients', '')), btrim(coalesce(p_data->>'processors', '')), v_transfers,
      btrim(coalesce(p_data->>'system_name', '')), btrim(coalesce(p_data->>'security_measures', '')), v_retention,
      btrim(coalesce(p_data->>'retention_note', '')), v_screening, v_dpia, v_status, v_reviewed,
      coalesce(v_review, (coalesce(v_reviewed, current_date) + interval '12 months')::date), coalesce(p_data->>'notes', ''), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.processing_activities SET name = v_name, purpose = btrim(coalesce(p_data->>'purpose', '')), owner_id = v_owner, role = v_role,
      controller_name = btrim(coalesce(p_data->>'controller_name', '')), lawful_basis = v_basis, basis_note = btrim(coalesce(p_data->>'basis_note', '')),
      special_category = v_special, special_condition = v_condition, criminal_data = coalesce(p_data->>'criminal_data', 'false') = 'true',
      data_subjects = v_subjects, data_categories = v_categories, recipients = btrim(coalesce(p_data->>'recipients', '')),
      processors = btrim(coalesce(p_data->>'processors', '')), transfers = v_transfers, system_name = btrim(coalesce(p_data->>'system_name', '')),
      security_measures = btrim(coalesce(p_data->>'security_measures', '')), retention_id = v_retention,
      retention_note = btrim(coalesce(p_data->>'retention_note', '')), dpia_screening = v_screening, dpia_required = v_dpia, status = v_status,
      last_reviewed_on = v_reviewed, review_on = coalesce(v_review, (coalesce(v_reviewed, current_date) + interval '12 months')::date),
      notes = coalesce(p_data->>'notes', ''), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Marks the activity reviewed today and sets the next review 12 months out
CREATE FUNCTION grc.review_processing_activity(p_tenant UUID, p_id UUID)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_next DATE := (current_date + interval '12 months')::date;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE grc.processing_activities SET last_reviewed_on = current_date, review_on = v_next,
    status = CASE WHEN status IN ('draft', 'under_review') THEN 'active' ELSE status END, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_next;
END;
$$;

-- ============================================================ DPIAs
-- Saves the assessment and replaces its list of risks. Signing off is a separate step (grc.sign_off_dpia).
CREATE FUNCTION grc.save_dpia(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_activity UUID := grc.uuid_or_null(p_data->>'activity_id');
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'draft');
  v_advice_on DATE := grc.date_or_null(p_data->>'dpo_advice_on');
  v_old TEXT;
  v_id UUID;
  k JSONB;
  i INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_activity IS NULL OR NOT EXISTS (SELECT 1 FROM grc.processing_activities WHERE id = v_activity AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the processing activity this DPIA covers';
  END IF;
  IF v_title = '' THEN SELECT 'DPIA: ' || name INTO v_title FROM grc.processing_activities WHERE id = v_activity; v_title := left(v_title, 200); END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the DPIA a title, in up to 200 characters'; END IF;
  IF v_status NOT IN ('draft', 'in_review') THEN RAISE EXCEPTION 'Use sign off to complete the DPIA'; END IF;
  IF length(coalesce(p_data->>'description', '')) > 8000 OR length(coalesce(p_data->>'necessity', '')) > 8000
    OR length(coalesce(p_data->>'proportionality', '')) > 8000 OR length(coalesce(p_data->>'dpo_advice', '')) > 8000 THEN
    RAISE EXCEPTION 'Each answer can be up to 8,000 characters';
  END IF;
  IF v_advice_on > current_date THEN RAISE EXCEPTION 'The DPO advice date can''t be in the future'; END IF;
  IF p_data ? 'risks' AND jsonb_typeof(p_data->'risks') = 'array' AND jsonb_array_length(p_data->'risks') > 50 THEN
    RAISE EXCEPTION 'Add up to 50 risks';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.dpias (tenant_id, activity_id, title, description, necessity, proportionality, status, dpo_advice, dpo_advice_on, created_by)
    VALUES (p_tenant, v_activity, v_title, coalesce(p_data->>'description', ''), coalesce(p_data->>'necessity', ''),
      coalesce(p_data->>'proportionality', ''), v_status, coalesce(p_data->>'dpo_advice', ''), v_advice_on, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT status INTO v_old FROM grc.dpias WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    -- Editing a signed-off DPIA reopens it: the sign-off no longer matches what was assessed
    UPDATE grc.dpias SET activity_id = v_activity, title = v_title, description = coalesce(p_data->>'description', ''),
      necessity = coalesce(p_data->>'necessity', ''), proportionality = coalesce(p_data->>'proportionality', ''), status = v_status,
      dpo_advice = coalesce(p_data->>'dpo_advice', ''), dpo_advice_on = v_advice_on,
      outcome = CASE WHEN v_old = 'signed_off' THEN NULL ELSE outcome END,
      signoff_on = CASE WHEN v_old = 'signed_off' THEN NULL ELSE signoff_on END,
      signoff_by = CASE WHEN v_old = 'signed_off' THEN NULL ELSE signoff_by END,
      updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
  END IF;
  IF p_data ? 'risks' AND jsonb_typeof(p_data->'risks') = 'array' THEN
    DELETE FROM grc.dpia_risks WHERE dpia_id = v_id;
    FOR k IN SELECT value FROM jsonb_array_elements(p_data->'risks') LOOP
      CONTINUE WHEN btrim(coalesce(k->>'risk', '')) = '';
      IF length(btrim(k->>'risk')) > 2000 THEN RAISE EXCEPTION 'Each risk can be up to 2,000 characters'; END IF;
      IF length(coalesce(k->>'mitigation', '')) > 4000 THEN RAISE EXCEPTION 'Each mitigation can be up to 4,000 characters'; END IF;
      IF coalesce(k->>'likelihood', '') NOT IN ('remote', 'possible', 'probable') THEN RAISE EXCEPTION 'Choose the likelihood for each risk'; END IF;
      IF coalesce(k->>'severity', '') NOT IN ('minimal', 'significant', 'severe') THEN RAISE EXCEPTION 'Choose the severity for each risk'; END IF;
      IF coalesce(k->>'residual', '') NOT IN ('low', 'medium', 'high') THEN RAISE EXCEPTION 'Choose the residual risk for each risk'; END IF;
      i := i + 1;
      INSERT INTO grc.dpia_risks (tenant_id, dpia_id, position, risk, likelihood, severity, mitigation, residual)
      VALUES (p_tenant, v_id, i, btrim(k->>'risk'), k->>'likelihood', k->>'severity', btrim(coalesce(k->>'mitigation', '')), k->>'residual');
    END LOOP;
  END IF;
  RETURN v_id;
END;
$$;

-- Records the outcome, who signed it off and when, and the next review (12 months after sign-off by default).
-- A remaining high residual risk means prior consultation with the regulator (art. 36).
CREATE FUNCTION grc.sign_off_dpia(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_outcome TEXT := nullif(p_data->>'outcome', '');
  v_by UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'signoff_by'));
  v_on DATE := coalesce(grc.date_or_null(p_data->>'signoff_on'), current_date);
  v_next DATE := grc.date_or_null(p_data->>'next_review_on');
  v_d RECORD;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT id, necessity, proportionality, dpo_advice INTO v_d FROM grc.dpias WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_outcome IS NULL OR v_outcome NOT IN ('proceed', 'proceed_with_changes', 'consult_regulator') THEN RAISE EXCEPTION 'Choose the outcome'; END IF;
  IF v_by IS NULL THEN RAISE EXCEPTION 'Choose who signed it off'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'The sign-off date can''t be in the future'; END IF;
  IF btrim(v_d.necessity) = '' OR btrim(v_d.proportionality) = '' THEN
    RAISE EXCEPTION 'Write up necessity and proportionality before you sign off';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM grc.dpia_risks WHERE dpia_id = p_id) THEN RAISE EXCEPTION 'Add at least one risk before you sign off'; END IF;
  IF v_outcome <> 'consult_regulator' AND EXISTS (SELECT 1 FROM grc.dpia_risks WHERE dpia_id = p_id AND residual = 'high') THEN
    RAISE EXCEPTION 'A high residual risk is left, so you must consult the regulator before you start (article 36). Reduce the risk or choose that outcome.';
  END IF;
  IF length(coalesce(p_data->>'outcome_note', '')) > 4000 THEN RAISE EXCEPTION 'The note can be up to 4,000 characters'; END IF;
  v_next := coalesce(v_next, (v_on + interval '12 months')::date);
  IF v_next <= v_on THEN RAISE EXCEPTION 'The next review must be after the sign-off date'; END IF;
  UPDATE grc.dpias SET status = 'signed_off', outcome = v_outcome, signoff_by = v_by, signoff_on = v_on, next_review_on = v_next,
    outcome_note = btrim(coalesce(p_data->>'outcome_note', '')), updated_at = now()
  WHERE id = p_id;
  RETURN v_next;
END;
$$;

-- ============================================================ starter activities
-- Six common activities. A starting point to check with an adviser, not legal advice. Returns how many were added;
-- ones already loaded (same starter key) are skipped. Each links to the matching retention starter row when there is one.
CREATE FUNCTION grc.load_processing_starter(p_tenant UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  WITH base (k, name, purpose, basis, special, cond, subjects, cats, recipients, processors, system_name, security, retention_key, screening) AS (VALUES
    ('payroll', 'Payroll', 'Pay staff, deduct tax and social security, run pensions and benefits, and report to the tax authority.',
      'legal_obligation', true, 'employment', ARRAY['staff'], ARRAY['identity', 'contact', 'financial', 'employment', 'health'],
      'Tax authority, pension provider, bank, auditors', 'Payroll bureau or software provider, if used', 'Payroll',
      'Access limited to payroll staff, multi-factor sign-in, encrypted backups, payslips sent through the staff portal.', 'payroll', ARRAY[]::text[]),
    ('recruitment', 'Recruitment', 'Advertise roles, assess applicants, interview and make offers.',
      'contract', true, 'employment', ARRAY['candidates'], ARRAY['identity', 'contact', 'employment', 'health'],
      'Hiring managers and interview panels, referees', 'Job boards, applicant tracking system', 'Recruitment',
      'Applications visible only to the hiring team, diversity and adjustment answers kept apart from the hiring decision.', 'candidates', ARRAY[]::text[]),
    ('crm', 'Customer CRM', 'Manage customer accounts, orders, invoices, support and service messages.',
      'contract', false, NULL, ARRAY['customers', 'prospects'], ARRAY['identity', 'contact', 'financial', 'communications'],
      'Accountants and auditors, delivery partners', 'CRM, email and hosting providers', 'CRM',
      'Role-based access, multi-factor sign-in, audit log of changes, encrypted in transit and at rest.', 'contracts', ARRAY[]::text[]),
    ('marketing_email', 'Marketing email', 'Send newsletters and offers to people who opted in, and measure opens and clicks.',
      'consent', false, NULL, ARRAY['customers', 'prospects'], ARRAY['identity', 'contact', 'online_identifiers'],
      'None outside the business', 'Email sending service', 'Marketing',
      'Consent recorded with date and source, unsubscribe link in every email, suppression list honoured.', 'marketing_consent', ARRAY[]::text[]),
    ('cctv', 'CCTV', 'Protect people and property and help investigate incidents on the premises.',
      'legitimate_interests', false, NULL, ARRAY['staff', 'customers', 'public'], ARRAY['images'],
      'Police on request, insurers', 'CCTV installer or maintenance contractor', 'CCTV recorder',
      'Signs at entrances, recorder in a locked room, viewing limited to named people, footage overwritten automatically.', 'cctv',
      ARRAY['systematic_monitoring', 'vulnerable_subjects']),
    ('web_analytics', 'Website analytics', 'Understand how visitors use the website so it can be improved.',
      'consent', false, NULL, ARRAY['website_visitors'], ARRAY['online_identifiers', 'location'],
      'None outside the business', 'Analytics provider', 'Website',
      'Analytics cookies only after consent, IP addresses shortened, reports show totals not individuals.', NULL, ARRAY[]::text[])
  )
  INSERT INTO grc.processing_activities (tenant_id, name, purpose, owner_id, role, lawful_basis, special_category, special_condition,
    data_subjects, data_categories, recipients, processors, system_name, security_measures, retention_id, retention_note, dpia_screening,
    dpia_required, status, starter_key, review_on, notes, created_by)
  SELECT p_tenant, b.name, b.purpose, auth.uid(), 'controller', b.basis, b.special, b.cond, b.subjects, b.cats, b.recipients, b.processors,
    b.system_name, b.security,
    (SELECT s.id FROM grc.retention_schedule s WHERE s.tenant_id = p_tenant AND s.starter_key = b.retention_key LIMIT 1),
    CASE WHEN b.retention_key IS NULL THEN 'Set how long analytics data is kept in the provider''s settings.' ELSE '' END,
    b.screening, cardinality(b.screening) >= 2, 'draft', b.k, current_date,
    'Starter entry. Check it with your adviser before you rely on it. This is not legal advice.'
      || CASE WHEN b.k = 'web_analytics' THEN ' Check where your analytics provider stores data and add any transfer outside your country.' ELSE '' END,
    auth.uid()
  FROM base b
  WHERE NOT EXISTS (SELECT 1 FROM grc.processing_activities a WHERE a.tenant_id = p_tenant AND a.starter_key = b.k);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- ============================================================ delete
-- An activity (only when it has no DPIAs) or a DPIA with its risks: managers.
CREATE FUNCTION grc.delete_processing(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_kind = 'activity' THEN
    IF EXISTS (SELECT 1 FROM grc.dpias WHERE activity_id = p_id AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'This activity has a DPIA. Delete the DPIA first, or mark the activity retired to keep the record.';
    END IF;
    DELETE FROM grc.processing_activities WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'dpia' THEN
    DELETE FROM grc.dpias WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION grc.processing_manager(UUID), grc.processing_list(JSONB), grc.processing(UUID),
  grc.save_processing_activity(UUID, UUID, JSONB), grc.review_processing_activity(UUID, UUID), grc.save_dpia(UUID, UUID, JSONB),
  grc.sign_off_dpia(UUID, UUID, JSONB), grc.load_processing_starter(UUID), grc.delete_processing(UUID, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.processing_manager(UUID), grc.processing(UUID),
  grc.save_processing_activity(UUID, UUID, JSONB), grc.review_processing_activity(UUID, UUID), grc.save_dpia(UUID, UUID, JSONB),
  grc.sign_off_dpia(UUID, UUID, JSONB), grc.load_processing_starter(UUID), grc.delete_processing(UUID, TEXT, UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
