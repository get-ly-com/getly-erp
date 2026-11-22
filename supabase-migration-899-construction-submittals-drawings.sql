-- 899: Construction submittals and drawings register, inside Projects (follows migration 750).
--
-- Submittals: shop drawings, product data, samples and method statements a subcontractor or supplier sends for review.
--   Each has reviewers, an approver, a due date and a ball-in-court. Every submission is a numbered revision
--   (rev 0, 1, 2...) with its own files and review outcome; every step is written to submittal_events (history).
--   Statuses: draft -> submitted -> under_review -> approved | approved_as_noted | revise_resubmit | rejected.
--   Revise and resubmit opens the next revision as a draft.
-- Drawings register: drawing number, title, discipline and revisions. Adding a revision makes it current and marks
--   the one before superseded. Removing the newest unissued revision makes the previous one current again.
-- Transmittals: the record of what was sent to whom (drawing revisions and/or submittal revisions), numbered per
--   project. Issued transmittals are a record; internal recipients get a bell.
-- Files: private "project-files" bucket, same <tenant>/<project>/<file> folder rule as the site diary bucket
--   (projects.diary_file_project). Editors upload, members read.
-- Alerts: a daily job rings the bell for reviewers and the approver (or the project manager and admins when nobody
--   is named) when a submitted or under-review submittal passes its due date. Dedupe by submittal, revision and date.
-- Every DELETE/UPDATE has a WHERE clause (pg_safeupdate).

-- ---------- Tables ----------

CREATE TABLE IF NOT EXISTS projects.submittals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  spec_section TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'shop_drawing' CHECK (kind IN ('shop_drawing', 'product_data', 'sample', 'method_statement')),
  description TEXT NOT NULL DEFAULT '',
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  submitter_name TEXT,
  reviewer_ids UUID[] NOT NULL DEFAULT '{}',
  approver_id UUID,
  due_date DATE,
  ball_in_court TEXT NOT NULL DEFAULT 'submitter' CHECK (ball_in_court IN ('submitter', 'contractor', 'reviewer', 'approver', 'none')),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'under_review', 'approved', 'approved_as_noted', 'revise_resubmit', 'rejected')),
  revision INTEGER NOT NULL DEFAULT 0,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, number)
);

CREATE TABLE IF NOT EXISTS projects.submittal_revisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  submittal_id UUID NOT NULL REFERENCES projects.submittals(id) ON DELETE CASCADE,
  revision INTEGER NOT NULL,
  files TEXT[] NOT NULL DEFAULT '{}',
  notes TEXT NOT NULL DEFAULT '',
  submitted_by UUID,
  submitted_at TIMESTAMP,
  outcome TEXT CHECK (outcome IS NULL OR outcome IN ('approved', 'approved_as_noted', 'revise_resubmit', 'rejected')),
  review_note TEXT,
  reviewed_by UUID,
  reviewed_at TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (submittal_id, revision)
);

CREATE TABLE IF NOT EXISTS projects.submittal_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  submittal_id UUID NOT NULL REFERENCES projects.submittals(id) ON DELETE CASCADE,
  revision INTEGER NOT NULL DEFAULT 0,
  action TEXT NOT NULL,
  from_status TEXT,
  to_status TEXT,
  note TEXT,
  by_user UUID,
  at TIMESTAMP NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS projects.drawings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number TEXT NOT NULL,
  title TEXT NOT NULL,
  discipline TEXT NOT NULL DEFAULT 'architectural' CHECK (discipline IN ('architectural', 'structural', 'civil', 'mechanical',
    'electrical', 'plumbing', 'fire', 'landscape', 'interiors', 'other')),
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS drawings_number_idx ON projects.drawings (project_id, lower(number));

CREATE TABLE IF NOT EXISTS projects.drawing_revisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  drawing_id UUID NOT NULL REFERENCES projects.drawings(id) ON DELETE CASCADE,
  revision TEXT NOT NULL,
  revision_date DATE NOT NULL DEFAULT current_date,
  purpose TEXT NOT NULL DEFAULT 'for_information' CHECK (purpose IN ('preliminary', 'for_information', 'for_approval', 'for_tender',
    'for_construction', 'as_built')),
  description TEXT NOT NULL DEFAULT '',
  file_path TEXT,
  status TEXT NOT NULL DEFAULT 'current' CHECK (status IN ('current', 'superseded')),
  superseded_at TIMESTAMP,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS drawing_revisions_rev_idx ON projects.drawing_revisions (drawing_id, lower(revision));
CREATE UNIQUE INDEX IF NOT EXISTS drawing_revisions_current_idx ON projects.drawing_revisions (drawing_id) WHERE status = 'current';

CREATE TABLE IF NOT EXISTS projects.transmittals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  subject TEXT NOT NULL,
  purpose TEXT NOT NULL DEFAULT 'for_information' CHECK (purpose IN ('for_information', 'for_review', 'for_approval', 'for_construction',
    'for_tender', 'returned_reviewed', 'as_requested')),
  sent_on DATE NOT NULL DEFAULT current_date,
  method TEXT NOT NULL DEFAULT 'email' CHECK (method IN ('email', 'hand', 'post', 'courier', 'portal')),
  recipients JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(recipients) = 'array'),
  note TEXT NOT NULL DEFAULT '',
  sent_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, number)
);

CREATE TABLE IF NOT EXISTS projects.transmittal_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  transmittal_id UUID NOT NULL REFERENCES projects.transmittals(id) ON DELETE CASCADE,
  drawing_revision_id UUID REFERENCES projects.drawing_revisions(id),
  submittal_id UUID REFERENCES projects.submittals(id),
  submittal_revision INTEGER,
  copies INTEGER NOT NULL DEFAULT 1 CHECK (copies BETWEEN 1 AND 100),
  CHECK ((drawing_revision_id IS NULL) <> (submittal_id IS NULL))
);

CREATE INDEX IF NOT EXISTS submittals_tenant_idx ON projects.submittals (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS submittals_due_idx ON projects.submittals (due_date) WHERE status IN ('submitted', 'under_review');
CREATE INDEX IF NOT EXISTS submittals_vendor_idx ON projects.submittals (vendor_id) WHERE vendor_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS submittal_revisions_tenant_idx ON projects.submittal_revisions (tenant_id);
CREATE INDEX IF NOT EXISTS submittal_events_sub_idx ON projects.submittal_events (submittal_id, at);
CREATE INDEX IF NOT EXISTS submittal_events_tenant_idx ON projects.submittal_events (tenant_id);
CREATE INDEX IF NOT EXISTS drawings_tenant_idx ON projects.drawings (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS drawing_revisions_tenant_idx ON projects.drawing_revisions (tenant_id);
CREATE INDEX IF NOT EXISTS transmittals_tenant_idx ON projects.transmittals (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS transmittal_items_tr_idx ON projects.transmittal_items (transmittal_id);
CREATE INDEX IF NOT EXISTS transmittal_items_tenant_idx ON projects.transmittal_items (tenant_id);
CREATE INDEX IF NOT EXISTS transmittal_items_drev_idx ON projects.transmittal_items (drawing_revision_id) WHERE drawing_revision_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS transmittal_items_sub_idx ON projects.transmittal_items (submittal_id) WHERE submittal_id IS NOT NULL;

ALTER TABLE projects.submittals ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.submittal_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.submittal_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.drawings ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.drawing_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.transmittals ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.transmittal_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.submittals, projects.submittal_revisions, projects.submittal_events, projects.drawings,
  projects.drawing_revisions, projects.transmittals, projects.transmittal_items FROM anon, authenticated;

-- ---------- Helpers ----------

CREATE OR REPLACE FUNCTION projects.check_project_files(p_tenant UUID, p_project UUID, p_files TEXT[])
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_files, '{}')) f WHERE f NOT LIKE p_tenant::text || '/' || p_project::text || '/%' OR length(f) > 400) THEN
    RAISE EXCEPTION 'A file does not belong to this project';
  END IF;
  IF coalesce(array_length(p_files, 1), 0) > 20 THEN RAISE EXCEPTION 'Add up to 20 files'; END IF;
END $$;

CREATE OR REPLACE FUNCTION projects.submittal_log(p_sub projects.submittals, p_action TEXT, p_from TEXT, p_to TEXT, p_note TEXT)
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO projects.submittal_events (tenant_id, submittal_id, revision, action, from_status, to_status, note, by_user)
  VALUES (p_sub.tenant_id, p_sub.id, p_sub.revision, p_action, p_from, p_to, nullif(left(btrim(coalesce(p_note, '')), 2000), ''), auth.uid());
$$;

CREATE OR REPLACE FUNCTION projects.submittal_code(p_number INTEGER)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 'SUB-' || lpad(p_number::text, 3, '0') $$;

CREATE OR REPLACE FUNCTION projects.submittal_word(p_status TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_status WHEN 'draft' THEN 'Draft' WHEN 'submitted' THEN 'Submitted' WHEN 'under_review' THEN 'Under review'
    WHEN 'approved' THEN 'Approved' WHEN 'approved_as_noted' THEN 'Approved as noted' WHEN 'revise_resubmit' THEN 'Revise and resubmit'
    WHEN 'rejected' THEN 'Rejected' ELSE p_status END
$$;

-- Bell for named people (or managers when none), skipping the person acting.
CREATE OR REPLACE FUNCTION projects.submittal_ring(p_sub projects.submittals, p_users UUID[], p_title TEXT, p_body TEXT, p_key TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_sub.tenant_id, m.user_id, left(p_title, 200), left(p_body, 1000),
    '/saas/projects/submittals?project=' || p_sub.project_id || '&submittal=' || p_sub.id, p_key
  FROM public.tenant_members m
  WHERE m.tenant_id = p_sub.tenant_id AND m.user_id IS DISTINCT FROM auth.uid() AND m.user_id = ANY (coalesce(p_users, '{}'))
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
END $$;

-- ---------- Submittals ----------

-- Register for one project, or every project when p_project is null.
CREATE OR REPLACE FUNCTION projects.submittals_list(p_tenant UUID, p_project UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_project UUID;
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF p_project IS NOT NULL THEN v_project := (projects.get_project(p_tenant, p_project)).id; END IF;
  RETURN jsonb_build_object(
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'me', auth.uid(),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name) ORDER BY v.name)
        FROM accounting.vendors v WHERE v.tenant_id = p_tenant AND coalesce(v.is_active, true)), '[]'::jsonb),
    'submittals', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', s.id, 'project_id', s.project_id, 'project_number', p.number, 'project_name', p.name,
        'number', s.number, 'code', projects.submittal_code(s.number), 'spec_section', s.spec_section, 'title', s.title,
        'kind', s.kind, 'description', s.description, 'vendor_id', s.vendor_id, 'vendor_name', v.name, 'submitter_name', s.submitter_name,
        'reviewer_ids', to_jsonb(s.reviewer_ids),
        'reviewer_names', (SELECT coalesce(jsonb_agg(projects.person_name(p_tenant, r)), '[]'::jsonb) FROM unnest(s.reviewer_ids) r),
        'approver_id', s.approver_id, 'approver_name', CASE WHEN s.approver_id IS NOT NULL THEN projects.person_name(p_tenant, s.approver_id) END,
        'due_date', s.due_date, 'ball_in_court', s.ball_in_court, 'status', s.status, 'revision', s.revision,
        'files', coalesce((SELECT to_jsonb(r.files) FROM projects.submittal_revisions r WHERE r.submittal_id = s.id AND r.revision = s.revision), '[]'::jsonb),
        'overdue', s.status IN ('submitted', 'under_review') AND s.due_date < current_date,
        'can_review', projects.can_plan(p_tenant, s.project_id) OR auth.uid() = ANY (s.reviewer_ids) OR auth.uid() = s.approver_id,
        'can_decide', projects.can_plan(p_tenant, s.project_id) OR auth.uid() = s.approver_id
          OR (s.approver_id IS NULL AND auth.uid() = ANY (s.reviewer_ids)),
        'updated_at', s.updated_at) ORDER BY p.number, s.number DESC)
      FROM projects.submittals s JOIN projects.projects p ON p.id = s.project_id
      LEFT JOIN accounting.vendors v ON v.id = s.vendor_id
      WHERE s.tenant_id = p_tenant AND (v_project IS NULL OR s.project_id = v_project)), '[]'::jsonb)
  );
END $$;

-- One submittal with every revision, its history and the transmittals it went out on.
CREATE OR REPLACE FUNCTION projects.submittal_detail(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s projects.submittals;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO s FROM projects.submittals WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submittal not found'; END IF;
  RETURN jsonb_build_object(
    'id', s.id,
    'revisions', coalesce((SELECT jsonb_agg(jsonb_build_object('revision', r.revision, 'files', to_jsonb(r.files), 'notes', r.notes,
        'submitted_at', r.submitted_at, 'submitted_by_name', CASE WHEN r.submitted_by IS NOT NULL THEN projects.person_name(p_tenant, r.submitted_by) END,
        'outcome', r.outcome, 'review_note', r.review_note, 'reviewed_at', r.reviewed_at,
        'reviewed_by_name', CASE WHEN r.reviewed_by IS NOT NULL THEN projects.person_name(p_tenant, r.reviewed_by) END) ORDER BY r.revision DESC)
      FROM projects.submittal_revisions r WHERE r.submittal_id = s.id), '[]'::jsonb),
    'events', coalesce((SELECT jsonb_agg(jsonb_build_object('revision', e.revision, 'action', e.action, 'from_status', e.from_status,
        'to_status', e.to_status, 'note', e.note, 'at', e.at,
        'by_name', CASE WHEN e.by_user IS NOT NULL THEN projects.person_name(p_tenant, e.by_user) END) ORDER BY e.at DESC, e.id)
      FROM projects.submittal_events e WHERE e.submittal_id = s.id), '[]'::jsonb),
    'transmittals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'number', t.number, 'subject', t.subject, 'purpose', t.purpose,
        'sent_on', t.sent_on, 'revision', i.submittal_revision, 'recipients', t.recipients) ORDER BY t.number DESC)
      FROM projects.transmittal_items i JOIN projects.transmittals t ON t.id = i.transmittal_id WHERE i.submittal_id = s.id), '[]'::jsonb)
  );
END $$;

-- p_data: spec_section, title, kind, description, vendor_id, submitter_name, reviewer_ids[], approver_id, due_date,
-- ball_in_court, files[] (files of the current revision; only while it is a draft), notes.
CREATE OR REPLACE FUNCTION projects.save_submittal(p_tenant UUID, p_project UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; cur projects.submittals; out_id UUID;
  v_title TEXT := left(btrim(coalesce(p_data->>'title', '')), 200);
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'shop_drawing');
  v_vendor UUID := nullif(p_data->>'vendor_id', '')::uuid;
  v_approver UUID := nullif(p_data->>'approver_id', '')::uuid;
  v_ball TEXT := nullif(p_data->>'ball_in_court', '');
  v_reviewers UUID[];
  v_files TEXT[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF v_title = '' THEN RAISE EXCEPTION 'Give the submittal a title'; END IF;
  IF v_kind NOT IN ('shop_drawing', 'product_data', 'sample', 'method_statement') THEN RAISE EXCEPTION 'Pick the submittal type'; END IF;
  IF v_ball IS NOT NULL AND v_ball NOT IN ('submitter', 'contractor', 'reviewer', 'approver', 'none') THEN RAISE EXCEPTION 'Unknown ball-in-court'; END IF;
  SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_reviewers
    FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_data->'reviewer_ids') = 'array' THEN p_data->'reviewer_ids' ELSE '[]'::jsonb END) x
    WHERE x <> '';
  IF coalesce(array_length(v_reviewers, 1), 0) > 10 THEN RAISE EXCEPTION 'Name up to 10 reviewers'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_reviewers || CASE WHEN v_approver IS NULL THEN '{}'::uuid[] ELSE ARRAY[v_approver] END) u
             WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = u)) THEN
    RAISE EXCEPTION 'Reviewers and the approver must be on your team';
  END IF;
  IF v_vendor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = v_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Supplier not found';
  END IF;
  v_files := CASE WHEN jsonb_typeof(p_data->'files') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(p_data->'files')) END;
  PERFORM projects.check_project_files(p_tenant, p.id, v_files);

  IF p_id IS NULL THEN
    INSERT INTO projects.submittals (tenant_id, project_id, number, spec_section, title, kind, description, vendor_id, submitter_name,
      reviewer_ids, approver_id, due_date, ball_in_court, created_by)
    VALUES (p_tenant, p.id, (SELECT coalesce(max(number), 0) + 1 FROM projects.submittals WHERE project_id = p.id),
      left(coalesce(btrim(p_data->>'spec_section'), ''), 40), v_title, v_kind, left(coalesce(btrim(p_data->>'description'), ''), 5000),
      v_vendor, nullif(left(btrim(coalesce(p_data->>'submitter_name', '')), 200), ''), v_reviewers, v_approver,
      nullif(p_data->>'due_date', '')::date, coalesce(v_ball, 'submitter'), auth.uid())
    RETURNING * INTO cur;
    INSERT INTO projects.submittal_revisions (tenant_id, submittal_id, revision, files, notes)
      VALUES (p_tenant, cur.id, 0, coalesce(v_files, '{}'), left(coalesce(btrim(p_data->>'notes'), ''), 2000));
    PERFORM projects.submittal_log(cur, 'created', NULL, 'draft', NULL);
    RETURN cur.id;
  END IF;

  SELECT * INTO cur FROM projects.submittals WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submittal not found'; END IF;
  IF cur.status IN ('approved', 'approved_as_noted', 'rejected') THEN RAISE EXCEPTION 'A closed submittal cannot be edited; raise a new one'; END IF;
  UPDATE projects.submittals SET spec_section = left(coalesce(btrim(p_data->>'spec_section'), ''), 40), title = v_title, kind = v_kind,
    description = left(coalesce(btrim(p_data->>'description'), ''), 5000), vendor_id = v_vendor,
    submitter_name = nullif(left(btrim(coalesce(p_data->>'submitter_name', '')), 200), ''), reviewer_ids = v_reviewers,
    approver_id = v_approver, due_date = nullif(p_data->>'due_date', '')::date, ball_in_court = coalesce(v_ball, ball_in_court), updated_at = now()
    WHERE id = cur.id RETURNING id INTO out_id;
  IF cur.status <> 'draft' AND v_files IS NOT NULL AND v_files IS DISTINCT FROM
     (SELECT files FROM projects.submittal_revisions WHERE submittal_id = cur.id AND revision = cur.revision) THEN
    RAISE EXCEPTION 'Files can only change while the revision is a draft';
  END IF;
  IF cur.status = 'draft' AND (v_files IS NOT NULL OR p_data ? 'notes') THEN
    UPDATE projects.submittal_revisions SET files = coalesce(v_files, files),
      notes = CASE WHEN p_data ? 'notes' THEN left(coalesce(btrim(p_data->>'notes'), ''), 2000) ELSE notes END
      WHERE submittal_id = cur.id AND revision = cur.revision;
  END IF;
  PERFORM projects.submittal_log(cur, 'edited', cur.status, cur.status, NULL);
  RETURN out_id;
END $$;

-- Moves a submittal on. Actions: submit, start_review, approved, approved_as_noted, revise_resubmit, rejected, resubmit
-- (opens the next revision as a draft after revise and resubmit), ball (only moves the ball-in-court: p_note is the side).
CREATE OR REPLACE FUNCTION projects.submittal_action(p_tenant UUID, p_id UUID, p_action TEXT, p_note TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s projects.submittals; v_to TEXT; v_ball TEXT; v_files INT; planner BOOLEAN; v_people UUID[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO s FROM projects.submittals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submittal not found'; END IF;
  PERFORM projects.get_project(p_tenant, s.project_id);
  planner := projects.can_plan(p_tenant, s.project_id);

  IF p_action = 'submit' THEN
    IF s.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft can be submitted'; END IF;
    SELECT coalesce(array_length(files, 1), 0) INTO v_files FROM projects.submittal_revisions WHERE submittal_id = s.id AND revision = s.revision;
    IF coalesce(v_files, 0) = 0 AND s.kind <> 'sample' THEN RAISE EXCEPTION 'Attach the submittal file before submitting'; END IF;
    IF coalesce(array_length(s.reviewer_ids, 1), 0) = 0 AND s.approver_id IS NULL THEN RAISE EXCEPTION 'Name a reviewer or an approver first'; END IF;
    v_to := 'submitted'; v_ball := CASE WHEN coalesce(array_length(s.reviewer_ids, 1), 0) > 0 THEN 'reviewer' ELSE 'approver' END;
    UPDATE projects.submittal_revisions SET submitted_by = auth.uid(), submitted_at = now()
      WHERE submittal_id = s.id AND revision = s.revision;
  ELSIF p_action = 'start_review' THEN
    IF s.status <> 'submitted' THEN RAISE EXCEPTION 'Only a submitted submittal can go under review'; END IF;
    IF NOT (planner OR auth.uid() = ANY (s.reviewer_ids) OR auth.uid() = s.approver_id) THEN
      RAISE EXCEPTION 'Only a named reviewer, the approver or the project manager can start the review';
    END IF;
    v_to := 'under_review'; v_ball := s.ball_in_court;
  ELSIF p_action IN ('approved', 'approved_as_noted', 'revise_resubmit', 'rejected') THEN
    IF s.status NOT IN ('submitted', 'under_review') THEN RAISE EXCEPTION 'This submittal is not waiting for a review'; END IF;
    IF p_action = 'revise_resubmit' THEN
      IF NOT (planner OR auth.uid() = ANY (s.reviewer_ids) OR auth.uid() = s.approver_id) THEN
        RAISE EXCEPTION 'Only a named reviewer, the approver or the project manager can return it';
      END IF;
    ELSIF NOT (planner OR auth.uid() = s.approver_id OR (s.approver_id IS NULL AND auth.uid() = ANY (s.reviewer_ids))) THEN
      RAISE EXCEPTION 'Only the approver or the project manager can record this decision';
    END IF;
    IF p_action IN ('approved_as_noted', 'revise_resubmit', 'rejected') AND coalesce(btrim(p_note), '') = '' THEN
      RAISE EXCEPTION 'Write the review comments';
    END IF;
    v_to := p_action; v_ball := CASE WHEN p_action IN ('approved', 'approved_as_noted') THEN 'none' ELSE 'submitter' END;
    UPDATE projects.submittal_revisions SET outcome = p_action, review_note = nullif(left(btrim(coalesce(p_note, '')), 5000), ''),
      reviewed_by = auth.uid(), reviewed_at = now()
      WHERE submittal_id = s.id AND revision = s.revision;
  ELSIF p_action = 'resubmit' THEN
    IF s.status <> 'revise_resubmit' THEN RAISE EXCEPTION 'Only a submittal returned for revision can be resubmitted'; END IF;
    INSERT INTO projects.submittal_revisions (tenant_id, submittal_id, revision) VALUES (p_tenant, s.id, s.revision + 1);
    UPDATE projects.submittals SET revision = s.revision + 1, status = 'draft', ball_in_court = 'submitter', updated_at = now() WHERE id = s.id
      RETURNING * INTO s;
    PERFORM projects.submittal_log(s, 'new_revision', 'revise_resubmit', 'draft', p_note);
    RETURN jsonb_build_object('status', 'draft', 'revision', s.revision);
  ELSIF p_action = 'ball' THEN
    IF coalesce(p_note, '') NOT IN ('submitter', 'contractor', 'reviewer', 'approver', 'none') THEN RAISE EXCEPTION 'Unknown ball-in-court'; END IF;
    UPDATE projects.submittals SET ball_in_court = p_note, updated_at = now() WHERE id = s.id;
    PERFORM projects.submittal_log(s, 'ball_in_court', s.status, s.status, 'Ball in court: ' || p_note);
    RETURN jsonb_build_object('status', s.status, 'ball_in_court', p_note);
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;

  UPDATE projects.submittals SET status = v_to, ball_in_court = v_ball, updated_at = now() WHERE id = s.id;
  PERFORM projects.submittal_log(s, p_action, s.status, v_to, p_note);

  IF p_action = 'submit' THEN
    v_people := CASE WHEN coalesce(array_length(s.reviewer_ids, 1), 0) > 0 THEN s.reviewer_ids ELSE ARRAY[s.approver_id] END;
    PERFORM projects.submittal_ring(s, v_people, 'Submittal to review: ' || projects.submittal_code(s.number) || ' ' || s.title,
      'Revision ' || s.revision || CASE WHEN s.due_date IS NOT NULL THEN ', due ' || to_char(s.due_date, 'FMDy DD Mon YYYY') ELSE '' END || '.',
      'submittal-submit:' || s.id || ':' || s.revision);
  ELSIF p_action IN ('approved', 'approved_as_noted', 'revise_resubmit', 'rejected') THEN
    PERFORM projects.submittal_ring(s, ARRAY[s.created_by], projects.submittal_code(s.number) || ' ' || projects.submittal_word(v_to) || ': ' || s.title,
      coalesce(left(btrim(p_note), 300), 'Review recorded.'), 'submittal-review:' || s.id || ':' || s.revision);
  END IF;
  RETURN jsonb_build_object('status', v_to, 'ball_in_court', v_ball);
END $$;

-- A first draft or a rejected submittal (never on a transmittal) submittals can be deleted. Returns the file paths to remove.
CREATE OR REPLACE FUNCTION projects.delete_submittal(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s projects.submittals; v_files TEXT[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO s FROM projects.submittals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submittal not found'; END IF;
  IF NOT ((s.status = 'draft' AND s.revision = 0) OR s.status = 'rejected') THEN
    RAISE EXCEPTION 'Only a first draft or a rejected submittal can be deleted';
  END IF;
  IF s.status = 'rejected' AND NOT projects.can_plan(p_tenant, s.project_id) THEN
    RAISE EXCEPTION 'Only the project manager or an admin can delete a reviewed submittal';
  END IF;
  IF EXISTS (SELECT 1 FROM projects.transmittal_items WHERE submittal_id = s.id) THEN
    RAISE EXCEPTION 'This submittal went out on a transmittal, so it stays on record';
  END IF;
  SELECT coalesce(array_agg(f), '{}') INTO v_files FROM projects.submittal_revisions r, unnest(r.files) f WHERE r.submittal_id = s.id;
  DELETE FROM projects.submittals WHERE id = s.id;
  RETURN jsonb_build_object('id', s.id, 'files', to_jsonb(v_files));
END $$;

-- ---------- Drawings register ----------

CREATE OR REPLACE FUNCTION projects.drawings_list(p_tenant UUID, p_project UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_project UUID;
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF p_project IS NOT NULL THEN v_project := (projects.get_project(p_tenant, p_project)).id; END IF;
  RETURN jsonb_build_object(
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'drawings', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', d.id, 'project_id', d.project_id, 'project_number', p.number, 'project_name', p.name,
        'number', d.number, 'title', d.title, 'discipline', d.discipline, 'updated_at', d.updated_at,
        'can_manage', projects.can_plan(p_tenant, d.project_id),
        'current', (SELECT jsonb_build_object('id', r.id, 'revision', r.revision, 'revision_date', r.revision_date, 'purpose', r.purpose,
            'file_path', r.file_path) FROM projects.drawing_revisions r WHERE r.drawing_id = d.id AND r.status = 'current'),
        'revisions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'revision', r.revision, 'revision_date', r.revision_date,
            'purpose', r.purpose, 'description', r.description, 'file_path', r.file_path, 'status', r.status, 'superseded_at', r.superseded_at,
            'created_at', r.created_at, 'by_name', CASE WHEN r.created_by IS NOT NULL THEN projects.person_name(p_tenant, r.created_by) END,
            'issued', (SELECT coalesce(jsonb_agg(jsonb_build_object('transmittal_id', t.id, 'number', t.number, 'sent_on', t.sent_on,
                'recipients', t.recipients) ORDER BY t.number), '[]'::jsonb)
              FROM projects.transmittal_items i JOIN projects.transmittals t ON t.id = i.transmittal_id WHERE i.drawing_revision_id = r.id)
          ) ORDER BY r.created_at DESC) FROM projects.drawing_revisions r WHERE r.drawing_id = d.id), '[]'::jsonb)
      ) ORDER BY p.number, d.discipline, d.number) FROM projects.drawings d JOIN projects.projects p ON p.id = d.project_id
      WHERE d.tenant_id = p_tenant AND (v_project IS NULL OR d.project_id = v_project)), '[]'::jsonb)
  );
END $$;

-- p_data: number, title, discipline, and for a new drawing its first revision (revision, revision_date, purpose, description, file_path).
CREATE OR REPLACE FUNCTION projects.save_drawing(p_tenant UUID, p_project UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; out_id UUID;
  v_number TEXT := left(btrim(coalesce(p_data->>'number', '')), 60);
  v_title TEXT := left(btrim(coalesce(p_data->>'title', '')), 200);
  v_disc TEXT := coalesce(nullif(p_data->>'discipline', ''), 'architectural');
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF v_number = '' THEN RAISE EXCEPTION 'Give the drawing a number'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Give the drawing a title'; END IF;
  IF v_disc NOT IN ('architectural', 'structural', 'civil', 'mechanical', 'electrical', 'plumbing', 'fire', 'landscape', 'interiors', 'other') THEN
    RAISE EXCEPTION 'Pick the discipline';
  END IF;
  IF EXISTS (SELECT 1 FROM projects.drawings WHERE project_id = p.id AND lower(number) = lower(v_number) AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'Drawing % is already on this project''s register', v_number;
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO projects.drawings (tenant_id, project_id, number, title, discipline, created_by)
      VALUES (p_tenant, p.id, v_number, v_title, v_disc, auth.uid()) RETURNING id INTO out_id;
    IF coalesce(btrim(p_data->>'revision'), '') <> '' THEN
      PERFORM projects.add_drawing_revision(p_tenant, out_id, p_data);
    END IF;
  ELSE
    UPDATE projects.drawings SET number = v_number, title = v_title, discipline = v_disc, updated_at = now()
      WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Drawing not found'; END IF;
  END IF;
  RETURN out_id;
END $$;

-- Adds a revision: it becomes current and the one before is marked superseded.
CREATE OR REPLACE FUNCTION projects.add_drawing_revision(p_tenant UUID, p_drawing UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d projects.drawings; out_id UUID;
  v_rev TEXT := left(btrim(coalesce(p_data->>'revision', '')), 20);
  v_purpose TEXT := coalesce(nullif(p_data->>'purpose', ''), 'for_information');
  v_file TEXT := nullif(btrim(coalesce(p_data->>'file_path', '')), '');
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO d FROM projects.drawings WHERE id = p_drawing AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Drawing not found'; END IF;
  IF v_rev = '' THEN RAISE EXCEPTION 'Give the revision a code, such as P1 or C02'; END IF;
  IF v_purpose NOT IN ('preliminary', 'for_information', 'for_approval', 'for_tender', 'for_construction', 'as_built') THEN
    RAISE EXCEPTION 'Pick what the revision is issued for';
  END IF;
  IF EXISTS (SELECT 1 FROM projects.drawing_revisions WHERE drawing_id = d.id AND lower(revision) = lower(v_rev)) THEN
    RAISE EXCEPTION 'Revision % is already on this drawing', v_rev;
  END IF;
  IF v_file IS NOT NULL THEN PERFORM projects.check_project_files(p_tenant, d.project_id, ARRAY[v_file]); END IF;
  UPDATE projects.drawing_revisions SET status = 'superseded', superseded_at = now() WHERE drawing_id = d.id AND status = 'current';
  INSERT INTO projects.drawing_revisions (tenant_id, drawing_id, revision, revision_date, purpose, description, file_path, created_by)
    VALUES (p_tenant, d.id, v_rev, coalesce(nullif(p_data->>'revision_date', '')::date, current_date), v_purpose,
      left(coalesce(btrim(p_data->>'description'), ''), 2000), v_file, auth.uid())
    RETURNING id INTO out_id;
  UPDATE projects.drawings SET updated_at = now() WHERE id = d.id;
  RETURN out_id;
END $$;

-- Removes the newest revision when it was never issued; the previous one becomes current again. Returns the file path.
CREATE OR REPLACE FUNCTION projects.delete_drawing_revision(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r projects.drawing_revisions; prev UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO r FROM projects.drawing_revisions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Revision not found'; END IF;
  IF r.status <> 'current' THEN RAISE EXCEPTION 'Only the current revision can be removed'; END IF;
  IF EXISTS (SELECT 1 FROM projects.transmittal_items WHERE drawing_revision_id = r.id) THEN
    RAISE EXCEPTION 'This revision was issued on a transmittal, so it stays on record; add a new revision instead';
  END IF;
  DELETE FROM projects.drawing_revisions WHERE id = r.id;
  SELECT id INTO prev FROM projects.drawing_revisions WHERE drawing_id = r.drawing_id ORDER BY created_at DESC LIMIT 1;
  IF prev IS NOT NULL THEN
    UPDATE projects.drawing_revisions SET status = 'current', superseded_at = NULL WHERE id = prev;
  END IF;
  UPDATE projects.drawings SET updated_at = now() WHERE id = r.drawing_id;
  RETURN jsonb_build_object('id', r.id, 'file_path', r.file_path);
END $$;

-- A drawing that was never issued can be deleted. Returns its file paths.
CREATE OR REPLACE FUNCTION projects.delete_drawing(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d projects.drawings; v_files TEXT[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO d FROM projects.drawings WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Drawing not found'; END IF;
  IF EXISTS (SELECT 1 FROM projects.transmittal_items i JOIN projects.drawing_revisions r ON r.id = i.drawing_revision_id WHERE r.drawing_id = d.id) THEN
    RAISE EXCEPTION 'This drawing was issued on a transmittal, so it stays on the register';
  END IF;
  SELECT coalesce(array_agg(file_path) FILTER (WHERE file_path IS NOT NULL), '{}') INTO v_files FROM projects.drawing_revisions WHERE drawing_id = d.id;
  DELETE FROM projects.drawings WHERE id = d.id;
  RETURN jsonb_build_object('id', d.id, 'files', to_jsonb(v_files));
END $$;

-- ---------- Transmittals ----------

CREATE OR REPLACE FUNCTION projects.transmittals_list(p_tenant UUID, p_project UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_project UUID;
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF p_project IS NOT NULL THEN v_project := (projects.get_project(p_tenant, p_project)).id; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'project_id', t.project_id, 'project_number', p.number, 'project_name', p.name,
      'number', t.number, 'code', 'TR-' || lpad(t.number::text, 3, '0'), 'subject', t.subject, 'purpose', t.purpose, 'sent_on', t.sent_on,
      'method', t.method, 'recipients', t.recipients, 'note', t.note,
      'sent_by_name', CASE WHEN t.sent_by IS NOT NULL THEN projects.person_name(p_tenant, t.sent_by) END,
      'can_delete', projects.can_plan(p_tenant, t.project_id),
      'items', coalesce((SELECT jsonb_agg(jsonb_build_object('copies', i.copies,
          'kind', CASE WHEN i.drawing_revision_id IS NOT NULL THEN 'drawing' ELSE 'submittal' END,
          'label', CASE WHEN i.drawing_revision_id IS NOT NULL THEN d.number || ' rev ' || r.revision || ' ' || d.title
            ELSE projects.submittal_code(s.number) || ' rev ' || i.submittal_revision || ' ' || s.title END,
          'file_path', CASE WHEN i.drawing_revision_id IS NOT NULL THEN r.file_path END,
          'revision_status', r.status) ORDER BY d.number NULLS LAST, s.number)
        FROM projects.transmittal_items i
        LEFT JOIN projects.drawing_revisions r ON r.id = i.drawing_revision_id
        LEFT JOIN projects.drawings d ON d.id = r.drawing_id
        LEFT JOIN projects.submittals s ON s.id = i.submittal_id
        WHERE i.transmittal_id = t.id), '[]'::jsonb)
    ) ORDER BY t.sent_on DESC, t.number DESC)
    FROM projects.transmittals t JOIN projects.projects p ON p.id = t.project_id
    WHERE t.tenant_id = p_tenant AND (v_project IS NULL OR t.project_id = v_project)), '[]'::jsonb);
END $$;

-- Records an issued transmittal. p_data: subject, purpose, sent_on, method, note,
-- recipients [{name, company, email, user_id}], drawing_revision_ids [], submittal_ids [], copies.
-- Submittal items carry the submittal's current revision. Internal recipients (user_id) get a bell.
CREATE OR REPLACE FUNCTION projects.save_transmittal(p_tenant UUID, p_project UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; t projects.transmittals; v_recipients JSONB := '[]'::jsonb; x JSONB; n_items INT;
  v_purpose TEXT := coalesce(nullif(p_data->>'purpose', ''), 'for_information');
  v_method TEXT := coalesce(nullif(p_data->>'method', ''), 'email');
  v_copies INT := greatest(1, least(100, coalesce(nullif(p_data->>'copies', '')::int, 1)));
  v_drevs UUID[]; v_subs UUID[]; v_users UUID[];
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF coalesce(btrim(p_data->>'subject'), '') = '' THEN RAISE EXCEPTION 'Give the transmittal a subject'; END IF;
  IF v_purpose NOT IN ('for_information', 'for_review', 'for_approval', 'for_construction', 'for_tender', 'returned_reviewed', 'as_requested') THEN
    RAISE EXCEPTION 'Pick what it is sent for';
  END IF;
  IF v_method NOT IN ('email', 'hand', 'post', 'courier', 'portal') THEN RAISE EXCEPTION 'Pick how it was sent'; END IF;

  FOR x IN SELECT * FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_data->'recipients') = 'array' THEN p_data->'recipients' ELSE '[]'::jsonb END) LOOP
    CONTINUE WHEN coalesce(btrim(x->>'name'), '') = '' AND coalesce(btrim(x->>'email'), '') = '' AND coalesce(x->>'user_id', '') = '';
    IF nullif(x->>'user_id', '') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = (x->>'user_id')::uuid) THEN
      RAISE EXCEPTION 'A recipient is not on your team';
    END IF;
    IF coalesce(btrim(x->>'email'), '') <> '' AND btrim(x->>'email') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
      RAISE EXCEPTION 'Check the email address %', btrim(x->>'email');
    END IF;
    v_recipients := v_recipients || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'name', coalesce(nullif(left(btrim(coalesce(x->>'name', '')), 200), ''),
        CASE WHEN nullif(x->>'user_id', '') IS NOT NULL THEN projects.person_name(p_tenant, (x->>'user_id')::uuid) END, btrim(x->>'email')),
      'company', nullif(left(btrim(coalesce(x->>'company', '')), 200), ''),
      'email', nullif(left(lower(btrim(coalesce(x->>'email', ''))), 200), ''),
      'user_id', nullif(x->>'user_id', ''))));
  END LOOP;
  IF jsonb_array_length(v_recipients) = 0 THEN RAISE EXCEPTION 'Add at least one recipient'; END IF;
  IF jsonb_array_length(v_recipients) > 50 THEN RAISE EXCEPTION 'Add up to 50 recipients'; END IF;

  SELECT coalesce(array_agg(DISTINCT v::uuid), '{}') INTO v_drevs FROM jsonb_array_elements_text(
    CASE WHEN jsonb_typeof(p_data->'drawing_revision_ids') = 'array' THEN p_data->'drawing_revision_ids' ELSE '[]'::jsonb END) v WHERE v <> '';
  SELECT coalesce(array_agg(DISTINCT v::uuid), '{}') INTO v_subs FROM jsonb_array_elements_text(
    CASE WHEN jsonb_typeof(p_data->'submittal_ids') = 'array' THEN p_data->'submittal_ids' ELSE '[]'::jsonb END) v WHERE v <> '';
  IF coalesce(array_length(v_drevs, 1), 0) + coalesce(array_length(v_subs, 1), 0) = 0 THEN RAISE EXCEPTION 'Pick what you are sending'; END IF;
  IF coalesce(array_length(v_drevs, 1), 0) + coalesce(array_length(v_subs, 1), 0) > 200 THEN RAISE EXCEPTION 'Send up to 200 items on one transmittal'; END IF;
  IF (SELECT count(*) FROM projects.drawing_revisions r JOIN projects.drawings d ON d.id = r.drawing_id
      WHERE r.id = ANY (v_drevs) AND d.project_id = p.id AND r.tenant_id = p_tenant) <> coalesce(array_length(v_drevs, 1), 0) THEN
    RAISE EXCEPTION 'A drawing does not belong to this project';
  END IF;
  IF (SELECT count(*) FROM projects.submittals s WHERE s.id = ANY (v_subs) AND s.project_id = p.id AND s.tenant_id = p_tenant)
      <> coalesce(array_length(v_subs, 1), 0) THEN
    RAISE EXCEPTION 'A submittal does not belong to this project';
  END IF;

  INSERT INTO projects.transmittals (tenant_id, project_id, number, subject, purpose, sent_on, method, recipients, note, sent_by)
    VALUES (p_tenant, p.id, (SELECT coalesce(max(number), 0) + 1 FROM projects.transmittals WHERE project_id = p.id),
      left(btrim(p_data->>'subject'), 200), v_purpose, coalesce(nullif(p_data->>'sent_on', '')::date, current_date), v_method,
      v_recipients, left(coalesce(btrim(p_data->>'note'), ''), 2000), auth.uid())
    RETURNING * INTO t;
  INSERT INTO projects.transmittal_items (tenant_id, transmittal_id, drawing_revision_id, copies)
    SELECT p_tenant, t.id, r, v_copies FROM unnest(v_drevs) r;
  INSERT INTO projects.transmittal_items (tenant_id, transmittal_id, submittal_id, submittal_revision, copies)
    SELECT p_tenant, t.id, s.id, s.revision, v_copies FROM projects.submittals s WHERE s.id = ANY (v_subs);
  INSERT INTO projects.submittal_events (tenant_id, submittal_id, revision, action, note, by_user)
    SELECT p_tenant, s.id, s.revision, 'transmittal', 'TR-' || lpad(t.number::text, 3, '0') || ' ' || t.subject, auth.uid()
    FROM projects.submittals s WHERE s.id = ANY (v_subs);
  GET DIAGNOSTICS n_items = ROW_COUNT;

  SELECT coalesce(array_agg((r->>'user_id')::uuid), '{}') INTO v_users FROM jsonb_array_elements(v_recipients) r WHERE r ? 'user_id';
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, m.user_id, left('Transmittal TR-' || lpad(t.number::text, 3, '0') || ': ' || t.subject, 200),
    left(p.number || ' ' || p.name || '. ' || (coalesce(array_length(v_drevs, 1), 0) + coalesce(array_length(v_subs, 1), 0)) || ' item(s) sent to you.', 1000),
    '/saas/projects/drawings?project=' || p.id || '&tab=transmittals', 'transmittal:' || t.id
  FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = ANY (v_users) AND m.user_id IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;

  RETURN jsonb_build_object('id', t.id, 'number', t.number, 'code', 'TR-' || lpad(t.number::text, 3, '0'));
END $$;

-- A transmittal recorded by mistake can be deleted by the project manager or an admin.
CREATE OR REPLACE FUNCTION projects.delete_transmittal(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t projects.transmittals;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO t FROM projects.transmittals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Transmittal not found'; END IF;
  IF NOT projects.can_plan(p_tenant, t.project_id) THEN RAISE EXCEPTION 'Only the project manager or an admin can delete a transmittal'; END IF;
  DELETE FROM projects.transmittals WHERE id = t.id;
END $$;

-- ---------- Daily overdue review alerts ----------

CREATE OR REPLACE FUNCTION projects.submittal_alerts()
RETURNS INTEGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  WITH due AS (
    SELECT s.*, p.number AS project_number, p.manager_id FROM projects.submittals s JOIN projects.projects p ON p.id = s.project_id
    WHERE s.status IN ('submitted', 'under_review') AND s.due_date < current_date
  ), people AS (
    SELECT d.id, d.tenant_id, u AS user_id FROM due d, unnest(d.reviewer_ids || CASE WHEN d.approver_id IS NULL THEN '{}'::uuid[] ELSE ARRAY[d.approver_id] END) u
    UNION
    SELECT d.id, d.tenant_id, m.user_id FROM due d JOIN public.tenant_members m ON m.tenant_id = d.tenant_id
      WHERE coalesce(array_length(d.reviewer_ids, 1), 0) = 0 AND d.approver_id IS NULL
        AND (m.user_id = d.manager_id OR m.role IN ('owner', 'admin'))
  )
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT d.tenant_id, pe.user_id, left('Submittal review overdue: ' || projects.submittal_code(d.number) || ' ' || d.title, 200),
    left(d.project_number || '. Revision ' || d.revision || ' was due on ' || to_char(d.due_date, 'FMDy DD Mon YYYY')
      || ' (' || (current_date - d.due_date) || ' day(s) late). Record the review or move the due date.', 1000),
    '/saas/projects/submittals?project=' || d.project_id || '&submittal=' || d.id,
    'submittal-overdue:' || d.id || ':' || d.revision || ':' || d.due_date
  FROM due d JOIN people pe ON pe.id = d.id
  JOIN public.tenant_members m ON m.tenant_id = d.tenant_id AND m.user_id = pe.user_id
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

SELECT cron.unschedule('projects-submittal-alerts') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'projects-submittal-alerts');
SELECT cron.schedule('projects-submittal-alerts', '35 6 * * *', 'SELECT projects.submittal_alerts()');

-- ---------- Storage: private project-files bucket, <tenant>/<project>/<file> ----------

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  VALUES ('project-files', 'project-files', false, 26214400, ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp',
    'image/vnd.dwg', 'application/acad', 'application/x-dwg', 'image/vnd.dxf', 'application/dxf',
    'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'application/zip', 'application/x-zip-compressed'])
  ON CONFLICT (id) DO NOTHING;

-- Editors (anyone but a viewer) upload, up to 2 GB per workspace. Same folder rule as the site diary.
CREATE OR REPLACE FUNCTION projects.can_upload_project_file(p_name TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects := projects.diary_file_project(p_name);
BEGIN
  IF p.id IS NULL THEN RETURN false; END IF;
  RETURN coalesce(projects.role_of(p.tenant_id) <> 'viewer', false)
    AND (SELECT coalesce(sum(coalesce((metadata->>'size')::bigint, 0)), 0) FROM storage.objects
         WHERE bucket_id = 'project-files' AND name LIKE p.tenant_id::text || '/%') < 2147483648;
END $$;

CREATE OR REPLACE FUNCTION projects.can_read_project_file(p_name TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects := projects.diary_file_project(p_name);
BEGIN
  RETURN p.id IS NOT NULL AND coalesce(projects.is_member(p.tenant_id), false);
END $$;

-- A file can be removed only while no submittal revision that was submitted, and no issued drawing revision, uses it.
CREATE OR REPLACE FUNCTION projects.can_delete_project_file(p_name TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN projects.can_upload_project_file(p_name)
    AND NOT EXISTS (SELECT 1 FROM projects.submittal_revisions r WHERE p_name = ANY (r.files) AND r.submitted_at IS NOT NULL)
    AND NOT EXISTS (SELECT 1 FROM projects.drawing_revisions r JOIN projects.transmittal_items i ON i.drawing_revision_id = r.id WHERE r.file_path = p_name);
END $$;

DROP POLICY IF EXISTS project_files_upload ON storage.objects;
DROP POLICY IF EXISTS project_files_read ON storage.objects;
DROP POLICY IF EXISTS project_files_delete ON storage.objects;
CREATE POLICY project_files_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'project-files' AND projects.can_upload_project_file(name));
CREATE POLICY project_files_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'project-files' AND projects.can_read_project_file(name));
CREATE POLICY project_files_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'project-files' AND projects.can_delete_project_file(name));

-- ---------- Grants ----------

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'projects.submittals_list(uuid,uuid)', 'projects.submittal_detail(uuid,uuid)', 'projects.save_submittal(uuid,uuid,uuid,jsonb)',
    'projects.submittal_action(uuid,uuid,text,text)', 'projects.delete_submittal(uuid,uuid)',
    'projects.drawings_list(uuid,uuid)', 'projects.save_drawing(uuid,uuid,uuid,jsonb)', 'projects.add_drawing_revision(uuid,uuid,jsonb)',
    'projects.delete_drawing_revision(uuid,uuid)', 'projects.delete_drawing(uuid,uuid)',
    'projects.transmittals_list(uuid,uuid)', 'projects.save_transmittal(uuid,uuid,jsonb)', 'projects.delete_transmittal(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'projects.check_project_files(uuid,uuid,text[])', 'projects.submittal_log(projects.submittals,text,text,text,text)',
    'projects.submittal_ring(projects.submittals,uuid[],text,text,text)', 'projects.submittal_alerts()'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  -- Storage policies run as the caller
  FOREACH f IN ARRAY ARRAY['projects.can_upload_project_file(text)', 'projects.can_read_project_file(text)', 'projects.can_delete_project_file(text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
