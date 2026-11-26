-- 894 Project templates (start or copy a project) and recurring tasks (/saas/projects/templates)
--
-- Templates
--   * projects.project_templates holds a reusable plan: stages, milestones, tasks and budget lines, all
--     with dates as day offsets from the project start (day 0). Tasks keep a role ("Project manager",
--     "Designer") instead of a person, their checklist, estimate, priority, tags, what they wait on and
--     their repeat rule.
--   * One code path for everything: projects.template_snapshot turns a live project into a template body,
--     projects.template_clean checks a body, projects.template_build makes a project from a body.
--       save a project as a template   = snapshot -> clean -> insert       (template_from_project)
--       create or edit a template      = clean -> insert or update         (template_save)
--       start a project from template  = clean -> build                    (template_start)
--       copy an existing project       = snapshot -> clean -> build        (project_copy, can keep the people)
--   * template_build creates the project through projects.save_project, so numbering, validation and
--     permissions stay exactly as they are for a new project. Roles are filled from p_data.roles
--     ({"Designer": "<user id>"}); "Project manager" falls back to the project's manager.
--   * If the new project gets an end date and the template has a length, task and milestone days are
--     stretched or squeezed to fit, with the same projects.onboarding_due rule onboarding plans use.
--   * Budgets: the project's money and hour budgets, rates and billing type; task estimates; bill of
--     quantities lines (projects.boq_lines, without actual costs) and department budgets
--     (projects.media_budget_lines) when the source project has them.
--   * Onboarding (migration 853) is not touched. Onboarding plans keep their own templates; copying an
--     onboarding project makes an ordinary project (kind stays NULL) and carries owner_role,
--     customer_visible and milestone phases over, which ordinary projects ignore.
--
-- Recurring tasks
--   * projects.tasks gets recurrence (the rule), series_id (the first task of the series) and occurrence
--     (1, 2, 3...). Rule: {freq: daily|weekly|monthly|yearly, interval: 1-99, weekdays: [1-7, ISO,
--     Monday = 1] for weekly, month_day: 1-31 or -1 (last day) for monthly, or month_week: 1-4 or -1 with
--     month_weekday: 1-7 for "second Tuesday", until: date, count: total occurrences 2-500, anchor: date}.
--   * The next occurrence is created WHEN THE CURRENT ONE IS COMPLETED (trigger on done_at), not by a cron.
--     Reasons: no pile-up of copies when nobody works the list, no scheduler to fail, works the same from
--     every path that completes a task (save_task, move_task, onboarding_task). If a task is completed
--     late, the next date rolls forward to the first date in the pattern that is today or later. The new
--     task goes into the project's first open stage with the checklist unticked. A unique index on
--     (series_id, occurrence) stops a reopened and re-completed task from making a second copy.
--   * It stops after "count" occurrences, after "until", when the rule is cleared, or when the project is
--     cancelled.

-- ============================================================ columns
-- Nullable on purpose: save_project and save_task insert whole rows (SELECT p.* / k.*).
ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS recurrence JSONB;
ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS series_id UUID;
ALTER TABLE projects.tasks ADD COLUMN IF NOT EXISTS occurrence INT;
ALTER TABLE projects.tasks DROP CONSTRAINT IF EXISTS tasks_recurrence_check;
ALTER TABLE projects.tasks ADD CONSTRAINT tasks_recurrence_check CHECK (recurrence IS NULL OR jsonb_typeof(recurrence) = 'object');
ALTER TABLE projects.tasks DROP CONSTRAINT IF EXISTS tasks_occurrence_check;
ALTER TABLE projects.tasks ADD CONSTRAINT tasks_occurrence_check CHECK (occurrence IS NULL OR occurrence BETWEEN 1 AND 100000);
CREATE UNIQUE INDEX IF NOT EXISTS tasks_series_occurrence ON projects.tasks (series_id, occurrence) WHERE series_id IS NOT NULL;

-- ============================================================ templates table
CREATE TABLE IF NOT EXISTS projects.project_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  description TEXT CHECK (length(description) <= 5000),
  billing_type TEXT NOT NULL DEFAULT 'time_materials' CHECK (billing_type IN ('fixed', 'time_materials', 'non_billable')),
  hourly_rate NUMERIC CHECK (hourly_rate >= 0),
  fixed_price NUMERIC CHECK (fixed_price >= 0),
  budget_hours NUMERIC CHECK (budget_hours >= 0),
  budget_amount NUMERIC CHECK (budget_amount >= 0),
  duration_days INT CHECK (duration_days BETWEEN 1 AND 3650),
  stages JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(stages) = 'array'),
  milestones JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(milestones) = 'array'),
  tasks JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(tasks) = 'array'),
  budget_lines JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(budget_lines) = 'array'),
  source_project_id UUID REFERENCES projects.projects(id) ON DELETE SET NULL,
  uses INT NOT NULL DEFAULT 0,
  last_used_at TIMESTAMPTZ,
  archived BOOLEAN NOT NULL DEFAULT false,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS project_templates_tenant ON projects.project_templates (tenant_id, archived);
CREATE UNIQUE INDEX IF NOT EXISTS project_templates_name ON projects.project_templates (tenant_id, lower(btrim(name)));
CREATE INDEX IF NOT EXISTS project_templates_source ON projects.project_templates (source_project_id);

-- Which template a project started from (nullable, see above)
ALTER TABLE projects.projects ADD COLUMN IF NOT EXISTS template_id UUID;
ALTER TABLE projects.projects DROP CONSTRAINT IF EXISTS projects_template_id_fkey;
ALTER TABLE projects.projects ADD CONSTRAINT projects_template_id_fkey FOREIGN KEY (template_id) REFERENCES projects.project_templates(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS projects_template ON projects.projects (template_id);

ALTER TABLE projects.project_templates ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON projects.project_templates;
CREATE POLICY tenant_rows ON projects.project_templates FOR SELECT TO authenticated USING (projects.is_member(tenant_id));
REVOKE ALL ON projects.project_templates FROM PUBLIC, anon;
GRANT SELECT ON projects.project_templates TO authenticated;

-- ============================================================ recurrence helpers
-- Checks a repeat rule and returns it in a fixed shape. NULL in, NULL out.
CREATE OR REPLACE FUNCTION projects.recur_clean(p_rule JSONB, p_anchor DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE
  v_freq TEXT;
  v_interval INT := 1;
  v_days INT[];
  v_mday INT;
  v_mweek INT;
  v_mwd INT;
  v_until DATE;
  v_count INT;
  v_anchor DATE := coalesce(projects.day(p_rule->'anchor', 'repeat start'), p_anchor, current_date);
BEGIN
  IF p_rule IS NULL OR jsonb_typeof(p_rule) = 'null' THEN RETURN NULL; END IF;
  IF jsonb_typeof(p_rule) <> 'object' THEN RAISE EXCEPTION 'Choose how often the task repeats'; END IF;
  v_freq := p_rule->>'freq';
  IF v_freq IS NULL OR v_freq NOT IN ('daily', 'weekly', 'monthly', 'yearly') THEN
    RAISE EXCEPTION 'Choose daily, weekly, monthly or yearly';
  END IF;
  IF coalesce(p_rule->>'interval', '') <> '' THEN
    IF p_rule->>'interval' !~ '^\d{1,2}$' OR (p_rule->>'interval')::int < 1 THEN
      RAISE EXCEPTION 'Repeat every 1 to 99';
    END IF;
    v_interval := (p_rule->>'interval')::int;
  END IF;

  IF v_freq = 'weekly' THEN
    IF jsonb_typeof(p_rule->'weekdays') = 'array' AND jsonb_array_length(p_rule->'weekdays') > 0 THEN
      IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_rule->'weekdays') x WHERE x !~ '^[1-7]$') THEN
        RAISE EXCEPTION 'Choose weekdays from Monday to Sunday';
      END IF;
      SELECT array_agg(DISTINCT x::int ORDER BY x::int) INTO v_days FROM jsonb_array_elements_text(p_rule->'weekdays') x;
    ELSE
      v_days := ARRAY[extract(isodow FROM v_anchor)::int];
    END IF;
  ELSIF v_freq = 'monthly' THEN
    IF coalesce(p_rule->>'month_week', '') <> '' THEN
      IF p_rule->>'month_week' NOT IN ('1', '2', '3', '4', '-1') THEN RAISE EXCEPTION 'Choose the first, second, third, fourth or last week'; END IF;
      IF coalesce(p_rule->>'month_weekday', '') !~ '^[1-7]$' THEN RAISE EXCEPTION 'Choose the weekday'; END IF;
      v_mweek := (p_rule->>'month_week')::int;
      v_mwd := (p_rule->>'month_weekday')::int;
    ELSIF coalesce(p_rule->>'month_day', '') <> '' THEN
      IF p_rule->>'month_day' !~ '^-?\d{1,2}$' OR (p_rule->>'month_day')::int NOT BETWEEN -1 AND 31 OR (p_rule->>'month_day')::int = 0 THEN
        RAISE EXCEPTION 'Choose a day of the month from 1 to 31, or the last day';
      END IF;
      v_mday := (p_rule->>'month_day')::int;
    ELSE
      v_mday := extract(day FROM v_anchor)::int;
    END IF;
  END IF;

  v_until := projects.day(p_rule->'until', 'repeat until');
  IF v_until IS NOT NULL AND v_until < v_anchor THEN RAISE EXCEPTION 'The repeat end date is before the first one'; END IF;
  IF coalesce(p_rule->>'count', '') <> '' THEN
    IF p_rule->>'count' !~ '^\d{1,3}$' OR (p_rule->>'count')::int NOT BETWEEN 2 AND 500 THEN
      RAISE EXCEPTION 'Repeat between 2 and 500 times';
    END IF;
    v_count := (p_rule->>'count')::int;
  END IF;

  RETURN jsonb_strip_nulls(jsonb_build_object('freq', v_freq, 'interval', v_interval, 'weekdays', to_jsonb(v_days),
    'month_day', v_mday, 'month_week', v_mweek, 'month_weekday', v_mwd, 'until', v_until, 'count', v_count, 'anchor', v_anchor));
END;
$$;

-- A rule as a template keeps it: checked, but with no dates, so weekday and day of month left out
-- are filled from each new task's own due date when a project is built
CREATE OR REPLACE FUNCTION projects.recur_template(p_rule JSONB)
RETURNS JSONB LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE v JSONB;
BEGIN
  IF p_rule IS NULL OR jsonb_typeof(p_rule) <> 'object' THEN RETURN NULL; END IF;
  v := projects.recur_clean(p_rule - 'anchor' - 'until', current_date) - 'anchor';
  IF NOT (jsonb_typeof(p_rule->'weekdays') = 'array' AND jsonb_array_length(p_rule->'weekdays') > 0) THEN v := v - 'weekdays'; END IF;
  IF coalesce(p_rule->>'month_day', '') = '' THEN v := v - 'month_day'; END IF;
  RETURN v;
END;
$$;

-- The day a monthly or yearly rule lands on in a given month
CREATE OR REPLACE FUNCTION projects.recur_month_day(p_month DATE, p_rule JSONB)
RETURNS DATE LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  m DATE := date_trunc('month', p_month)::date;
  last_day DATE := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  wd INT;
  d DATE;
  v_day INT;
BEGIN
  IF p_rule ? 'month_week' THEN
    wd := (p_rule->>'month_weekday')::int;
    IF (p_rule->>'month_week')::int = -1 THEN
      RETURN last_day - ((extract(isodow FROM last_day)::int - wd + 7) % 7);
    END IF;
    d := m + ((wd - extract(isodow FROM m)::int + 7) % 7) + ((p_rule->>'month_week')::int - 1) * 7;
    RETURN d;
  END IF;
  v_day := coalesce((p_rule->>'month_day')::int, extract(day FROM (p_rule->>'anchor')::date)::int);
  IF v_day = -1 THEN RETURN last_day; END IF;
  RETURN least(m + (v_day - 1), last_day);
END;
$$;

-- The next date of a cleaned rule strictly after p_from
CREATE OR REPLACE FUNCTION projects.recur_next(p_rule JSONB, p_from DATE)
RETURNS DATE LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE
  v_freq TEXT := p_rule->>'freq';
  v_int INT := greatest(coalesce((p_rule->>'interval')::int, 1), 1);
  v_anchor DATE := coalesce((p_rule->>'anchor')::date, p_from);
  v_days INT[];
  d DATE;
  m DATE;
  k INT;
  months INT;
  y INT;
BEGIN
  IF v_freq = 'daily' THEN
    RETURN p_from + v_int;
  ELSIF v_freq = 'weekly' THEN
    SELECT coalesce(array_agg(x::int), ARRAY[extract(isodow FROM v_anchor)::int]) INTO v_days FROM jsonb_array_elements_text(p_rule->'weekdays') x;
    FOR k IN 1 .. 7 * v_int + 7 LOOP
      d := p_from + k;
      IF extract(isodow FROM d)::int = ANY (v_days)
         AND ((date_trunc('week', d)::date - date_trunc('week', v_anchor)::date) / 7) % v_int = 0 THEN
        RETURN d;
      END IF;
    END LOOP;
    RETURN p_from + 7 * v_int;
  ELSIF v_freq = 'monthly' THEN
    FOR k IN 0 .. 2 * v_int + 1 LOOP
      m := (date_trunc('month', p_from) + make_interval(months => k))::date;
      months := (extract(year FROM m)::int - extract(year FROM v_anchor)::int) * 12 + extract(month FROM m)::int - extract(month FROM v_anchor)::int;
      IF months % v_int = 0 THEN
        d := projects.recur_month_day(m, p_rule);
        IF d > p_from THEN RETURN d; END IF;
      END IF;
    END LOOP;
  ELSIF v_freq = 'yearly' THEN
    FOR k IN 0 .. v_int + 1 LOOP
      y := extract(year FROM p_from)::int + k;
      IF (y - extract(year FROM v_anchor)::int) % v_int = 0 THEN
        m := make_date(y, extract(month FROM v_anchor)::int, 1);
        d := least(m + (extract(day FROM v_anchor)::int - 1), (m + interval '1 month - 1 day')::date);
        IF d > p_from THEN RETURN d; END IF;
      END IF;
    END LOOP;
  END IF;
  RAISE EXCEPTION 'Could not work out the next date for this repeat';
END;
$$;

-- Plain words for a rule, for lists and toasts
CREATE OR REPLACE FUNCTION projects.recur_label(p_rule JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_rule IS NULL THEN NULL ELSE
    CASE p_rule->>'freq'
      WHEN 'daily' THEN CASE WHEN (p_rule->>'interval')::int > 1 THEN 'Every ' || (p_rule->>'interval') || ' days' ELSE 'Every day' END
      WHEN 'weekly' THEN CASE WHEN (p_rule->>'interval')::int > 1 THEN 'Every ' || (p_rule->>'interval') || ' weeks' ELSE 'Every week' END
        || coalesce(' on ' || (SELECT string_agg((ARRAY['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'])[x::int], ', ' ORDER BY x::int)
                      FROM jsonb_array_elements_text(p_rule->'weekdays') x), ' on the due weekday')
      WHEN 'monthly' THEN CASE WHEN (p_rule->>'interval')::int > 1 THEN 'Every ' || (p_rule->>'interval') || ' months' ELSE 'Every month' END
        || CASE WHEN p_rule ? 'month_week' THEN ' on the '
              || (ARRAY['first', 'second', 'third', 'fourth'])[nullif((p_rule->>'month_week')::int, -1)]
              || CASE WHEN (p_rule->>'month_week')::int = -1 THEN 'last' ELSE '' END || ' '
              || (ARRAY['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'])[(p_rule->>'month_weekday')::int]
            WHEN (p_rule->>'month_day')::int = -1 THEN ' on the last day'
            ELSE coalesce(' on day ' || (p_rule->>'month_day'), ' on the due day') END
      WHEN 'yearly' THEN CASE WHEN (p_rule->>'interval')::int > 1 THEN 'Every ' || (p_rule->>'interval') || ' years' ELSE 'Every year' END
        || coalesce(' on ' || to_char((p_rule->>'anchor')::date, 'FMDD Mon'), '')
    END
    || CASE WHEN p_rule ? 'count' THEN ', ' || (p_rule->>'count') || ' times' ELSE '' END
    || CASE WHEN p_rule ? 'until' THEN ', until ' || to_char((p_rule->>'until')::date, 'FMDD Mon YYYY') ELSE '' END
  END;
$$;

-- ============================================================ next occurrence on completion
CREATE OR REPLACE FUNCTION projects.task_repeat_next()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_status TEXT;
  v_occ INT := coalesce(NEW.occurrence, 1);
  v_base DATE := coalesce(NEW.due_date, NEW.start_date, NEW.done_at::date);
  v_next DATE;
  v_start DATE;
  v_stage UUID;
  n INT := 0;
BEGIN
  SELECT status INTO v_status FROM projects.projects WHERE id = NEW.project_id;
  IF v_status IS NULL OR v_status = 'cancelled' THEN RETURN NEW; END IF;
  IF NEW.recurrence ? 'count' AND v_occ >= (NEW.recurrence->>'count')::int THEN RETURN NEW; END IF;

  v_next := projects.recur_next(NEW.recurrence, v_base);
  -- Completed late: roll forward to the first date that is today or later, so no overdue copies pile up
  WHILE v_next < current_date AND n < 2000 LOOP
    v_next := projects.recur_next(NEW.recurrence, v_next);
    n := n + 1;
  END LOOP;
  IF NEW.recurrence ? 'until' AND v_next > (NEW.recurrence->>'until')::date THEN RETURN NEW; END IF;
  IF NEW.start_date IS NOT NULL AND NEW.due_date IS NOT NULL THEN
    v_start := v_next - (NEW.due_date - NEW.start_date);
  END IF;

  SELECT id INTO v_stage FROM projects.stages WHERE project_id = NEW.project_id AND NOT is_done ORDER BY position, name LIMIT 1;
  IF v_stage IS NULL THEN
    SELECT id INTO v_stage FROM projects.stages WHERE project_id = NEW.project_id ORDER BY position, name LIMIT 1;
  END IF;
  IF v_stage IS NULL THEN RETURN NEW; END IF;

  INSERT INTO projects.tasks (tenant_id, project_id, stage_id, milestone_id, title, description, assignees, start_date, due_date,
      priority, tags, estimated_hours, checklist, blocked_by, position, created_by, owner_role, customer_visible,
      recurrence, series_id, occurrence)
    SELECT NEW.tenant_id, NEW.project_id, v_stage, NEW.milestone_id, NEW.title, NEW.description, NEW.assignees, v_start, v_next,
      NEW.priority, NEW.tags, NEW.estimated_hours,
      coalesce((SELECT jsonb_agg(jsonb_build_object('id', gen_random_uuid()::text, 'text', x->>'text', 'done', false) ORDER BY i)
        FROM jsonb_array_elements(NEW.checklist) WITH ORDINALITY c(x, i)), '[]'::jsonb),
      '{}', coalesce((SELECT max(position) + 1 FROM projects.tasks WHERE stage_id = v_stage), 0),
      NEW.created_by, NEW.owner_role, NEW.customer_visible,
      NEW.recurrence, coalesce(NEW.series_id, NEW.id), v_occ + 1
  ON CONFLICT (series_id, occurrence) WHERE series_id IS NOT NULL DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tasks_repeat_next ON projects.tasks;
CREATE TRIGGER tasks_repeat_next AFTER UPDATE OF done_at ON projects.tasks
  FOR EACH ROW WHEN (OLD.done_at IS NULL AND NEW.done_at IS NOT NULL AND NEW.recurrence IS NOT NULL)
  EXECUTE FUNCTION projects.task_repeat_next();

-- ============================================================ recurring task RPCs
-- Set or clear (p_rule NULL) the repeat rule on one task. Applies to this task and the ones made after it.
CREATE OR REPLACE FUNCTION projects.task_repeat_set(p_tenant UUID, p_task UUID, p_rule JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  k projects.tasks;
  p projects.projects;
  v_rule JSONB;
  v_dates JSONB := '[]'::jsonb;
  d DATE;
  i INT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO k FROM projects.tasks WHERE id = p_task AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  p := projects.get_project(p_tenant, k.project_id);
  IF p.status = 'cancelled' THEN RAISE EXCEPTION 'This project is cancelled. Reopen it to change its tasks.'; END IF;

  v_rule := projects.recur_clean(p_rule, coalesce(k.due_date, k.start_date, current_date));
  UPDATE projects.tasks SET recurrence = v_rule,
      series_id = CASE WHEN v_rule IS NULL THEN series_id ELSE coalesce(series_id, id) END,
      occurrence = CASE WHEN v_rule IS NULL THEN occurrence ELSE coalesce(occurrence, 1) END,
      updated_at = now()
    WHERE id = k.id;
  SELECT * INTO k FROM projects.tasks WHERE id = k.id;

  IF v_rule IS NOT NULL THEN
    d := coalesce(k.due_date, k.start_date, current_date);
    FOR i IN 1 .. 3 LOOP
      EXIT WHEN v_rule ? 'count' AND coalesce(k.occurrence, 1) + i > (v_rule->>'count')::int;
      d := projects.recur_next(v_rule, d);
      EXIT WHEN v_rule ? 'until' AND d > (v_rule->>'until')::date;
      v_dates := v_dates || to_jsonb(d);
    END LOOP;
  END IF;
  RETURN projects.task_json(k) || jsonb_build_object('repeat_label', projects.recur_label(v_rule), 'next_dates', v_dates);
END;
$$;

-- Preview the next dates of a rule without saving, for the repeat form
CREATE OR REPLACE FUNCTION projects.task_repeat_preview(p_tenant UUID, p_rule JSONB, p_from DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_rule JSONB;
  v_dates JSONB := '[]'::jsonb;
  d DATE := coalesce(p_from, current_date);
  i INT;
BEGIN
  PERFORM projects.require_member(p_tenant);
  v_rule := projects.recur_clean(p_rule, d);
  IF v_rule IS NULL THEN RETURN jsonb_build_object('label', NULL, 'next_dates', v_dates); END IF;
  FOR i IN 1 .. 5 LOOP
    EXIT WHEN v_rule ? 'count' AND 1 + i > (v_rule->>'count')::int;
    d := projects.recur_next(v_rule, d);
    EXIT WHEN v_rule ? 'until' AND d > (v_rule->>'until')::date;
    v_dates := v_dates || to_jsonb(d);
  END LOOP;
  RETURN jsonb_build_object('rule', v_rule, 'label', projects.recur_label(v_rule), 'next_dates', v_dates);
END;
$$;

-- ============================================================ template body: check
-- Returns the body in a fixed shape. Keys tie tasks to milestones and to each other inside one body.
CREATE OR REPLACE FUNCTION projects.template_clean(p_tenant UUID, p_body JSONB, p_keep_people BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  x JSONB;
  n INT;
  v_stages JSONB := '[]'::jsonb;
  v_miles JSONB := '[]'::jsonb;
  v_tasks JSONB := '[]'::jsonb;
  v_lines JSONB := '[]'::jsonb;
  v_keys TEXT[] := '{}';
  v_mkeys TEXT[] := '{}';
  v_key TEXT;
  v_name TEXT;
  v_title TEXT;
  v_role TEXT;
  v_start INT;
  v_due INT;
  v_people UUID[];
  v_tags TEXT[];
  v_check JSONB;
  v_blocked TEXT[];
  v_kind TEXT;
  v_stage_count INT;
BEGIN
  IF p_body IS NULL OR jsonb_typeof(p_body) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;

  -- Stages
  IF jsonb_typeof(p_body->'stages') = 'array' AND jsonb_array_length(p_body->'stages') > 0 THEN
    IF jsonb_array_length(p_body->'stages') > 12 THEN RAISE EXCEPTION 'Use up to 12 stages'; END IF;
    n := 0;
    FOR x IN SELECT * FROM jsonb_array_elements(p_body->'stages') LOOP
      n := n + 1;
      v_name := CASE WHEN jsonb_typeof(x) = 'string' THEN btrim(x #>> '{}') ELSE projects.txt(x->'name', 60, 'the stage name') END;
      IF coalesce(v_name, '') = '' THEN RAISE EXCEPTION 'Give stage % a name', n; END IF;
      IF length(v_name) > 60 THEN RAISE EXCEPTION 'Keep stage names to 60 characters'; END IF;
      v_stages := v_stages || jsonb_build_object('name', v_name,
        'is_done', CASE WHEN jsonb_typeof(x) = 'object' AND x ? 'is_done' THEN coalesce((x->>'is_done')::boolean, false)
                        ELSE n = jsonb_array_length(p_body->'stages') AND n > 1 END);
    END LOOP;
  ELSE
    v_stages := '[{"name":"To do","is_done":false},{"name":"In progress","is_done":false},{"name":"Review","is_done":false},{"name":"Done","is_done":true}]'::jsonb;
  END IF;
  v_stage_count := jsonb_array_length(v_stages);
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_stages) s WHERE NOT (s->>'is_done')::boolean) THEN
    RAISE EXCEPTION 'Keep at least one stage that is not a done stage';
  END IF;

  -- Milestones
  IF jsonb_typeof(p_body->'milestones') = 'array' THEN
    IF jsonb_array_length(p_body->'milestones') > 50 THEN RAISE EXCEPTION 'Use up to 50 milestones'; END IF;
    n := 0;
    FOR x IN SELECT * FROM jsonb_array_elements(p_body->'milestones') LOOP
      n := n + 1;
      IF jsonb_typeof(x) <> 'object' THEN RAISE EXCEPTION 'Milestone % is not valid', n; END IF;
      v_name := projects.txt(x->'name', 200, 'the milestone name');
      IF v_name IS NULL THEN RAISE EXCEPTION 'Give milestone % a name', n; END IF;
      v_key := left(coalesce(nullif(x->>'key', ''), 'm' || n), 60);
      IF v_key = ANY (v_mkeys) THEN v_key := 'm' || n || '-' || v_key; END IF;
      v_mkeys := v_mkeys || v_key;
      v_due := projects.num(x->'day', 'the milestone day', -3650, 3650)::int;
      v_miles := v_miles || jsonb_strip_nulls(jsonb_build_object('key', v_key, 'name', v_name, 'day', v_due,
        'amount', projects.num(x->'amount', 'the milestone amount', 0, 1000000000),
        'phase', CASE WHEN x->>'phase' = ANY (projects.onboarding_phases()) THEN x->>'phase' END,
        'customer_visible', CASE WHEN x ? 'customer_visible' THEN coalesce((x->>'customer_visible')::boolean, false) END));
    END LOOP;
  END IF;

  -- Tasks: first pass collects keys so "waits on" can point forward
  IF jsonb_typeof(p_body->'tasks') = 'array' THEN
    IF jsonb_array_length(p_body->'tasks') > 500 THEN RAISE EXCEPTION 'Use up to 500 tasks'; END IF;
    n := 0;
    FOR x IN SELECT * FROM jsonb_array_elements(p_body->'tasks') LOOP
      n := n + 1;
      v_key := left(coalesce(nullif(x->>'key', ''), 't' || n), 60);
      IF v_key = ANY (v_keys) THEN RAISE EXCEPTION 'Two tasks share the key %', v_key; END IF;
      v_keys := v_keys || v_key;
    END LOOP;
    n := 0;
    FOR x IN SELECT * FROM jsonb_array_elements(p_body->'tasks') LOOP
      n := n + 1;
      IF jsonb_typeof(x) <> 'object' THEN RAISE EXCEPTION 'Task % is not valid', n; END IF;
      v_key := v_keys[n];
      v_title := projects.txt(x->'title', 300, 'the task title');
      IF v_title IS NULL THEN RAISE EXCEPTION 'Give task % a title', n; END IF;
      v_role := projects.txt(x->'role', 60, 'the role');
      v_start := projects.num(x->'start_day', 'the start day', -3650, 3650)::int;
      v_due := projects.num(x->'due_day', 'the due day', -3650, 3650)::int;
      IF v_start IS NOT NULL AND v_due IS NOT NULL AND v_due < v_start THEN
        RAISE EXCEPTION 'Task "%" is due before it starts', v_title;
      END IF;
      IF coalesce(x->>'priority', 'normal') NOT IN ('low', 'normal', 'high', 'urgent') THEN RAISE EXCEPTION 'Choose a priority for "%"', v_title; END IF;
      IF coalesce(x->>'stage', '') <> '' AND (x->>'stage' !~ '^\d{1,2}$' OR (x->>'stage')::int >= v_stage_count) THEN
        RAISE EXCEPTION 'Choose a stage for "%"', v_title;
      END IF;
      IF nullif(x->>'milestone', '') IS NOT NULL AND NOT (x->>'milestone') = ANY (v_mkeys) THEN
        RAISE EXCEPTION 'Task "%" points at a milestone that is not in the template', v_title;
      END IF;

      v_people := '{}';
      IF p_keep_people AND jsonb_typeof(x->'assignees') = 'array' THEN
        SELECT coalesce(array_agg(DISTINCT (a #>> '{}')::uuid), '{}') INTO v_people
          FROM jsonb_array_elements(x->'assignees') a
         WHERE (a #>> '{}') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
           AND projects.is_person(p_tenant, (a #>> '{}')::uuid);
      END IF;

      v_tags := '{}';
      IF jsonb_typeof(x->'tags') = 'array' THEN
        IF jsonb_array_length(x->'tags') > 10 THEN RAISE EXCEPTION 'Use up to 10 tags on "%"', v_title; END IF;
        SELECT coalesce(array_agg(DISTINCT lower(btrim(t))), '{}') INTO v_tags FROM jsonb_array_elements_text(x->'tags') t WHERE btrim(t) <> '';
        IF EXISTS (SELECT 1 FROM unnest(v_tags) t WHERE length(t) > 40) THEN RAISE EXCEPTION 'Keep tags to 40 characters'; END IF;
      END IF;

      v_check := '[]'::jsonb;
      IF jsonb_typeof(x->'checklist') = 'array' THEN
        IF jsonb_array_length(x->'checklist') > 50 THEN RAISE EXCEPTION 'Use up to 50 checklist items on "%"', v_title; END IF;
        SELECT coalesce(jsonb_agg(jsonb_build_object('text', left(btrim(CASE WHEN jsonb_typeof(c) = 'string' THEN c #>> '{}' ELSE c->>'text' END), 300)) ORDER BY i), '[]'::jsonb)
          INTO v_check
          FROM jsonb_array_elements(x->'checklist') WITH ORDINALITY y(c, i)
         WHERE btrim(coalesce(CASE WHEN jsonb_typeof(c) = 'string' THEN c #>> '{}' ELSE c->>'text' END, '')) <> '';
      END IF;

      v_blocked := '{}';
      IF jsonb_typeof(x->'blocked_by') = 'array' THEN
        SELECT coalesce(array_agg(DISTINCT b), '{}') INTO v_blocked FROM jsonb_array_elements_text(x->'blocked_by') b WHERE b <> '';
        IF v_key = ANY (v_blocked) THEN RAISE EXCEPTION 'Task "%" cannot wait on itself', v_title; END IF;
        IF EXISTS (SELECT 1 FROM unnest(v_blocked) b WHERE NOT b = ANY (v_keys)) THEN
          RAISE EXCEPTION 'Task "%" waits on a task that is not in the template', v_title;
        END IF;
        IF cardinality(v_blocked) > 20 THEN RAISE EXCEPTION 'A task can wait on up to 20 others'; END IF;
      END IF;

      v_tasks := v_tasks || jsonb_strip_nulls(jsonb_build_object(
        'key', v_key, 'title', v_title,
        'description', projects.txt(x->'description', 10000, 'the description'),
        'stage', coalesce(nullif(x->>'stage', '')::int, 0),
        'milestone', nullif(x->>'milestone', ''),
        'role', v_role,
        'assignees', CASE WHEN cardinality(v_people) > 0 THEN to_jsonb(v_people) END,
        'start_day', v_start, 'due_day', v_due,
        'priority', coalesce(x->>'priority', 'normal'),
        'tags', CASE WHEN cardinality(v_tags) > 0 THEN to_jsonb(v_tags) END,
        'estimated_hours', projects.num(x->'estimated_hours', 'the estimate', 0, 100000),
        'checklist', CASE WHEN jsonb_array_length(v_check) > 0 THEN v_check END,
        'blocked_by', CASE WHEN cardinality(v_blocked) > 0 THEN to_jsonb(v_blocked) END,
        'recurrence', projects.recur_template(x->'recurrence'),
        'customer_visible', CASE WHEN x ? 'customer_visible' THEN coalesce((x->>'customer_visible')::boolean, false) END));
    END LOOP;
  END IF;

  -- Budget lines: bill of quantities lines, or department budgets
  IF jsonb_typeof(p_body->'budget_lines') = 'array' THEN
    IF jsonb_array_length(p_body->'budget_lines') > 300 THEN RAISE EXCEPTION 'Use up to 300 budget lines'; END IF;
    n := 0;
    FOR x IN SELECT * FROM jsonb_array_elements(p_body->'budget_lines') LOOP
      n := n + 1;
      IF jsonb_typeof(x) <> 'object' THEN RAISE EXCEPTION 'Budget line % is not valid', n; END IF;
      v_kind := coalesce(x->>'kind', CASE WHEN x ? 'department' THEN 'department' ELSE 'boq' END);
      IF v_kind = 'boq' THEN
        v_name := projects.txt(x->'description', 500, 'the budget line');
        IF v_name IS NULL THEN RAISE EXCEPTION 'Describe budget line %', n; END IF;
        v_lines := v_lines || jsonb_build_object('kind', 'boq',
          'section', left(coalesce(projects.txt(x->'section', 120, 'the section'), 'General'), 120),
          'description', v_name,
          'unit', left(coalesce(projects.txt(x->'unit', 20, 'the unit'), 'item'), 20),
          'quantity', coalesce(projects.num(x->'quantity', 'the quantity', 0, 1000000000), 1),
          'rate', coalesce(projects.num(x->'rate', 'the rate', 0, 1000000000), 0));
      ELSIF v_kind = 'department' THEN
        v_name := projects.txt(x->'department', 120, 'the department');
        IF v_name IS NULL THEN RAISE EXCEPTION 'Name the department on budget line %', n; END IF;
        IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE l->>'kind' = 'department' AND lower(l->>'department') = lower(v_name)) THEN
          RAISE EXCEPTION 'The department % is in the budget twice', v_name;
        END IF;
        v_lines := v_lines || jsonb_build_object('kind', 'department', 'department', v_name,
          'budget', coalesce(projects.num(x->'budget', 'the budget', 0, 1000000000), 0));
      ELSE
        RAISE EXCEPTION 'Budget line % is not valid', n;
      END IF;
    END LOOP;
  END IF;

  IF coalesce(p_body->>'billing_type', 'time_materials') NOT IN ('fixed', 'time_materials', 'non_billable') THEN
    RAISE EXCEPTION 'Choose how the project is billed';
  END IF;

  RETURN jsonb_build_object(
    'description', projects.txt(p_body->'description', 5000, 'the description'),
    'billing_type', coalesce(p_body->>'billing_type', 'time_materials'),
    'hourly_rate', projects.num(p_body->'hourly_rate', 'the hourly rate', 0, 1000000),
    'fixed_price', projects.num(p_body->'fixed_price', 'the fixed price', 0, 1000000000),
    'budget_hours', projects.num(p_body->'budget_hours', 'the hour budget', 0, 10000000),
    'budget_amount', projects.num(p_body->'budget_amount', 'the money budget', 0, 1000000000),
    'duration_days', projects.num(p_body->'duration_days', 'the length in days', 1, 3650)::int,
    'stages', v_stages, 'milestones', v_miles, 'tasks', v_tasks, 'budget_lines', v_lines);
END;
$$;

-- ============================================================ template body: from a live project
CREATE OR REPLACE FUNCTION projects.template_snapshot(p projects.projects, p_keep_people BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_anchor DATE;
  v_open INT;
BEGIN
  -- Work in done stages starts again in the first open stage
  SELECT count(*) INTO v_open FROM projects.stages s2
    WHERE s2.project_id = p.id
      AND (s2.position, s2.name) < (SELECT s3.position, s3.name FROM projects.stages s3
                                     WHERE s3.project_id = p.id AND NOT s3.is_done ORDER BY s3.position, s3.name LIMIT 1);
  v_anchor := coalesce(p.start_date,
    (SELECT min(least(k.start_date, k.due_date)) FROM projects.tasks k WHERE k.project_id = p.id),
    (SELECT min(m.due_date) FROM projects.milestones m WHERE m.project_id = p.id),
    p.created_at::date);

  RETURN jsonb_build_object(
    'description', p.description,
    'billing_type', p.billing_type,
    'hourly_rate', p.hourly_rate,
    'fixed_price', p.fixed_price,
    'budget_hours', p.budget_hours,
    'budget_amount', p.budget_amount,
    'duration_days', CASE WHEN p.end_date > v_anchor THEN p.end_date - v_anchor END,
    'stages', coalesce((SELECT jsonb_agg(jsonb_build_object('name', s.name, 'is_done', s.is_done) ORDER BY s.position, s.name)
      FROM projects.stages s WHERE s.project_id = p.id), '[]'::jsonb),
    'milestones', coalesce((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('key', m.id::text, 'name', m.name,
        'day', m.due_date - v_anchor, 'amount', m.amount, 'phase', m.phase, 'customer_visible', m.customer_visible))
      ORDER BY m.position, m.due_date NULLS LAST, m.name)
      FROM projects.milestones m WHERE m.project_id = p.id), '[]'::jsonb),
    -- One task per repeat series: the earliest one left, so a copy starts the series again
    'tasks', coalesce((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'key', k.id::text, 'title', k.title, 'description', k.description,
        'stage', CASE WHEN s.is_done THEN coalesce(v_open, 0) ELSE (SELECT count(*) FROM projects.stages s2 WHERE s2.project_id = p.id
                   AND (s2.position, s2.name) < (s.position, s.name)) END,
        'milestone', k.milestone_id::text,
        'role', coalesce(k.owner_role,
          CASE WHEN cardinality(k.assignees) = 0 THEN NULL
               WHEN p.manager_id = ANY (k.assignees) THEN 'Project manager'
               ELSE coalesce((SELECT left(e.job_title, 60) FROM hr.employees e
                               WHERE e.tenant_id = p.tenant_id AND e.user_id = k.assignees[1] AND btrim(coalesce(e.job_title, '')) <> '' LIMIT 1),
                             'Team member') END),
        'assignees', CASE WHEN p_keep_people THEN to_jsonb(k.assignees) END,
        'start_day', k.start_date - v_anchor, 'due_day', k.due_date - v_anchor,
        'priority', k.priority, 'tags', to_jsonb(k.tags), 'estimated_hours', k.estimated_hours,
        'checklist', (SELECT jsonb_agg(jsonb_build_object('text', c->>'text') ORDER BY i) FROM jsonb_array_elements(k.checklist) WITH ORDINALITY y(c, i)),
        'blocked_by', (SELECT jsonb_agg(b::text) FROM unnest(k.blocked_by) b
                        WHERE EXISTS (SELECT 1 FROM projects.tasks t2 WHERE t2.id = b AND t2.project_id = p.id
                          AND NOT (t2.series_id IS NOT NULL AND EXISTS (SELECT 1 FROM projects.tasks t3 WHERE t3.series_id = t2.series_id AND t3.occurrence < t2.occurrence)))),
        'recurrence', k.recurrence - 'anchor' - 'until',
        'customer_visible', k.customer_visible))
      ORDER BY s.position, k.position, k.created_at)
      FROM projects.tasks k JOIN projects.stages s ON s.id = k.stage_id
      WHERE k.project_id = p.id
        AND NOT (k.series_id IS NOT NULL AND EXISTS (SELECT 1 FROM projects.tasks t3 WHERE t3.series_id = k.series_id AND t3.occurrence < k.occurrence))),
      '[]'::jsonb),
    'budget_lines', coalesce((SELECT jsonb_agg(l ORDER BY g, o2, o) FROM (
        SELECT jsonb_build_object('kind', 'boq', 'section', b.section, 'description', b.description, 'unit', b.unit,
          'quantity', b.quantity, 'rate', b.rate) AS l, 0 AS g, b.sort AS o2, b.created_at AS o
          FROM projects.boq_lines b WHERE b.project_id = p.id
        UNION ALL
        SELECT jsonb_build_object('kind', 'department', 'department', d.department, 'budget', d.budget), 1, 0, d.created_at
          FROM projects.media_budget_lines d WHERE d.project_id = p.id) z), '[]'::jsonb));
END;
$$;

-- ============================================================ build a project from a body
CREATE OR REPLACE FUNCTION projects.template_build(p_tenant UUID, p_body JSONB, p_data JSONB, p_template UUID, p_keep_people BOOLEAN)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  b JSONB := projects.template_clean(p_tenant, p_body, p_keep_people);
  v_data JSONB := coalesce(p_data, '{}'::jsonb);
  v_start DATE := coalesce(projects.day(v_data->'start_date', 'start'), current_date);
  v_end DATE := projects.day(v_data->'end_date', 'end');
  v_len INT := (b->>'duration_days')::int;
  v_fit BOOLEAN;
  v_project UUID;
  v_manager UUID;
  v_roles JSONB := '{}'::jsonb;
  v_stage_ids UUID[];
  v_mile JSONB := '{}'::jsonb;
  v_task JSONB := '{}'::jsonb;
  x JSONB;
  r TEXT;
  v_user UUID;
  v_id UUID;
  v_sd DATE;
  v_dd DATE;
  v_people UUID[];
  v_rule JSONB;
  v_pos INT := 0;
  cycle BOOLEAN;
  res JSONB;
BEGIN
  IF jsonb_typeof(v_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF v_end IS NULL AND v_len IS NOT NULL THEN v_end := v_start + v_len; END IF;
  IF v_end IS NOT NULL AND v_end < v_start THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  v_fit := v_len IS NOT NULL AND v_end IS NOT NULL AND v_end > v_start AND v_end <> v_start + v_len;

  -- The project itself goes through save_project: same numbering, checks and permissions as a new project
  res := projects.save_project(p_tenant, NULL, jsonb_strip_nulls(jsonb_build_object(
      'name', v_data->'name',
      'description', coalesce(v_data->'description', b->'description'),
      'customer_id', v_data->'customer_id', 'company_id', v_data->'company_id', 'deal_id', v_data->'deal_id',
      'manager_id', v_data->'manager_id',
      'status', coalesce(v_data->>'status', 'planned'),
      'billing_type', b->'billing_type', 'hourly_rate', b->'hourly_rate', 'fixed_price', b->'fixed_price',
      'budget_hours', b->'budget_hours', 'budget_amount', b->'budget_amount',
      'start_date', to_jsonb(v_start), 'end_date', to_jsonb(v_end),
      'stages', (SELECT jsonb_agg(s->'name') FROM jsonb_array_elements(b->'stages') s))));
  v_project := (res->>'id')::uuid;
  SELECT manager_id INTO v_manager FROM projects.projects WHERE id = v_project;
  UPDATE projects.projects SET template_id = p_template WHERE id = v_project;

  -- Stage done flags as the template has them
  UPDATE projects.stages st SET is_done = (b->'stages'->st.position->>'is_done')::boolean
    WHERE st.project_id = v_project;
  SELECT array_agg(id ORDER BY position) INTO v_stage_ids FROM projects.stages WHERE project_id = v_project;

  -- Who fills each role
  IF jsonb_typeof(v_data->'roles') = 'object' THEN
    FOR r IN SELECT jsonb_object_keys(v_data->'roles') LOOP
      v_user := projects.uid(v_data->'roles'->r);
      IF v_user IS NOT NULL THEN
        IF NOT projects.is_person(p_tenant, v_user) THEN RAISE EXCEPTION 'Choose people from your team'; END IF;
        v_roles := v_roles || jsonb_build_object(lower(btrim(r)), v_user);
      END IF;
    END LOOP;
  END IF;
  IF NOT v_roles ? 'project manager' AND v_manager IS NOT NULL THEN
    v_roles := v_roles || jsonb_build_object('project manager', v_manager);
  END IF;

  FOR x IN SELECT * FROM jsonb_array_elements(b->'milestones') LOOP
    v_id := gen_random_uuid();
    v_pos := v_pos + 1;
    INSERT INTO projects.milestones (id, tenant_id, project_id, name, due_date, amount, position, phase, customer_visible)
      VALUES (v_id, p_tenant, v_project, x->>'name',
        CASE WHEN x ? 'day' THEN CASE WHEN v_fit AND (x->>'day')::int >= 0 THEN projects.onboarding_due(v_start, v_end, v_len, (x->>'day')::int)
                                       ELSE v_start + (x->>'day')::int END END,
        coalesce((x->>'amount')::numeric, 0), v_pos, x->>'phase', (x->>'customer_visible')::boolean);
    v_mile := v_mile || jsonb_build_object(x->>'key', v_id);
  END LOOP;

  v_pos := 0;
  FOR x IN SELECT * FROM jsonb_array_elements(b->'tasks') LOOP
    v_id := gen_random_uuid();
    v_pos := v_pos + 1;
    v_sd := CASE WHEN x ? 'start_day' THEN CASE WHEN v_fit AND (x->>'start_day')::int >= 0 THEN projects.onboarding_due(v_start, v_end, v_len, (x->>'start_day')::int)
                                                ELSE v_start + (x->>'start_day')::int END END;
    v_dd := CASE WHEN x ? 'due_day' THEN CASE WHEN v_fit AND (x->>'due_day')::int >= 0 THEN projects.onboarding_due(v_start, v_end, v_len, (x->>'due_day')::int)
                                              ELSE v_start + (x->>'due_day')::int END END;
    IF v_sd IS NOT NULL AND v_dd IS NOT NULL AND v_dd < v_sd THEN v_dd := v_sd; END IF;
    IF p_keep_people AND x ? 'assignees' THEN
      SELECT array_agg((a #>> '{}')::uuid) INTO v_people FROM jsonb_array_elements(x->'assignees') a;
    ELSIF x ? 'role' AND v_roles ? lower(x->>'role') THEN
      v_people := ARRAY[(v_roles->>lower(x->>'role'))::uuid];
    ELSE
      v_people := '{}';
    END IF;
    v_rule := CASE WHEN x ? 'recurrence' THEN projects.recur_clean((x->'recurrence') - 'anchor', coalesce(v_dd, v_sd, v_start)) END;

    INSERT INTO projects.tasks (id, tenant_id, project_id, stage_id, milestone_id, title, description, assignees, start_date, due_date,
        priority, tags, estimated_hours, checklist, blocked_by, position, created_by, owner_role, customer_visible,
        recurrence, series_id, occurrence, done_at)
      VALUES (v_id, p_tenant, v_project, v_stage_ids[(x->>'stage')::int + 1], (v_mile->>(x->>'milestone'))::uuid,
        x->>'title', x->>'description', coalesce(v_people, '{}'), v_sd, v_dd,
        x->>'priority', coalesce((SELECT array_agg(t) FROM jsonb_array_elements_text(x->'tags') t), '{}'),
        (x->>'estimated_hours')::numeric,
        coalesce((SELECT jsonb_agg(jsonb_build_object('id', gen_random_uuid()::text, 'text', c->>'text', 'done', false) ORDER BY i)
          FROM jsonb_array_elements(x->'checklist') WITH ORDINALITY y(c, i)), '[]'::jsonb),
        '{}', v_pos, auth.uid(), x->>'role', (x->>'customer_visible')::boolean,
        v_rule, CASE WHEN v_rule IS NOT NULL THEN v_id END, CASE WHEN v_rule IS NOT NULL THEN 1 END,
        CASE WHEN (b->'stages'->((x->>'stage')::int)->>'is_done')::boolean THEN now() END);
    v_task := v_task || jsonb_build_object(x->>'key', v_id);
  END LOOP;

  -- Waits-on links, now every task has its new id
  UPDATE projects.tasks k SET blocked_by = (SELECT array_agg((v_task->>bk)::uuid) FROM jsonb_array_elements_text(x.body->'blocked_by') bk)
    FROM (SELECT (v_task->>(t->>'key'))::uuid AS id, t AS body FROM jsonb_array_elements(b->'tasks') t WHERE t ? 'blocked_by') x
    WHERE k.id = x.id AND k.project_id = v_project;
  WITH RECURSIVE chain(start_id, id) AS (
    SELECT k.id, bb FROM projects.tasks k, unnest(k.blocked_by) bb WHERE k.project_id = v_project
    UNION
    SELECT c.start_id, bb FROM chain c JOIN projects.tasks t ON t.id = c.id, unnest(t.blocked_by) bb
  )
  SELECT EXISTS (SELECT 1 FROM chain WHERE start_id = id) INTO cycle;
  IF cycle THEN RAISE EXCEPTION 'Some tasks wait on each other in a loop. Fix the waits-on links in the template.'; END IF;

  -- Budget lines
  INSERT INTO projects.boq_lines (tenant_id, project_id, section, description, unit, quantity, rate, sort)
    SELECT p_tenant, v_project, l->>'section', l->>'description', l->>'unit', (l->>'quantity')::numeric, (l->>'rate')::numeric, i::int
      FROM jsonb_array_elements(b->'budget_lines') WITH ORDINALITY z(l, i) WHERE l->>'kind' = 'boq';
  INSERT INTO projects.media_budget_lines (tenant_id, project_id, department, budget)
    SELECT p_tenant, v_project, l->>'department', (l->>'budget')::numeric
      FROM jsonb_array_elements(b->'budget_lines') l WHERE l->>'kind' = 'department';

  IF p_template IS NOT NULL THEN
    UPDATE projects.project_templates SET uses = uses + 1, last_used_at = now() WHERE id = p_template AND tenant_id = p_tenant;
  END IF;
  RETURN v_project;
END;
$$;

-- ============================================================ template RPCs
CREATE OR REPLACE FUNCTION projects.template_json(t projects.project_templates)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', t.id, 'name', t.name, 'description', t.description, 'billing_type', t.billing_type,
    'hourly_rate', t.hourly_rate, 'fixed_price', t.fixed_price, 'budget_hours', t.budget_hours, 'budget_amount', t.budget_amount,
    'duration_days', t.duration_days, 'archived', t.archived, 'uses', t.uses, 'last_used_at', t.last_used_at,
    'stage_count', jsonb_array_length(t.stages), 'milestone_count', jsonb_array_length(t.milestones),
    'task_count', jsonb_array_length(t.tasks), 'budget_line_count', jsonb_array_length(t.budget_lines),
    'repeating_count', (SELECT count(*) FROM jsonb_array_elements(t.tasks) x WHERE x ? 'recurrence'),
    'roles', coalesce((SELECT jsonb_agg(DISTINCT x->>'role') FROM jsonb_array_elements(t.tasks) x WHERE x ? 'role'), '[]'::jsonb),
    'estimated_hours', (SELECT sum((x->>'estimated_hours')::numeric) FROM jsonb_array_elements(t.tasks) x),
    'source_project_id', t.source_project_id,
    'source_project_name', (SELECT p.number || ' ' || p.name FROM projects.projects p WHERE p.id = t.source_project_id),
    'created_by', t.created_by, 'created_by_name', projects.person_name(t.tenant_id, t.created_by),
    'created_at', t.created_at, 'updated_at', t.updated_at,
    'can_edit', projects.is_manager(t.tenant_id) OR (t.created_by = auth.uid() AND coalesce(projects.role_of(t.tenant_id), 'viewer') <> 'viewer'));
$$;

CREATE OR REPLACE FUNCTION projects.template_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN jsonb_build_object(
    'templates', coalesce((SELECT jsonb_agg(projects.template_json(t) ORDER BY t.archived, lower(t.name))
      FROM projects.project_templates t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'projects', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'name', p.name, 'status', p.status,
        'kind', p.kind, 'start_date', p.start_date, 'end_date', p.end_date, 'manager_id', p.manager_id,
        'task_count', (SELECT count(*) FROM projects.tasks k WHERE k.project_id = p.id))
      ORDER BY p.created_at DESC) FROM projects.projects p WHERE p.tenant_id = p_tenant), '[]'::jsonb),
    'people', projects.people_list(p_tenant),
    'can_create', coalesce(projects.role_of(p_tenant), 'viewer') <> 'viewer',
    'is_manager', projects.is_manager(p_tenant));
END;
$$;

CREATE OR REPLACE FUNCTION projects.template_get(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t projects.project_templates;
BEGIN
  PERFORM projects.require_member(p_tenant);
  SELECT * INTO t FROM projects.project_templates WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  RETURN projects.template_json(t) || jsonb_build_object('stages', t.stages, 'milestones', t.milestones, 'tasks',
    (SELECT coalesce(jsonb_agg(x || CASE WHEN x ? 'recurrence' THEN jsonb_build_object('repeat_label', projects.recur_label(x->'recurrence')) ELSE '{}'::jsonb END ORDER BY i), '[]'::jsonb)
       FROM jsonb_array_elements(t.tasks) WITH ORDINALITY y(x, i)),
    'budget_lines', t.budget_lines);
END;
$$;

-- Create (p_id NULL) or change a template. Any editor can create; the creator, owners and admins can change it.
CREATE OR REPLACE FUNCTION projects.template_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t projects.project_templates;
  b JSONB;
  v_name TEXT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO t FROM projects.project_templates WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
    PERFORM access.check(p_tenant, true, projects.is_manager(p_tenant) OR t.created_by = auth.uid(),
      'Only the person who made this template, owners and admins can change it');
  ELSE
    t.id := gen_random_uuid();
    t.tenant_id := p_tenant;
    t.created_by := auth.uid();
    t.created_at := now();
    t.uses := 0;
    t.archived := false;
    SELECT p.id INTO t.source_project_id FROM projects.projects p
      WHERE p.id = projects.uid(p_data->'source_project_id') AND p.tenant_id = p_tenant;
  END IF;

  IF p_data ? 'name' OR p_id IS NULL THEN
    v_name := projects.txt(p_data->'name', 120, 'the name');
    IF v_name IS NULL THEN RAISE EXCEPTION 'Give the template a name'; END IF;
    IF EXISTS (SELECT 1 FROM projects.project_templates WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(v_name) AND id <> t.id) THEN
      RAISE EXCEPTION 'There is already a template called %', v_name;
    END IF;
    t.name := v_name;
  END IF;
  IF p_data ? 'archived' THEN t.archived := coalesce((p_data->>'archived')::boolean, false); END IF;

  -- Content: a full body replaces the plan; a save with only name or archived keeps it
  IF p_id IS NULL OR p_data ?| ARRAY['description', 'billing_type', 'hourly_rate', 'fixed_price', 'budget_hours', 'budget_amount',
      'duration_days', 'stages', 'milestones', 'tasks', 'budget_lines'] THEN
    b := projects.template_clean(p_tenant, jsonb_build_object(
        'description', t.description, 'billing_type', t.billing_type, 'hourly_rate', t.hourly_rate, 'fixed_price', t.fixed_price,
        'budget_hours', t.budget_hours, 'budget_amount', t.budget_amount, 'duration_days', t.duration_days,
        'stages', CASE WHEN p_id IS NULL THEN NULL ELSE t.stages END, 'milestones', t.milestones, 'tasks', t.tasks,
        'budget_lines', t.budget_lines) || (p_data - 'name' - 'archived' - 'source_project_id'), false);
    t.description := b->>'description';
    t.billing_type := b->>'billing_type';
    t.hourly_rate := (b->>'hourly_rate')::numeric;
    t.fixed_price := (b->>'fixed_price')::numeric;
    t.budget_hours := (b->>'budget_hours')::numeric;
    t.budget_amount := (b->>'budget_amount')::numeric;
    t.duration_days := (b->>'duration_days')::int;
    t.stages := b->'stages';
    t.milestones := b->'milestones';
    t.tasks := b->'tasks';
    t.budget_lines := b->'budget_lines';
  END IF;
  t.updated_at := now();

  IF p_id IS NULL THEN
    INSERT INTO projects.project_templates SELECT t.*;
  ELSE
    UPDATE projects.project_templates SET name = t.name, description = t.description, billing_type = t.billing_type,
      hourly_rate = t.hourly_rate, fixed_price = t.fixed_price, budget_hours = t.budget_hours, budget_amount = t.budget_amount,
      duration_days = t.duration_days, stages = t.stages, milestones = t.milestones, tasks = t.tasks,
      budget_lines = t.budget_lines, archived = t.archived, updated_at = t.updated_at
    WHERE id = t.id;
  END IF;
  RETURN projects.template_json(t);
END;
$$;

-- Save a live project as a template
CREATE OR REPLACE FUNCTION projects.template_from_project(p_tenant UUID, p_project UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p projects.projects;
  v_data JSONB := coalesce(p_data, '{}'::jsonb);
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  RETURN projects.template_save(p_tenant, NULL, projects.template_snapshot(p, false)
    || jsonb_build_object('name', coalesce(nullif(btrim(v_data->>'name'), ''), left(p.name, 110) || ' template'),
                          'source_project_id', p.id)
    || CASE WHEN v_data ? 'description' THEN jsonb_build_object('description', v_data->'description') ELSE '{}'::jsonb END);
END;
$$;

-- Start a project from a template.
-- p_data: name, start_date, end_date (fits the plan to it), customer_id, company_id, manager_id, status, roles {role: user id}
CREATE OR REPLACE FUNCTION projects.template_start(p_tenant UUID, p_template UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t projects.project_templates;
  v_project UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO t FROM projects.project_templates WHERE id = p_template AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  IF t.archived THEN RAISE EXCEPTION 'This template is archived. Restore it first.'; END IF;
  IF p_data IS NOT NULL AND jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  p_data := coalesce(p_data, '{}'::jsonb);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN p_data := p_data || jsonb_build_object('name', t.name); END IF;
  v_project := projects.template_build(p_tenant, jsonb_build_object('description', t.description, 'billing_type', t.billing_type,
      'hourly_rate', t.hourly_rate, 'fixed_price', t.fixed_price, 'budget_hours', t.budget_hours, 'budget_amount', t.budget_amount,
      'duration_days', t.duration_days, 'stages', t.stages, 'milestones', t.milestones, 'tasks', t.tasks, 'budget_lines', t.budget_lines),
    p_data, t.id, false);
  RETURN jsonb_build_object('id', v_project, 'number', (SELECT number FROM projects.projects WHERE id = v_project));
END;
$$;

-- Copy an existing project. p_data as template_start, plus keep_people (default true): same people on the same tasks.
CREATE OR REPLACE FUNCTION projects.project_copy(p_tenant UUID, p_project UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p projects.projects;
  v_data JSONB := coalesce(p_data, '{}'::jsonb);
  v_keep BOOLEAN := coalesce((v_data->>'keep_people')::boolean, true);
  v_project UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  v_data := jsonb_build_object('name', left('Copy of ' || p.name, 200), 'customer_id', p.customer_id, 'company_id', p.company_id)
    || CASE WHEN v_keep THEN jsonb_build_object('manager_id', p.manager_id) ELSE '{}'::jsonb END
    || (v_data - 'keep_people');
  v_project := projects.template_build(p_tenant, projects.template_snapshot(p, v_keep), v_data, p.template_id, v_keep);
  RETURN jsonb_build_object('id', v_project, 'number', (SELECT number FROM projects.projects WHERE id = v_project));
END;
$$;

-- Delete path. Projects made from it keep their tasks; they just lose the link.
CREATE OR REPLACE FUNCTION projects.template_delete(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t projects.project_templates;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO t FROM projects.project_templates WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Template not found'; END IF;
  PERFORM access.check(p_tenant, true, projects.is_manager(p_tenant) OR t.created_by = auth.uid(),
    'Only the person who made this template, owners and admins can delete it');
  DELETE FROM projects.project_templates WHERE id = t.id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true);
END;
$$;

-- ============================================================ grants
REVOKE EXECUTE ON FUNCTION projects.template_clean(UUID, JSONB, BOOLEAN), projects.template_snapshot(projects.projects, BOOLEAN),
  projects.template_build(UUID, JSONB, JSONB, UUID, BOOLEAN), projects.template_json(projects.project_templates),
  projects.task_repeat_next()
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION projects.template_list(UUID), projects.template_get(UUID, UUID), projects.template_save(UUID, UUID, JSONB),
  projects.template_from_project(UUID, UUID, JSONB), projects.template_start(UUID, UUID, JSONB), projects.project_copy(UUID, UUID, JSONB),
  projects.template_delete(UUID, UUID), projects.task_repeat_set(UUID, UUID, JSONB), projects.task_repeat_preview(UUID, JSONB, DATE)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.template_list(UUID), projects.template_get(UUID, UUID), projects.template_save(UUID, UUID, JSONB),
  projects.template_from_project(UUID, UUID, JSONB), projects.template_start(UUID, UUID, JSONB), projects.project_copy(UUID, UUID, JSONB),
  projects.template_delete(UUID, UUID), projects.task_repeat_set(UUID, UUID, JSONB), projects.task_repeat_preview(UUID, JSONB, DATE)
  TO authenticated;
GRANT EXECUTE ON FUNCTION projects.recur_clean(JSONB, DATE), projects.recur_next(JSONB, DATE), projects.recur_month_day(DATE, JSONB),
  projects.recur_label(JSONB), projects.recur_template(JSONB) TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
