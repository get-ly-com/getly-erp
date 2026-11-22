-- 836: Staff documents and right to work in HR (/saas/hr/documents). (Assigned 821, which was already taken by
-- supabase-migration-821-role-tests-new-screens.sql, so this uses the next free number above 834 (835 went to the processing register).)
-- One row per identity or work document an employee holds: passport, national ID or Emirates ID, visa or residence
-- permit, work permit or labour card, a right-to-work check (UK share code), driving licence, professional licence,
-- employment contract or other. Each has a number (kept in full, shown masked except the last 4 characters; only HR
-- managers can reveal it), issuing country, issued and expiry dates, an optional file, who verified it, when and how
-- (original seen, online check, employer checking service), a follow-up check date (a UK time-limited right to work
-- needs a re-check before it ends) and notes.
-- Files reuse the private hr-documents bucket and its tenant/employee/ folder rule (see the employee profile's
-- Documents tab), in a staff-documents subfolder: <tenant>/<employee>/staff-documents/<uuid>-<file>. Read access to
-- files is the existing rule (HR managers, or the person themself). This adds an upload and delete rule for the
-- subfolder so a member can add their own document for HR to verify.
-- Who sees what: HR managers (owners, admins, or anyone Access lets manage HR) see every document. Everyone else sees
-- only their own, and can upload new ones, which wait for HR to verify. Tables are read only through these functions;
-- RLS is on and the tables are not granted to anyone.
-- Alerts: a daily job sends bell notifications to owners and admins 90, 30 and 7 days before a current document
-- expires, on expiry, and when a follow-up check is due. Each workspace can switch them off.

CREATE TABLE IF NOT EXISTS hr.staff_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  doc_type text NOT NULL CHECK (doc_type IN ('passport', 'national_id', 'visa', 'work_permit', 'right_to_work',
    'driving_licence', 'professional_licence', 'contract', 'other')),
  title text CHECK (title IS NULL OR length(title) <= 200),
  doc_number text CHECK (doc_number IS NULL OR length(doc_number) BETWEEN 1 AND 100),
  issuing_country text CHECK (issuing_country IS NULL OR length(issuing_country) <= 80),
  issued_on date,
  expires_on date,
  storage_path text CHECK (storage_path IS NULL OR length(storage_path) <= 400),
  file_name text CHECK (file_name IS NULL OR length(file_name) <= 200),
  size_bytes bigint CHECK (size_bytes IS NULL OR size_bytes BETWEEN 1 AND 5242880),
  mime_type text CHECK (mime_type IS NULL OR length(mime_type) <= 120),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'verified', 'rejected')),
  verified_by uuid,
  verified_on date,
  verification_method text CHECK (verification_method IS NULL OR verification_method IN ('original_seen', 'online_check', 'employer_checking_service')),
  follow_up_on date,
  notes text CHECK (notes IS NULL OR length(notes) <= 4000),
  self_uploaded boolean NOT NULL DEFAULT false,
  uploaded_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (expires_on IS NULL OR issued_on IS NULL OR expires_on >= issued_on),
  CHECK (status <> 'verified' OR (verified_on IS NOT NULL AND verification_method IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS staff_documents_tenant_idx ON hr.staff_documents (tenant_id, expires_on);
CREATE INDEX IF NOT EXISTS staff_documents_employee_idx ON hr.staff_documents (employee_id, doc_type);
CREATE UNIQUE INDEX IF NOT EXISTS staff_documents_path_idx ON hr.staff_documents (storage_path) WHERE storage_path IS NOT NULL;

CREATE TABLE IF NOT EXISTS hr.staff_document_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  expiry_alerts boolean NOT NULL DEFAULT true,
  updated_by uuid DEFAULT auth.uid(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE hr.staff_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.staff_document_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.staff_documents, hr.staff_document_settings FROM anon, authenticated;

-- Helpers ------------------------------------------------------------------------------------------------------------

-- HR managers: owners, admins, or anyone Access lets manage HR
CREATE OR REPLACE FUNCTION hr.staff_doc_admin(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT hr.is_manager(p_tenant)
    OR (access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow');
$$;

-- The caller's employee record in this workspace (only when they are a member)
CREATE OR REPLACE FUNCTION hr.staff_doc_me(p_tenant uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.id FROM hr.employees e
  JOIN public.tenant_members tm ON tm.tenant_id = e.tenant_id AND tm.user_id = e.user_id
  WHERE e.tenant_id = p_tenant AND e.user_id = auth.uid() ORDER BY e.end_date NULLS FIRST LIMIT 1;
$$;

-- A number shown with everything but the last 4 characters hidden (spaces are ignored, so "W12 345 678" shows 5678)
CREATE OR REPLACE FUNCTION hr.staff_doc_mask(p_number text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN n IS NULL THEN NULL
    WHEN length(n) <= 4 THEN repeat('•', length(n))
    ELSE repeat('•', least(length(n) - 4, 8)) || right(n, 4) END
  FROM (SELECT regexp_replace(p_number, '\s', '', 'g') AS n) s;
$$;

CREATE OR REPLACE FUNCTION hr.staff_doc_type_word(p_type text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_type WHEN 'passport' THEN 'Passport' WHEN 'national_id' THEN 'National ID' WHEN 'visa' THEN 'Visa or residence permit'
    WHEN 'work_permit' THEN 'Work permit' WHEN 'right_to_work' THEN 'Right-to-work check' WHEN 'driving_licence' THEN 'Driving licence'
    WHEN 'professional_licence' THEN 'Professional licence' WHEN 'contract' THEN 'Employment contract' ELSE 'Document' END;
$$;

-- Current: not rejected, and not replaced by a later document of the same kind for the same person. Professional
-- licences and other documents can be several different things, so they are never treated as replaced.
CREATE OR REPLACE FUNCTION hr.staff_doc_current(d hr.staff_documents)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT d.status <> 'rejected' AND (d.doc_type IN ('professional_licence', 'other') OR d.expires_on IS NULL OR NOT EXISTS (
    SELECT 1 FROM hr.staff_documents o WHERE o.tenant_id = d.tenant_id AND o.employee_id = d.employee_id AND o.doc_type = d.doc_type
      AND o.id <> d.id AND o.status <> 'rejected' AND (o.expires_on IS NULL OR o.expires_on > d.expires_on)));
$$;

-- Counts as right-to-work evidence on file
CREATE OR REPLACE FUNCTION hr.staff_doc_has_rtw(p_employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM hr.staff_documents d WHERE d.employee_id = p_employee
    AND d.doc_type IN ('right_to_work', 'visa', 'work_permit') AND d.status <> 'rejected');
$$;

-- One document as JSON. The number is always masked here; HR managers reveal it with staff_document_reveal.
CREATE OR REPLACE FUNCTION hr.staff_doc_json(d hr.staff_documents, p_admin boolean, p_me uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH e AS (SELECT * FROM hr.employees WHERE id = d.employee_id), x AS (SELECT hr.staff_doc_current(d) AS cur)
  SELECT jsonb_build_object(
    'id', d.id, 'employee_id', d.employee_id, 'employee', hr.person_name(d.employee_id), 'job_title', e.job_title,
    'employee_left', e.end_date IS NOT NULL AND e.end_date < current_date, 'is_mine', d.employee_id = p_me,
    'doc_type', d.doc_type, 'title', d.title, 'number_masked', hr.staff_doc_mask(d.doc_number), 'has_number', d.doc_number IS NOT NULL,
    'issuing_country', d.issuing_country, 'issued_on', d.issued_on, 'expires_on', d.expires_on,
    'days_left', CASE WHEN d.expires_on IS NOT NULL THEN d.expires_on - current_date END,
    'expiry_state', CASE WHEN d.expires_on IS NULL THEN NULL WHEN d.expires_on < current_date THEN 'expired'
      WHEN d.expires_on - current_date <= 30 THEN 'soon' WHEN d.expires_on - current_date <= 90 THEN 'due' ELSE 'ok' END,
    'current', x.cur,
    'storage_path', d.storage_path, 'file_name', d.file_name, 'size_bytes', d.size_bytes, 'mime_type', d.mime_type,
    'status', d.status, 'verified_by', hr.member_name(d.verified_by), 'verified_on', d.verified_on, 'verification_method', d.verification_method,
    'follow_up_on', d.follow_up_on, 'follow_up_due', d.follow_up_on IS NOT NULL AND x.cur AND d.follow_up_on <= current_date + 30,
    'notes', d.notes, 'self_uploaded', d.self_uploaded, 'uploaded_by', hr.member_name(d.uploaded_by),
    'created_at', d.created_at, 'updated_at', d.updated_at,
    'can_edit', p_admin OR (d.employee_id = p_me AND d.status = 'pending'),
    'can_delete', p_admin OR (d.employee_id = p_me AND d.status = 'pending'))
  FROM x LEFT JOIN e ON true;
$$;

-- Read --------------------------------------------------------------------------------------------------------------

-- The page: the caller's view, the documents they may see, and for HR the stats, people list and settings
CREATE OR REPLACE FUNCTION hr.staff_documents_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean; v_me uuid; v_docs jsonb; v_stats jsonb := NULL; v_people jsonb := '[]'::jsonb; v_alerts boolean;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_admin := hr.staff_doc_admin(p_tenant);
  v_me := hr.staff_doc_me(p_tenant);
  SELECT coalesce(jsonb_agg(hr.staff_doc_json(d, v_admin, v_me) ORDER BY d.expires_on NULLS LAST, d.created_at DESC), '[]'::jsonb) INTO v_docs
    FROM hr.staff_documents d WHERE d.tenant_id = p_tenant AND (v_admin OR (v_me IS NOT NULL AND d.employee_id = v_me));
  IF v_admin THEN
    SELECT jsonb_build_object(
      'expiring_90', count(*) FILTER (WHERE d.expires_on BETWEEN current_date AND current_date + 90),
      'expiring_30', count(*) FILTER (WHERE d.expires_on BETWEEN current_date AND current_date + 30),
      'expired', count(*) FILTER (WHERE d.expires_on < current_date),
      'checks_due', count(*) FILTER (WHERE d.follow_up_on <= current_date + 30),
      'checks_overdue', count(*) FILTER (WHERE d.follow_up_on < current_date),
      'pending', count(*) FILTER (WHERE d.status = 'pending')) INTO v_stats
    FROM hr.staff_documents d JOIN hr.employees e ON e.id = d.employee_id
    WHERE d.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date) AND hr.staff_doc_current(d);
    v_stats := v_stats || jsonb_build_object('missing_rtw', (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant
      AND (e.end_date IS NULL OR e.end_date >= current_date) AND NOT hr.staff_doc_has_rtw(e.id)));
    SELECT coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id), 'job_title', e.job_title,
        'employee_number', e.employee_number, 'is_me', e.id = v_me, 'active', e.end_date IS NULL OR e.end_date >= current_date,
        'has_rtw', hr.staff_doc_has_rtw(e.id))
      ORDER BY (e.end_date IS NOT NULL AND e.end_date < current_date), e.first_name, e.last_name), '[]'::jsonb) INTO v_people
      FROM hr.employees e WHERE e.tenant_id = p_tenant;
    SELECT s.expiry_alerts INTO v_alerts FROM hr.staff_document_settings s WHERE s.tenant_id = p_tenant;
  END IF;
  RETURN jsonb_build_object(
    'role', CASE WHEN v_admin THEN 'admin' ELSE 'staff' END, 'me', v_me, 'today', current_date,
    'documents', v_docs, 'stats', v_stats, 'people', v_people,
    'settings', CASE WHEN v_admin THEN jsonb_build_object('expiry_alerts', coalesce(v_alerts, true)) END);
END $$;

-- The full number of one document (HR managers only)
CREATE OR REPLACE FUNCTION hr.staff_document_reveal(p_tenant uuid, p_id uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_number text; v_found boolean;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  PERFORM access.check(p_tenant, true, hr.staff_doc_admin(p_tenant), 'Only HR managers and admins can see the full number');
  SELECT true, doc_number INTO v_found, v_number FROM hr.staff_documents WHERE id = p_id AND tenant_id = p_tenant;
  IF v_found IS NULL THEN RAISE EXCEPTION 'That document was not found'; END IF;
  RETURN v_number;
END $$;

-- Write -------------------------------------------------------------------------------------------------------------

-- Add or change a document. HR managers can do anything. Anyone else can add their own (it waits for HR to verify)
-- and change or delete it until HR has looked at it. doc_number is only changed when the key is sent.
CREATE OR REPLACE FUNCTION hr.staff_document_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d hr.staff_documents; v_admin boolean; v_me uuid; v_id uuid := p_id;
  v_emp uuid := nullif(p_data->>'employee_id', '')::uuid;
  v_type text := coalesce(nullif(p_data->>'doc_type', ''), 'other');
  v_title text := nullif(btrim(coalesce(p_data->>'title', '')), '');
  v_number text := nullif(regexp_replace(btrim(coalesce(p_data->>'doc_number', '')), '\s+', ' ', 'g'), '');
  v_country text := nullif(btrim(coalesce(p_data->>'issuing_country', '')), '');
  v_issued date := nullif(p_data->>'issued_on', '')::date;
  v_expires date := nullif(p_data->>'expires_on', '')::date;
  v_path text := nullif(p_data->>'storage_path', '');
  v_status text := coalesce(nullif(p_data->>'status', ''), 'pending');
  v_vby uuid := nullif(p_data->>'verified_by', '')::uuid;
  v_von date := nullif(p_data->>'verified_on', '')::date;
  v_method text := nullif(p_data->>'verification_method', '');
  v_follow date := nullif(p_data->>'follow_up_on', '')::date;
  v_notes text := nullif(btrim(coalesce(p_data->>'notes', '')), '');
  v_warn text[] := '{}';
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_admin := hr.staff_doc_admin(p_tenant);
  v_me := hr.staff_doc_me(p_tenant);
  IF v_id IS NOT NULL THEN
    SELECT * INTO d FROM hr.staff_documents WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF d.id IS NULL OR NOT (v_admin OR d.employee_id = v_me) THEN RAISE EXCEPTION 'That document was not found'; END IF;
    v_emp := d.employee_id;
    IF NOT p_data ? 'doc_number' THEN v_number := d.doc_number; END IF;
    IF NOT p_data ? 'storage_path' THEN v_path := d.storage_path; END IF;
  END IF;

  IF v_admin THEN
    PERFORM access.check(p_tenant, true, true, 'Only HR managers and admins can change staff documents');
  ELSE
    PERFORM access.check(p_tenant, false, v_me IS NOT NULL, 'You need an employee record in HR to add your documents. Ask HR to add you.');
    IF v_emp IS NULL THEN v_emp := v_me; END IF;
    IF v_emp IS DISTINCT FROM v_me THEN RAISE EXCEPTION 'You can only add your own documents'; END IF;
    IF d.id IS NOT NULL AND d.status <> 'pending' THEN RAISE EXCEPTION 'HR has already checked this document, so only HR can change it'; END IF;
    -- Members never verify: their document waits for HR
    v_status := 'pending'; v_vby := NULL; v_von := NULL; v_method := NULL;
    v_follow := CASE WHEN d.id IS NOT NULL THEN d.follow_up_on END;
    IF v_path IS NULL THEN RAISE EXCEPTION 'Attach a photo or scan of the document so HR can check it'; END IF;
  END IF;

  IF v_emp IS NULL OR NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the employee';
  END IF;
  IF v_type NOT IN ('passport', 'national_id', 'visa', 'work_permit', 'right_to_work', 'driving_licence', 'professional_licence', 'contract', 'other') THEN
    RAISE EXCEPTION 'Choose a document type';
  END IF;
  IF v_type = 'other' AND v_title IS NULL THEN RAISE EXCEPTION 'Give the document a name'; END IF;
  IF length(coalesce(v_title, '')) > 200 THEN RAISE EXCEPTION 'Keep the name under 200 characters'; END IF;
  IF length(coalesce(v_number, '')) > 100 THEN RAISE EXCEPTION 'The document number is too long'; END IF;
  IF length(coalesce(v_country, '')) > 80 THEN RAISE EXCEPTION 'The issuing country is too long'; END IF;
  IF length(coalesce(v_notes, '')) > 4000 THEN RAISE EXCEPTION 'Keep notes under 4000 characters'; END IF;
  IF v_expires IS NOT NULL AND v_issued IS NOT NULL AND v_expires < v_issued THEN RAISE EXCEPTION 'The expiry date is before the issue date'; END IF;
  IF v_issued IS NOT NULL AND v_issued > current_date THEN RAISE EXCEPTION 'The issue date is in the future'; END IF;
  IF v_path IS NOT NULL AND (v_path NOT LIKE p_tenant::text || '/' || v_emp::text || '/staff-documents/%' OR v_path LIKE '%..%') THEN
    RAISE EXCEPTION 'That file does not belong to this employee';
  END IF;
  IF v_status NOT IN ('pending', 'verified', 'rejected') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF v_method IS NOT NULL AND v_method NOT IN ('original_seen', 'online_check', 'employer_checking_service') THEN
    RAISE EXCEPTION 'Choose how it was checked';
  END IF;
  IF v_status = 'verified' THEN
    v_von := coalesce(v_von, current_date);
    v_vby := coalesce(v_vby, CASE WHEN d.status = 'verified' THEN d.verified_by END, auth.uid());
    IF v_method IS NULL THEN RAISE EXCEPTION 'Say how the document was checked: original seen, online check or employer checking service'; END IF;
    IF v_von > current_date THEN RAISE EXCEPTION 'The verified date is in the future'; END IF;
    IF v_vby IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_vby) THEN
      RAISE EXCEPTION 'The person who verified it must be a member of this workspace';
    END IF;
  ELSIF v_status = 'pending' THEN
    v_vby := NULL; v_von := NULL; v_method := NULL;
  END IF;

  -- Friendly prompts, not errors
  IF v_type = 'right_to_work' AND v_expires IS NOT NULL AND v_follow IS NULL AND v_admin THEN
    v_warn := v_warn || 'This right to work is time-limited. Set a follow-up check date before it ends.'::text;
  END IF;
  IF v_expires IS NOT NULL AND v_expires < current_date THEN v_warn := v_warn || 'This document has already expired.'::text; END IF;
  IF v_follow IS NOT NULL AND v_expires IS NOT NULL AND v_follow > v_expires THEN
    v_warn := v_warn || 'The follow-up check is after the expiry date. A re-check should happen before it expires.'::text;
  END IF;

  IF d.id IS NULL THEN
    INSERT INTO hr.staff_documents (tenant_id, employee_id, doc_type, title, doc_number, issuing_country, issued_on, expires_on,
      storage_path, file_name, size_bytes, mime_type, status, verified_by, verified_on, verification_method, follow_up_on, notes,
      self_uploaded, uploaded_by)
    VALUES (p_tenant, v_emp, v_type, v_title, v_number, v_country, v_issued, v_expires,
      v_path, CASE WHEN v_path IS NOT NULL THEN left(nullif(p_data->>'file_name', ''), 200) END,
      CASE WHEN v_path IS NOT NULL THEN nullif(p_data->>'size_bytes', '')::bigint END,
      CASE WHEN v_path IS NOT NULL THEN left(nullif(p_data->>'mime_type', ''), 120) END,
      v_status, v_vby, v_von, v_method, v_follow, v_notes, NOT v_admin, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE hr.staff_documents SET doc_type = v_type, title = v_title, doc_number = v_number, issuing_country = v_country,
      issued_on = v_issued, expires_on = v_expires, storage_path = v_path,
      file_name = CASE WHEN v_path IS NULL THEN NULL WHEN p_data ? 'storage_path' THEN left(nullif(p_data->>'file_name', ''), 200) ELSE file_name END,
      size_bytes = CASE WHEN v_path IS NULL THEN NULL WHEN p_data ? 'storage_path' THEN nullif(p_data->>'size_bytes', '')::bigint ELSE size_bytes END,
      mime_type = CASE WHEN v_path IS NULL THEN NULL WHEN p_data ? 'storage_path' THEN left(nullif(p_data->>'mime_type', ''), 120) ELSE mime_type END,
      status = v_status, verified_by = v_vby, verified_on = v_von, verification_method = v_method, follow_up_on = v_follow,
      notes = v_notes, updated_at = now()
    WHERE id = d.id;
  END IF;

  -- A member's new document: tell HR it is waiting
  IF NOT v_admin AND d.id IS NULL THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT p_tenant, m.user_id, left(hr.person_name(v_emp) || ' added a document to check', 200),
      hr.staff_doc_type_word(v_type) || coalesce(': ' || v_title, '') || '. Check it and mark it verified.',
      '/saas/hr/documents?doc=' || v_id, 'staffdoc-new:' || v_id
    FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.role IN ('owner', 'admin') AND m.user_id IS DISTINCT FROM auth.uid()
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;

  -- The old file, when the file was replaced, so the page can remove it from storage
  RETURN jsonb_build_object('id', v_id, 'warnings', to_jsonb(v_warn),
    'old_path', CASE WHEN d.id IS NOT NULL AND d.storage_path IS DISTINCT FROM v_path THEN d.storage_path END);
END $$;

-- Delete a document. Returns its file path so the page removes the file too.
CREATE OR REPLACE FUNCTION hr.staff_document_delete(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d hr.staff_documents; v_admin boolean;
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  v_admin := hr.staff_doc_admin(p_tenant);
  SELECT * INTO d FROM hr.staff_documents WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF d.id IS NULL OR NOT (v_admin OR d.employee_id = hr.staff_doc_me(p_tenant)) THEN RAISE EXCEPTION 'That document was not found'; END IF;
  IF v_admin THEN
    PERFORM access.check(p_tenant, true, true, 'Only HR managers and admins can delete staff documents');
  ELSE
    PERFORM access.check(p_tenant, false, true, 'You can only delete your own documents');
    IF d.status <> 'pending' THEN RAISE EXCEPTION 'HR has already checked this document, so only HR can delete it'; END IF;
  END IF;
  DELETE FROM hr.staff_documents WHERE id = d.id;
  RETURN jsonb_build_object('id', d.id, 'storage_path', d.storage_path);
END $$;

-- Switch the expiry alerts on or off for this workspace (HR managers)
CREATE OR REPLACE FUNCTION hr.staff_document_settings_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_on boolean := coalesce((p_data->>'expiry_alerts')::boolean, true);
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
  PERFORM access.check(p_tenant, true, hr.staff_doc_admin(p_tenant), 'Only HR managers and admins can change document alerts');
  INSERT INTO hr.staff_document_settings (tenant_id, expiry_alerts, updated_by, updated_at)
  VALUES (p_tenant, v_on, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET expiry_alerts = EXCLUDED.expiry_alerts, updated_by = EXCLUDED.updated_by, updated_at = now();
  RETURN jsonb_build_object('expiry_alerts', v_on);
END $$;

-- Daily alerts --------------------------------------------------------------------------------------------------------

-- Owners and admins hear about current documents of people still employed: 90, 30 and 7 days before expiry and on
-- expiry (one bell each, dedupe by stage and date), and follow-up checks 30 days ahead and when due.
CREATE OR REPLACE FUNCTION hr.staff_document_alerts()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_count int := 0; n int;
BEGIN
  WITH docs AS (
    SELECT d.*, hr.person_name(d.employee_id) AS person, d.expires_on - current_date AS left_days, d.follow_up_on - current_date AS check_days
    FROM hr.staff_documents d JOIN hr.employees e ON e.id = d.employee_id
    LEFT JOIN hr.staff_document_settings s ON s.tenant_id = d.tenant_id
    WHERE coalesce(s.expiry_alerts, true) AND (e.end_date IS NULL OR e.end_date >= current_date) AND hr.staff_doc_current(d)
      AND ((d.expires_on BETWEEN current_date - 30 AND current_date + 90) OR (d.follow_up_on BETWEEN current_date - 30 AND current_date + 30))
  ), due AS (
    SELECT tenant_id, id, person, doc_type, title, expires_on AS on_date, 'expiry' AS kind,
      CASE WHEN left_days <= 0 THEN 'expired' WHEN left_days <= 7 THEN '7' WHEN left_days <= 30 THEN '30' ELSE '90' END AS stage
    FROM docs WHERE expires_on BETWEEN current_date - 30 AND current_date + 90
    UNION ALL
    SELECT tenant_id, id, person, doc_type, title, follow_up_on, 'check', CASE WHEN check_days <= 0 THEN 'due' ELSE '30' END
    FROM docs WHERE follow_up_on BETWEEN current_date - 30 AND current_date + 30
  )
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT u.tenant_id, m.user_id,
    left(CASE WHEN u.kind = 'check' THEN CASE WHEN u.stage = 'due' THEN 'Right-to-work re-check due: ' ELSE 'Right-to-work re-check in 30 days: ' END
      ELSE coalesce(u.title, hr.staff_doc_type_word(u.doc_type)) || CASE WHEN u.stage = 'expired' THEN ' expired: ' ELSE ' expires in ' || u.stage || ' days: ' END
      END || u.person, 200),
    CASE WHEN u.kind = 'check' THEN 'Follow-up check on ' || to_char(u.on_date, 'FMDy DD Mon YYYY') || '. Check again and record the result.'
      WHEN u.stage = 'expired' THEN 'Expired on ' || to_char(u.on_date, 'FMDy DD Mon YYYY') || '. Upload the renewed document.'
      ELSE 'Expires on ' || to_char(u.on_date, 'FMDy DD Mon YYYY') || '. Ask for the renewed document.' END,
    '/saas/hr/documents?doc=' || u.id, 'staffdoc-' || u.kind || ':' || u.id || ':' || u.on_date || ':' || u.stage
  FROM due u JOIN public.tenant_members m ON m.tenant_id = u.tenant_id AND m.role IN ('owner', 'admin')
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  v_count := v_count + n;
  RETURN v_count;
END $$;

-- Storage: uploads and deletes in <tenant>/<employee>/staff-documents/ ----------------------------------------------

-- HR managers, or the person themself, can upload into their staff-documents folder (same 200 MB workspace limit)
CREATE OR REPLACE FUNCTION hr.can_upload_staff_document_file(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  folders text[] := storage.foldername(p_name);
  v_tenant uuid := hr.uuid_or_null(folders[1]);
  v_employee uuid := hr.uuid_or_null(folders[2]);
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 OR folders[3] <> 'staff-documents' OR v_tenant IS NULL OR v_employee IS NULL THEN
    RETURN false;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_employee AND tenant_id = v_tenant) THEN RETURN false; END IF;
  IF hr.document_space_used(v_tenant) >= 209715200 THEN RETURN false; END IF;
  RETURN hr.staff_doc_admin(v_tenant) OR hr.staff_doc_me(v_tenant) = v_employee;
END $$;

-- HR managers can delete any file there; the person can delete their own file while no checked record points to it
CREATE OR REPLACE FUNCTION hr.can_delete_staff_document_file(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  folders text[] := storage.foldername(p_name);
  v_tenant uuid := hr.uuid_or_null(folders[1]);
  v_employee uuid := hr.uuid_or_null(folders[2]);
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 OR folders[3] <> 'staff-documents' OR v_tenant IS NULL OR v_employee IS NULL THEN
    RETURN false;
  END IF;
  IF hr.staff_doc_admin(v_tenant) THEN RETURN true; END IF;
  RETURN hr.staff_doc_me(v_tenant) = v_employee
    AND NOT EXISTS (SELECT 1 FROM hr.staff_documents d WHERE d.storage_path = p_name AND d.status <> 'pending');
END $$;

DROP POLICY IF EXISTS hr_staff_documents_upload ON storage.objects;
CREATE POLICY hr_staff_documents_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'hr-documents' AND hr.can_upload_staff_document_file(name));
DROP POLICY IF EXISTS hr_staff_documents_delete ON storage.objects;
CREATE POLICY hr_staff_documents_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'hr-documents' AND hr.can_delete_staff_document_file(name));

-- Grants --------------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION hr.staff_doc_admin(uuid), hr.staff_doc_me(uuid), hr.staff_doc_mask(text), hr.staff_doc_type_word(text),
  hr.staff_doc_current(hr.staff_documents), hr.staff_doc_has_rtw(uuid), hr.staff_doc_json(hr.staff_documents, boolean, uuid),
  hr.staff_document_alerts()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.staff_documents_overview(uuid), hr.staff_document_reveal(uuid, uuid), hr.staff_document_save(uuid, uuid, jsonb),
  hr.staff_document_delete(uuid, uuid), hr.staff_document_settings_save(uuid, jsonb),
  hr.can_upload_staff_document_file(text), hr.can_delete_staff_document_file(text)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.staff_documents_overview(uuid), hr.staff_document_reveal(uuid, uuid), hr.staff_document_save(uuid, uuid, jsonb),
  hr.staff_document_delete(uuid, uuid), hr.staff_document_settings_save(uuid, jsonb),
  hr.can_upload_staff_document_file(text), hr.can_delete_staff_document_file(text)
  TO authenticated;

SELECT cron.unschedule('hr-staff-document-alerts') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'hr-staff-document-alerts');
SELECT cron.schedule('hr-staff-document-alerts', '20 6 * * *', 'SELECT hr.staff_document_alerts()');
SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
