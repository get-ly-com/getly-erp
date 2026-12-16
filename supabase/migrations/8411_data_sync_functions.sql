-- 8411 Data sync hub functions (tables in 8410).
--
--   schedules      manual, every 15 minutes, hourly, daily or weekly (Mondays) at a chosen UTC hour. A cron tick every
--                  5 minutes queues a run for each active job that is due and moves its next run forward.
--   conflict rule  newest_wins: the side changed most recently wins (a tie, or a missing time, keeps ours);
--                  ours_wins / theirs_wins: that side always wins; ask_me: nothing is decided, the owner picks.
--                  Every decision stores a plain "why".
--   retry queue    a failed record waits 5, 15, 60, then 240 minutes between tries; after max_attempts it gives up
--                  and stays listed so someone can look. "Retry now" and "Give up" work by hand too.
-- Owner and admin only. Connector workers report back through planning.sync_record_result (service role).

create or replace function planning.sync_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text;
begin
  select tm.role into r from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = (select auth.uid());
  if r is null or r not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can manage data sync' using errcode = '42501';
  end if;
  return r;
end $$;

create or replace function planning.sync_next_run(p_schedule text, p_hour int, p_from timestamptz)
returns timestamptz language sql immutable set search_path to '' as $$
  select case p_schedule
    when 'manual' then null
    when 'every_15_min' then p_from + interval '15 minutes'
    when 'hourly' then date_trunc('hour', p_from) + interval '1 hour'
    when 'daily' then case when date_trunc('day', p_from at time zone 'UTC') + make_interval(hours => p_hour) > (p_from at time zone 'UTC')
                           then (date_trunc('day', p_from at time zone 'UTC') + make_interval(hours => p_hour)) at time zone 'UTC'
                           else (date_trunc('day', p_from at time zone 'UTC') + interval '1 day' + make_interval(hours => p_hour)) at time zone 'UTC' end
    when 'weekly' then (date_trunc('week', p_from at time zone 'UTC') + interval '1 week' + make_interval(hours => p_hour)) at time zone 'UTC'
  end
$$;

-- Which side wins a clash under a rule, and why, in plain words.
create or replace function planning.sync_conflict_pick(p_rule text, p_our_at timestamptz, p_their_at timestamptz)
returns jsonb language sql immutable set search_path to '' as $$
  select case p_rule
    when 'ours_wins' then jsonb_build_object('winner', 'ours', 'why', 'This sync is set so ErpJoy always wins.')
    when 'theirs_wins' then jsonb_build_object('winner', 'theirs', 'why', 'This sync is set so the other system always wins.')
    when 'ask_me' then jsonb_build_object('winner', null, 'why', 'This sync is set to ask you. '
      || case when p_their_at > p_our_at then 'The other system changed it more recently.'
              when p_our_at > p_their_at then 'ErpJoy changed it more recently.' else 'No change times to compare.' end)
    else case
      when p_their_at is not null and (p_our_at is null or p_their_at > p_our_at)
        then jsonb_build_object('winner', 'theirs', 'why', 'Newest change wins: the other system changed it later'
             || coalesce(' (' || to_char(p_their_at, 'DD Mon HH24:MI') || ' vs ' || to_char(p_our_at, 'DD Mon HH24:MI') || ' UTC).', '.'))
      else jsonb_build_object('winner', 'ours', 'why', case when p_our_at is null and p_their_at is null
             then 'Newest change wins, but neither side has a change time, so ErpJoy is kept.'
             when p_our_at = p_their_at then 'Both changed at the same moment, so ErpJoy is kept.'
             else 'Newest change wins: ErpJoy changed it later.' end)
    end
  end
$$;

create or replace function planning.sync_hub(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform planning.sync_role(p_tenant);
  return jsonb_build_object(
    'catalogue', coalesce((select jsonb_agg(to_jsonb(c) order by c.category, c.name) from planning.sync_catalogue c), '[]'::jsonb),
    'jobs', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', j.id, 'name', j.name, 'connector', j.connector, 'entity', j.entity, 'direction', j.direction,
        'schedule', j.schedule, 'run_at_hour', j.run_at_hour, 'conflict_rule', j.conflict_rule, 'active', j.active,
        'next_run_at', j.next_run_at, 'created_at', j.created_at,
        'maps', coalesce((select jsonb_agg(jsonb_build_object('our_field', m.our_field, 'their_field', m.their_field,
                   'transform', m.transform, 'is_key', m.is_key) order by m.position)
                   from planning.sync_field_maps m where m.job_id = j.id), '[]'::jsonb),
        'last_run', (select to_jsonb(r) - 'tenant_id' from planning.sync_runs r where r.job_id = j.id order by r.queued_at desc limit 1),
        'open_conflicts', (select count(*) from planning.sync_conflicts c where c.job_id = j.id and c.status = 'open'),
        'waiting_retries', (select count(*) from planning.sync_retry_queue q where q.job_id = j.id and q.status in ('waiting', 'retrying'))
      ) order by j.name)
      from planning.sync_jobs j where j.tenant_id = p_tenant), '[]'::jsonb));
end $$;

create or replace function planning.sync_job_save(p_tenant uuid, p_job jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  v_id uuid := nullif(p_job->>'id', '')::uuid;
  v_cat planning.sync_catalogue;
  v_entity text := p_job->>'entity';
  v_dir text := p_job->>'direction';
  v_sched text := coalesce(p_job->>'schedule', 'daily');
  v_hour int := coalesce((p_job->>'run_at_hour')::int, 2);
  v_maps jsonb := coalesce(p_job->'maps', '[]'::jsonb);
  v_active boolean := coalesce((p_job->>'active')::boolean, true);
  m jsonb; i int := 0;
begin
  perform planning.sync_role(p_tenant);
  select * into v_cat from planning.sync_catalogue c where c.key = p_job->>'connector';
  if v_cat.key is null then raise exception 'Pick a system to sync with' using errcode = '22023'; end if;
  if v_entity is null or not (v_entity = any(v_cat.entities)) then
    raise exception '% cannot sync that kind of record', v_cat.name using errcode = '22023';
  end if;
  if v_dir is null or not (v_dir = any(v_cat.directions)) then
    raise exception '% does not support that direction', v_cat.name using errcode = '22023';
  end if;
  if jsonb_typeof(v_maps) <> 'array' or jsonb_array_length(v_maps) > 100 then
    raise exception 'A sync can map up to 100 fields' using errcode = '22023';
  end if;
  if jsonb_array_length(v_maps) > 0 and not exists (select 1 from jsonb_array_elements(v_maps) e where (e->>'is_key')::boolean) then
    raise exception 'Mark one field as the match field, so records can be paired up' using errcode = '22023';
  end if;

  if v_id is null then
    insert into planning.sync_jobs (tenant_id, name, connector, entity, direction, schedule, run_at_hour, conflict_rule, active, next_run_at, created_by)
    values (p_tenant, btrim(p_job->>'name'), v_cat.key, v_entity, v_dir, v_sched, v_hour,
            coalesce(p_job->>'conflict_rule', 'newest_wins'), v_active,
            case when v_active then planning.sync_next_run(v_sched, v_hour, now()) end, (select auth.uid()))
    returning id into v_id;
  else
    update planning.sync_jobs j set name = btrim(p_job->>'name'), connector = v_cat.key, entity = v_entity, direction = v_dir,
           schedule = v_sched, run_at_hour = v_hour, conflict_rule = coalesce(p_job->>'conflict_rule', 'newest_wins'),
           active = v_active, next_run_at = case when v_active then planning.sync_next_run(v_sched, v_hour, now()) end, updated_at = now()
     where j.id = v_id and j.tenant_id = p_tenant;
    if not found then raise exception 'That sync was not found' using errcode = 'P0002'; end if;
    delete from planning.sync_field_maps m where m.job_id = v_id and m.tenant_id = p_tenant;
  end if;

  for m in select * from jsonb_array_elements(v_maps) loop
    i := i + 1;
    insert into planning.sync_field_maps (tenant_id, job_id, our_field, their_field, transform, is_key, position)
    values (p_tenant, v_id, btrim(m->>'our_field'), btrim(m->>'their_field'), coalesce(m->>'transform', 'none'),
            coalesce((m->>'is_key')::boolean, false), i);
  end loop;
  return v_id;
end $$;

create or replace function planning.sync_job_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform planning.sync_role(p_tenant);
  delete from planning.sync_jobs j where j.id = p_id and j.tenant_id = p_tenant;
  if not found then raise exception 'That sync was not found' using errcode = 'P0002'; end if;
end $$;

create or replace function planning.sync_run_now(p_tenant uuid, p_id uuid)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_run uuid;
begin
  perform planning.sync_role(p_tenant);
  if not exists (select 1 from planning.sync_jobs j where j.id = p_id and j.tenant_id = p_tenant) then
    raise exception 'That sync was not found' using errcode = 'P0002';
  end if;
  if exists (select 1 from planning.sync_runs r where r.job_id = p_id and r.status in ('queued', 'running')) then
    raise exception 'This sync is already waiting to run' using errcode = '55000';
  end if;
  insert into planning.sync_runs (tenant_id, job_id, trigger, requested_by) values (p_tenant, p_id, 'manual', (select auth.uid()))
  returning id into v_run;
  return v_run;
end $$;

create or replace function planning.sync_log(p_tenant uuid, p_job uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform planning.sync_role(p_tenant);
  return jsonb_build_object(
    'jobs', coalesce((select jsonb_agg(jsonb_build_object('id', j.id, 'name', j.name, 'conflict_rule', j.conflict_rule) order by j.name)
                        from planning.sync_jobs j where j.tenant_id = p_tenant), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(to_jsonb(r) - 'tenant_id' order by r.queued_at desc) from (
        select r.* from planning.sync_runs r where r.tenant_id = p_tenant and (p_job is null or r.job_id = p_job)
         order by r.queued_at desc limit 100) r), '[]'::jsonb),
    'conflicts', coalesce((select jsonb_agg((to_jsonb(c) - 'tenant_id') || jsonb_build_object('rule', j.conflict_rule,
                     'suggest', planning.sync_conflict_pick(j.conflict_rule, c.our_changed_at, c.their_changed_at))
                     order by c.status, c.created_at desc) from (
        select c.* from planning.sync_conflicts c where c.tenant_id = p_tenant and (p_job is null or c.job_id = p_job)
           and (c.status = 'open' or c.resolved_at > now() - interval '30 days')
         order by c.created_at desc limit 200) c join planning.sync_jobs j on j.id = c.job_id), '[]'::jsonb),
    'retries', coalesce((select jsonb_agg(to_jsonb(q) - 'tenant_id' order by q.status, q.next_try_at) from (
        select q.* from planning.sync_retry_queue q where q.tenant_id = p_tenant and (p_job is null or q.job_id = p_job)
           and (q.status in ('waiting', 'retrying', 'gave_up') or q.updated_at > now() - interval '7 days')
         order by q.updated_at desc limit 200) q), '[]'::jsonb));
end $$;

create or replace function planning.sync_conflict_resolve(p_tenant uuid, p_id uuid, p_winner text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform planning.sync_role(p_tenant);
  if p_winner not in ('ours', 'theirs') then raise exception 'Pick ErpJoy or the other system' using errcode = '22023'; end if;
  update planning.sync_conflicts c set status = 'resolved', winner = p_winner, resolved_by = (select auth.uid()), resolved_at = now(),
         resolved_how = 'Picked by hand: ' || case p_winner when 'ours' then 'kept the ErpJoy value.' else 'took the other system''s value.' end
   where c.id = p_id and c.tenant_id = p_tenant and c.status = 'open';
  if not found then raise exception 'That clash is already settled or was not found' using errcode = 'P0002'; end if;
end $$;

-- Settle every open clash whose sync has a rule other than "ask me". Returns how many were settled.
create or replace function planning.sync_conflicts_apply_rules(p_tenant uuid)
returns int language plpgsql security definer set search_path to '' as $$
declare n int;
begin
  perform planning.sync_role(p_tenant);
  with picked as (
    select c.id, planning.sync_conflict_pick(j.conflict_rule, c.our_changed_at, c.their_changed_at) p
      from planning.sync_conflicts c join planning.sync_jobs j on j.id = c.job_id
     where c.tenant_id = p_tenant and c.status = 'open' and j.conflict_rule <> 'ask_me')
  update planning.sync_conflicts c set status = 'resolved', winner = picked.p->>'winner', resolved_how = picked.p->>'why',
         resolved_by = (select auth.uid()), resolved_at = now()
    from picked where picked.id = c.id;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function planning.sync_retry_action(p_tenant uuid, p_id uuid, p_action text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform planning.sync_role(p_tenant);
  if p_action = 'retry_now' then
    update planning.sync_retry_queue q set status = 'waiting', next_try_at = now(),
           max_attempts = greatest(q.max_attempts, least(q.attempts + 1, 10)), updated_at = now()
     where q.id = p_id and q.tenant_id = p_tenant and q.status in ('waiting', 'gave_up');
  elsif p_action = 'give_up' then
    update planning.sync_retry_queue q set status = 'gave_up', updated_at = now()
     where q.id = p_id and q.tenant_id = p_tenant and q.status in ('waiting', 'retrying');
  else
    raise exception 'Unknown action' using errcode = '22023';
  end if;
  if not found then raise exception 'That record is not waiting to retry' using errcode = 'P0002'; end if;
end $$;

-- Connector workers report a finished run. p_result: {status, read, written, skipped, message,
--   failures: [{record, error}], conflicts: [{record, field, ours, theirs, our_at, their_at}], retried_ok: [retry ids]}
create or replace function planning.sync_record_result(p_run uuid, p_result jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare r planning.sync_runs; j planning.sync_jobs; f jsonb; c jsonb; v_pick jsonb; v_status text;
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

  update planning.sync_runs x set status = v_status, read_count = coalesce((p_result->>'read')::int, 0),
         written = coalesce((p_result->>'written')::int, 0), skipped = coalesce((p_result->>'skipped')::int, 0),
         failed = jsonb_array_length(coalesce(p_result->'failures', '[]'::jsonb)),
         conflicts = jsonb_array_length(coalesce(p_result->'conflicts', '[]'::jsonb)),
         message = left(p_result->>'message', 500), started_at = coalesce(x.started_at, x.queued_at), finished_at = now()
   where x.id = r.id;
end $$;

-- Every 5 minutes: queue due scheduled runs, and a retry run for jobs with records due another try.
create or replace function planning.sync_tick()
returns int language plpgsql security definer set search_path to '' as $$
declare j record; n int := 0;
begin
  for j in select * from planning.sync_jobs x where x.active and x.next_run_at is not null and x.next_run_at <= now() loop
    if not exists (select 1 from planning.sync_runs r where r.job_id = j.id and r.status in ('queued', 'running')) then
      insert into planning.sync_runs (tenant_id, job_id, trigger) values (j.tenant_id, j.id, 'schedule');
      n := n + 1;
    end if;
    update planning.sync_jobs x set next_run_at = planning.sync_next_run(j.schedule, j.run_at_hour, now()) where x.id = j.id;
  end loop;

  for j in select distinct q.tenant_id, q.job_id from planning.sync_retry_queue q join planning.sync_jobs x on x.id = q.job_id
            where x.active and q.status = 'waiting' and q.next_try_at <= now() loop
    update planning.sync_retry_queue q set status = 'retrying', updated_at = now()
     where q.job_id = j.job_id and q.status = 'waiting' and q.next_try_at <= now();
    if not exists (select 1 from planning.sync_runs r where r.job_id = j.job_id and r.status in ('queued', 'running')) then
      insert into planning.sync_runs (tenant_id, job_id, trigger) values (j.tenant_id, j.job_id, 'retry');
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

revoke all on function planning.sync_role(uuid), planning.sync_next_run(text, int, timestamptz),
  planning.sync_conflict_pick(text, timestamptz, timestamptz), planning.sync_hub(uuid), planning.sync_job_save(uuid, jsonb),
  planning.sync_job_delete(uuid, uuid), planning.sync_run_now(uuid, uuid), planning.sync_log(uuid, uuid),
  planning.sync_conflict_resolve(uuid, uuid, text), planning.sync_conflicts_apply_rules(uuid),
  planning.sync_retry_action(uuid, uuid, text), planning.sync_record_result(uuid, jsonb), planning.sync_tick()
  from public, anon, authenticated;
grant execute on function planning.sync_hub(uuid), planning.sync_job_save(uuid, jsonb), planning.sync_job_delete(uuid, uuid),
  planning.sync_run_now(uuid, uuid), planning.sync_log(uuid, uuid), planning.sync_conflict_resolve(uuid, uuid, text),
  planning.sync_conflicts_apply_rules(uuid), planning.sync_retry_action(uuid, uuid, text) to authenticated;
grant execute on function planning.sync_record_result(uuid, jsonb) to service_role;

select cron.schedule('data-sync-tick', '*/5 * * * *', 'select planning.sync_tick()')
 where not exists (select 1 from cron.job where jobname = 'data-sync-tick');
