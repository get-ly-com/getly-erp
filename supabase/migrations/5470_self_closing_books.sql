-- 5470 Self-closing books.
--
-- The month-end pieces already exist one by one: the close checklist (accounting.close_checklist), and runners for
-- recurring journals, accrual templates, prepayment releases, depreciation and FX revaluation, plus separate agents
-- that each propose one of them for approval. Nobody has to remember the order or the day any more:
--
--   On the chosen day each month (1-10, default 3) for last month:
--     1. post what is already scheduled through month end: recurring journals, accruals, prepayment releases,
--        depreciation, and (if switched on) FX revaluation of receivables, payables and bank accounts
--     2. re-run the close checklist
--     3. if nothing is blocking and auto-lock is on, lock the ledger through month end
--     4. tell owners what was posted and what only a person can do (reconcile, approve drafts, fix VAT)
--
-- Each step runs on its own: one failing is logged and the rest go on. It runs as the owner who switched it on
-- (stops and switches off if they are no longer an owner). The lock can be undone in one tap by an owner while the
-- lock date is still the one it set. Off by default. Rules only, no AI.

create table if not exists accounting.self_close_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  enabled boolean not null default false,
  run_day int not null default 3 check (run_day between 1 and 10),
  auto_lock boolean not null default false,
  fx boolean not null default false,
  set_by uuid not null,
  set_at timestamptz not null default now()
);
create table if not exists accounting.self_close_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  month_end date not null,
  ran_at timestamptz not null default now(),
  ran_by uuid,
  how text not null check (how in ('scheduled', 'by_hand')),
  steps jsonb not null default '[]'::jsonb,
  blocking jsonb not null default '[]'::jsonb,
  locked boolean not null default false,
  prev_lock date,
  lock_undone_at timestamptz, lock_undone_by uuid
);
create index if not exists self_close_runs_idx on accounting.self_close_runs (tenant_id, month_end desc, ran_at desc);
alter table accounting.self_close_settings enable row level security;
alter table accounting.self_close_runs enable row level security;
revoke all on accounting.self_close_settings, accounting.self_close_runs from public, anon, authenticated;

-- One close for p_month_end, as whoever is in the request claims. Returns the run row as json.
create or replace function accounting.self_close_do(p_tenant uuid, p_month_end date, p_how text, p_auto_lock boolean, p_fx boolean)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  steps jsonb := '[]'::jsonb; st record; res jsonb; c jsonb; blocking jsonb; v_lock date; v_locked boolean := false; v_id uuid;
  v_end date := (date_trunc('month', p_month_end) + interval '1 month - 1 day')::date;
begin
  perform accounting.require_manager(p_tenant);
  if v_end >= current_date then raise exception 'That month has not ended yet' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 5470));
  select lock_date into v_lock from accounting.settings where tenant_id = p_tenant;
  if v_lock >= v_end then
    raise exception 'The books are already locked through %', to_char(v_lock, 'FMDD Mon YYYY') using errcode = '22023';
  end if;

  for st in select * from (values
      (1, 'recurring', 'Recurring journals', 'run_recurring_journals', true),
      (2, 'accruals', 'Monthly accruals', 'run_accrual_templates', true),
      (3, 'prepayments', 'Prepayment releases', 'release_prepayments', true),
      (4, 'depreciation', 'Depreciation', 'run_depreciation', true),
      (5, 'fx', 'FX revaluation of receivables and payables', 'run_fx_revaluation', p_fx),
      (6, 'fx_bank', 'FX revaluation of bank accounts', 'run_fx_bank_revaluation', p_fx)) s(n, key, label, fn, wanted)
    order by n
  loop
    if not st.wanted then
      steps := steps || jsonb_build_object('key', st.key, 'label', st.label, 'status', 'off');
      continue;
    end if;
    begin
      execute format('select to_jsonb(accounting.%I($1, $2))', st.fn) into res using p_tenant, v_end;
      steps := steps || jsonb_build_object('key', st.key, 'label', st.label, 'status', 'done', 'result', res,
        'detail', case
          when jsonb_typeof(res) = 'number' then case when res::text = '0' then 'Nothing due' else res::text || ' posted' end
          when jsonb_typeof(res) = 'object' and res ? 'posted' then case when res->>'posted' = '0' then 'Nothing due' else (res->>'posted') || ' posted' end
          when jsonb_typeof(res) = 'string' then 'Posted'
          when res is null or jsonb_typeof(res) = 'null' then 'Nothing due'
          else 'Done' end);
    exception when others then
      steps := steps || jsonb_build_object('key', st.key, 'label', st.label, 'status',
        case when sqlerrm ilike '%already%' then 'done' else 'failed' end,
        'detail', left(sqlerrm, 300));
    end;
  end loop;

  c := accounting.close_checklist(p_tenant, v_end);
  select coalesce(jsonb_agg(jsonb_build_object('label', x->>'label', 'detail', x->>'detail', 'link', x->>'link')), '[]'::jsonb)
    into blocking from jsonb_array_elements(c->'items') x where x->>'status' = 'blocking' and x->>'key' <> 'lock';

  if p_auto_lock and jsonb_array_length(blocking) = 0 then
    begin
      perform accounting.set_lock_date(p_tenant, v_end);
      v_locked := true;
    exception when others then
      steps := steps || jsonb_build_object('key', 'lock', 'label', 'Lock the month', 'status', 'failed', 'detail', left(sqlerrm, 300));
    end;
  end if;
  steps := steps || jsonb_build_object('key', 'lock', 'label', 'Lock the month',
    'status', case when v_locked then 'done' when not p_auto_lock then 'off' when jsonb_array_length(blocking) > 0 then 'waiting' else 'failed' end,
    'detail', case when v_locked then 'Locked through ' || to_char(v_end, 'FMDD Mon YYYY')
                   when not p_auto_lock then 'Auto-lock is off: lock it yourself when you are happy'
                   when jsonb_array_length(blocking) > 0 then 'Waiting for ' || jsonb_array_length(blocking) || ' thing' || case when jsonb_array_length(blocking) = 1 then '' else 's' end || ' only a person can do'
                   else 'Not locked' end);

  insert into accounting.self_close_runs (tenant_id, month_end, ran_by, how, steps, blocking, locked, prev_lock)
  values (p_tenant, v_end, (select auth.uid()), p_how, steps, blocking, v_locked, v_lock)
  returning id into v_id;

  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select p_tenant, m.user_id,
    to_char(v_end, 'FMMonth') || case when v_locked then ' is closed and locked'
                                       when jsonb_array_length(blocking) = 0 then ' is ready to lock'
                                       else ' close: ' || jsonb_array_length(blocking) || ' thing' || case when jsonb_array_length(blocking) = 1 then '' else 's' end || ' for you' end,
    left(coalesce((select string_agg((s->>'label') || ': ' || coalesce(s->>'detail', s->>'status'), E'\n')
                     from jsonb_array_elements(steps) s where s->>'status' in ('done', 'failed') and s->>'key' <> 'lock'), '')
      || coalesce(E'\n\nFor you:\n' || (select string_agg('- ' || (b->>'label') || ': ' || (b->>'detail'), E'\n') from jsonb_array_elements(blocking) b), ''), 2000),
    '/dashboard/accounting/close#self-close', 'self-close:' || v_id, 'accounting'
  from public.tenant_members m where m.tenant_id = p_tenant and m.role = 'owner'
  on conflict do nothing;

  return (select to_jsonb(r) - 'tenant_id' from accounting.self_close_runs r where r.id = v_id);
end $$;

-- Owner or manager: close last month now, as themselves
create or replace function accounting.self_close_now(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare s accounting.self_close_settings;
begin
  select * into s from accounting.self_close_settings where tenant_id = p_tenant;
  return accounting.self_close_do(p_tenant, (date_trunc('month', current_date) - interval '1 day')::date, 'by_hand',
                                   coalesce(s.auto_lock, false), coalesce(s.fx, false));
end $$;

-- Owner switches it on or off. Switching on makes the caller the person it runs as.
create or replace function accounting.self_close_set(p_tenant uuid, p_enabled boolean, p_run_day int, p_auto_lock boolean, p_fx boolean)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') <> 'owner' then
    raise exception 'Only an owner can set up self-closing books' using errcode = '42501';
  end if;
  if p_run_day is null or p_run_day not between 1 and 10 then raise exception 'Pick a day from 1 to 10' using errcode = '22023'; end if;
  insert into accounting.self_close_settings (tenant_id, enabled, run_day, auto_lock, fx, set_by, set_at)
  values (p_tenant, coalesce(p_enabled, false), p_run_day, coalesce(p_auto_lock, false), coalesce(p_fx, false), (select auth.uid()), now())
  on conflict (tenant_id) do update set enabled = excluded.enabled, run_day = excluded.run_day, auto_lock = excluded.auto_lock,
    fx = excluded.fx, set_by = excluded.set_by, set_at = now();
  return accounting.self_close_view(p_tenant);
end $$;

-- Owner: put the lock back where it was, only while it is still the date this run set
create or replace function accounting.self_close_undo_lock(p_tenant uuid, p_run uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r accounting.self_close_runs; v_lock date;
begin
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') <> 'owner' then
    raise exception 'Only an owner can reopen a locked month' using errcode = '42501';
  end if;
  select * into r from accounting.self_close_runs where id = p_run and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found' using errcode = 'P0002'; end if;
  if not r.locked or r.lock_undone_at is not null then raise exception 'This run did not leave a lock to undo' using errcode = '22023'; end if;
  select lock_date into v_lock from accounting.settings where tenant_id = p_tenant;
  if v_lock is distinct from r.month_end then
    raise exception 'The lock date has changed since (now %), so it was left as it is', coalesce(to_char(v_lock, 'FMDD Mon YYYY'), 'none') using errcode = '22023';
  end if;
  perform accounting.set_lock_date(p_tenant, r.prev_lock);
  update accounting.self_close_runs set lock_undone_at = now(), lock_undone_by = (select auth.uid()) where id = r.id;
  return jsonb_build_object('lock_date', r.prev_lock);
end $$;

-- Screen: settings, last month's live checklist summary and the last 12 runs
create or replace function accounting.self_close_view(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s accounting.self_close_settings; v_role text := accounting.require_manager(p_tenant);
  v_end date := (date_trunc('month', current_date) - interval '1 day')::date; v_lock date;
begin
  select * into s from accounting.self_close_settings where tenant_id = p_tenant;
  select lock_date into v_lock from accounting.settings where tenant_id = p_tenant;
  return jsonb_build_object(
    'is_owner', coalesce(access.base_role(p_tenant, (select auth.uid())), '') = 'owner',
    'settings', jsonb_build_object('enabled', coalesce(s.enabled, false), 'run_day', coalesce(s.run_day, 3),
      'auto_lock', coalesce(s.auto_lock, false), 'fx', coalesce(s.fx, false), 'set_at', s.set_at,
      'set_by', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = s.set_by)),
    'last_month_end', v_end, 'lock_date', v_lock,
    'next_run', case when coalesce(s.enabled, false) then
        case when extract(day from current_date) < s.run_day and coalesce(v_lock, '1900-01-01') < v_end
               and not exists (select 1 from accounting.self_close_runs r where r.tenant_id = p_tenant and r.month_end = v_end and r.how = 'scheduled')
             then date_trunc('month', current_date)::date + (s.run_day - 1)
             else (date_trunc('month', current_date) + interval '1 month')::date + (s.run_day - 1) end end,
    'runs', coalesce((select jsonb_agg(to_jsonb(r) - 'tenant_id' order by r.ran_at desc)
                        from (select * from accounting.self_close_runs x where x.tenant_id = p_tenant order by x.ran_at desc limit 12) r), '[]'::jsonb));
end $$;

-- Daily: each company whose day it is (or later, if a day was missed) and whose last month is not yet locked or run
create or replace function accounting.self_close_cron()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare s accounting.self_close_settings; n int := 0; v_end date := (date_trunc('month', current_date) - interval '1 day')::date;
begin
  for s in select * from accounting.self_close_settings x where x.enabled and extract(day from current_date) >= x.run_day
             and not exists (select 1 from accounting.self_close_runs r where r.tenant_id = x.tenant_id and r.month_end = v_end and r.how = 'scheduled')
             and coalesce((select lock_date from accounting.settings a where a.tenant_id = x.tenant_id), '1900-01-01') < v_end
  loop
    begin
      if coalesce(access.base_role(s.tenant_id, s.set_by), '') <> 'owner' then
        update accounting.self_close_settings set enabled = false where tenant_id = s.tenant_id;
        continue;
      end if;
      perform set_config('request.jwt.claims', jsonb_build_object('sub', s.set_by, 'role', 'authenticated', 'aal', 'aal2', 'via', 'self_close')::text, true);
      perform set_config('request.jwt.claim.sub', s.set_by::text, true);
      if brain.agent_stopped(s.tenant_id, 'self_close', null) then continue; end if;
      perform accounting.self_close_do(s.tenant_id, v_end, 'scheduled', s.auto_lock, s.fx);
      n := n + 1;
    exception when others then
      raise warning 'self close % failed: %', s.tenant_id, sqlerrm;
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function accounting.self_close_do(uuid, date, text, boolean, boolean), accounting.self_close_cron() from public, anon, authenticated;
revoke all on function accounting.self_close_now(uuid), accounting.self_close_set(uuid, boolean, int, boolean, boolean),
  accounting.self_close_undo_lock(uuid, uuid), accounting.self_close_view(uuid) from public, anon;
grant execute on function accounting.self_close_now(uuid), accounting.self_close_set(uuid, boolean, int, boolean, boolean),
  accounting.self_close_undo_lock(uuid, uuid), accounting.self_close_view(uuid) to authenticated;

select cron.schedule('self-close-daily', '0 4 * * *', 'select accounting.self_close_cron()')
 where not exists (select 1 from cron.job where jobname = 'self-close-daily');
