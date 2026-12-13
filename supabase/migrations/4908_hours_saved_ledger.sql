-- 4908: Hours-saved ledger. Turns what the agents did into an honest time estimate,
-- grouped into three AI staff roles a small business understands:
--   bookkeeper  AI bookkeeper        (Accounting, Finance, Tax, E-invoicing, Subscriptions)
--   sales       AI sales assistant   (Sales, Marketing, Social, Shop, Support)
--   office      AI office manager    (everything else: HR, Projects, Purchasing, Stock, ...)
--
-- Counting, per finished proposal (status done, not undone):
--   items an agent finished itself (result->'did', 4906)  x done_min
--   every other approved item it prepared                 x prep_min
-- prep_min = time a person spends finding the case and getting it ready;
-- done_min = that plus doing it. Rejected, failed and expired work counts nothing.
-- These are estimates and every screen must say so.

CREATE TABLE IF NOT EXISTS planning.agent_staff (
  agent    text PRIMARY KEY,
  role     text NOT NULL CHECK (role IN ('bookkeeper', 'sales', 'office')),
  prep_min numeric NOT NULL CHECK (prep_min > 0 AND prep_min <= 240),
  done_min numeric NOT NULL CHECK (done_min >= prep_min AND done_min <= 480)
);
ALTER TABLE planning.agent_staff ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.agent_staff FROM PUBLIC, anon, authenticated;

-- Built-in agents (not in agent_registry)
INSERT INTO planning.agent_staff (agent, role, prep_min, done_min) VALUES
  ('collections', 'bookkeeper', 4, 8), ('close', 'bookkeeper', 10, 20), ('cash', 'bookkeeper', 5, 10),
  ('banking', 'bookkeeper', 2, 3), ('bills', 'bookkeeper', 3, 5), ('expenses', 'bookkeeper', 3, 5),
  ('payroll', 'bookkeeper', 5, 10), ('credit', 'bookkeeper', 5, 10), ('billcheck', 'bookkeeper', 3, 6),
  ('prepay', 'bookkeeper', 3, 6), ('payready', 'bookkeeper', 3, 6), ('cashwatch', 'bookkeeper', 3, 6),
  ('margin', 'bookkeeper', 5, 10),
  ('renewals', 'sales', 5, 10), ('quotes', 'sales', 5, 10), ('winback', 'sales', 5, 10),
  ('triage', 'sales', 3, 6), ('markdown', 'sales', 4, 8),
  ('purchasing', 'office', 5, 10), ('stock', 'office', 3, 6), ('chase', 'office', 3, 6),
  ('season', 'office', 4, 8), ('ship', 'office', 3, 6)
ON CONFLICT (agent) DO NOTHING;

-- The 4905 agents, with their own minutes
INSERT INTO planning.agent_staff (agent, role, prep_min, done_min) VALUES
  ('timesheet_approve', 'office', 3, 5), ('project_paperwork', 'office', 4, 8),
  ('purchase_request', 'office', 4, 8), ('contract_tasks', 'office', 4, 8),
  ('travel_spend', 'office', 4, 8), ('lead_first_touch', 'sales', 4, 10), ('chat_waiting', 'sales', 3, 6)
ON CONFLICT (agent) DO NOTHING;

-- Every other registry agent by its module
INSERT INTO planning.agent_staff (agent, role, prep_min, done_min)
SELECT r.key,
  CASE WHEN r.module IN ('Accounting', 'Finance', 'Tax', 'E-invoicing', 'Subscriptions') THEN 'bookkeeper'
       WHEN r.module IN ('Sales', 'Marketing', 'Social', 'Shop', 'Support') THEN 'sales'
       ELSE 'office' END,
  4, 8
FROM planning.agent_registry r
ON CONFLICT (agent) DO NOTHING;

CREATE OR REPLACE FUNCTION planning.staff_role_label(p_role text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_role WHEN 'bookkeeper' THEN 'AI bookkeeper' WHEN 'sales' THEN 'AI sales assistant' ELSE 'AI office manager' END;
$$;

-- The ledger rows: one per finished proposal, with its counted minutes.
CREATE OR REPLACE FUNCTION planning.hours_saved_rows(p_tenant uuid, p_from date, p_to date)
RETURNS TABLE(proposal_id uuid, agent text, role text, executed_at timestamptz, auto boolean,
              prepared int, finished int, minutes numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH p AS (
    SELECT p.id, p.agent, p.executed_at, coalesce(p.auto, false) AS auto,
      (SELECT count(*) FROM jsonb_array_elements(coalesce(p.items, '[]'::jsonb)) x
        WHERE NOT ((x->>'key') = ANY (coalesce(p.skipped, '{}'))))::int AS approved,
      CASE WHEN jsonb_typeof(p.result->'did') = 'array' THEN jsonb_array_length(p.result->'did') ELSE 0 END AS did
    FROM planning.agent_proposals p
    WHERE p.tenant_id = p_tenant AND p.status = 'done' AND NOT coalesce(p.result ? 'undone_at', false)
      AND p.executed_at >= p_from AND p.executed_at < p_to + 1
  )
  SELECT p.id, p.agent, coalesce(s.role, 'office'), p.executed_at, p.auto,
    greatest(p.approved - p.did, 0), p.did,
    greatest(p.approved - p.did, 0) * coalesce(s.prep_min, 3) + p.did * coalesce(s.done_min, 6)
  FROM p LEFT JOIN planning.agent_staff s ON s.agent = p.agent;
$$;

CREATE OR REPLACE FUNCTION planning.hours_saved(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_from date := coalesce(p_from, date_trunc('month', current_date)::date);
        v_to date := coalesce(p_to, current_date);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_to < v_from OR v_to - v_from > 400 THEN RAISE EXCEPTION 'Choose a range of up to 400 days'; END IF;
  RETURN (
    WITH r AS (SELECT * FROM planning.hours_saved_rows(p_tenant, v_from, v_to))
    SELECT jsonb_build_object(
      'from', v_from, 'to', v_to, 'estimate', true,
      'minutes', coalesce(sum(r.minutes), 0),
      'hours', round(coalesce(sum(r.minutes), 0) / 60.0, 1),
      'prepared', coalesce(sum(r.prepared), 0), 'finished', coalesce(sum(r.finished), 0),
      'on_its_own', count(*) FILTER (WHERE r.auto),
      'roles', (SELECT jsonb_agg(jsonb_build_object('role', x.role, 'label', planning.staff_role_label(x.role),
                   'tasks', coalesce(y.tasks, 0), 'finished', coalesce(y.finished, 0),
                   'hours', round(coalesce(y.minutes, 0) / 60.0, 1),
                   'top', coalesce(y.top, '[]'::jsonb)) ORDER BY coalesce(y.minutes, 0) DESC, x.ord)
                FROM (VALUES ('bookkeeper', 1), ('sales', 2), ('office', 3)) x(role, ord)
                LEFT JOIN LATERAL (
                  SELECT sum(r2.prepared + r2.finished) AS tasks, sum(r2.finished) AS finished, sum(r2.minutes) AS minutes,
                    (SELECT jsonb_agg(jsonb_build_object('agent', a.agent, 'name', a.name, 'tasks', a.tasks, 'hours', a.hours)
                       ORDER BY a.minutes DESC)
                     FROM (SELECT r3.agent, coalesce(g.name, initcap(replace(r3.agent, '_', ' '))) AS name,
                             sum(r3.prepared + r3.finished) AS tasks, sum(r3.minutes) AS minutes,
                             round(sum(r3.minutes) / 60.0, 1) AS hours
                           FROM r r3 LEFT JOIN planning.agent_registry g ON g.key = r3.agent
                           WHERE r3.role = x.role GROUP BY r3.agent, g.name ORDER BY sum(r3.minutes) DESC LIMIT 5) a) AS top
                  FROM r r2 WHERE r2.role = x.role) y ON true))
    FROM r);
END $$;

REVOKE ALL ON FUNCTION planning.hours_saved_rows(uuid, date, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION planning.hours_saved(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.hours_saved(uuid, date, date) TO authenticated;
