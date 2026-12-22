-- 8950: typed instructions for platform admins, and features that stop themselves.
--   Instructions   a fixed list of actions, each on companies picked by country, trade, plan or name. First a preview
--                  that changes nothing, then one approval of exactly what was shown, then an undo for 30 days.
--                  A company that changed in between is left alone, both when approving and when undoing.
--   Automatic stop the app reports when a released feature is used and when it breaks. When too many people hit an
--                  error during a gradual release, the feature is switched off for everyone and the admins are told.
begin;

-- ---------------------------------------------------------------- instructions
create table platform.ops (
  id uuid primary key default gen_random_uuid(),
  action text not null check (action in ('trial_extend', 'space_set', 'feature_set')),
  params jsonb not null, filter jsonb not null, words text check (length(words) <= 500),
  picked_by text not null default 'you' check (picked_by in ('rules', 'ai', 'you')),
  status text not null default 'preview' check (status in ('preview', 'done', 'undone', 'dropped')),
  created_by uuid not null, created_at timestamptz not null default now(),
  approved_by uuid, approved_at timestamptz, undone_by uuid, undone_at timestamptz
);
create index ops_recent on platform.ops (created_at desc);
create table platform.op_items (
  op_id uuid not null references platform.ops(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  before jsonb not null, after jsonb,
  state text not null check (state in ('ready', 'skipped', 'done', 'changed', 'undone', 'kept')),
  note text, primary key (op_id, tenant_id)
);
create index op_items_tenant on platform.op_items (tenant_id);
alter table platform.ops enable row level security;
alter table platform.op_items enable row level security;
revoke all on platform.ops, platform.op_items from public, anon, authenticated;

create function platform.utc(p timestamptz) returns text language sql immutable set search_path to '' as $$
  select to_char(p at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
$$;

-- What the action would touch in one company, as it is now
create function platform.op_state(p_tenant uuid, p_action text, p_params jsonb) returns jsonb
language sql stable security definer set search_path to '' as $$
  select case p_action
    when 'trial_extend' then coalesce((select jsonb_object_agg(x.k, platform.utc(x.ends)) from (
        select 'module:' || module_key as k, ends_at as ends from sysadmin.trial_modules where tenant_id = p_tenant and ends_at > now()
        union all select 'trial', ends_at from sysadmin.tenant_trials where tenant_id = p_tenant and ends_at > now()
        union all select 'company', next_step_at from platform.company_lifecycle where tenant_id = p_tenant and state = 'trial' and next_step_at > now()) x), '{}'::jsonb)
    when 'space_set' then coalesce((select jsonb_build_object('gb', gb, 'reason', reason) from sysadmin.storage_limits where tenant_id = p_tenant), '{"gb": null, "reason": null}'::jsonb)
    when 'feature_set' then coalesce((select jsonb_build_object('on', enabled, 'reason', reason) from platform.feature_flag_overrides where tenant_id = p_tenant and flag_key = p_params->>'key'), '{"on": null, "reason": null}'::jsonb)
  end;
$$;

create function platform.op_next(p_state jsonb, p_action text, p_params jsonb) returns jsonb language sql immutable set search_path to '' as $$
  select case p_action
    when 'trial_extend' then (select jsonb_object_agg(key, platform.utc(value::timestamptz + make_interval(days => (p_params->>'days')::int))) from jsonb_each_text(p_state))
    when 'space_set' then jsonb_build_object('gb', (p_params->>'gb')::numeric, 'reason', 'Set by an admin instruction')
    when 'feature_set' then jsonb_build_object('on', (p_params->>'on')::boolean, 'reason', 'Set by an admin instruction')
  end;
$$;

-- Writes a state back; the same function applies and undoes
create function platform.op_write(p_tenant uuid, p_action text, p_params jsonb, p_state jsonb) returns void
language plpgsql security definer set search_path to '' as $$
begin
  if p_action = 'trial_extend' then
    update sysadmin.trial_modules m set ends_at = (p_state->>('module:' || m.module_key))::timestamptz where m.tenant_id = p_tenant and p_state ? ('module:' || m.module_key);
    update sysadmin.tenant_trials set ends_at = (p_state->>'trial')::timestamptz where tenant_id = p_tenant and p_state ? 'trial';
    update platform.company_lifecycle set next_step_at = (p_state->>'company')::timestamptz, updated_at = now() where tenant_id = p_tenant and state = 'trial' and p_state ? 'company';
  elsif p_action = 'space_set' then
    if p_state->>'gb' is null then delete from sysadmin.storage_limits where tenant_id = p_tenant;
    else
      insert into sysadmin.storage_limits (tenant_id, gb, reason, set_by) values (p_tenant, (p_state->>'gb')::numeric, p_state->>'reason', auth.uid())
      on conflict (tenant_id) do update set gb = excluded.gb, reason = excluded.reason, set_by = excluded.set_by, set_at = now();
    end if;
  elsif p_action = 'feature_set' then
    if p_state->>'on' is null then delete from platform.feature_flag_overrides where tenant_id = p_tenant and flag_key = p_params->>'key';
    else
      insert into platform.feature_flag_overrides (flag_key, tenant_id, enabled, reason, set_by) values (p_params->>'key', p_tenant, (p_state->>'on')::boolean, p_state->>'reason', auth.uid())
      on conflict (flag_key, tenant_id) do update set enabled = excluded.enabled, reason = excluded.reason, set_by = excluded.set_by, set_at = now();
    end if;
  end if;
end $$;

create function platform.op_check(p_action text, p jsonb) returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if p_action = 'trial_extend' then
    if coalesce(p->>'days', '') !~ '^\d{1,2}$' or (p->>'days')::int not between 1 and 90 then raise exception 'Choose from 1 to 90 days'; end if;
    return jsonb_build_object('days', (p->>'days')::int);
  elsif p_action = 'space_set' then
    if coalesce(p->>'gb', '') !~ '^\d{1,5}(\.\d{1,2})?$' or (p->>'gb')::numeric not between 0.1 and 10000 then raise exception 'Choose a size from 0.1 to 10,000 GB'; end if;
    return jsonb_build_object('gb', (p->>'gb')::numeric);
  elsif p_action = 'feature_set' then
    if not exists (select 1 from platform.feature_flags where key = p->>'key') then raise exception 'There is no feature called “%”', left(coalesce(p->>'key', ''), 60); end if;
    if coalesce(p->>'on', '') not in ('true', 'false') then raise exception 'Say whether to switch it on or off'; end if;
    return jsonb_build_object('key', p->>'key', 'on', (p->>'on')::boolean);
  end if;
  raise exception 'That is not something this page can do';
end $$;

-- The companies an instruction is about. An empty filter picks nobody: "all" has to be said.
create function platform.op_companies(p jsonb) returns table (id uuid, name text) language plpgsql stable security definer set search_path to '' as $$
declare v_env text := coalesce(p->>'env', 'live'); v_trade text := nullif(btrim(lower(p->>'trade')), ''); v_name text := nullif(btrim(p->>'name'), '');
begin
  perform platform.cc_check_env(v_env);
  if coalesce(p->>'country', '') <> '' and (p->>'country') !~ '^[A-Z]{2}$' then raise exception 'Use a two-letter country code'; end if;
  if coalesce(p->>'plan', '') <> '' and not exists (select 1 from sysadmin.plan_limits l where l.plan = p->>'plan') then raise exception 'There is no plan called “%”', left(p->>'plan', 40); end if;
  if coalesce(p->>'country', '') = '' and v_trade is null and coalesce(p->>'plan', '') = '' and v_name is null and coalesce(p->>'all', '') <> 'true' then
    raise exception 'Say which companies: a country, a trade, a plan, a name, or all companies'; end if;
  return query select t.id, t.name from public.tenants t
    where t.is_active is not false and platform.env_of(t.id) = v_env
      and (coalesce(p->>'country', '') = '' or exists (select 1 from core.tenant_countries c where c.tenant_id = t.id and c.country = p->>'country' and c.is_home))
      and (coalesce(p->>'plan', '') = '' or sysadmin.tenant_plan(t.id) = p->>'plan')
      and (v_name is null or strpos(lower(t.name), lower(v_name)) > 0)
      and (v_trade is null or exists (select 1 from core.tenant_industry i left join core.industry_taxonomy x on x.code = i.code
        where i.tenant_id = t.id and (strpos(replace(lower(i.code), '_', ' '), v_trade) > 0 or strpos(lower(coalesce(x.name, '')), v_trade) > 0)))
    order by t.name limit 501;
end $$;

create function platform.op_json(p_id uuid) returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', o.id, 'action', o.action, 'params', o.params, 'filter', o.filter, 'words', o.words, 'picked_by', o.picked_by, 'status', o.status,
    'created_at', o.created_at, 'approved_at', o.approved_at, 'undone_at', o.undone_at, 'can_undo', o.status = 'done' and o.approved_at > now() - interval '30 days',
    'items', coalesce((select jsonb_agg(jsonb_build_object('company', t.name, 'before', i.before, 'after', i.after, 'state', i.state, 'note', i.note) order by (i.state = 'skipped'), t.name)
      from platform.op_items i join public.tenants t on t.id = i.tenant_id where i.op_id = o.id), '[]'::jsonb))
  from platform.ops o where o.id = p_id;
$$;

create function public.platform_op_preview(p_action text, p_params jsonb, p_filter jsonb, p_words text default null, p_picked_by text default 'you') returns jsonb
language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); v_params jsonb := platform.op_check(p_action, coalesce(p_params, '{}')); v_id uuid; c record; v_before jsonb; v_after jsonb; n int := 0;
begin
  insert into platform.ops (action, params, filter, words, picked_by, created_by)
    values (p_action, v_params, coalesce(p_filter, '{}'), nullif(left(btrim(coalesce(p_words, '')), 500), ''), p_picked_by, me) returning id into v_id;
  for c in select * from platform.op_companies(coalesce(p_filter, '{}')) loop
    n := n + 1;
    if n > 500 then raise exception 'That is more than 500 companies. Narrow it down.'; end if;
    v_before := platform.op_state(c.id, p_action, v_params);
    if v_before = '{}'::jsonb then
      insert into platform.op_items values (v_id, c.id, v_before, null, 'skipped', 'No trial running');
    else
      v_after := platform.op_next(v_before, p_action, v_params);
      if v_after - 'reason' = v_before - 'reason' then insert into platform.op_items values (v_id, c.id, v_before, null, 'skipped', 'Already like this');
      else insert into platform.op_items values (v_id, c.id, v_before, v_after, 'ready', null); end if;
    end if;
  end loop;
  return platform.op_json(v_id);
end $$;

-- p_count is how many companies the admin saw, so nothing beyond the preview can be approved
create function public.platform_op_approve(p_id uuid, p_count integer) returns jsonb language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); o platform.ops; i platform.op_items;
begin
  select * into o from platform.ops where id = p_id for update;
  if o.id is null or o.status <> 'preview' then raise exception 'That preview is no longer open'; end if;
  if o.created_by <> me then raise exception 'Only the person who made the preview can approve it'; end if;
  if o.created_at < now() - interval '1 hour' then raise exception 'That preview is over an hour old. Preview it again.'; end if;
  if (select count(*) from platform.op_items where op_id = p_id and state = 'ready') is distinct from p_count::bigint or p_count = 0 then raise exception 'The preview does not match what you approved. Preview it again.'; end if;
  for i in select * from platform.op_items where op_id = p_id and state = 'ready' order by tenant_id for update loop
    if platform.op_state(i.tenant_id, o.action, o.params) = i.before then
      perform platform.op_write(i.tenant_id, o.action, o.params, i.after);
      update platform.op_items set state = 'done' where op_id = p_id and tenant_id = i.tenant_id;
      perform sysadmin.log('instruction_done', null, i.tenant_id, jsonb_build_object('id', p_id, 'action', o.action, 'before', i.before, 'after', i.after));
    else
      update platform.op_items set state = 'changed', note = 'Changed since the preview, so it was left alone' where op_id = p_id and tenant_id = i.tenant_id;
    end if;
  end loop;
  update platform.ops set status = 'done', approved_by = me, approved_at = now() where id = p_id;
  return platform.op_json(p_id);
end $$;

create function public.platform_op_undo(p_id uuid) returns jsonb language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); o platform.ops; i platform.op_items;
begin
  select * into o from platform.ops where id = p_id for update;
  if o.id is null or o.status <> 'done' then raise exception 'There is nothing to undo here'; end if;
  if o.approved_at < now() - interval '30 days' then raise exception 'An instruction can be undone for 30 days'; end if;
  for i in select * from platform.op_items where op_id = p_id and state = 'done' order by tenant_id for update loop
    if platform.op_state(i.tenant_id, o.action, o.params) = i.after then
      perform platform.op_write(i.tenant_id, o.action, o.params, i.before);
      update platform.op_items set state = 'undone' where op_id = p_id and tenant_id = i.tenant_id;
      perform sysadmin.log('instruction_undone', null, i.tenant_id, jsonb_build_object('id', p_id, 'action', o.action));
    else
      update platform.op_items set state = 'kept', note = 'Changed since then, so it was left alone' where op_id = p_id and tenant_id = i.tenant_id;
    end if;
  end loop;
  update platform.ops set status = 'undone', undone_by = me, undone_at = now() where id = p_id;
  return platform.op_json(p_id);
end $$;

create function public.platform_op_drop(p_id uuid) returns void language plpgsql security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  update platform.ops set status = 'dropped' where id = p_id and status = 'preview';
end $$;

create function public.platform_ops() returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(platform.op_json(x.id) order by x.created_at desc) from (select id, created_at from platform.ops where status in ('done', 'undone') order by created_at desc limit 20) x), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- features that stop themselves
alter table platform.feature_flags
  add column stop_percent integer default 10 check (stop_percent between 1 and 100),
  add column stop_people integer not null default 5 check (stop_people between 3 and 1000);
-- One line per person and hour, so one person refreshing a broken page counts once
create table platform.feature_signals (
  flag_key text not null references platform.feature_flags(key) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null, hour timestamptz not null, failed boolean not null default false, message text check (length(message) <= 200),
  primary key (flag_key, tenant_id, user_id, hour)
);
create index feature_signals_tenant on platform.feature_signals (tenant_id);
create table platform.feature_stops (
  id bigint generated always as identity primary key,
  flag_key text not null references platform.feature_flags(key) on delete cascade,
  at timestamptz not null default now(), rollout text not null, percent integer not null,
  people integer not null, failed integer not null, companies integer not null, message text
);
create index feature_stops_flag on platform.feature_stops (flag_key, at desc);
alter table platform.feature_signals enable row level security;
alter table platform.feature_stops enable row level security;
revoke all on platform.feature_signals, platform.feature_stops from public, anon, authenticated;

create function platform.feature_trusted(p_tenant uuid) returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from public.tenants t where t.id = p_tenant and (t.created_at < now() - interval '14 days' or sysadmin.tenant_plan(t.id) <> 'free'));
$$;

create function platform.feature_count(p_key text) returns table (people integer, failed integer, companies integer, message text)
language sql stable security definer set search_path to '' as $$
  select count(distinct user_id)::int, (count(distinct user_id) filter (where s.failed))::int, (count(distinct tenant_id) filter (where s.failed))::int,
    (array_agg(s.message order by s.hour desc) filter (where s.failed and s.message is not null))[1]
  from platform.feature_signals s where s.flag_key = p_key and s.hour > now() - interval '24 hours' and platform.feature_trusted(s.tenant_id);
$$;

-- Counting starts again whenever the release is changed
create function platform.feature_signals_reset() returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.rollout is distinct from old.rollout or new.percent is distinct from old.percent then delete from platform.feature_signals where flag_key = new.key; end if;
  return null;
end $$;
create trigger feature_signals_reset after update on platform.feature_flags for each row execute function platform.feature_signals_reset();

-- Reports come from people's browsers, so a stop needs errors from three or more companies that pay or have been here 14 days.
-- A handful of new free sign-ups cannot switch a feature off for everyone.
create function platform.feature_stop_check(p_key text) returns boolean language plpgsql security definer set search_path to '' as $$
declare f platform.feature_flags; n record;
begin
  select * into f from platform.feature_flags where key = p_key for update;
  if f.key is null or f.rollout not in ('cohort', 'percent') or f.stop_percent is null then return false; end if;
  select * into n from platform.feature_count(p_key);
  if n.people < f.stop_people or n.companies < 3 or n.failed * 100 < f.stop_percent * n.people then return false; end if;
  insert into platform.feature_stops (flag_key, rollout, percent, people, failed, companies, message) values (p_key, f.rollout, f.percent, n.people, n.failed, n.companies, n.message);
  update platform.feature_flags set rollout = 'off', percent = 0, updated_at = now(), updated_by = null where key = p_key;
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    select distinct on (a.user_id) m.tenant_id, a.user_id, 'A feature was switched off automatically', format('%s: %s of %s people hit an error.', f.title, n.failed, n.people),
      '/dashboard/platform/features', 'feature-stop:' || p_key || ':' || extract(epoch from now())::bigint, 'security'
    from sysadmin.admins a join public.tenant_members m on m.user_id = a.user_id order by a.user_id, (m.role = 'owner') desc, m.tenant_id;
  return true;
end $$;

-- Called by the app when someone opens a released feature, and when it breaks for them
create function public.feature_report(p_tenant uuid, p_key text, p_failed boolean, p_message text default null) returns void language plpgsql security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) or not access.signin_ok(p_tenant) or not platform.feature_enabled(p_tenant, p_key) then return; end if;
  insert into platform.feature_signals as s (flag_key, tenant_id, user_id, hour, failed, message)
    values (p_key, p_tenant, auth.uid(), date_trunc('hour', now()), coalesce(p_failed, false), case when p_failed then left(p_message, 200) end)
  on conflict (flag_key, tenant_id, user_id, hour) do update set failed = true, message = excluded.message where excluded.failed and not s.failed;
  if p_failed then perform platform.feature_stop_check(p_key); end if;
end $$;

create function public.platform_flag_health() returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_object_agg(f.key, jsonb_build_object('stop_percent', f.stop_percent, 'stop_people', f.stop_people, 'people', n.people, 'failed', n.failed,
      'stops', coalesce((select jsonb_agg(jsonb_build_object('at', s.at, 'rollout', s.rollout, 'percent', s.percent, 'people', s.people, 'failed', s.failed, 'companies', s.companies, 'message', s.message) order by s.at desc)
        from (select * from platform.feature_stops where flag_key = f.key order by at desc limit 5) s), '[]'::jsonb)))
    from platform.feature_flags f cross join lateral platform.feature_count(f.key) n), '{}'::jsonb);
end $$;

-- p_percent null turns the automatic stop off for this feature
create function public.platform_flag_stop_save(p_key text, p_percent integer, p_people integer) returns void language plpgsql security definer set search_path to '' as $$
declare v_old platform.feature_flags;
begin
  perform sysadmin.require_admin();
  if p_percent not between 1 and 100 then raise exception 'Choose from 1 to 100 percent'; end if;
  if p_people is null or p_people not between 3 and 1000 then raise exception 'Choose from 3 to 1,000 people'; end if;
  select * into v_old from platform.feature_flags where key = p_key for update;
  if not found then raise exception 'There is no feature with that key'; end if;
  update platform.feature_flags set stop_percent = p_percent, stop_people = p_people where key = p_key;
  perform sysadmin.log('feature_stop_rule', null, null, jsonb_build_object('key', p_key, 'before', jsonb_build_object('percent', v_old.stop_percent, 'people', v_old.stop_people), 'after', jsonb_build_object('percent', p_percent, 'people', p_people)));
end $$;

do $grants$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, n.nspname as s from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'public' and p.proname in ('platform_op_preview', 'platform_op_approve', 'platform_op_undo', 'platform_op_drop', 'platform_ops', 'feature_report', 'platform_flag_health', 'platform_flag_stop_save'))
      or (n.nspname = 'platform' and p.proname in ('utc', 'op_state', 'op_next', 'op_write', 'op_check', 'op_companies', 'op_json', 'feature_count', 'feature_trusted', 'feature_signals_reset', 'feature_stop_check')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.s = 'public' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $grants$;
notify pgrst, 'reload schema';
commit;
