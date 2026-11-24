-- 202: Agents in every module.
-- 1) A registry for new agents, so adding one is a row plus a scan function instead of editing seven functions.
-- 2) run_agent hands registry agents to planning.scan_<key>(tenant) -> (items, total, title, summary).
-- 3) decide_agent turns each approved item into a task (crm.activities) for the approver, skipping open duplicates.
-- 4) Batch 1 agents: Manufacturing, Projects, Field service, Scheduler.

CREATE TABLE IF NOT EXISTS planning.agent_registry (
  key TEXT PRIMARY KEY CHECK (key ~ '^[a-z_]{2,30}$'),
  module TEXT NOT NULL,
  name TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE planning.agent_registry ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS agent_registry_read ON planning.agent_registry;
CREATE POLICY agent_registry_read ON planning.agent_registry FOR SELECT TO authenticated USING (true);
GRANT SELECT ON planning.agent_registry TO authenticated;

CREATE OR REPLACE FUNCTION planning.agent_keys(p_cash BOOLEAN)
RETURNS TEXT[] LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT ARRAY['collections', 'purchasing', 'close'] || CASE WHEN p_cash THEN ARRAY['cash'] ELSE '{}'::text[] END
    || ARRAY['banking', 'triage', 'bills', 'expenses', 'payroll', 'credit', 'stock', 'chase', 'renewals', 'quotes', 'season',
             'ship', 'winback', 'margin', 'billcheck', 'prepay', 'markdown', 'payready', 'cashwatch']
    || coalesce((SELECT array_agg(key ORDER BY created_at, key) FROM planning.agent_registry), '{}');
$$;

-- The agent columns had fixed CHECK lists; check against the registry-aware list with a trigger instead.
CREATE OR REPLACE FUNCTION planning.check_agent_key() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $$
BEGIN
  IF NOT (NEW.agent = ANY (planning.agent_keys(true))) THEN RAISE EXCEPTION 'Unknown agent %', NEW.agent USING ERRCODE = '23514'; END IF;
  RETURN NEW;
END $$;
ALTER TABLE brain.agent_policies DROP CONSTRAINT IF EXISTS agent_policies_agent_check;
ALTER TABLE planning.agent_settings DROP CONSTRAINT IF EXISTS agent_settings_agent_check;
ALTER TABLE planning.agent_proposals DROP CONSTRAINT IF EXISTS agent_proposals_agent_check;
DROP TRIGGER IF EXISTS check_agent_key ON brain.agent_policies;
DROP TRIGGER IF EXISTS check_agent_key ON planning.agent_settings;
DROP TRIGGER IF EXISTS check_agent_key ON planning.agent_proposals;
CREATE TRIGGER check_agent_key BEFORE INSERT OR UPDATE OF agent ON brain.agent_policies FOR EACH ROW EXECUTE FUNCTION planning.check_agent_key();
CREATE TRIGGER check_agent_key BEFORE INSERT OR UPDATE OF agent ON planning.agent_settings FOR EACH ROW EXECUTE FUNCTION planning.check_agent_key();
CREATE TRIGGER check_agent_key BEFORE INSERT OR UPDATE OF agent ON planning.agent_proposals FOR EACH ROW EXECUTE FUNCTION planning.check_agent_key();

-- Replace the hard-coded agent lists with the registry-aware one.
DO $x$ DECLARE f RECORD; src TEXT; out TEXT;
  core TEXT := '''collections'', ''purchasing'', ''close'',( ''cash'',)? ''banking'', ''triage'', ''bills'', ''expenses'', ''payroll'', ''credit'', ''stock'', ''chase'', ''renewals'', ''quotes'', ''season'', ''ship'', ''winback'', ''margin'', ''billcheck'', ''prepay'', ''markdown'', ''payready'', ''cashwatch''';
BEGIN
  FOR f IN SELECT p.oid, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname, p.proname) IN (('planning','run_agent'), ('planning','agents_overview'), ('planning','save_agent_settings'), ('brain','save_agent_policy')) LOOP
    src := pg_get_functiondef(f.oid);
    IF src ~ 'agent_keys\(' AND f.proname <> 'run_agent' THEN CONTINUE; END IF;
    out := regexp_replace(src, 'NOT IN \(' || replace(core, '( ''cash'',)?', ' ''cash'',') || '\)', '<> ALL (planning.agent_keys(true))', 'g');
    out := regexp_replace(out, 'NOT IN \(' || replace(core, '( ''cash'',)?', '') || '\)', '<> ALL (planning.agent_keys(false))', 'g');
    out := regexp_replace(out, 'ARRAY\[' || replace(core, '( ''cash'',)?', ' ''cash'',') || '\]', 'planning.agent_keys(true)', 'g');
    IF f.proname = 'run_agent' AND out !~ 'agent_registry' THEN
      out := replace(out, E'  IF p_agent = ''collections'' THEN',
        E'  IF p_agent IN (SELECT r.key FROM planning.agent_registry r) THEN\n'
        || E'    EXECUTE format(''SELECT s.items, s.total, s.title, s.summary FROM planning.%I($1) s'', ''scan_'' || p_agent)\n'
        || E'      INTO items, total, title, summary USING p_tenant;\n'
        || E'    items := coalesce(items, ''[]''::jsonb); total := coalesce(total, 0);\n\n'
        || E'  ELSIF p_agent = ''collections'' THEN');
    END IF;
    IF out = src THEN RAISE NOTICE 'unchanged: %', f.proname; ELSE EXECUTE out; END IF;
  END LOOP;
END $x$;

-- Approving a registry agent: one task per item for the person who approved, unless the same task is still open.
CREATE OR REPLACE FUNCTION planning.act_registry(p_tenant UUID, p_items JSONB, p_skip TEXT[], p_agent TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE it JSONB; made INT := 0; open_already INT := 0; subj TEXT;
BEGIN
  FOR it IN SELECT x FROM jsonb_array_elements(p_items) x WHERE NOT (x->>'key' = ANY(coalesce(p_skip, '{}'))) LOOP
    subj := left(coalesce(nullif(btrim(it->>'task'), ''), it->>'title', 'Follow up'), 200);
    IF EXISTS (SELECT 1 FROM crm.activities a WHERE a.tenant_id = p_tenant AND a.kind = 'task' AND a.done_at IS NULL AND a.subject = subj) THEN
      open_already := open_already + 1; CONTINUE;
    END IF;
    INSERT INTO crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
    VALUES (p_tenant, 'task', subj,
      coalesce(it->>'why', '') || CASE WHEN it->>'link' IS NOT NULL THEN chr(10) || 'Open: ' || (it->>'link') ELSE '' END
        || chr(10) || 'From the ' || p_agent || ' agent.',
      current_date + coalesce((it->>'due_in_days')::int, 1), auth.uid(), auth.uid());
    made := made + 1;
  END LOOP;
  RETURN jsonb_build_object('tasks', made, 'already_open', open_already,
    'message', made || CASE WHEN made = 1 THEN ' task' ELSE ' tasks' END || ' added to your to-do list'
      || CASE WHEN open_already > 0 THEN '; ' || open_already || ' were already on it' ELSE '' END || '.');
END $$;
REVOKE ALL ON FUNCTION planning.act_registry(UUID, JSONB, TEXT[], TEXT) FROM PUBLIC, anon, authenticated;

DO $x$ DECLARE src TEXT; out TEXT;
BEGIN
  src := pg_get_functiondef('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure);
  IF src ~ 'act_registry' THEN RETURN; END IF;
  out := replace(src, E'    ELSIF p.agent = ''purchasing'' THEN',
    E'    ELSIF p.agent IN (SELECT r.key FROM planning.agent_registry r) THEN\n'
    || E'      res := planning.act_registry(p_tenant, p.items, skip, p.agent);\n\n'
    || E'    ELSIF p.agent = ''purchasing'' THEN');
  IF out = src THEN RAISE EXCEPTION 'decide_agent hook not placed'; END IF;
  EXECUTE out;
END $x$;

-- ---------- Batch 1 ----------

-- Manufacturing: orders due within 3 days or late, and orders short of components.
CREATE OR REPLACE FUNCTION planning.scan_mfglate(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH o AS (
    SELECT o.id, o.number, o.due_date, o.status, o.quantity - o.produced AS left_to_make, i.name AS item,
      (SELECT string_agg(ci.name || ' (short ' || (c.required - c.consumed - coalesce(ci.quantity, 0)) || ')', ', ')
         FROM mfg.order_components c JOIN inventory.items ci ON ci.id = c.item_id
         WHERE c.order_id = o.id AND c.required - c.consumed > coalesce(ci.quantity, 0)) AS short
    FROM mfg.orders o LEFT JOIN inventory.items i ON i.id = o.item_id
    WHERE o.tenant_id = p_tenant AND o.status IN ('draft', 'confirmed', 'in_progress') AND o.quantity > o.produced
  ), f AS (
    SELECT o.*, CASE WHEN o.due_date < current_date THEN 'late' WHEN o.short IS NOT NULL THEN 'short' ELSE 'due_soon' END AS kind
    FROM o WHERE o.due_date < current_date + 3 OR o.short IS NOT NULL
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'mo:' || f.id || ':' || f.kind, 'order_id', f.id, 'number', f.number, 'item', f.item, 'kind', f.kind,
      'due_date', f.due_date, 'left_to_make', f.left_to_make, 'short', f.short,
      'title', 'MO-' || f.number || coalesce(' · ' || f.item, ''),
      'why', CASE f.kind WHEN 'late' THEN 'Was due ' || to_char(f.due_date, 'FMDD Mon') || ', ' || f.left_to_make || ' still to make.'
                         WHEN 'short' THEN 'Not enough stock to finish: ' || f.short || '.'
                         ELSE 'Due ' || to_char(f.due_date, 'FMDD Mon') || ' and still ' || replace(f.status, '_', ' ') || ', ' || f.left_to_make || ' to make.' END,
      'task', CASE f.kind WHEN 'short' THEN 'Get components for MO-' || f.number ELSE 'Finish or reschedule MO-' || f.number END,
      'link', '/saas/manufacturing/orders/' || f.id) ORDER BY f.due_date), '[]'::jsonb),
    0::numeric,
    CASE count(*) WHEN 1 THEN '1 production order at risk' ELSE count(*) || ' production orders at risk' END,
    'Open orders that are late, due in the next 3 days, or short of components in stock. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Projects: over hours budget, and approved billable time nobody has invoiced after 14 days.
CREATE OR REPLACE FUNCTION planning.scan_projburn(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH p AS (
    SELECT p.id, p.number, p.name, p.budget_hours, p.hourly_rate,
      coalesce((SELECT sum(t.hours) FROM projects.time_entries t WHERE t.project_id = p.id AND t.status <> 'rejected'), 0) AS used,
      (SELECT count(*) FROM projects.tasks k WHERE k.project_id = p.id) AS tasks,
      (SELECT count(*) FROM projects.tasks k WHERE k.project_id = p.id AND k.done_at IS NOT NULL) AS done,
      coalesce((SELECT sum(t.hours * coalesce(t.rate, p.hourly_rate, 0)) FROM projects.time_entries t
         WHERE t.project_id = p.id AND t.billable AND t.status = 'approved' AND t.invoice_id IS NULL AND t.entry_date < current_date - 14), 0) AS unbilled
    FROM projects.projects p WHERE p.tenant_id = p_tenant AND p.status IN ('active', 'on_hold')
  ), f AS (
    SELECT p.*, 'budget' AS kind FROM p
      WHERE p.budget_hours > 0 AND p.used >= p.budget_hours * 0.8 AND (p.tasks = 0 OR p.done::numeric / p.tasks < p.used / p.budget_hours)
    UNION ALL SELECT p.*, 'unbilled' FROM p WHERE p.unbilled > 0
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'proj:' || f.id || ':' || f.kind, 'project_id', f.id, 'project', f.name, 'kind', f.kind, 'amount', round(f.unbilled, 2),
      'title', coalesce(f.number || ' · ', '') || f.name,
      'why', CASE f.kind WHEN 'budget' THEN round(f.used, 1) || ' of ' || round(f.budget_hours, 1) || ' budgeted hours used, '
                    || CASE WHEN f.tasks > 0 THEN round(100.0 * f.done / f.tasks) || '% of tasks done.' ELSE 'no tasks tracked.' END
                  ELSE round(f.unbilled, 2) || ' of approved billable time older than 14 days is not invoiced.' END,
      'task', CASE f.kind WHEN 'budget' THEN 'Review budget on ' || f.name ELSE 'Invoice unbilled time on ' || f.name END,
      'link', '/saas/projects/' || f.id)), '[]'::jsonb),
    coalesce(sum(f.unbilled) FILTER (WHERE f.kind = 'unbilled'), 0),
    CASE count(*) WHEN 1 THEN '1 project needs attention' ELSE count(*) || ' projects need attention' END,
    'Projects using hours faster than tasks get done (80% of budget or more), and approved billable time left uninvoiced for over 14 days. Approving puts a task for each on your to-do list.'
  FROM f;
$$;

-- Field service: jobs with no technician, visits past their window with nobody on site, and jobs past their resolve-by time.
CREATE OR REPLACE FUNCTION planning.scan_fieldgaps(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT j.id, j.number, j.title, j.customer_name, j.priority,
      CASE WHEN j.resolve_due < now() THEN 'overdue'
           WHEN j.technician_id IS NULL THEN 'unassigned'
           ELSE 'missed' END AS kind, j.resolve_due, j.scheduled_start, j.window_start
    FROM field.jobs j
    WHERE j.tenant_id = p_tenant AND j.status IN ('new', 'scheduled', 'travelling', 'on_site')
      AND (j.resolve_due < now()
        OR (j.technician_id IS NULL AND (j.created_at < now() - interval '1 day' OR j.window_start < now() + interval '2 days'))
        OR (j.status IN ('scheduled', 'travelling') AND j.arrived_at IS NULL AND coalesce(j.scheduled_end, j.scheduled_start + interval '2 hours') < now()))
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'job:' || f.id || ':' || f.kind, 'job_id', f.id, 'number', f.number, 'customer', f.customer_name, 'kind', f.kind,
      'title', 'Job ' || f.number || ' · ' || coalesce(f.title, 'service visit') || coalesce(' for ' || f.customer_name, ''),
      'why', CASE f.kind WHEN 'overdue' THEN 'Should have been resolved by ' || to_char(f.resolve_due, 'FMDD Mon HH24:MI') || '.'
                         WHEN 'unassigned' THEN 'No technician assigned' || coalesce(', customer window starts ' || to_char(f.window_start, 'FMDD Mon'), '') || '.'
                         ELSE 'Was booked for ' || to_char(f.scheduled_start, 'FMDD Mon HH24:MI') || ' and nobody has arrived.' END,
      'task', CASE f.kind WHEN 'unassigned' THEN 'Assign a technician to job ' || f.number ELSE 'Call the customer about job ' || f.number END,
      'due_in_days', 0,
      'link', '/saas/field/jobs/' || f.id) ORDER BY f.kind, f.number), '[]'::jsonb),
    0::numeric,
    CASE count(*) WHEN 1 THEN '1 service job slipping' ELSE count(*) || ' service jobs slipping' END,
    'Open jobs past their resolve-by time, jobs with no technician after a day or within 2 days of the visit, and booked visits where nobody arrived. Approving puts a same-day task for each on your to-do list.'
  FROM f;
$$;

-- Scheduler: bookings in the next 48 hours with no reminder sent, and past bookings never marked attended or no-show.
CREATE OR REPLACE FUNCTION planning.scan_bookings(p_tenant UUID)
RETURNS TABLE (items JSONB, total NUMERIC, title TEXT, summary TEXT) LANGUAGE sql STABLE SET search_path TO '' AS $$
  WITH f AS (
    SELECT b.id, b.customer_name, b.customer_email, b.starts_at,
      CASE WHEN b.starts_at < now() THEN 'unmarked' ELSE 'unreminded' END AS kind
    FROM scheduler.bookings b
    WHERE b.tenant_id = p_tenant AND b.status = 'booked'
      AND ((b.starts_at BETWEEN now() AND now() + interval '48 hours' AND b.reminded_at IS NULL)
        OR (b.ends_at < now() AND b.ends_at > now() - interval '14 days' AND b.attendance IS NULL))
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'key', 'bk:' || f.id || ':' || f.kind, 'booking_id', f.id, 'customer', f.customer_name, 'email', f.customer_email, 'kind', f.kind,
      'starts_at', f.starts_at,
      'title', coalesce(f.customer_name, 'Booking') || ' · ' || to_char(f.starts_at, 'FMDD Mon HH24:MI'),
      'why', CASE f.kind WHEN 'unreminded' THEN 'Coming up and no reminder has gone out.' ELSE 'Finished but not marked attended or no-show.' END,
      'task', CASE f.kind WHEN 'unreminded' THEN 'Remind ' || coalesce(f.customer_name, 'customer') || ' of ' || to_char(f.starts_at, 'FMDD Mon HH24:MI')
                         ELSE 'Mark attendance for ' || coalesce(f.customer_name, 'booking') || ' on ' || to_char(f.starts_at, 'FMDD Mon') END,
      'due_in_days', 0,
      'link', '/saas/scheduler') ORDER BY f.starts_at), '[]'::jsonb),
    0::numeric,
    CASE count(*) WHEN 1 THEN '1 booking needs a hand' ELSE count(*) || ' bookings need a hand' END,
    'Bookings in the next 48 hours with no reminder sent, and bookings from the last 2 weeks never marked attended or no-show. Approving puts a same-day task for each on your to-do list.'
  FROM f;
$$;

REVOKE ALL ON FUNCTION planning.scan_mfglate(UUID), planning.scan_projburn(UUID), planning.scan_fieldgaps(UUID), planning.scan_bookings(UUID) FROM PUBLIC, anon, authenticated;

INSERT INTO planning.agent_registry (key, module, name) VALUES
  ('mfglate', 'Manufacturing', 'Production at risk'),
  ('projburn', 'Projects', 'Project budgets'),
  ('fieldgaps', 'Field service', 'Slipping jobs'),
  ('bookings', 'Scheduler', 'Booking follow-up')
ON CONFLICT (key) DO UPDATE SET module = EXCLUDED.module, name = EXCLUDED.name;
