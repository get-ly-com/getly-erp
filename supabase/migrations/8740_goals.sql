-- 8740 Goals / OKRs (wave 2): goals with key results fed by manual check-ins, tasks, projects, milestones
-- or a few real ERP numbers (read-only, tenant-checked). Progress rolls up; status is rule-based.

CREATE TABLE IF NOT EXISTS projects.goals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
  description text CHECK (length(description) <= 5000),
  owner_id uuid,
  project_id uuid REFERENCES projects.projects(id) ON DELETE SET NULL,
  start_date date NOT NULL DEFAULT current_date,
  due_date date,
  target_type text NOT NULL DEFAULT 'number' CHECK (target_type IN ('number', 'percent', 'yes_no', 'tasks_done')),
  start_value numeric NOT NULL DEFAULT 0,
  target_value numeric NOT NULL DEFAULT 100,
  current_value numeric NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (due_date IS NULL OR due_date >= start_date)
);
CREATE TABLE IF NOT EXISTS projects.goal_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  goal_id uuid NOT NULL REFERENCES projects.goals(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
  kind text NOT NULL CHECK (kind IN ('manual', 'task', 'project', 'milestone', 'erp')),
  ref_id uuid,
  erp_source text CHECK (erp_source IN ('paid_this_quarter', 'new_customers_quarter', 'open_deals_value', 'hours_logged_quarter')),
  start_value numeric NOT NULL DEFAULT 0,
  target_value numeric NOT NULL DEFAULT 100,
  current_value numeric NOT NULL DEFAULT 0,
  position integer NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS projects.goal_checkins (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  goal_id uuid NOT NULL REFERENCES projects.goals(id) ON DELETE CASCADE,
  key_id uuid REFERENCES projects.goal_keys(id) ON DELETE SET NULL,
  value numeric,
  progress numeric NOT NULL,
  note text CHECK (length(note) <= 2000),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS goals_tenant_idx ON projects.goals (tenant_id, due_date);
CREATE INDEX IF NOT EXISTS goal_keys_goal_idx ON projects.goal_keys (goal_id);
CREATE INDEX IF NOT EXISTS goal_checkins_goal_idx ON projects.goal_checkins (goal_id, created_at DESC);
ALTER TABLE projects.goals ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.goal_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.goal_checkins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON projects.goals, projects.goal_keys, projects.goal_checkins FROM anon, authenticated;

-- The only ERP numbers goals may read. Read-only and always filtered by the tenant.
CREATE OR REPLACE FUNCTION projects.goal_erp_value(p_tenant uuid, p_source text)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE q date := date_trunc('quarter', current_date)::date;
BEGIN
  RETURN CASE p_source
    WHEN 'paid_this_quarter' THEN (SELECT coalesce(sum(coalesce(py.base_amount, py.amount)), 0) FROM accounting.payments py
        WHERE py.tenant_id = p_tenant AND py.invoice_id IS NOT NULL AND py.voided_at IS NULL
          AND coalesce(py.is_write_off, false) = false AND py.payment_date >= q)
    WHEN 'new_customers_quarter' THEN (SELECT count(*) FROM accounting.customers c WHERE c.tenant_id = p_tenant AND c.created_at >= q)
    WHEN 'open_deals_value' THEN (SELECT coalesce(sum(d.value), 0) FROM crm.deals d WHERE d.tenant_id = p_tenant AND d.closed_at IS NULL)
    WHEN 'hours_logged_quarter' THEN (SELECT coalesce(sum(e.hours), 0) FROM projects.time_entries e WHERE e.tenant_id = p_tenant AND e.entry_date >= q)
    ELSE 0 END;
END $$;

CREATE OR REPLACE FUNCTION projects.goal_ratio(v numeric, s numeric, t numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path TO '' AS
$$ SELECT round(least(100, greatest(0, CASE WHEN t = s THEN CASE WHEN v >= t THEN 100 ELSE 0 END ELSE (v - s) / (t - s) * 100 END)), 1) $$;

-- Current value and progress (0-100) of one key result
CREATE OR REPLACE FUNCTION projects.goal_key_json(p_tenant uuid, k projects.goal_keys)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v numeric; pr numeric; total integer; done integer;
BEGIN
  IF k.kind = 'task' THEN
    SELECT CASE WHEN s.is_done THEN 100 ELSE 0 END INTO pr FROM projects.tasks t JOIN projects.stages s ON s.id = t.stage_id
      WHERE t.id = k.ref_id AND t.tenant_id = p_tenant;
    v := pr;
  ELSIF k.kind = 'project' THEN
    SELECT count(*), count(*) FILTER (WHERE s.is_done) INTO total, done FROM projects.tasks t JOIN projects.stages s ON s.id = t.stage_id
      WHERE t.project_id = k.ref_id AND t.tenant_id = p_tenant AND t.parent_id IS NULL;
    pr := CASE WHEN total = 0 THEN 0 ELSE round(done * 100.0 / total, 1) END;
    v := pr;
  ELSIF k.kind = 'milestone' THEN
    SELECT CASE WHEN m.reached_at IS NOT NULL THEN 100 ELSE 0 END INTO pr FROM projects.milestones m WHERE m.id = k.ref_id AND m.tenant_id = p_tenant;
    v := pr;
  ELSIF k.kind = 'erp' THEN
    v := projects.goal_erp_value(p_tenant, k.erp_source);
    pr := projects.goal_ratio(v, k.start_value, k.target_value);
  ELSE
    v := k.current_value;
    pr := projects.goal_ratio(v, k.start_value, k.target_value);
  END IF;
  RETURN to_jsonb(k) || jsonb_build_object('value', coalesce(v, 0), 'progress', coalesce(pr, 0));
END $$;

CREATE OR REPLACE FUNCTION projects.goal_json(p_tenant uuid, g projects.goals)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE keys jsonb; pr numeric; expected numeric; st text; total integer; done integer;
BEGIN
  SELECT coalesce(jsonb_agg(projects.goal_key_json(p_tenant, k) ORDER BY k.position, k.name), '[]'::jsonb) INTO keys
    FROM projects.goal_keys k WHERE k.goal_id = g.id;
  IF jsonb_array_length(keys) > 0 THEN
    SELECT round(avg((x->>'progress')::numeric), 1) INTO pr FROM jsonb_array_elements(keys) x;
  ELSIF g.target_type = 'yes_no' THEN pr := CASE WHEN g.current_value >= 1 THEN 100 ELSE 0 END;
  ELSIF g.target_type = 'tasks_done' THEN
    SELECT count(*), count(*) FILTER (WHERE s.is_done) INTO total, done FROM projects.tasks t JOIN projects.stages s ON s.id = t.stage_id
      WHERE t.project_id = g.project_id AND t.tenant_id = p_tenant AND t.parent_id IS NULL;
    pr := CASE WHEN total = 0 THEN 0 ELSE round(done * 100.0 / total, 1) END;
  ELSE pr := projects.goal_ratio(g.current_value, g.start_value, g.target_value);
  END IF;
  pr := coalesce(pr, 0);
  IF pr >= 100 THEN st := 'done';
  ELSIF g.due_date IS NULL THEN st := 'on_track';
  ELSIF current_date > g.due_date THEN st := 'behind';
  ELSE
    expected := least(100, greatest(0, (current_date - g.start_date)::numeric / greatest(1, g.due_date - g.start_date) * 100));
    st := CASE WHEN pr >= expected - 10 THEN 'on_track' WHEN pr >= expected - 25 THEN 'at_risk' ELSE 'behind' END;
  END IF;
  RETURN to_jsonb(g) || jsonb_build_object('keys', keys, 'progress', pr, 'status', st,
    'owner_name', CASE WHEN g.owner_id IS NOT NULL THEN projects.person_name(p_tenant, g.owner_id) END,
    'last_checkin', (SELECT to_jsonb(c) FROM projects.goal_checkins c WHERE c.goal_id = g.id ORDER BY c.created_at DESC LIMIT 1));
END $$;

CREATE OR REPLACE FUNCTION projects.goals_list(p_tenant uuid, p_project uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(projects.goal_json(p_tenant, g) ORDER BY g.due_date NULLS LAST, g.created_at)
    FROM (SELECT * FROM projects.goals WHERE tenant_id = p_tenant AND (p_project IS NULL OR project_id = p_project)
          ORDER BY due_date NULLS LAST LIMIT 200) g), '[]'::jsonb);
END $$;

-- Small summary for dashboards: counts by status and the goals needing attention
CREATE OR REPLACE FUNCTION projects.goals_widget(p_tenant uuid, p_project uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE all_goals jsonb;
BEGIN
  all_goals := projects.goals_list(p_tenant, p_project);
  RETURN jsonb_build_object(
    'total', jsonb_array_length(all_goals),
    'on_track', (SELECT count(*) FROM jsonb_array_elements(all_goals) x WHERE x->>'status' = 'on_track'),
    'at_risk', (SELECT count(*) FROM jsonb_array_elements(all_goals) x WHERE x->>'status' = 'at_risk'),
    'behind', (SELECT count(*) FROM jsonb_array_elements(all_goals) x WHERE x->>'status' = 'behind'),
    'done', (SELECT count(*) FROM jsonb_array_elements(all_goals) x WHERE x->>'status' = 'done'),
    'attention', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x->'id', 'name', x->'name', 'progress', x->'progress', 'status', x->'status', 'due_date', x->'due_date'))
        FROM (SELECT x FROM jsonb_array_elements(all_goals) x WHERE x->>'status' IN ('behind', 'at_risk') LIMIT 5) y), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.save_goal(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE g projects.goals; v text;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.goals WHERE tenant_id = p_tenant) >= 500 THEN RAISE EXCEPTION 'You can keep up to 500 goals'; END IF;
    g.id := gen_random_uuid(); g.tenant_id := p_tenant; g.created_by := auth.uid(); g.start_date := current_date;
    g.target_type := 'number'; g.start_value := 0; g.target_value := 100; g.current_value := 0;
  ELSE
    SELECT * INTO g FROM projects.goals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Goal not found'; END IF;
  END IF;
  IF p_data ? 'name' OR p_id IS NULL THEN
    g.name := projects.txt(p_data->'name', 200, 'the goal name');
    IF g.name IS NULL THEN RAISE EXCEPTION 'Give the goal a name'; END IF;
  END IF;
  IF p_data ? 'description' THEN g.description := projects.txt(p_data->'description', 5000, 'the description'); END IF;
  IF p_data ? 'owner_id' THEN
    g.owner_id := projects.uid(p_data->'owner_id');
    IF g.owner_id IS NOT NULL AND NOT projects.is_person(p_tenant, g.owner_id) THEN RAISE EXCEPTION 'Choose an owner from your team'; END IF;
  END IF;
  IF p_data ? 'project_id' THEN
    g.project_id := projects.uid(p_data->'project_id');
    IF g.project_id IS NOT NULL THEN PERFORM projects.get_project(p_tenant, g.project_id); END IF;
  END IF;
  IF p_data ? 'start_date' THEN g.start_date := coalesce(projects.day(p_data->'start_date', 'start'), current_date); END IF;
  IF p_data ? 'due_date' THEN g.due_date := projects.day(p_data->'due_date', 'due'); END IF;
  IF g.due_date IS NOT NULL AND g.due_date < g.start_date THEN RAISE EXCEPTION 'The due date is before the start date'; END IF;
  IF p_data ? 'target_type' THEN
    v := p_data->>'target_type';
    IF v IS NULL OR v NOT IN ('number', 'percent', 'yes_no', 'tasks_done') THEN RAISE EXCEPTION 'Choose a target type'; END IF;
    g.target_type := v;
  END IF;
  IF g.target_type = 'tasks_done' AND g.project_id IS NULL THEN RAISE EXCEPTION 'Choose the project whose tasks count'; END IF;
  IF p_data ? 'start_value' THEN g.start_value := coalesce(projects.num(p_data->'start_value', 'the starting value', -1e12, 1e12), 0); END IF;
  IF p_data ? 'target_value' THEN g.target_value := coalesce(projects.num(p_data->'target_value', 'the target', -1e12, 1e12), 100); END IF;
  IF p_data ? 'current_value' THEN g.current_value := coalesce(projects.num(p_data->'current_value', 'the current value', -1e12, 1e12), 0); END IF;
  IF p_id IS NULL THEN INSERT INTO projects.goals SELECT g.*;
  ELSE UPDATE projects.goals SET name = g.name, description = g.description, owner_id = g.owner_id, project_id = g.project_id,
    start_date = g.start_date, due_date = g.due_date, target_type = g.target_type, start_value = g.start_value,
    target_value = g.target_value, current_value = g.current_value WHERE id = g.id;
  END IF;
  SELECT * INTO g FROM projects.goals WHERE id = g.id;
  RETURN projects.goal_json(p_tenant, g);
END $$;

CREATE OR REPLACE FUNCTION projects.delete_goal(p_tenant uuid, p_goal uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.goals WHERE id = p_goal AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Goal not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION projects.save_goal_key(p_tenant uuid, p_goal uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE g projects.goals; k projects.goal_keys; v text; ok boolean;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  SELECT * INTO g FROM projects.goals WHERE id = p_goal AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Goal not found'; END IF;
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM projects.goal_keys WHERE goal_id = g.id) >= 20 THEN RAISE EXCEPTION 'A goal can have up to 20 key results'; END IF;
    k.id := gen_random_uuid(); k.tenant_id := p_tenant; k.goal_id := g.id; k.kind := 'manual'; k.start_value := 0; k.target_value := 100; k.current_value := 0;
    k.position := coalesce((SELECT max(position) + 1 FROM projects.goal_keys WHERE goal_id = g.id), 0);
  ELSE
    SELECT * INTO k FROM projects.goal_keys WHERE id = p_id AND goal_id = g.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Key result not found'; END IF;
  END IF;
  IF p_data ? 'name' OR p_id IS NULL THEN
    k.name := projects.txt(p_data->'name', 200, 'the key result');
    IF k.name IS NULL THEN RAISE EXCEPTION 'Give the key result a name'; END IF;
  END IF;
  IF p_data ? 'kind' OR p_id IS NULL THEN
    v := coalesce(p_data->>'kind', 'manual');
    IF v NOT IN ('manual', 'task', 'project', 'milestone', 'erp') THEN RAISE EXCEPTION 'Choose where the number comes from'; END IF;
    k.kind := v;
    k.ref_id := projects.uid(p_data->'ref_id');
    k.erp_source := NULLIF(p_data->>'erp_source', '');
  END IF;
  IF k.kind = 'task' THEN ok := EXISTS (SELECT 1 FROM projects.tasks WHERE id = k.ref_id AND tenant_id = p_tenant);
  ELSIF k.kind = 'project' THEN ok := EXISTS (SELECT 1 FROM projects.projects WHERE id = k.ref_id AND tenant_id = p_tenant);
  ELSIF k.kind = 'milestone' THEN ok := EXISTS (SELECT 1 FROM projects.milestones WHERE id = k.ref_id AND tenant_id = p_tenant);
  ELSIF k.kind = 'erp' THEN ok := k.erp_source IN ('paid_this_quarter', 'new_customers_quarter', 'open_deals_value', 'hours_logged_quarter');
  ELSE ok := true; END IF;
  IF NOT coalesce(ok, false) THEN RAISE EXCEPTION 'Choose what this key result follows'; END IF;
  IF k.kind NOT IN ('manual', 'erp') THEN k.erp_source := NULL; END IF;
  IF k.kind IN ('manual', 'erp') THEN
    IF p_data ? 'start_value' THEN k.start_value := coalesce(projects.num(p_data->'start_value', 'the starting value', -1e12, 1e12), 0); END IF;
    IF p_data ? 'target_value' THEN k.target_value := coalesce(projects.num(p_data->'target_value', 'the target', -1e12, 1e12), 100); END IF;
    IF p_data ? 'current_value' THEN k.current_value := coalesce(projects.num(p_data->'current_value', 'the current value', -1e12, 1e12), 0); END IF;
  END IF;
  IF p_id IS NULL THEN INSERT INTO projects.goal_keys SELECT k.*;
  ELSE UPDATE projects.goal_keys SET name = k.name, kind = k.kind, ref_id = k.ref_id, erp_source = k.erp_source,
    start_value = k.start_value, target_value = k.target_value, current_value = k.current_value WHERE id = k.id;
  END IF;
  RETURN projects.goal_json(p_tenant, g);
END $$;

CREATE OR REPLACE FUNCTION projects.delete_goal_key(p_tenant uuid, p_key uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.goal_keys WHERE id = p_key AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Key result not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $$;

-- A manual update with a note. p_key NULL updates the goal itself.
CREATE OR REPLACE FUNCTION projects.check_in_goal(p_tenant uuid, p_goal uuid, p_key uuid, p_value numeric, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE g projects.goals; j jsonb; n text := nullif(btrim(p_note), '');
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF length(n) > 2000 THEN RAISE EXCEPTION 'Keep the note to 2000 characters'; END IF;
  IF p_value IS NOT NULL AND abs(p_value) > 1e12 THEN RAISE EXCEPTION 'Enter a smaller number'; END IF;
  SELECT * INTO g FROM projects.goals WHERE id = p_goal AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Goal not found'; END IF;
  IF p_key IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM projects.goal_keys WHERE id = p_key AND goal_id = g.id AND kind = 'manual') THEN
      RAISE EXCEPTION 'Only typed-in key results can be updated by hand';
    END IF;
    IF p_value IS NULL THEN RAISE EXCEPTION 'Enter the new number'; END IF;
    UPDATE projects.goal_keys SET current_value = p_value WHERE id = p_key;
  ELSIF p_value IS NOT NULL THEN
    UPDATE projects.goals SET current_value = p_value WHERE id = g.id;
  ELSIF n IS NULL THEN RAISE EXCEPTION 'Enter a number or write a note';
  END IF;
  SELECT * INTO g FROM projects.goals WHERE id = g.id;
  j := projects.goal_json(p_tenant, g);
  INSERT INTO projects.goal_checkins (tenant_id, goal_id, key_id, value, progress, note, created_by)
    VALUES (p_tenant, g.id, p_key, p_value, (j->>'progress')::numeric, n, auth.uid());
  RETURN projects.goal_json(p_tenant, g);
END $$;

CREATE OR REPLACE FUNCTION projects.goal_history(p_tenant uuid, p_goal uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.goals WHERE id = p_goal AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Goal not found'; END IF;
  RETURN coalesce((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object('by', projects.person_name(p_tenant, c.created_by), 'key_name', k.name) ORDER BY c.created_at DESC)
    FROM (SELECT * FROM projects.goal_checkins WHERE goal_id = p_goal ORDER BY created_at DESC LIMIT 100) c
    LEFT JOIN projects.goal_keys k ON k.id = c.key_id), '[]'::jsonb);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['goal_erp_value(uuid,text)', 'goal_ratio(numeric,numeric,numeric)', 'goal_key_json(uuid,projects.goal_keys)', 'goal_json(uuid,projects.goals)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['goals_list(uuid,uuid)', 'goals_widget(uuid,uuid)', 'save_goal(uuid,uuid,jsonb)', 'delete_goal(uuid,uuid)',
    'save_goal_key(uuid,uuid,uuid,jsonb)', 'delete_goal_key(uuid,uuid)', 'check_in_goal(uuid,uuid,uuid,numeric,text)', 'goal_history(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION projects.%s TO authenticated', f);
  END LOOP;
END $$;
