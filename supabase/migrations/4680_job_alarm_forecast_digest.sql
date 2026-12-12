-- 4680: the quiet-failure alarm (4660) now also watches the forecast and agent digest jobs.
--
-- Why: forecast-ledger-daily (03:10) swallowed the two-step error too. Companies that
-- require two-step sign-in got no forecast snapshots from 2026-12-03 to 2026-12-11
-- (fixed by 4650). The cron run still showed "succeeded", so nobody could see it.
-- Same logic as before; each failure is now counted and reported through platform.note_job_run.

CREATE OR REPLACE FUNCTION analytics.forecast_daily()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s record; n int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
begin
  for s in
    select distinct on (m.tenant_id) m.tenant_id, m.user_id
    from public.tenant_members m
    where m.role = 'owner'
      and core.insights_on(m.tenant_id)
      and (exists (select 1 from accounting.accounts a where a.tenant_id = m.tenant_id and a.is_cash)
           or exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id))
    order by m.tenant_id, m.user_id
  loop
    begin
      perform core.insights_ran(s.tenant_id, 'forecast');
      perform set_config('request.jwt.claims', json_build_object('sub', s.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform analytics.fc_capture_tenant(s.tenant_id);
      n := n + 1;
    exception when others then
      v_failed := v_failed + 1;
      v_errors := platform.job_error_add(v_errors, sqlerrm);
      raise warning 'Forecast ledger for % failed: %', s.tenant_id, sqlerrm;
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform platform.note_job_run('forecast-ledger-daily', n, v_failed, v_errors);
  return n;
end $function$;
REVOKE ALL ON FUNCTION analytics.forecast_daily() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION planning.agent_digest_daily()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r record; n int := 0; v_failed int := 0; v_errors jsonb := '{}'::jsonb;
begin
  for r in select distinct p.tenant_id, u.user_id
           from planning.agent_proposals p
           cross join lateral planning.agent_recipients(p.tenant_id, p.agent) as u(user_id)
           where p.status = 'pending'
  loop
    begin
      perform planning.agent_notify_user(r.tenant_id, r.user_id);
      n := n + 1;
    exception when others then
      v_failed := v_failed + 1;
      v_errors := platform.job_error_add(v_errors, sqlerrm);
      raise warning 'Agent digest for % failed: %', r.tenant_id, sqlerrm;
    end;
  end loop;
  -- 4640: what agents did on their own in the last 24 hours
  for r in select distinct p.tenant_id, u.user_id
           from planning.agent_proposals p
           cross join lateral planning.agent_recipients(p.tenant_id, p.agent) as u(user_id)
           where p.auto and p.status = 'done' and p.executed_at > now() - interval '24 hours'
  loop
    begin
      perform planning.agent_auto_notify(r.tenant_id, r.user_id);
      n := n + 1;
    exception when others then
      v_failed := v_failed + 1;
      v_errors := platform.job_error_add(v_errors, sqlerrm);
      raise warning 'Agent auto summary for % failed: %', r.tenant_id, sqlerrm;
    end;
  end loop;
  perform platform.note_job_run('planning-agent-digest', n, v_failed, v_errors);
  return n;
end $function$;
REVOKE ALL ON FUNCTION planning.agent_digest_daily() FROM PUBLIC, anon, authenticated;
