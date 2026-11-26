-- 922c: people compliance tracker (HR > People compliance, /saas/hr/compliance)
--
-- HR lists what each person must hold or complete (training, certificates, licences, background checks, signed
-- policies, medicals), who it applies to (everyone, a department, a job title, or named people) and how often it
-- is renewed. HR records when each person completed it, and the tracker shows per person and per requirement what
-- is missing, expired, due soon or in date. A daily job (06:58) tells HR in the bell what expires within the
-- warning window, and tells the person too if they have a login.
--
-- Who sees what: HR (owners, admins, hr.manage) sees and records everything; a line manager sees their direct
-- reports; everyone sees their own items under "Mine". Staff documents (right to work, visas) stay on
-- /saas/hr/documents; this page covers everything else.

CREATE TABLE hr.compliance_requirements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 120),
  category TEXT NOT NULL DEFAULT 'training' CHECK (category IN ('training', 'certificate', 'licence', 'check', 'policy', 'medical', 'other')),
  description TEXT CHECK (length(description) <= 2000),
  applies_to TEXT NOT NULL DEFAULT 'everyone' CHECK (applies_to IN ('everyone', 'department', 'job_title', 'people')),
  department_id UUID REFERENCES hr.departments(id) ON DELETE SET NULL,
  job_title_match TEXT CHECK (length(job_title_match) <= 120),
  employee_ids UUID[] NOT NULL DEFAULT '{}',
  renew_months INT CHECK (renew_months BETWEEN 1 AND 120),
  warn_days INT NOT NULL DEFAULT 30 CHECK (warn_days BETWEEN 0 AND 365),
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX compliance_requirements_tenant ON hr.compliance_requirements (tenant_id, active);
CREATE INDEX compliance_requirements_department ON hr.compliance_requirements (department_id);

CREATE TABLE hr.compliance_records (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  requirement_id UUID NOT NULL REFERENCES hr.compliance_requirements(id) ON DELETE CASCADE,
  employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'done' CHECK (status IN ('done', 'waived')),
  completed_on DATE NOT NULL,
  expires_on DATE,
  reference TEXT CHECK (length(reference) <= 200),
  notes TEXT CHECK (length(notes) <= 2000),
  recorded_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (expires_on IS NULL OR expires_on >= completed_on)
);
CREATE INDEX compliance_records_lookup ON hr.compliance_records (requirement_id, employee_id, completed_on DESC);
CREATE INDEX compliance_records_employee ON hr.compliance_records (employee_id);
CREATE INDEX compliance_records_tenant ON hr.compliance_records (tenant_id);

-- Which employees can this person see? HR: all. Line manager: direct reports. Everyone: themselves.
CREATE FUNCTION hr.pc_visible_employees(p_tenant UUID)
RETURNS SETOF UUID LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT e.id FROM hr.employees e
  WHERE e.tenant_id = p_tenant
    AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND (hr.oo_is_hr(p_tenant) OR e.user_id = auth.uid()
         OR e.manager_id IN (SELECT m.id FROM hr.employees m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()));
$$;

CREATE FUNCTION hr.pc_require_hr(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.is_manager(p_tenant), 'Only HR can change compliance records');
END $$;

-- Does a requirement apply to an employee?
CREATE FUNCTION hr.pc_applies(q hr.compliance_requirements, e hr.employees)
RETURNS BOOLEAN LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT q.active AND q.tenant_id = e.tenant_id AND e.end_date IS NULL AND CASE q.applies_to
    WHEN 'everyone' THEN true
    WHEN 'department' THEN e.department_id IS NOT DISTINCT FROM q.department_id AND q.department_id IS NOT NULL
    WHEN 'job_title' THEN coalesce(e.job_title, '') ILIKE '%' || coalesce(nullif(q.job_title_match, ''), '#none#') || '%'
    WHEN 'people' THEN e.id = ANY (q.employee_ids)
    ELSE false END;
$$;

-- One row per person and requirement that applies, with its current state
CREATE FUNCTION hr.pc_items(p_tenant UUID)
RETURNS TABLE (requirement_id UUID, employee_id UUID, record_id UUID, status TEXT, completed_on DATE, expires_on DATE, reference TEXT, warn_days INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT q.id, e.id, l.id,
    CASE WHEN l.id IS NULL THEN 'missing'
         WHEN l.status = 'waived' THEN 'waived'
         WHEN l.expires_on IS NOT NULL AND l.expires_on < current_date THEN 'expired'
         WHEN l.expires_on IS NOT NULL AND l.expires_on <= current_date + q.warn_days THEN 'due_soon'
         ELSE 'ok' END,
    l.completed_on, l.expires_on, l.reference, q.warn_days
  FROM hr.compliance_requirements q
  JOIN hr.employees e ON hr.pc_applies(q, e)
  LEFT JOIN LATERAL (SELECT r.* FROM hr.compliance_records r WHERE r.requirement_id = q.id AND r.employee_id = e.id
                     ORDER BY r.completed_on DESC, r.created_at DESC LIMIT 1) l ON true
  WHERE q.tenant_id = p_tenant AND e.id IN (SELECT hr.pc_visible_employees(p_tenant));
$$;

ALTER TABLE hr.compliance_requirements ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON hr.compliance_requirements FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = compliance_requirements.tenant_id AND m.user_id = (SELECT auth.uid())));
ALTER TABLE hr.compliance_records ENABLE ROW LEVEL SECURITY;
CREATE POLICY visible_rows ON hr.compliance_records FOR SELECT TO authenticated
  USING (employee_id IN (SELECT hr.pc_visible_employees(tenant_id)));
REVOKE ALL ON hr.compliance_requirements, hr.compliance_records FROM PUBLIC, anon;
GRANT SELECT ON hr.compliance_requirements, hr.compliance_records TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON hr.compliance_requirements FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON hr.compliance_records FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ============================================================ overview
CREATE FUNCTION hr.compliance_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_hr BOOLEAN; v_me UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_hr := hr.oo_is_hr(p_tenant);
  SELECT id INTO v_me FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() AND end_date IS NULL LIMIT 1;
  RETURN json_build_object(
    'can_manage', v_hr,
    'me', v_me,
    'requirements', (SELECT coalesce(json_agg(json_build_object(
        'id', q.id, 'name', q.name, 'category', q.category, 'description', coalesce(q.description, ''), 'applies_to', q.applies_to,
        'department_id', q.department_id, 'department', d.name, 'job_title_match', coalesce(q.job_title_match, ''),
        'employee_ids', to_json(q.employee_ids), 'renew_months', q.renew_months, 'warn_days', q.warn_days, 'active', q.active)
        ORDER BY q.active DESC, q.name), '[]'::json)
      FROM hr.compliance_requirements q LEFT JOIN hr.departments d ON d.id = q.department_id WHERE q.tenant_id = p_tenant),
    'employees', (SELECT coalesce(json_agg(json_build_object('id', e.id, 'name', btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')),
        'job_title', coalesce(e.job_title, ''), 'department_id', e.department_id, 'department', d.name, 'is_me', e.id = v_me)
        ORDER BY e.first_name, e.last_name), '[]'::json)
      FROM hr.employees e LEFT JOIN hr.departments d ON d.id = e.department_id
      WHERE e.tenant_id = p_tenant AND e.end_date IS NULL AND e.id IN (SELECT hr.pc_visible_employees(p_tenant))),
    'items', (SELECT coalesce(json_agg(json_build_object('requirement_id', i.requirement_id, 'employee_id', i.employee_id, 'record_id', i.record_id,
        'status', i.status, 'completed_on', i.completed_on, 'expires_on', i.expires_on, 'reference', coalesce(i.reference, ''))), '[]'::json)
      FROM hr.pc_items(p_tenant) i),
    'departments', (SELECT coalesce(json_agg(json_build_object('id', id, 'name', name) ORDER BY name), '[]'::json) FROM hr.departments WHERE tenant_id = p_tenant),
    'stats', (SELECT json_build_object('items', count(*), 'missing', count(*) FILTER (WHERE status = 'missing'),
        'expired', count(*) FILTER (WHERE status = 'expired'), 'due_soon', count(*) FILTER (WHERE status = 'due_soon'),
        'ok', count(*) FILTER (WHERE status IN ('ok', 'waived')),
        'people_with_gaps', count(DISTINCT employee_id) FILTER (WHERE status IN ('missing', 'expired')))
      FROM hr.pc_items(p_tenant))
  );
END $$;

-- History of one person's records for one requirement
CREATE FUNCTION hr.compliance_history(p_tenant UUID, p_requirement UUID, p_employee UUID)
RETURNS JSON LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(json_agg(json_build_object('id', r.id, 'status', r.status, 'completed_on', r.completed_on, 'expires_on', r.expires_on,
      'reference', coalesce(r.reference, ''), 'notes', coalesce(r.notes, ''), 'recorded_by', grc.person_name(r.recorded_by), 'created_at', r.created_at)
      ORDER BY r.completed_on DESC, r.created_at DESC), '[]'::json)
  FROM hr.compliance_records r
  WHERE r.tenant_id = p_tenant AND r.requirement_id = p_requirement AND r.employee_id = p_employee
    AND p_employee IN (SELECT hr.pc_visible_employees(p_tenant));
$$;

-- ============================================================ save a requirement
CREATE FUNCTION hr.compliance_requirement_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := p_id;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_applies TEXT := coalesce(nullif(p_data->>'applies_to', ''), 'everyone');
  v_department UUID := nullif(p_data->>'department_id', '')::uuid;
  v_people UUID[] := coalesce((SELECT array_agg(value::uuid) FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'employee_ids') = 'array' THEN p_data->'employee_ids' ELSE '[]'::jsonb END)), '{}');
BEGIN
  PERFORM hr.pc_require_hr(p_tenant);
  IF length(v_name) = 0 OR length(v_name) > 120 THEN RAISE EXCEPTION 'Enter a name of up to 120 characters'; END IF;
  IF coalesce(p_data->>'category', 'training') NOT IN ('training', 'certificate', 'licence', 'check', 'policy', 'medical', 'other') THEN RAISE EXCEPTION 'Choose a type'; END IF;
  IF v_applies NOT IN ('everyone', 'department', 'job_title', 'people') THEN RAISE EXCEPTION 'Choose who it applies to'; END IF;
  IF v_applies = 'department' AND (v_department IS NULL OR NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_department AND tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Choose the department';
  END IF;
  IF v_applies = 'job_title' AND length(btrim(coalesce(p_data->>'job_title_match', ''))) = 0 THEN RAISE EXCEPTION 'Enter the job title it applies to'; END IF;
  IF v_applies = 'people' AND cardinality(v_people) = 0 THEN RAISE EXCEPTION 'Choose at least one person'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_people) p WHERE NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p AND tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Everyone chosen must be one of your employees';
  END IF;
  IF length(p_data->>'description') > 2000 OR length(p_data->>'job_title_match') > 120 THEN RAISE EXCEPTION 'One of the fields is too long'; END IF;
  IF nullif(p_data->>'renew_months', '')::int NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Renew every 1 to 120 months, or leave it blank for one-off'; END IF;
  IF coalesce(nullif(p_data->>'warn_days', '')::int, 30) NOT BETWEEN 0 AND 365 THEN RAISE EXCEPTION 'Warn between 0 and 365 days ahead'; END IF;

  IF v_id IS NULL THEN
    INSERT INTO hr.compliance_requirements (tenant_id, name, created_by) VALUES (p_tenant, v_name, auth.uid()) RETURNING id INTO v_id;
  ELSIF NOT EXISTS (SELECT 1 FROM hr.compliance_requirements WHERE id = v_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Requirement not found';
  END IF;
  UPDATE hr.compliance_requirements SET name = v_name, category = coalesce(nullif(p_data->>'category', ''), 'training'),
    description = nullif(btrim(p_data->>'description'), ''), applies_to = v_applies,
    department_id = CASE WHEN v_applies = 'department' THEN v_department END,
    job_title_match = CASE WHEN v_applies = 'job_title' THEN btrim(p_data->>'job_title_match') END,
    employee_ids = CASE WHEN v_applies = 'people' THEN v_people ELSE '{}' END,
    renew_months = nullif(p_data->>'renew_months', '')::int, warn_days = coalesce(nullif(p_data->>'warn_days', '')::int, 30),
    active = coalesce((p_data->>'active')::boolean, true), updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant;
  RETURN v_id;
END $$;

-- ============================================================ record completion (one person or many at once)
CREATE FUNCTION hr.compliance_record_save(p_tenant UUID, p_data JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  q hr.compliance_requirements;
  v_done DATE := nullif(p_data->>'completed_on', '')::date;
  v_expires DATE := nullif(p_data->>'expires_on', '')::date;
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'done');
  v_people UUID[] := coalesce((SELECT array_agg(value::uuid) FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'employee_ids') = 'array' THEN p_data->'employee_ids' ELSE '[]'::jsonb END)), '{}');
  n INT;
BEGIN
  PERFORM hr.pc_require_hr(p_tenant);
  SELECT * INTO q FROM hr.compliance_requirements WHERE id = nullif(p_data->>'requirement_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Requirement not found'; END IF;
  IF cardinality(v_people) = 0 OR cardinality(v_people) > 500 THEN RAISE EXCEPTION 'Choose who completed it'; END IF;
  IF v_status NOT IN ('done', 'waived') THEN RAISE EXCEPTION 'Choose completed or waived'; END IF;
  IF v_done IS NULL THEN RAISE EXCEPTION 'Enter the date it was completed'; END IF;
  IF v_done > current_date THEN RAISE EXCEPTION 'The completed date can''t be in the future'; END IF;
  IF v_status = 'waived' AND length(btrim(coalesce(p_data->>'notes', ''))) = 0 THEN RAISE EXCEPTION 'Say why it was waived'; END IF;
  IF v_expires IS NULL AND q.renew_months IS NOT NULL AND v_status = 'done' THEN
    v_expires := (v_done + make_interval(months => q.renew_months))::date;
  END IF;
  IF v_expires IS NOT NULL AND v_expires < v_done THEN RAISE EXCEPTION 'The expiry date must be after the completed date'; END IF;
  IF length(p_data->>'reference') > 200 OR length(p_data->>'notes') > 2000 THEN RAISE EXCEPTION 'One of the fields is too long'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_people) p WHERE NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p AND tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Everyone chosen must be one of your employees';
  END IF;
  INSERT INTO hr.compliance_records (tenant_id, requirement_id, employee_id, status, completed_on, expires_on, reference, notes, recorded_by)
  SELECT p_tenant, q.id, p, v_status, v_done, v_expires, nullif(btrim(p_data->>'reference'), ''), nullif(btrim(p_data->>'notes'), ''), auth.uid()
  FROM unnest(v_people) p;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- ============================================================ delete a requirement (and its records) or one record
CREATE FUNCTION hr.compliance_delete(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT;
BEGIN
  PERFORM hr.pc_require_hr(p_tenant);
  IF p_kind = 'requirement' THEN
    DELETE FROM hr.compliance_requirements WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'record' THEN
    DELETE FROM hr.compliance_records WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- ============================================================ daily expiry alerts (cron)
CREATE FUNCTION hr.compliance_alerts()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT := 0; k INT;
BEGIN
  -- To HR (owners and admins) for each item expiring within the warning window or just expired
  WITH due AS (
    SELECT q.tenant_id, q.id AS requirement_id, q.name, e.id AS employee_id, e.user_id AS employee_user,
      btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) AS person, l.expires_on
    FROM hr.compliance_requirements q
    JOIN hr.employees e ON hr.pc_applies(q, e)
    JOIN LATERAL (SELECT r.* FROM hr.compliance_records r WHERE r.requirement_id = q.id AND r.employee_id = e.id
                  ORDER BY r.completed_on DESC, r.created_at DESC LIMIT 1) l ON l.status = 'done'
    WHERE l.expires_on IS NOT NULL AND l.expires_on BETWEEN current_date - 7 AND current_date + q.warn_days
      AND NOT demo.is_demo_tenant(q.tenant_id)
  ), targets AS (
    SELECT d.*, m.user_id AS target FROM due d JOIN public.tenant_members m ON m.tenant_id = d.tenant_id AND m.role IN ('owner', 'admin')
    UNION
    SELECT d.*, d.employee_user FROM due d WHERE d.employee_user IS NOT NULL
  )
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT t.tenant_id, t.target,
    left(CASE WHEN t.expires_on < current_date THEN 'Expired: ' ELSE 'Expiring soon: ' END || t.name || CASE WHEN t.target = t.employee_user THEN '' ELSE ' for ' || t.person END, 200),
    left(CASE WHEN t.expires_on < current_date THEN 'It expired on ' ELSE 'It expires on ' END || to_char(t.expires_on, 'FMDD Mon YYYY') || '. Renew it and record the new date.', 1000),
    '/saas/hr/compliance?person=' || t.employee_id,
    'pc-' || t.requirement_id || '-' || t.employee_id || '-' || t.expires_on || CASE WHEN t.expires_on < current_date THEN '-x' ELSE '' END
  FROM targets t
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS k = ROW_COUNT;
  n := n + k;
  RETURN n;
END $$;

REVOKE EXECUTE ON FUNCTION hr.pc_visible_employees(UUID), hr.pc_require_hr(UUID), hr.pc_applies(hr.compliance_requirements, hr.employees),
  hr.pc_items(UUID), hr.compliance_overview(UUID), hr.compliance_history(UUID, UUID, UUID), hr.compliance_requirement_save(UUID, UUID, JSONB),
  hr.compliance_record_save(UUID, JSONB), hr.compliance_delete(UUID, TEXT, UUID), hr.compliance_alerts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.pc_visible_employees(UUID), hr.compliance_overview(UUID), hr.compliance_history(UUID, UUID, UUID),
  hr.compliance_requirement_save(UUID, UUID, JSONB), hr.compliance_record_save(UUID, JSONB), hr.compliance_delete(UUID, TEXT, UUID) TO authenticated;

SELECT cron.schedule('people-compliance-alerts', '58 6 * * *', 'SELECT hr.compliance_alerts()');

NOTIFY pgrst, 'reload schema';
