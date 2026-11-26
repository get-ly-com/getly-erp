-- 819: Records retention schedule in Governance (/saas/governance/retention)
-- GDPR art. 5(1)(e) storage limitation and ISO 15489: say how long each kind of record is kept, from when, why, and what
-- happens at the end. Then log every disposal run.
-- * Schedule rows: record type, the system or module it lives in, owner, period (number plus months or years), the trigger
--   the period runs from, legal basis, end action (delete, anonymise, archive, review), personal data, legal hold,
--   last reviewed, next review (12 months on by default), notes.
-- * Starter schedule: one click loads common defaults for UK, EU general, US general, UAE or Pakistan. Values are kept
--   conservative and are a starting point to check with an adviser, not legal advice. Rows already loaded are skipped.
-- * Disposal log: record type, what was disposed (description and count), method, date, who did it, who approved it and a
--   certificate or reference. A record type on legal hold can't be disposed of.
-- Gates: owners, admins and anyone the Access Brain gives governance.manage manage everything. Members read the schedule
-- only; the disposal log is hidden from them (row level security and the list RPC).

-- ============================================================ tables
CREATE TABLE grc.retention_schedule (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  record_type TEXT NOT NULL CHECK (length(btrim(record_type)) BETWEEN 1 AND 200),
  category TEXT NOT NULL DEFAULT 'other' CHECK (category IN ('people', 'finance', 'customers', 'legal', 'health_safety', 'security', 'marketing', 'it', 'other')),
  system_name TEXT NOT NULL DEFAULT '' CHECK (length(system_name) <= 200),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  period_value INT NOT NULL CHECK (period_value BETWEEN 0 AND 1200),
  period_unit TEXT NOT NULL DEFAULT 'years' CHECK (period_unit IN ('months', 'years')),
  trigger_event TEXT NOT NULL DEFAULT 'created' CHECK (trigger_event IN ('created', 'year_end', 'contract_end', 'employee_leaves', 'last_contact', 'case_closed')),
  legal_basis TEXT NOT NULL DEFAULT '' CHECK (length(legal_basis) <= 2000),
  end_action TEXT NOT NULL DEFAULT 'delete' CHECK (end_action IN ('delete', 'anonymise', 'archive', 'review')),
  personal_data BOOLEAN NOT NULL DEFAULT true,
  legal_hold BOOLEAN NOT NULL DEFAULT false,
  legal_hold_reason TEXT NOT NULL DEFAULT '' CHECK (length(legal_hold_reason) <= 1000),
  jurisdiction TEXT CHECK (jurisdiction IS NULL OR jurisdiction IN ('uk', 'eu', 'us', 'uae', 'pk')),
  starter_key TEXT CHECK (starter_key IS NULL OR length(starter_key) <= 60),
  last_reviewed_on DATE,
  review_on DATE,
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 4000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX retention_schedule_tenant ON grc.retention_schedule (tenant_id, review_on);
CREATE INDEX retention_schedule_owner ON grc.retention_schedule (owner_id);
CREATE UNIQUE INDEX retention_schedule_starter ON grc.retention_schedule (tenant_id, starter_key) WHERE starter_key IS NOT NULL;

CREATE TABLE grc.retention_disposals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  schedule_id UUID REFERENCES grc.retention_schedule(id) ON DELETE SET NULL,
  record_type TEXT NOT NULL CHECK (length(btrim(record_type)) BETWEEN 1 AND 200),
  description TEXT NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 4000),
  item_count INT CHECK (item_count IS NULL OR item_count BETWEEN 0 AND 1000000000),
  method TEXT NOT NULL DEFAULT 'secure_delete' CHECK (method IN ('secure_delete', 'shredding', 'anonymised', 'archived', 'returned', 'other')),
  disposed_on DATE NOT NULL,
  disposed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  approved_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  certificate_ref TEXT NOT NULL DEFAULT '' CHECK (length(certificate_ref) <= 200),
  notes TEXT NOT NULL DEFAULT '' CHECK (length(notes) <= 4000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX retention_disposals_tenant ON grc.retention_disposals (tenant_id, disposed_on DESC);
CREATE INDEX retention_disposals_schedule ON grc.retention_disposals (schedule_id);
CREATE INDEX retention_disposals_people ON grc.retention_disposals (disposed_by, approved_by);

-- Owners, admins, or anyone the Access Brain allows governance.manage (and never someone it denies)
CREATE FUNCTION grc.retention_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'governance.manage') <> 'deny'
    AND (grc.is_manager(p_tenant) OR access.gate(p_tenant, 'governance.manage') = 'allow');
$$;

-- ============================================================ row level security
ALTER TABLE grc.retention_schedule ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.retention_schedule FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
ALTER TABLE grc.retention_disposals ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON grc.retention_disposals FOR SELECT TO authenticated USING (grc.retention_manager(tenant_id));
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['retention_schedule', 'retention_disposals'] LOOP
    EXECUTE format('REVOKE ALL ON grc.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON grc.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;

-- ============================================================ list
CREATE FUNCTION grc.retention(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
BEGIN
  PERFORM grc.must_read(p_tenant);
  v_mgr := grc.retention_manager(p_tenant);
  RETURN json_build_object(
    'schedule', coalesce((
      SELECT json_agg(json_build_object(
        'id', s.id, 'record_type', s.record_type, 'category', s.category, 'system_name', s.system_name,
        'owner_id', s.owner_id, 'owner', grc.person_name(s.owner_id), 'period_value', s.period_value, 'period_unit', s.period_unit,
        'trigger_event', s.trigger_event, 'legal_basis', s.legal_basis, 'end_action', s.end_action, 'personal_data', s.personal_data,
        'legal_hold', s.legal_hold, 'legal_hold_reason', s.legal_hold_reason, 'jurisdiction', s.jurisdiction, 'starter_key', s.starter_key,
        'last_reviewed_on', s.last_reviewed_on, 'review_on', s.review_on, 'notes', s.notes, 'updated_at', s.updated_at,
        'disposals', CASE WHEN v_mgr THEN (SELECT count(*) FROM grc.retention_disposals d WHERE d.schedule_id = s.id) END,
        'last_disposed_on', CASE WHEN v_mgr THEN (SELECT max(d.disposed_on) FROM grc.retention_disposals d WHERE d.schedule_id = s.id) END)
        ORDER BY s.category, lower(s.record_type))
      FROM grc.retention_schedule s WHERE s.tenant_id = p_tenant), '[]'::json),
    'disposals', CASE WHEN v_mgr THEN coalesce((
      SELECT json_agg(json_build_object(
        'id', d.id, 'schedule_id', d.schedule_id, 'record_type', d.record_type, 'description', d.description,
        'item_count', d.item_count, 'method', d.method, 'disposed_on', d.disposed_on,
        'disposed_by_id', d.disposed_by, 'disposed_by', grc.person_name(d.disposed_by),
        'approved_by_id', d.approved_by, 'approved_by', grc.person_name(d.approved_by),
        'certificate_ref', d.certificate_ref, 'notes', d.notes, 'updated_at', d.updated_at)
        ORDER BY d.disposed_on DESC, d.created_at DESC)
      FROM grc.retention_disposals d WHERE d.tenant_id = p_tenant), '[]'::json) ELSE '[]'::json END,
    'stats', json_build_object(
      'record_types', (SELECT count(DISTINCT lower(btrim(s.record_type))) FROM grc.retention_schedule s WHERE s.tenant_id = p_tenant),
      'review_due', (SELECT count(*) FROM grc.retention_schedule s WHERE s.tenant_id = p_tenant AND (s.review_on IS NULL OR s.review_on <= current_date)),
      'legal_hold', (SELECT count(*) FROM grc.retention_schedule s WHERE s.tenant_id = p_tenant AND s.legal_hold),
      'disposals_12m', CASE WHEN v_mgr THEN (SELECT count(*) FROM grc.retention_disposals d WHERE d.tenant_id = p_tenant
        AND d.disposed_on > (current_date - interval '12 months')::date) END),
    'people', grc.people(p_tenant),
    'can_manage', v_mgr);
END;
$$;

-- ============================================================ schedule rows
CREATE FUNCTION grc.save_retention_rule(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_type TEXT := btrim(coalesce(p_data->>'record_type', ''));
  v_cat TEXT := coalesce(nullif(p_data->>'category', ''), 'other');
  v_unit TEXT := coalesce(nullif(p_data->>'period_unit', ''), 'years');
  v_trigger TEXT := coalesce(nullif(p_data->>'trigger_event', ''), 'created');
  v_action TEXT := coalesce(nullif(p_data->>'end_action', ''), 'delete');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_reviewed DATE := grc.date_or_null(p_data->>'last_reviewed_on');
  v_review DATE := grc.date_or_null(p_data->>'review_on');
  v_hold BOOLEAN := coalesce(p_data->>'legal_hold', 'false') = 'true';
  v_value INT;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_type) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Name the record type, in up to 200 characters'; END IF;
  IF v_cat NOT IN ('people', 'finance', 'customers', 'legal', 'health_safety', 'security', 'marketing', 'it', 'other') THEN RAISE EXCEPTION 'Choose an area'; END IF;
  IF v_unit NOT IN ('months', 'years') THEN RAISE EXCEPTION 'Choose months or years'; END IF;
  IF v_trigger NOT IN ('created', 'year_end', 'contract_end', 'employee_leaves', 'last_contact', 'case_closed') THEN RAISE EXCEPTION 'Choose when the period starts'; END IF;
  IF v_action NOT IN ('delete', 'anonymise', 'archive', 'review') THEN RAISE EXCEPTION 'Choose what happens at the end'; END IF;
  BEGIN
    v_value := nullif(btrim(coalesce(p_data->>'period_value', '')), '')::int;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the period as a whole number, for example 6';
  END;
  IF v_value IS NULL THEN RAISE EXCEPTION 'Say how long to keep it'; END IF;
  IF v_value < 0 OR (v_unit = 'years' AND v_value > 100) OR (v_unit = 'months' AND v_value > 1200) THEN
    RAISE EXCEPTION 'Keep it for 0 to 100 years';
  END IF;
  IF length(coalesce(p_data->>'system_name', '')) > 200 THEN RAISE EXCEPTION 'The system name can be up to 200 characters'; END IF;
  IF length(coalesce(p_data->>'legal_basis', '')) > 2000 THEN RAISE EXCEPTION 'The reason can be up to 2,000 characters'; END IF;
  IF length(coalesce(p_data->>'notes', '')) > 4000 THEN RAISE EXCEPTION 'Notes can be up to 4,000 characters'; END IF;
  IF length(coalesce(p_data->>'legal_hold_reason', '')) > 1000 THEN RAISE EXCEPTION 'The hold reason can be up to 1,000 characters'; END IF;
  IF v_hold AND btrim(coalesce(p_data->>'legal_hold_reason', '')) = '' THEN RAISE EXCEPTION 'Say why the records are on legal hold'; END IF;
  IF v_reviewed > current_date THEN RAISE EXCEPTION 'Last reviewed can''t be in the future'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.retention_schedule (tenant_id, record_type, category, system_name, owner_id, period_value, period_unit, trigger_event,
      legal_basis, end_action, personal_data, legal_hold, legal_hold_reason, last_reviewed_on, review_on, notes, created_by)
    VALUES (p_tenant, v_type, v_cat, btrim(coalesce(p_data->>'system_name', '')), coalesce(v_owner, auth.uid()), v_value, v_unit, v_trigger,
      btrim(coalesce(p_data->>'legal_basis', '')), v_action, coalesce(p_data->>'personal_data', 'true') = 'true', v_hold,
      CASE WHEN v_hold THEN btrim(coalesce(p_data->>'legal_hold_reason', '')) ELSE '' END,
      v_reviewed, coalesce(v_review, (coalesce(v_reviewed, current_date) + interval '12 months')::date),
      coalesce(p_data->>'notes', ''), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.retention_schedule SET record_type = v_type, category = v_cat, system_name = btrim(coalesce(p_data->>'system_name', '')),
      owner_id = v_owner, period_value = v_value, period_unit = v_unit, trigger_event = v_trigger,
      legal_basis = btrim(coalesce(p_data->>'legal_basis', '')), end_action = v_action,
      personal_data = coalesce(p_data->>'personal_data', 'true') = 'true', legal_hold = v_hold,
      legal_hold_reason = CASE WHEN v_hold THEN btrim(coalesce(p_data->>'legal_hold_reason', '')) ELSE '' END,
      last_reviewed_on = v_reviewed, review_on = coalesce(v_review, (coalesce(v_reviewed, current_date) + interval '12 months')::date),
      notes = coalesce(p_data->>'notes', ''), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- Marks the row reviewed today and sets the next review 12 months out
CREATE FUNCTION grc.review_retention_rule(p_tenant UUID, p_id UUID)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_next DATE := (current_date + interval '12 months')::date;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE grc.retention_schedule SET last_reviewed_on = current_date, review_on = v_next, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v_next;
END;
$$;

-- ============================================================ starter schedule
-- Conservative common defaults per jurisdiction. A starting point to check with an adviser, not legal advice.
-- Returns how many rows were added; record types already loaded (same starter key) are skipped.
CREATE FUNCTION grc.load_retention_starter(p_tenant UUID, p_jurisdiction TEXT)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_jurisdiction IS NULL OR p_jurisdiction NOT IN ('uk', 'eu', 'us', 'uae', 'pk') THEN RAISE EXCEPTION 'Choose a jurisdiction'; END IF;
  WITH base (k, record_type, category, system_name, trigger_event, end_action, personal) AS (VALUES
    ('payroll', 'Payroll and tax records', 'finance', 'Payroll', 'year_end', 'delete', true),
    ('employee_files', 'Employee files after leaving', 'people', 'HR employees', 'employee_leaves', 'delete', true),
    ('right_to_work', 'Right to work and ID checks', 'people', 'HR employees', 'employee_leaves', 'delete', true),
    ('candidates', 'Unsuccessful candidates'' CVs and interview notes', 'people', 'Recruitment', 'case_closed', 'delete', true),
    ('invoices', 'Customer invoices and accounting records', 'finance', 'Accounting', 'year_end', 'delete', true),
    ('contracts', 'Contracts with customers and suppliers', 'legal', 'Documents', 'contract_end', 'review', true),
    ('cctv', 'CCTV footage', 'security', 'CCTV recorder', 'created', 'delete', true),
    ('accident_book', 'Accident book and injury reports', 'health_safety', 'Health and safety', 'created', 'archive', true),
    ('marketing_consent', 'Marketing consent records', 'marketing', 'Marketing', 'last_contact', 'anonymise', true),
    ('emails', 'Business emails', 'it', 'Email', 'created', 'review', true)
  ), vals (k, j, v, u, basis) AS (VALUES
    -- United Kingdom
    ('payroll', 'uk', 6, 'years', 'HMRC asks for at least 3 years after the tax year; 6 years covers claims under the Limitation Act 1980.'),
    ('employee_files', 'uk', 6, 'years', 'Limitation Act 1980: contract claims can be brought for 6 years.'),
    ('right_to_work', 'uk', 2, 'years', 'Home Office: keep copies during employment and for 2 years after it ends.'),
    ('candidates', 'uk', 6, 'months', 'Equality Act 2010 claims window plus a margin, in line with ICO guidance.'),
    ('invoices', 'uk', 6, 'years', 'Companies Act 2006 and HMRC VAT rules: 6 years after the end of the financial year.'),
    ('contracts', 'uk', 6, 'years', 'Limitation Act 1980: 6 years after the contract ends, 12 years for contracts signed as deeds.'),
    ('cctv', 'uk', 1, 'months', 'UK GDPR storage limitation and ICO guidance: keep only as long as needed, often about 30 days.'),
    ('accident_book', 'uk', 3, 'years', 'RIDDOR 2013: at least 3 years from the date of the entry. Keep longer for injuries to children.'),
    ('marketing_consent', 'uk', 2, 'years', 'UK GDPR and PECR: keep proof of consent while you rely on it; refresh it about every 2 years.'),
    ('emails', 'uk', 2, 'years', 'No fixed rule. Move emails that are business records to the right place first.'),
    -- EU general
    ('payroll', 'eu', 10, 'years', 'Tax and social security rules differ by country, often 5 to 10 years. Check your member state.'),
    ('employee_files', 'eu', 5, 'years', 'Limitation periods for employment claims differ by country, often 3 to 5 years.'),
    ('right_to_work', 'eu', 2, 'years', 'Keep work permit checks for the employment and a short period after. Check local rules.'),
    ('candidates', 'eu', 6, 'months', 'GDPR storage limitation: regulators usually accept up to 6 months, longer only with consent.'),
    ('invoices', 'eu', 10, 'years', 'VAT and commercial codes differ by country, commonly up to 10 years.'),
    ('contracts', 'eu', 10, 'years', 'Civil limitation periods differ by country, up to 10 years in many.'),
    ('cctv', 'eu', 1, 'months', 'GDPR storage limitation: many regulators expect a few days, rarely more than a month.'),
    ('accident_book', 'eu', 5, 'years', 'Health and safety record rules differ by country, commonly 5 years or more.'),
    ('marketing_consent', 'eu', 2, 'years', 'GDPR and ePrivacy: keep proof of consent while you rely on it, then a short period after.'),
    ('emails', 'eu', 2, 'years', 'No fixed rule. Keep only what is still needed.'),
    -- US general
    ('payroll', 'us', 4, 'years', 'IRS employment tax records: at least 4 years. FLSA payroll records: 3 years.'),
    ('employee_files', 'us', 7, 'years', 'EEOC asks for 1 year after leaving; many states and claims run longer, so 7 years is common.'),
    ('right_to_work', 'us', 3, 'years', 'Form I-9: 3 years after hire or 1 year after leaving, whichever is later.'),
    ('candidates', 'us', 2, 'years', 'EEOC: 1 year from the hiring decision, 2 years for federal contractors.'),
    ('invoices', 'us', 7, 'years', 'IRS: 3 to 7 years depending on the case; 7 years covers most.'),
    ('contracts', 'us', 7, 'years', 'State limitation periods for written contracts are commonly 4 to 10 years.'),
    ('cctv', 'us', 1, 'months', 'No general federal rule. Keep only as long as needed unless an incident is under review.'),
    ('accident_book', 'us', 5, 'years', 'OSHA injury and illness logs: 5 years after the end of the calendar year.'),
    ('marketing_consent', 'us', 5, 'years', 'TCPA claims can be brought for 4 years, so keep proof of consent for at least that long.'),
    ('emails', 'us', 3, 'years', 'No fixed rule. Keep business records under the right category.'),
    -- United Arab Emirates
    ('payroll', 'uae', 7, 'years', 'Corporate Tax: keep records for 7 years after the tax period.'),
    ('employee_files', 'uae', 2, 'years', 'Labour law: keep the employee file for at least 2 years after the end of service.'),
    ('right_to_work', 'uae', 2, 'years', 'Keep visa and work permit copies with the employee file.'),
    ('candidates', 'uae', 6, 'months', 'PDPL storage limitation: keep only as long as needed.'),
    ('invoices', 'uae', 7, 'years', 'VAT asks for 5 years and Corporate Tax for 7; 7 years covers both.'),
    ('contracts', 'uae', 10, 'years', 'Commercial claims limitation is commonly 10 years.'),
    ('cctv', 'uae', 3, 'months', 'Emirate security rules often require at least 31 to 90 days. Check your emirate.'),
    ('accident_book', 'uae', 5, 'years', 'Keep injury records for claims and inspections.'),
    ('marketing_consent', 'uae', 2, 'years', 'PDPL: keep proof of consent while you rely on it.'),
    ('emails', 'uae', 2, 'years', 'No fixed rule. Keep only what is still needed.'),
    -- Pakistan
    ('payroll', 'pk', 6, 'years', 'Income Tax Ordinance 2001: 6 years after the end of the tax year.'),
    ('employee_files', 'pk', 6, 'years', 'Keep for claims and tax checks; 6 years matches tax record rules.'),
    ('right_to_work', 'pk', 2, 'years', 'Keep CNIC and work permit copies with the employee file.'),
    ('candidates', 'pk', 6, 'months', 'Keep only as long as needed.'),
    ('invoices', 'pk', 10, 'years', 'Companies Act 2017: books of account for 10 years; sales tax records 6 years.'),
    ('contracts', 'pk', 6, 'years', 'Limitation Act 1908 periods are commonly 3 to 6 years.'),
    ('cctv', 'pk', 1, 'months', 'Keep only as long as needed unless an incident is under review.'),
    ('accident_book', 'pk', 5, 'years', 'Keep injury records for claims and labour inspections.'),
    ('marketing_consent', 'pk', 2, 'years', 'Keep proof of consent while you rely on it.'),
    ('emails', 'pk', 2, 'years', 'No fixed rule. Keep only what is still needed.')
  )
  INSERT INTO grc.retention_schedule (tenant_id, record_type, category, system_name, owner_id, period_value, period_unit, trigger_event,
    legal_basis, end_action, personal_data, jurisdiction, starter_key, review_on, notes, created_by)
  SELECT p_tenant, b.record_type, b.category, b.system_name, auth.uid(), v.v, v.u, b.trigger_event, v.basis, b.end_action, b.personal,
    p_jurisdiction, b.k, current_date, 'Starter value. Check it with your adviser before you rely on it.', auth.uid()
  FROM base b JOIN vals v ON v.k = b.k AND v.j = p_jurisdiction
  WHERE NOT EXISTS (SELECT 1 FROM grc.retention_schedule s WHERE s.tenant_id = p_tenant AND s.starter_key = b.k);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- ============================================================ disposal log
CREATE FUNCTION grc.save_retention_disposal(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_schedule UUID := grc.uuid_or_null(p_data->>'schedule_id');
  v_type TEXT := btrim(coalesce(p_data->>'record_type', ''));
  v_desc TEXT := btrim(coalesce(p_data->>'description', ''));
  v_method TEXT := coalesce(nullif(p_data->>'method', ''), 'secure_delete');
  v_on DATE := coalesce(grc.date_or_null(p_data->>'disposed_on'), current_date);
  v_by UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'disposed_by'));
  v_approver UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'approved_by'));
  v_rule RECORD;
  v_count INT;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_schedule IS NOT NULL THEN
    SELECT record_type, legal_hold INTO v_rule FROM grc.retention_schedule WHERE id = v_schedule AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose a record type from your schedule'; END IF;
    IF v_rule.legal_hold THEN RAISE EXCEPTION 'These records are on legal hold. Lift the hold before you dispose of them.'; END IF;
    IF v_type = '' THEN v_type := v_rule.record_type; END IF;
  END IF;
  IF length(v_type) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Say which record type was disposed of'; END IF;
  IF length(v_desc) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Describe what was disposed of'; END IF;
  IF v_method NOT IN ('secure_delete', 'shredding', 'anonymised', 'archived', 'returned', 'other') THEN RAISE EXCEPTION 'Choose a method'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'The disposal date can''t be in the future'; END IF;
  BEGIN
    v_count := nullif(btrim(coalesce(p_data->>'item_count', '')), '')::int;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Enter the count as a whole number';
  END;
  IF v_count < 0 THEN RAISE EXCEPTION 'The count can''t be below zero'; END IF;
  IF length(coalesce(p_data->>'certificate_ref', '')) > 200 THEN RAISE EXCEPTION 'The reference can be up to 200 characters'; END IF;
  IF length(coalesce(p_data->>'notes', '')) > 4000 THEN RAISE EXCEPTION 'Notes can be up to 4,000 characters'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO grc.retention_disposals (tenant_id, schedule_id, record_type, description, item_count, method, disposed_on, disposed_by,
      approved_by, certificate_ref, notes, created_by)
    VALUES (p_tenant, v_schedule, v_type, v_desc, v_count, v_method, v_on, coalesce(v_by, auth.uid()), v_approver,
      btrim(coalesce(p_data->>'certificate_ref', '')), coalesce(p_data->>'notes', ''), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.retention_disposals SET schedule_id = v_schedule, record_type = v_type, description = v_desc, item_count = v_count,
      method = v_method, disposed_on = v_on, disposed_by = v_by, approved_by = v_approver,
      certificate_ref = btrim(coalesce(p_data->>'certificate_ref', '')), notes = coalesce(p_data->>'notes', ''), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ delete
-- A schedule row (its disposals stay in the log, unlinked) or a disposal entry: managers.
CREATE FUNCTION grc.delete_retention(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_kind = 'rule' THEN
    DELETE FROM grc.retention_schedule WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'disposal' THEN
    DELETE FROM grc.retention_disposals WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION grc.retention_manager(UUID), grc.retention(UUID), grc.save_retention_rule(UUID, UUID, JSONB),
  grc.review_retention_rule(UUID, UUID), grc.load_retention_starter(UUID, TEXT), grc.save_retention_disposal(UUID, UUID, JSONB),
  grc.delete_retention(UUID, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.retention_manager(UUID), grc.retention(UUID), grc.save_retention_rule(UUID, UUID, JSONB),
  grc.review_retention_rule(UUID, UUID), grc.load_retention_starter(UUID, TEXT), grc.save_retention_disposal(UUID, UUID, JSONB),
  grc.delete_retention(UUID, TEXT, UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
