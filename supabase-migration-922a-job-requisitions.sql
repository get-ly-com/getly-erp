-- 922a: job requisition approval (HR > Job requisitions, /saas/hr/requisitions)
--
-- A manager asks to hire before a job is posted: title, department, openings, why (new role or replacement),
-- budget, start date and who should approve. Submitting tells the approver in the bell. The approver (or HR)
-- approves or rejects with a note. Once approved, HR opens the job in Recruitment with one click: it goes through
-- the existing hr.save_job, so the job shows in /saas/hr/recruitment as a draft linked to the requisition.
--
-- Who sees what: the person who raised it, the named approver and the hiring manager see a requisition;
-- HR (owners, admins, or anyone the Access layer gives hr.manage) sees all of them.
-- Delete: the requester while it is a draft, or HR at any time (the job, if opened, stays).

CREATE TABLE hr.job_requisitions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  req_number INT NOT NULL,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 120),
  department_id UUID REFERENCES hr.departments(id) ON DELETE SET NULL,
  location TEXT CHECK (length(location) <= 120),
  employment_type TEXT NOT NULL DEFAULT 'full_time' CHECK (employment_type IN ('full_time', 'part_time', 'contractor')),
  work_mode TEXT NOT NULL DEFAULT 'on_site' CHECK (work_mode IN ('on_site', 'hybrid', 'remote')),
  openings INT NOT NULL DEFAULT 1 CHECK (openings BETWEEN 1 AND 500),
  reason TEXT NOT NULL DEFAULT 'new_role' CHECK (reason IN ('new_role', 'replacement', 'temporary', 'growth')),
  replacing TEXT CHECK (length(replacing) <= 200),
  budget_text TEXT CHECK (length(budget_text) <= 120),
  justification TEXT CHECK (length(justification) <= 4000),
  target_start DATE,
  hiring_manager_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  approver_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'rejected', 'cancelled')),
  submitted_at TIMESTAMPTZ,
  decided_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  decided_at TIMESTAMPTZ,
  decision_note TEXT CHECK (length(decision_note) <= 2000),
  job_id UUID REFERENCES hr.jobs(id) ON DELETE SET NULL,
  requested_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, req_number)
);
CREATE INDEX job_requisitions_tenant ON hr.job_requisitions (tenant_id, status);
CREATE INDEX job_requisitions_approver ON hr.job_requisitions (approver_id);
CREATE INDEX job_requisitions_requested ON hr.job_requisitions (requested_by);
CREATE INDEX job_requisitions_job ON hr.job_requisitions (job_id);

-- Can this person see the requisition?
CREATE FUNCTION hr.req_can_see(p_tenant UUID, r hr.job_requisitions)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND r.tenant_id = p_tenant
    AND (hr.oo_is_hr(p_tenant) OR auth.uid() IN (r.requested_by, r.approver_id, r.hiring_manager_id));
$$;

CREATE FUNCTION hr.req_require_member(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');
END $$;

CREATE FUNCTION hr.req_notify(r hr.job_requisitions, p_user UUID, p_title TEXT, p_body TEXT, p_key TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT r.tenant_id, p_user, left(p_title, 200), left(p_body, 1000), '/saas/hr/requisitions?id=' || r.id, p_key
  WHERE p_user IS NOT NULL AND p_user IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
END $$;

ALTER TABLE hr.job_requisitions ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON hr.job_requisitions FOR SELECT TO authenticated USING (hr.req_can_see(tenant_id, job_requisitions));
REVOKE ALL ON hr.job_requisitions FROM PUBLIC, anon;
GRANT SELECT ON hr.job_requisitions TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON hr.job_requisitions FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ============================================================ list
CREATE FUNCTION hr.requisitions_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_hr BOOLEAN; v_rows JSON;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  v_hr := hr.oo_is_hr(p_tenant);
  SELECT coalesce(json_agg(json_build_object(
      'id', r.id, 'number', r.req_number, 'title', r.title, 'department_id', r.department_id, 'department', d.name,
      'location', coalesce(r.location, ''), 'employment_type', r.employment_type, 'work_mode', r.work_mode, 'openings', r.openings,
      'reason', r.reason, 'replacing', coalesce(r.replacing, ''), 'budget_text', coalesce(r.budget_text, ''),
      'justification', coalesce(r.justification, ''), 'target_start', r.target_start,
      'hiring_manager_id', r.hiring_manager_id, 'hiring_manager', grc.person_name(r.hiring_manager_id),
      'approver_id', r.approver_id, 'approver', grc.person_name(r.approver_id),
      'requested_by_id', r.requested_by, 'requested_by', grc.person_name(r.requested_by),
      'status', r.status, 'submitted_at', r.submitted_at, 'decided_by', grc.person_name(r.decided_by), 'decided_at', r.decided_at,
      'decision_note', coalesce(r.decision_note, ''), 'job_id', r.job_id, 'job_number', j.job_number, 'job_status', j.status,
      'created_at', r.created_at, 'updated_at', r.updated_at,
      'can_edit', r.status = 'draft' AND (r.requested_by = auth.uid() OR v_hr),
      'can_decide', r.status = 'submitted' AND (r.approver_id = auth.uid() OR v_hr),
      'can_open_job', r.status = 'approved' AND r.job_id IS NULL AND v_hr,
      'can_delete', (r.status = 'draft' AND r.requested_by = auth.uid()) OR v_hr,
      'waiting_on_me', r.status = 'submitted' AND r.approver_id = auth.uid()
    ) ORDER BY (r.status = 'submitted' AND r.approver_id = auth.uid()) DESC, r.req_number DESC), '[]'::json)
  INTO v_rows
  FROM hr.job_requisitions r
  LEFT JOIN hr.departments d ON d.id = r.department_id
  LEFT JOIN hr.jobs j ON j.id = r.job_id
  WHERE r.tenant_id = p_tenant AND (v_hr OR auth.uid() IN (r.requested_by, r.approver_id, r.hiring_manager_id));

  RETURN json_build_object(
    'requisitions', v_rows,
    'departments', (SELECT coalesce(json_agg(json_build_object('id', id, 'name', name) ORDER BY name), '[]'::json) FROM hr.departments WHERE tenant_id = p_tenant),
    'people', grc.people(p_tenant),
    'can_manage', v_hr,
    'stats', (SELECT json_build_object(
        'waiting', count(*) FILTER (WHERE status = 'submitted'),
        'waiting_on_me', count(*) FILTER (WHERE status = 'submitted' AND approver_id = auth.uid()),
        'approved_not_open', count(*) FILTER (WHERE status = 'approved' AND job_id IS NULL),
        'approved_openings', coalesce(sum(openings) FILTER (WHERE status = 'approved' AND decided_at > now() - interval '90 days'), 0),
        'avg_days', round(avg(extract(epoch FROM decided_at - submitted_at) / 86400) FILTER (WHERE decided_at IS NOT NULL AND submitted_at IS NOT NULL)::numeric, 1))
      FROM hr.job_requisitions WHERE tenant_id = p_tenant AND (v_hr OR auth.uid() IN (requested_by, approver_id, hiring_manager_id))));
END $$;

-- ============================================================ save (and optionally submit)
CREATE FUNCTION hr.requisition_save(p_tenant UUID, p_id UUID, p_data JSONB, p_submit BOOLEAN DEFAULT false)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_hr BOOLEAN;
  r hr.job_requisitions;
  v_id UUID := p_id;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_department UUID := nullif(p_data->>'department_id', '')::uuid;
  v_manager UUID := nullif(p_data->>'hiring_manager_id', '')::uuid;
  v_approver UUID := nullif(p_data->>'approver_id', '')::uuid;
  v_openings INT := coalesce(nullif(p_data->>'openings', '')::int, 1);
  v_reason TEXT := coalesce(nullif(p_data->>'reason', ''), 'new_role');
  v_next INT;
BEGIN
  PERFORM hr.req_require_member(p_tenant);
  v_hr := hr.oo_is_hr(p_tenant);
  IF length(v_title) = 0 OR length(v_title) > 120 THEN RAISE EXCEPTION 'Enter a job title of up to 120 characters'; END IF;
  IF coalesce(p_data->>'employment_type', 'full_time') NOT IN ('full_time', 'part_time', 'contractor') THEN RAISE EXCEPTION 'Choose full time, part time or contractor'; END IF;
  IF coalesce(p_data->>'work_mode', 'on_site') NOT IN ('on_site', 'hybrid', 'remote') THEN RAISE EXCEPTION 'Choose on site, hybrid or remote'; END IF;
  IF v_reason NOT IN ('new_role', 'replacement', 'temporary', 'growth') THEN RAISE EXCEPTION 'Choose why you need this hire'; END IF;
  IF v_openings NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Openings must be between 1 and 500'; END IF;
  IF length(p_data->>'justification') > 4000 OR length(p_data->>'location') > 120 OR length(p_data->>'budget_text') > 120 OR length(p_data->>'replacing') > 200 THEN
    RAISE EXCEPTION 'One of the fields is too long';
  END IF;
  IF v_department IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_department AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Department not found'; END IF;
  IF v_manager IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_manager) THEN
    RAISE EXCEPTION 'The hiring manager must be in your team';
  END IF;
  IF v_approver IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_approver AND role <> 'viewer') THEN
    RAISE EXCEPTION 'The approver must be in your team and able to make changes';
  END IF;
  IF p_submit AND v_approver IS NULL THEN RAISE EXCEPTION 'Choose who approves this hire'; END IF;
  IF p_submit AND v_approver = auth.uid() AND NOT v_hr THEN RAISE EXCEPTION 'Someone else needs to approve your request'; END IF;
  IF p_submit AND v_reason = 'replacement' AND length(btrim(coalesce(p_data->>'replacing', ''))) = 0 THEN RAISE EXCEPTION 'Say who this hire replaces'; END IF;

  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 9221));
    SELECT coalesce(max(req_number), 0) + 1 INTO v_next FROM hr.job_requisitions WHERE tenant_id = p_tenant;
    INSERT INTO hr.job_requisitions (tenant_id, req_number, title, requested_by) VALUES (p_tenant, v_next, v_title, auth.uid()) RETURNING id INTO v_id;
  ELSE
    SELECT * INTO r FROM hr.job_requisitions WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND OR NOT hr.req_can_see(p_tenant, r) THEN RAISE EXCEPTION 'Requisition not found'; END IF;
    IF r.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft can be changed. Ask the approver to reject it so you can raise a new one.'; END IF;
    IF r.requested_by IS DISTINCT FROM auth.uid() AND NOT v_hr THEN RAISE EXCEPTION 'Only the person who raised it or HR can change it'; END IF;
  END IF;

  UPDATE hr.job_requisitions SET
    title = v_title, department_id = v_department, location = nullif(btrim(p_data->>'location'), ''),
    employment_type = coalesce(nullif(p_data->>'employment_type', ''), 'full_time'), work_mode = coalesce(nullif(p_data->>'work_mode', ''), 'on_site'),
    openings = v_openings, reason = v_reason, replacing = nullif(btrim(p_data->>'replacing'), ''),
    budget_text = nullif(btrim(p_data->>'budget_text'), ''), justification = nullif(btrim(p_data->>'justification'), ''),
    target_start = nullif(p_data->>'target_start', '')::date, hiring_manager_id = v_manager, approver_id = v_approver,
    status = CASE WHEN p_submit THEN 'submitted' ELSE 'draft' END,
    submitted_at = CASE WHEN p_submit THEN now() ELSE NULL END, updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant
  RETURNING * INTO r;

  IF p_submit THEN
    PERFORM hr.req_notify(r, r.approver_id, 'Hiring request to approve: ' || r.title,
      format('%s asks to hire %s %s. Open it to approve or reject.', grc.person_name(auth.uid()), r.openings, r.title), 'req-submit-' || r.id || '-' || extract(epoch FROM r.submitted_at)::bigint);
  END IF;
  RETURN v_id;
END $$;

-- ============================================================ approve, reject, cancel
CREATE FUNCTION hr.requisition_decide(p_tenant UUID, p_id UUID, p_decision TEXT, p_note TEXT DEFAULT NULL, p_open_job BOOLEAN DEFAULT false)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.job_requisitions; v_hr BOOLEAN; v_job UUID;
BEGIN
  PERFORM hr.req_require_member(p_tenant);
  v_hr := hr.oo_is_hr(p_tenant);
  SELECT * INTO r FROM hr.job_requisitions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR NOT hr.req_can_see(p_tenant, r) THEN RAISE EXCEPTION 'Requisition not found'; END IF;
  IF length(p_note) > 2000 THEN RAISE EXCEPTION 'Keep the note under 2,000 characters'; END IF;

  IF p_decision = 'cancelled' THEN
    IF r.status NOT IN ('draft', 'submitted') THEN RAISE EXCEPTION 'Only a draft or waiting request can be withdrawn'; END IF;
    IF r.requested_by IS DISTINCT FROM auth.uid() AND NOT v_hr THEN RAISE EXCEPTION 'Only the person who raised it or HR can withdraw it'; END IF;
  ELSIF p_decision IN ('approved', 'rejected') THEN
    IF r.status <> 'submitted' THEN RAISE EXCEPTION 'This request isn''t waiting for a decision'; END IF;
    IF r.approver_id IS DISTINCT FROM auth.uid() AND NOT v_hr THEN RAISE EXCEPTION 'Only the approver or HR can decide'; END IF;
    IF r.requested_by = auth.uid() AND NOT v_hr THEN RAISE EXCEPTION 'You can''t approve your own request'; END IF;
    IF p_decision = 'rejected' AND length(btrim(coalesce(p_note, ''))) = 0 THEN RAISE EXCEPTION 'Say why it was rejected'; END IF;
  ELSE
    RAISE EXCEPTION 'Choose approve, reject or withdraw';
  END IF;

  UPDATE hr.job_requisitions SET status = p_decision, decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(btrim(coalesce(p_note, '')), ''), updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO r;

  IF p_decision IN ('approved', 'rejected') THEN
    PERFORM hr.req_notify(r, r.requested_by,
      CASE WHEN p_decision = 'approved' THEN 'Hiring request approved: ' ELSE 'Hiring request rejected: ' END || r.title,
      coalesce(r.decision_note, CASE WHEN p_decision = 'approved' THEN 'HR can now open the job in Recruitment.' ELSE '' END),
      'req-decided-' || r.id);
  END IF;
  IF p_decision = 'approved' AND p_open_job AND v_hr THEN
    v_job := (hr.requisition_open_job(p_tenant, p_id) ->> 'job_id')::uuid;
  END IF;
  RETURN json_build_object('id', r.id, 'status', r.status, 'job_id', coalesce(v_job, r.job_id));
END $$;

-- ============================================================ open the job in Recruitment (HR only, through hr.save_job)
CREATE FUNCTION hr.requisition_open_job(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.job_requisitions; v_job JSON;
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  SELECT * INTO r FROM hr.job_requisitions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Requisition not found'; END IF;
  IF r.status <> 'approved' THEN RAISE EXCEPTION 'Approve the request before opening the job'; END IF;
  IF r.job_id IS NOT NULL THEN RAISE EXCEPTION 'The job is already open in Recruitment'; END IF;
  v_job := hr.save_job(p_tenant, NULL, jsonb_build_object(
    'title', r.title, 'department_id', r.department_id, 'location', r.location, 'employment_type', r.employment_type,
    'work_mode', r.work_mode, 'salary_text', r.budget_text, 'hiring_manager_id', r.hiring_manager_id, 'openings', r.openings,
    'description', r.justification));
  UPDATE hr.job_requisitions SET job_id = (v_job ->> 'id')::uuid, updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  RETURN json_build_object('job_id', v_job ->> 'id', 'job_number', v_job ->> 'job_number');
END $$;

-- ============================================================ delete
CREATE FUNCTION hr.requisition_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.job_requisitions;
BEGIN
  PERFORM hr.req_require_member(p_tenant);
  SELECT * INTO r FROM hr.job_requisitions WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND OR NOT hr.req_can_see(p_tenant, r) THEN RAISE EXCEPTION 'Requisition not found'; END IF;
  IF NOT hr.oo_is_hr(p_tenant) AND NOT (r.status = 'draft' AND r.requested_by = auth.uid()) THEN
    RAISE EXCEPTION 'Only HR can delete a request once it has been sent';
  END IF;
  DELETE FROM hr.job_requisitions WHERE id = p_id AND tenant_id = p_tenant;
END $$;

REVOKE EXECUTE ON FUNCTION hr.req_can_see(UUID, hr.job_requisitions), hr.req_require_member(UUID),
  hr.req_notify(hr.job_requisitions, UUID, TEXT, TEXT, TEXT), hr.requisitions_overview(UUID),
  hr.requisition_save(UUID, UUID, JSONB, BOOLEAN), hr.requisition_decide(UUID, UUID, TEXT, TEXT, BOOLEAN),
  hr.requisition_open_job(UUID, UUID), hr.requisition_delete(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.req_can_see(UUID, hr.job_requisitions), hr.requisitions_overview(UUID),
  hr.requisition_save(UUID, UUID, JSONB, BOOLEAN), hr.requisition_decide(UUID, UUID, TEXT, TEXT, BOOLEAN),
  hr.requisition_open_job(UUID, UUID), hr.requisition_delete(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
