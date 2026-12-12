-- 4660: alarm for scheduled jobs that fail quietly.
--
-- Why: the 06:15 agent job turned every failure into a RAISE WARNING. In the
-- 141 companies that require two-step sign-in, every agent run was refused for
-- about two weeks and nobody saw it (fixed in 4640/4650). 2,562 functions
-- swallow errors the same way, so instead of rewriting them, jobs that matter
-- record what happened and the platform admins get a notification when more
-- than 10% of a run fails.
--
-- platform.job_outcomes            one row per job run: ok, failed, top errors (kept 90 days)
-- platform.note_job_run(...)       records a run; raises the alarm; never breaks the job
-- planning.run_agents_scheduled()  first job wired in (same logic as 4640, plus counting)
--
-- The alarm is a crm.notifications row for each platform admin (sysadmin.admins)
-- who is a member of the house company (core.sales_desk()), at most one per job a day.

CREATE TABLE IF NOT EXISTS platform.job_outcomes (
  id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  job     text NOT NULL,
  ran_at  timestamptz NOT NULL DEFAULT now(),
  ok      int NOT NULL DEFAULT 0 CHECK (ok >= 0),
  failed  int NOT NULL DEFAULT 0 CHECK (failed >= 0),
  errors  jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(errors) = 'array')
);
CREATE INDEX IF NOT EXISTS job_outcomes_job_ran_at ON platform.job_outcomes (job, ran_at DESC);
ALTER TABLE platform.job_outcomes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON platform.job_outcomes FROM PUBLIC, anon, authenticated;

-- Share of failed runs above which the platform admins are told.
CREATE OR REPLACE FUNCTION platform.job_alarm_threshold()
 RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$ SELECT 0.10::numeric $function$;

-- p_errors: an object of {"error text": count}; the 5 most common are kept.
CREATE OR REPLACE FUNCTION platform.note_job_run(p_job text, p_ok int, p_failed int, p_errors jsonb DEFAULT '{}'::jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_total int := coalesce(p_ok, 0) + coalesce(p_failed, 0);
  v_top jsonb;
  v_body text;
BEGIN
  SELECT coalesce(jsonb_agg(jsonb_build_object('error', e.key, 'n', e.n) ORDER BY e.n DESC), '[]'::jsonb)
    INTO v_top
    FROM (SELECT key, value::int AS n FROM jsonb_each_text(coalesce(p_errors, '{}'::jsonb))
          ORDER BY value::int DESC LIMIT 5) e;

  INSERT INTO platform.job_outcomes (job, ok, failed, errors)
  VALUES (p_job, coalesce(p_ok, 0), coalesce(p_failed, 0), v_top);

  IF coalesce(p_failed, 0) > 0 AND p_failed::numeric / greatest(v_total, 1) > platform.job_alarm_threshold() THEN
    v_body := p_failed || ' of ' || v_total || ' runs failed at ' || to_char(now() AT TIME ZONE 'UTC', 'HH24:MI') || ' UTC.'
      || coalesce(E'\n\nMost common: ' || (SELECT string_agg((x->>'error') || ' (' || (x->>'n') || ')', E'\n' ORDER BY (x->>'n')::int DESC)
                                           FROM jsonb_array_elements(v_top) x), '');
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    SELECT core.sales_desk(), a.user_id, 'Scheduled job failing: ' || p_job, left(v_body, 4000), '/dashboard/platform',
           'job-alarm:' || p_job || ':' || to_char((now() AT TIME ZONE 'UTC')::date, 'YYYY-MM-DD'), 'platform'
      FROM sysadmin.admins a
      JOIN public.tenant_members m ON m.user_id = a.user_id AND m.tenant_id = core.sales_desk()
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL
    DO UPDATE SET title = excluded.title, body = excluded.body, read_at = NULL;
  END IF;

  DELETE FROM platform.job_outcomes WHERE job = p_job AND ran_at < now() - interval '90 days';
EXCEPTION WHEN OTHERS THEN
  -- the alarm must never break the job it watches
  RAISE WARNING 'note_job_run for % failed: %', p_job, SQLERRM;
END;
$function$;
REVOKE ALL ON FUNCTION platform.note_job_run(text, int, int, jsonb) FROM PUBLIC, anon, authenticated;

-- Adds one error to an {"error": count} object (errors cut to 150 characters).
CREATE OR REPLACE FUNCTION platform.job_error_add(p_errors jsonb, p_error text)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT coalesce(p_errors, '{}'::jsonb)
    || jsonb_build_object(left(coalesce(p_error, 'unknown'), 150),
                          coalesce((p_errors ->> left(coalesce(p_error, 'unknown'), 150))::int, 0) + 1);
$function$;

CREATE OR REPLACE FUNCTION planning.run_agents_scheduled()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE s RECORD; n INT := 0; v_failed INT := 0; v_errors jsonb := '{}'::jsonb;
BEGIN
  FOR s IN
    SELECT DISTINCT ON (q.tenant_id, q.agent) q.tenant_id, q.agent, q.run_as FROM (
      SELECT st.tenant_id, st.agent, st.updated_by AS run_as, 2 AS pick
        FROM planning.agent_settings st
        WHERE st.enabled AND st.auto_run AND NOT EXISTS (SELECT 1 FROM brain.agent_policies bp WHERE bp.tenant_id = st.tenant_id AND bp.agent = st.agent)
      UNION ALL
      SELECT bp.tenant_id, bp.agent, bp.updated_by, 1
        FROM brain.agent_policies bp
        WHERE bp.mode = 'auto' AND NOT bp.paused
          AND (planning.agent_setting(bp.tenant_id, bp.agent)).enabled
    ) q
    WHERE q.agent IN ('collections', 'purchasing', 'banking', 'triage', 'bills', 'stock') AND q.run_as IS NOT NULL
      AND NOT coalesce(demo.is_demo_tenant(q.tenant_id), false)
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = q.tenant_id AND m.user_id = q.run_as AND m.role IN ('owner', 'admin'))
    ORDER BY q.tenant_id, q.agent, q.pick
  LOOP
    BEGIN
      -- 4640: the scheduled job has no session to verify, so it counts as two-step verified (aal2)
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.run_as, 'role', 'authenticated', 'aal', 'aal2',
        'email', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1;
      v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  FOR s IN
    SELECT t.tenant_id, r.key AS agent, (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = t.tenant_id AND m.role = 'owner'
      ORDER BY m.user_id LIMIT 1) AS run_as
    FROM (SELECT DISTINCT tenant_id FROM public.tenant_members) t CROSS JOIN planning.agent_registry r
    WHERE NOT coalesce(demo.is_demo_tenant(t.tenant_id), false)
      AND core.insights_on(t.tenant_id)
      AND (planning.agent_setting(t.tenant_id, r.key)).enabled
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals p WHERE p.tenant_id = t.tenant_id AND p.agent = r.key AND p.created_at::date = current_date)
  LOOP
    CONTINUE WHEN s.run_as IS NULL;
    BEGIN
      PERFORM core.insights_ran(s.tenant_id, 'daily_agents');
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.run_as, 'role', 'authenticated', 'aal', 'aal2',
        'email', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1;
      v_errors := platform.job_error_add(v_errors, SQLERRM);
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  -- 4660: record the run; tells the platform admins if more than 10% failed
  PERFORM platform.note_job_run('planning-agents-daily', n, v_failed, v_errors);
  RETURN n;
END;
$function$;
REVOKE ALL ON FUNCTION planning.run_agents_scheduled() FROM PUBLIC, anon, authenticated;
