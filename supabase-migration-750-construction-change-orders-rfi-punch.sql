-- 750: Construction change orders (variations), RFIs and punch list / snagging, inside Projects.
-- Approved change orders add a "Variations" BOQ line (so they are billable through progress claims),
-- raise the contract value when one is set, raise the project budget by the variation cost and push the end date.

CREATE TABLE IF NOT EXISTS projects.change_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  title TEXT NOT NULL,
  reason TEXT NOT NULL DEFAULT 'client_request' CHECK (reason IN ('client_request', 'design_change', 'site_condition', 'omission', 'regulatory', 'other')),
  description TEXT NOT NULL DEFAULT '',
  amount NUMERIC(16,2) NOT NULL DEFAULT 0,
  cost NUMERIC(16,2) NOT NULL DEFAULT 0,
  days INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'rejected')),
  client_name TEXT,
  decision_note TEXT,
  decided_by UUID,
  decided_at TIMESTAMP,
  boq_line_id UUID REFERENCES projects.boq_lines(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, number)
);

CREATE TABLE IF NOT EXISTS projects.rfis (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  subject TEXT NOT NULL,
  question TEXT NOT NULL DEFAULT '',
  assignee_id UUID,
  due_date DATE,
  cost_impact BOOLEAN NOT NULL DEFAULT false,
  schedule_impact BOOLEAN NOT NULL DEFAULT false,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'answered', 'closed')),
  answer TEXT,
  answered_by UUID,
  answered_at TIMESTAMP,
  photos TEXT[] NOT NULL DEFAULT '{}',
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, number)
);

CREATE TABLE IF NOT EXISTS projects.punch_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  location TEXT NOT NULL DEFAULT '',
  trade TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL,
  priority TEXT NOT NULL DEFAULT 'normal' CHECK (priority IN ('low', 'normal', 'high')),
  assignee_id UUID,
  due_date DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'ready', 'closed')),
  photos TEXT[] NOT NULL DEFAULT '{}',
  closed_by UUID,
  closed_at TIMESTAMP,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, number)
);

CREATE INDEX IF NOT EXISTS change_orders_tenant_idx ON projects.change_orders (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS rfis_tenant_idx ON projects.rfis (tenant_id, project_id);
CREATE INDEX IF NOT EXISTS punch_items_tenant_idx ON projects.punch_items (tenant_id, project_id);
ALTER TABLE projects.change_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.rfis ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.punch_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.change_orders, projects.rfis, projects.punch_items FROM anon, authenticated;

-- ---------- Change orders ----------

CREATE OR REPLACE FUNCTION projects.change_orders_list(p_tenant UUID, p_project UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; manager BOOLEAN := projects.is_manager(p_tenant);
BEGIN
  PERFORM projects.require_member(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  RETURN jsonb_build_object(
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'can_decide', projects.can_plan(p_tenant, p.id),
    'can_see_cost', manager,
    'approved_amount', (SELECT coalesce(sum(amount), 0) FROM projects.change_orders WHERE project_id = p.id AND status = 'approved'),
    'pending_amount', (SELECT coalesce(sum(amount), 0) FROM projects.change_orders WHERE project_id = p.id AND status IN ('draft', 'submitted')),
    'approved_days', (SELECT coalesce(sum(days), 0) FROM projects.change_orders WHERE project_id = p.id AND status = 'approved'),
    'orders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'number', c.number, 'title', c.title, 'reason', c.reason,
        'description', c.description, 'amount', c.amount, 'cost', CASE WHEN manager THEN c.cost END, 'days', c.days, 'status', c.status,
        'client_name', c.client_name, 'decision_note', c.decision_note, 'decided_at', c.decided_at, 'boq_line_id', c.boq_line_id,
        'created_at', c.created_at) ORDER BY c.number DESC) FROM projects.change_orders c WHERE c.project_id = p.id), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION projects.save_change_order(p_tenant UUID, p_project UUID, p_id UUID, p_title TEXT, p_reason TEXT,
  p_description TEXT, p_amount NUMERIC, p_cost NUMERIC, p_days INTEGER)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; out_id UUID; cur projects.change_orders;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF coalesce(btrim(p_title), '') = '' THEN RAISE EXCEPTION 'Give the change order a title'; END IF;
  IF coalesce(p_days, 0) < -365 OR coalesce(p_days, 0) > 3650 THEN RAISE EXCEPTION 'Time extension looks wrong'; END IF;
  IF coalesce(p_cost, 0) < 0 THEN RAISE EXCEPTION 'Cost cannot be negative'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO projects.change_orders (tenant_id, project_id, number, title, reason, description, amount, cost, days, created_by)
      VALUES (p_tenant, p.id, (SELECT coalesce(max(number), 0) + 1 FROM projects.change_orders WHERE project_id = p.id),
        left(btrim(p_title), 200), coalesce(p_reason, 'client_request'), left(coalesce(btrim(p_description), ''), 5000),
        round(coalesce(p_amount, 0), 2), round(coalesce(p_cost, 0), 2), coalesce(p_days, 0), auth.uid())
      RETURNING id INTO out_id;
  ELSE
    SELECT * INTO cur FROM projects.change_orders WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Change order not found'; END IF;
    IF cur.status IN ('approved', 'rejected') THEN RAISE EXCEPTION 'A decided change order cannot be edited; raise a new one'; END IF;
    UPDATE projects.change_orders SET title = left(btrim(p_title), 200), reason = coalesce(p_reason, reason),
      description = left(coalesce(btrim(p_description), ''), 5000), amount = round(coalesce(p_amount, 0), 2),
      cost = CASE WHEN projects.is_manager(p_tenant) THEN round(coalesce(p_cost, 0), 2) ELSE cost END,
      days = coalesce(p_days, 0), updated_at = now()
      WHERE id = cur.id RETURNING id INTO out_id;
  END IF;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION projects.submit_change_order(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  UPDATE projects.change_orders SET status = 'submitted', updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a draft change order can be sent to the client'; END IF;
END $$;

-- Records the client's decision. Approval makes the variation part of the contract.
CREATE OR REPLACE FUNCTION projects.decide_change_order(p_tenant UUID, p_id UUID, p_approve BOOLEAN, p_client_name TEXT, p_note TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c projects.change_orders; line_id UUID;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO c FROM projects.change_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Change order not found'; END IF;
  IF NOT projects.can_plan(p_tenant, c.project_id) THEN RAISE EXCEPTION 'Only the project manager or an admin can record the client decision'; END IF;
  IF c.status NOT IN ('draft', 'submitted') THEN RAISE EXCEPTION 'This change order is already %', c.status; END IF;
  IF p_approve AND coalesce(btrim(p_client_name), '') = '' THEN RAISE EXCEPTION 'Name the client who approved it'; END IF;
  PERFORM projects.get_project(p_tenant, c.project_id, true);

  IF p_approve THEN
    INSERT INTO projects.boq_lines (tenant_id, project_id, section, description, unit, quantity, rate, actual_cost, sort)
      VALUES (p_tenant, c.project_id, 'Variations', left('CO-' || lpad(c.number::text, 3, '0') || ' ' || c.title, 500), 'item', 1, c.amount, 0,
        (SELECT coalesce(max(sort), 0) + 1 FROM projects.boq_lines WHERE project_id = c.project_id))
      RETURNING id INTO line_id;
    UPDATE projects.contract_terms SET contract_value = contract_value + c.amount, updated_at = now()
      WHERE project_id = c.project_id AND contract_value IS NOT NULL;
    UPDATE projects.projects SET budget_amount = CASE WHEN c.cost > 0 THEN coalesce(budget_amount, 0) + c.cost ELSE budget_amount END,
      fixed_price = CASE WHEN fixed_price IS NOT NULL THEN fixed_price + c.amount ELSE fixed_price END,
      end_date = CASE WHEN end_date IS NOT NULL AND c.days <> 0 THEN end_date + c.days ELSE end_date END,
      updated_at = now()
      WHERE id = c.project_id;
  END IF;
  UPDATE projects.change_orders SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    client_name = nullif(left(btrim(coalesce(p_client_name, '')), 200), ''), decision_note = nullif(left(btrim(coalesce(p_note, '')), 2000), ''),
    decided_by = auth.uid(), decided_at = now(), boq_line_id = line_id, updated_at = now()
    WHERE id = c.id;
  RETURN jsonb_build_object('status', CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, 'boq_line_id', line_id);
END $$;

CREATE OR REPLACE FUNCTION projects.delete_change_order(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.change_orders WHERE id = p_id AND tenant_id = p_tenant AND status IN ('draft', 'rejected');
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a draft or rejected change order can be deleted'; END IF;
END $$;

-- ---------- RFIs and punch list ----------

CREATE OR REPLACE FUNCTION projects.site_issues(p_tenant UUID, p_project UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects;
BEGIN
  PERFORM projects.require_member(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  RETURN jsonb_build_object(
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'rfis', coalesce((SELECT jsonb_agg(to_jsonb(r) - 'tenant_id' || jsonb_build_object(
        'assignee_name', CASE WHEN r.assignee_id IS NOT NULL THEN projects.person_name(p_tenant, r.assignee_id) END,
        'overdue', r.status = 'open' AND r.due_date < current_date) ORDER BY r.number DESC)
        FROM projects.rfis r WHERE r.project_id = p.id), '[]'::jsonb),
    'punch', coalesce((SELECT jsonb_agg(to_jsonb(i) - 'tenant_id' || jsonb_build_object(
        'assignee_name', CASE WHEN i.assignee_id IS NOT NULL THEN projects.person_name(p_tenant, i.assignee_id) END,
        'overdue', i.status <> 'closed' AND i.due_date < current_date) ORDER BY (i.status = 'closed'), i.number DESC)
        FROM projects.punch_items i WHERE i.project_id = p.id), '[]'::jsonb)
  );
END $$;

CREATE OR REPLACE FUNCTION projects.check_issue_refs(p_tenant UUID, p_project UUID, p_assignee UUID, p_photos TEXT[])
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_assignee IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_assignee) THEN
    RAISE EXCEPTION 'Assign it to someone on your team';
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_photos, '{}')) ph WHERE ph NOT LIKE p_tenant::text || '/' || p_project::text || '/%') THEN
    RAISE EXCEPTION 'A photo does not belong to this project';
  END IF;
  IF coalesce(array_length(p_photos, 1), 0) > 20 THEN RAISE EXCEPTION 'Add up to 20 photos'; END IF;
END $$;

CREATE OR REPLACE FUNCTION projects.save_rfi(p_tenant UUID, p_project UUID, p_id UUID, p_subject TEXT, p_question TEXT,
  p_assignee UUID, p_due DATE, p_cost_impact BOOLEAN, p_schedule_impact BOOLEAN, p_photos TEXT[])
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; out_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF coalesce(btrim(p_subject), '') = '' THEN RAISE EXCEPTION 'Give the RFI a subject'; END IF;
  PERFORM projects.check_issue_refs(p_tenant, p.id, p_assignee, p_photos);
  IF p_id IS NULL THEN
    INSERT INTO projects.rfis (tenant_id, project_id, number, subject, question, assignee_id, due_date, cost_impact, schedule_impact, photos, created_by)
      VALUES (p_tenant, p.id, (SELECT coalesce(max(number), 0) + 1 FROM projects.rfis WHERE project_id = p.id), left(btrim(p_subject), 200),
        left(coalesce(btrim(p_question), ''), 5000), p_assignee, p_due, coalesce(p_cost_impact, false), coalesce(p_schedule_impact, false),
        coalesce(p_photos, '{}'), auth.uid())
      RETURNING id INTO out_id;
  ELSE
    UPDATE projects.rfis SET subject = left(btrim(p_subject), 200), question = left(coalesce(btrim(p_question), ''), 5000), assignee_id = p_assignee,
      due_date = p_due, cost_impact = coalesce(p_cost_impact, false), schedule_impact = coalesce(p_schedule_impact, false),
      photos = coalesce(p_photos, '{}'), updated_at = now()
      WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id AND status <> 'closed' RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'RFI not found or already closed'; END IF;
  END IF;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION projects.answer_rfi(p_tenant UUID, p_id UUID, p_answer TEXT, p_close BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF coalesce(btrim(p_answer), '') = '' AND NOT coalesce(p_close, false) THEN RAISE EXCEPTION 'Write the answer'; END IF;
  UPDATE projects.rfis SET answer = coalesce(nullif(left(btrim(coalesce(p_answer, '')), 5000), ''), answer),
    answered_by = coalesce(answered_by, auth.uid()), answered_at = coalesce(answered_at, now()),
    status = CASE WHEN coalesce(p_close, false) THEN 'closed' ELSE 'answered' END, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant AND status <> 'closed';
  IF NOT FOUND THEN RAISE EXCEPTION 'RFI not found or already closed'; END IF;
END $$;

CREATE OR REPLACE FUNCTION projects.save_punch_item(p_tenant UUID, p_project UUID, p_id UUID, p_location TEXT, p_trade TEXT,
  p_description TEXT, p_priority TEXT, p_assignee UUID, p_due DATE, p_photos TEXT[])
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; out_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project, true);
  IF coalesce(btrim(p_description), '') = '' THEN RAISE EXCEPTION 'Describe the defect'; END IF;
  PERFORM projects.check_issue_refs(p_tenant, p.id, p_assignee, p_photos);
  IF p_id IS NULL THEN
    INSERT INTO projects.punch_items (tenant_id, project_id, number, location, trade, description, priority, assignee_id, due_date, photos, created_by)
      VALUES (p_tenant, p.id, (SELECT coalesce(max(number), 0) + 1 FROM projects.punch_items WHERE project_id = p.id),
        left(coalesce(btrim(p_location), ''), 200), left(coalesce(btrim(p_trade), ''), 100), left(btrim(p_description), 2000),
        coalesce(p_priority, 'normal'), p_assignee, p_due, coalesce(p_photos, '{}'), auth.uid())
      RETURNING id INTO out_id;
  ELSE
    UPDATE projects.punch_items SET location = left(coalesce(btrim(p_location), ''), 200), trade = left(coalesce(btrim(p_trade), ''), 100),
      description = left(btrim(p_description), 2000), priority = coalesce(p_priority, priority), assignee_id = p_assignee, due_date = p_due,
      photos = coalesce(p_photos, '{}'), updated_at = now()
      WHERE id = p_id AND tenant_id = p_tenant AND project_id = p.id RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Snag not found'; END IF;
  END IF;
  RETURN out_id;
END $$;

-- open -> ready (trade says fixed) -> closed (checked and signed off). Closing needs a planner.
CREATE OR REPLACE FUNCTION projects.set_punch_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i projects.punch_items;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_status NOT IN ('open', 'ready', 'closed') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  SELECT * INTO i FROM projects.punch_items WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Snag not found'; END IF;
  IF p_status = 'closed' AND NOT projects.can_plan(p_tenant, i.project_id) THEN RAISE EXCEPTION 'Only the project manager or an admin can close out a snag'; END IF;
  UPDATE projects.punch_items SET status = p_status,
    closed_by = CASE WHEN p_status = 'closed' THEN auth.uid() END, closed_at = CASE WHEN p_status = 'closed' THEN now() END, updated_at = now()
    WHERE id = i.id;
END $$;

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'projects.change_orders_list(uuid,uuid)', 'projects.save_change_order(uuid,uuid,uuid,text,text,text,numeric,numeric,integer)',
    'projects.submit_change_order(uuid,uuid)', 'projects.decide_change_order(uuid,uuid,boolean,text,text)', 'projects.delete_change_order(uuid,uuid)',
    'projects.site_issues(uuid,uuid)', 'projects.save_rfi(uuid,uuid,uuid,text,text,uuid,date,boolean,boolean,text[])',
    'projects.answer_rfi(uuid,uuid,text,boolean)', 'projects.save_punch_item(uuid,uuid,uuid,text,text,text,text,uuid,date,text[])',
    'projects.set_punch_status(uuid,uuid,text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
  REVOKE ALL ON FUNCTION projects.check_issue_refs(uuid,uuid,uuid,text[]) FROM PUBLIC, anon, authenticated;
END $$;
