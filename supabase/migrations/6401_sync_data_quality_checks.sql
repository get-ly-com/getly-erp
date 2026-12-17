-- Gap register category 52 "Data Synchronization": "Data quality checks" (MEDIUM).
--
-- Findings before writing this (live checks via Supabase MCP execute_sql on project
-- tgnlwebvbuppafytztym, plus a repo grep of D:\wt-live-gaps, the tip of build/live-gaps):
--   - planning.sync_jobs / sync_runs / sync_conflicts / sync_retry_queue is a real, already-wired
--     generic sync-job framework (migration 6397's comment confirms: planning.sync_tick(), a
--     "data-sync-tick" cron job, GET /sync/dashboard in accounting-service/sync-dashboard.js). It is
--     at 0 rows today because no tenant has configured a sync job yet, not because it is unbuilt.
--   - planning.sync_record_result(p_run, p_result) is how an external sync run reports back: it
--     already turns a jsonb 'failures' array into retry-queue rows and a jsonb 'conflicts' array into
--     planning.sync_conflicts rows (field-level value mismatches between "our" and "their" copy of a
--     record, auto-resolved per job by conflict_rule -- this is the "Advanced conflict resolution"
--     gap item in this same category, and it is ALREADY LIVE, confirmed by reading
--     sync_conflict_pick/sync_conflict_resolve/sync_conflicts_apply_rules: no further work needed
--     there).
--   - What sync_record_result has never had: any notion of a *data quality* issue -- a record that
--     synced successfully (it is not a write failure) and has no competing value from the other side
--     (it is not a conflict), but fails a shape check the business cares about: a required field is
--     blank, a value does not match the expected format (e.g. an email/phone pattern), or a value is
--     out of an allowed range/list. Grepping sync_record_result, sync_tick, sync_log and every
--     planning.sync_* function found nothing of the kind, and no table anywhere named or shaped like
--     a quality-issue log exists in schema planning.
--
-- This migration adds exactly that missing piece, at the same "bookkeeping, not execution" layer the
-- rest of the sync framework already lives at (the actual field-level checking happens wherever the
-- external sync run is driven from -- same division of labour as failures/conflicts today, which are
-- also computed outside Postgres and simply reported in via p_result):
--   1. planning.sync_quality_rules: per job, the field-level checks a tenant wants enforced
--      (required / format / max_length), so a quality dashboard can show *what* is being checked, not
--      just violations after the fact.
--   2. planning.sync_quality_issues: one row per flagged record/field on a given run, mirroring
--      sync_conflicts' shape (tenant_id, job_id, run_id, record_ref, field, detail) plus a severity.
--   3. sync_record_result is replaced (CREATE OR REPLACE, same signature) to additionally drain a new
--      'quality_issues' array out of p_result into sync_quality_issues, the same loop shape it already
--      uses for 'failures' and 'conflicts'. Existing failures/conflicts handling is untouched.
--   4. planning.sync_quality_summary(p_tenant, p_job default null): a read-only rollup (counts by
--      rule_type and severity, most recent 50 issues) for a dashboard, gated the same way
--      planning.sync_log already is (planning.sync_role: owner/admin only to manage, but see below
--      for the reporting grant).
--
-- Access: sync_quality_rules and sync_quality_issues get the same two-tier read split migration 6397
-- introduced for sync_jobs/sync_runs -- a "_managers_read" policy (owner, admin; matches every other
-- planning.sync_* table's existing read policy) plus an additive "_reporting_read" policy (owner,
-- admin, accountant, viewer), so this new table starts at the same reporting access level the rest of
-- the sync dashboard already uses, never a role outside {owner, admin, accountant, viewer}. Writes to
-- both tables only happen through SECURITY DEFINER functions (sync_quality_rules_save/delete gated by
-- planning.sync_role; sync_record_result already SECURITY DEFINER), so no INSERT/UPDATE/DELETE policy
-- is needed on either table (RLS defaults to deny, matching sync_conflicts/sync_retry_queue today).
--
-- Idempotent: CREATE TABLE IF NOT EXISTS, DROP POLICY IF EXISTS before each CREATE POLICY,
-- CREATE OR REPLACE FUNCTION throughout. Additive only: no existing table, column, policy or function
-- behaviour is changed except sync_record_result gaining one more loop (failures/conflicts logic is
-- copied verbatim from the live function read via pg_get_functiondef before this was written).
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS planning.sync_quality_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  job_id UUID NOT NULL REFERENCES planning.sync_jobs(id) ON DELETE CASCADE,
  field TEXT NOT NULL,
  rule_type TEXT NOT NULL CHECK (rule_type IN ('required', 'format', 'max_length')),
  rule_value TEXT,
  active BOOLEAN NOT NULL DEFAULT TRUE,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (job_id, field, rule_type)
);

CREATE TABLE IF NOT EXISTS planning.sync_quality_issues (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  job_id UUID NOT NULL REFERENCES planning.sync_jobs(id) ON DELETE CASCADE,
  run_id UUID REFERENCES planning.sync_runs(id) ON DELETE CASCADE,
  record_ref TEXT NOT NULL,
  field TEXT,
  rule_type TEXT,
  severity TEXT NOT NULL DEFAULT 'warning' CHECK (severity IN ('warning', 'error')),
  detail TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS sync_quality_rules_job_idx ON planning.sync_quality_rules(job_id);
CREATE INDEX IF NOT EXISTS sync_quality_issues_job_idx ON planning.sync_quality_issues(job_id, created_at DESC);
CREATE INDEX IF NOT EXISTS sync_quality_issues_run_idx ON planning.sync_quality_issues(run_id);

ALTER TABLE planning.sync_quality_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE planning.sync_quality_issues ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS sync_quality_rules_managers_read ON planning.sync_quality_rules;
CREATE POLICY sync_quality_rules_managers_read ON planning.sync_quality_rules FOR SELECT TO authenticated
  USING (tenant_id IN (
    SELECT tm.tenant_id FROM public.tenant_members tm
    WHERE tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin')
  ));

DROP POLICY IF EXISTS sync_quality_rules_reporting_read ON planning.sync_quality_rules;
CREATE POLICY sync_quality_rules_reporting_read ON planning.sync_quality_rules FOR SELECT TO authenticated
  USING (tenant_id IN (
    SELECT tm.tenant_id FROM public.tenant_members tm
    WHERE tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin', 'accountant', 'viewer')
  ));

DROP POLICY IF EXISTS sync_quality_issues_managers_read ON planning.sync_quality_issues;
CREATE POLICY sync_quality_issues_managers_read ON planning.sync_quality_issues FOR SELECT TO authenticated
  USING (tenant_id IN (
    SELECT tm.tenant_id FROM public.tenant_members tm
    WHERE tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin')
  ));

DROP POLICY IF EXISTS sync_quality_issues_reporting_read ON planning.sync_quality_issues;
CREATE POLICY sync_quality_issues_reporting_read ON planning.sync_quality_issues FOR SELECT TO authenticated
  USING (tenant_id IN (
    SELECT tm.tenant_id FROM public.tenant_members tm
    WHERE tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin', 'accountant', 'viewer')
  ));

-- Create, replace or deactivate one quality rule for a job. Gated to owner/admin via sync_role, the
-- same gate every other sync-management write in this framework uses (sync_job_save, sync_job_delete).
CREATE OR REPLACE FUNCTION planning.sync_quality_rule_save(
  p_tenant UUID, p_job UUID, p_field TEXT, p_rule_type TEXT, p_rule_value TEXT DEFAULT NULL, p_active BOOLEAN DEFAULT TRUE
) RETURNS planning.sync_quality_rules
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_job planning.sync_jobs; v_row planning.sync_quality_rules;
BEGIN
  PERFORM planning.sync_role(p_tenant);
  SELECT * INTO v_job FROM planning.sync_jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF v_job.id IS NULL THEN
    RAISE EXCEPTION 'Sync job not found';
  END IF;
  IF p_rule_type NOT IN ('required', 'format', 'max_length') THEN
    RAISE EXCEPTION 'rule_type must be required, format or max_length';
  END IF;
  INSERT INTO planning.sync_quality_rules (tenant_id, job_id, field, rule_type, rule_value, active, created_by)
  VALUES (p_tenant, p_job, p_field, p_rule_type, p_rule_value, coalesce(p_active, TRUE), auth.uid())
  ON CONFLICT (job_id, field, rule_type) DO UPDATE
    SET rule_value = EXCLUDED.rule_value, active = EXCLUDED.active
  RETURNING * INTO v_row;
  RETURN v_row;
END;
$$;

CREATE OR REPLACE FUNCTION planning.sync_quality_rule_delete(p_tenant UUID, p_rule UUID)
 RETURNS VOID
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM planning.sync_role(p_tenant);
  DELETE FROM planning.sync_quality_rules WHERE id = p_rule AND tenant_id = p_tenant;
END;
$$;

-- sync_record_result, replaced to additionally drain a 'quality_issues' array out of p_result. The
-- failures/conflicts handling below is unchanged from the live function (read via pg_get_functiondef
-- before writing this migration); only the new loop at the end, and p_result->'quality_issues', is
-- added.
CREATE OR REPLACE FUNCTION planning.sync_record_result(p_run uuid, p_result jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r planning.sync_runs; j planning.sync_jobs; f jsonb; c jsonb; q jsonb; v_pick jsonb; v_status text;
begin
  select * into r from planning.sync_runs x where x.id = p_run for update;
  if r.id is null then raise exception 'Run not found' using errcode = 'P0002'; end if;
  select * into j from planning.sync_jobs x where x.id = r.job_id;
  v_status := coalesce(p_result->>'status', 'done');
  if v_status not in ('done', 'partial', 'failed') then v_status := 'failed'; end if;

  for f in select * from jsonb_array_elements(coalesce(p_result->'failures', '[]'::jsonb)) loop
    update planning.sync_retry_queue q set attempts = q.attempts + 1, error = left(f->>'error', 500), updated_at = now(),
           status = case when q.attempts + 1 >= q.max_attempts then 'gave_up' else 'waiting' end,
           next_try_at = now() + (array[5, 15, 60, 240, 240, 240, 240, 240, 240, 240])[least(q.attempts + 1, 10)] * interval '1 minute'
     where q.job_id = j.id and q.record_ref = f->>'record' and q.status in ('waiting', 'retrying');
    if not found then
      insert into planning.sync_retry_queue (tenant_id, job_id, run_id, record_ref, error)
      values (j.tenant_id, j.id, r.id, left(f->>'record', 200), left(coalesce(f->>'error', 'Unknown error'), 500));
    end if;
  end loop;

  update planning.sync_retry_queue q set status = 'done', updated_at = now()
   where q.job_id = j.id and q.id in (select (x #>> '{}')::uuid from jsonb_array_elements(coalesce(p_result->'retried_ok', '[]'::jsonb)) x);

  for c in select * from jsonb_array_elements(coalesce(p_result->'conflicts', '[]'::jsonb)) loop
    v_pick := planning.sync_conflict_pick(j.conflict_rule, (c->>'our_at')::timestamptz, (c->>'their_at')::timestamptz);
    insert into planning.sync_conflicts (tenant_id, job_id, run_id, record_ref, field, our_value, their_value, our_changed_at, their_changed_at,
                                         status, winner, resolved_how, resolved_at)
    values (j.tenant_id, j.id, r.id, left(c->>'record', 200), left(c->>'field', 120), left(c->>'ours', 1000), left(c->>'theirs', 1000),
            (c->>'our_at')::timestamptz, (c->>'their_at')::timestamptz,
            case when v_pick->>'winner' is null then 'open' else 'resolved' end, v_pick->>'winner',
            case when v_pick->>'winner' is not null then v_pick->>'why' end,
            case when v_pick->>'winner' is not null then now() end);
  end loop;

  -- New: data quality issues reported alongside this run's result (gap register category 52,
  -- "Data quality checks"). Each entry is a flagged record/field that is neither a write failure nor
  -- a cross-system conflict -- it is a shape problem (missing required value, bad format, too long).
  for q in select * from jsonb_array_elements(coalesce(p_result->'quality_issues', '[]'::jsonb)) loop
    insert into planning.sync_quality_issues (tenant_id, job_id, run_id, record_ref, field, rule_type, severity, detail)
    values (j.tenant_id, j.id, r.id, left(q->>'record', 200), left(q->>'field', 120), left(q->>'rule_type', 40),
            case when q->>'severity' in ('warning', 'error') then q->>'severity' else 'warning' end,
            left(q->>'detail', 500));
  end loop;

  update planning.sync_runs x set status = v_status, read_count = coalesce((p_result->>'read')::int, 0),
         written = coalesce((p_result->>'written')::int, 0), skipped = coalesce((p_result->>'skipped')::int, 0),
         failed = jsonb_array_length(coalesce(p_result->'failures', '[]'::jsonb)),
         conflicts = jsonb_array_length(coalesce(p_result->'conflicts', '[]'::jsonb)),
         message = left(p_result->>'message', 500), started_at = coalesce(x.started_at, x.queued_at), finished_at = now()
   where x.id = r.id;
end $function$;

-- Read-only rollup for a quality dashboard: active rules per job, counts by rule_type/severity, and
-- the most recent 50 issues. Membership-gated like planning.sync_log (any tenant member may read,
-- matching the reporting_read policies above -- this function itself only needs a membership check,
-- not the owner/admin-only sync_role, since it never writes).
CREATE OR REPLACE FUNCTION planning.sync_quality_summary(p_tenant UUID, p_job UUID DEFAULT NULL)
 RETURNS JSONB
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN jsonb_build_object(
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'job_id', r.job_id, 'field', r.field,
        'rule_type', r.rule_type, 'rule_value', r.rule_value, 'active', r.active) ORDER BY r.field)
      FROM planning.sync_quality_rules r WHERE r.tenant_id = p_tenant AND (p_job IS NULL OR r.job_id = p_job)), '[]'::jsonb),
    'counts_by_rule_type', coalesce((SELECT jsonb_object_agg(t.rule_type, t.n) FROM (
        SELECT coalesce(i.rule_type, 'unknown') rule_type, count(*) n FROM planning.sync_quality_issues i
         WHERE i.tenant_id = p_tenant AND (p_job IS NULL OR i.job_id = p_job)
         GROUP BY coalesce(i.rule_type, 'unknown')) t), '{}'::jsonb),
    'counts_by_severity', coalesce((SELECT jsonb_object_agg(t.severity, t.n) FROM (
        SELECT i.severity, count(*) n FROM planning.sync_quality_issues i
         WHERE i.tenant_id = p_tenant AND (p_job IS NULL OR i.job_id = p_job)
         GROUP BY i.severity) t), '{}'::jsonb),
    'recent_issues', coalesce((SELECT jsonb_agg(to_jsonb(x) - 'tenant_id' ORDER BY x.created_at DESC) FROM (
        SELECT i.* FROM planning.sync_quality_issues i
         WHERE i.tenant_id = p_tenant AND (p_job IS NULL OR i.job_id = p_job)
         ORDER BY i.created_at DESC LIMIT 50) x), '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION planning.sync_quality_rule_save(UUID, UUID, TEXT, TEXT, TEXT, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION planning.sync_quality_rule_delete(UUID, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION planning.sync_quality_rule_save(UUID, UUID, TEXT, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.sync_quality_rule_delete(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.sync_quality_summary(UUID, UUID) TO authenticated;
