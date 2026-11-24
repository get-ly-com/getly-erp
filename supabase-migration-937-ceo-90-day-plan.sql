-- 937: 90-day CEO plan, written by rules from the books and measured automatically
--
-- intelligence.build_plan(p_tenant) turns what the CEO view found into at most 10 ranked actions:
--   urgent and warning alerts (with a measurable target per metric), failed or warning book checks, a cash shortfall
--   in the 13-week forecast, and the top open opportunities. Each has why, first steps, money at stake, a due date,
--   an owner and a target. Rebuilding keeps owners, dates and statuses people set; items whose cause has gone and whose
--   target is met close themselves.
-- analytics.ceo_plan(p_tenant) returns the plan with live progress: the metric now against its baseline and target,
--   read from the latest snapshot, the book checks and the cash forecast.
-- analytics.ceo_plan_build / ceo_plan_update: owner and admin only. No AI.

create table if not exists intelligence.ceo_plan_items (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  key text not null,
  source text not null,                 -- alert | books | cash | opportunity
  title text not null,
  why text,
  steps jsonb not null default '[]'::jsonb,
  metric text,                          -- snapshot metric key, 'book:<check>', 'cash_low', or null (done by hand)
  direction text,                       -- up | down
  baseline numeric,
  target numeric,
  impact numeric,
  priority int not null default 100,
  due_on date,
  owner uuid,
  status text not null default 'open' check (status in ('open','in_progress','done','dropped')),
  auto_closed boolean not null default false,
  link text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  done_at timestamptz
);
create unique index if not exists ceo_plan_open_key on intelligence.ceo_plan_items(company_id, key) where status in ('open','in_progress');
alter table intelligence.ceo_plan_items enable row level security;

create or replace function intelligence.plan_cash_low(p_tenant uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select (select jsonb_build_object('low', min((e->>'closing')::numeric), 'week', (array_agg(e->>'week' order by (e->>'closing')::numeric))[1])
          from jsonb_array_elements(intelligence.role_report(p_tenant, 'cash_13w')->'rows') e);
$$;

create or replace function intelligence.build_plan(p_tenant uuid)
returns int language plpgsql security definer set search_path = '' as $$
declare
  m jsonb := (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1);
  q jsonb := intelligence.book_checks(p_tenant);
  cl jsonb := intelligence.plan_cash_low(p_tenant);
  a record; c jsonb; o record; keys text[] := '{}'; n int; k text;
  t_title text; t_target numeric; t_dir text; t_link text;
begin
  -- 1. Alerts
  for a in select * from intelligence.real_time_alerts where company_id = p_tenant and status in ('active','acknowledged') loop
    t_title := case a.metric_name
      when 'cash_runway_months' then 'Get cash runway back above 6 months'
      when 'net_margin_pct' then 'Bring net margin above 5%'
      when 'revenue_growth_pct' then 'Return sales to growth'
      when 'ar_overdue_pct' then 'Cut overdue receivables below 15%'
      when 'dso_days' then 'Get paid within 45 days'
      when 'top_customer_share_pct' then 'Bring the biggest customer below 30% of sales'
      else initcap(replace(a.metric_name,'_',' ')) end;
    t_target := case a.metric_name when 'cash_runway_months' then 6 when 'net_margin_pct' then 5 when 'revenue_growth_pct' then 0
                  when 'ar_overdue_pct' then 15 when 'dso_days' then 45 when 'top_customer_share_pct' then 30 else a.target_value end;
    t_dir := case when a.metric_name in ('ar_overdue_pct','dso_days','top_customer_share_pct') then 'down' else 'up' end;
    t_link := case a.metric_name when 'cash_runway_months' then '/saas/finance' when 'net_margin_pct' then '/saas/accounting/reports'
                when 'revenue_growth_pct' then '/saas/crm' when 'ar_overdue_pct' then '/saas/accounting/invoices'
                when 'dso_days' then '/saas/accounting/invoices' else '/saas/crm' end;
    k := 'alert:'||a.metric_name; keys := array_append(keys, k);
    insert into intelligence.ceo_plan_items as p (company_id, key, source, title, why, steps, metric, direction, baseline, target, impact, priority, due_on, link)
    values (p_tenant, k, 'alert', t_title,
      regexp_replace(a.threshold_violated, '\s*\((lt|gt) [^)]*\)', '')||': now '||a.current_value||' against a target of '||t_target||'.',
      to_jsonb(regexp_split_to_array(a.recommended_action, ';\s*|\.\s+(?=[A-Z])')),
      a.metric_name, t_dir, a.current_value, t_target, a.financial_impact,
      case a.alert_level when 'RED' then 10 else 40 end,
      current_date + case a.alert_level when 'RED' then case when a.metric_name = 'top_customer_share_pct' then 90 else 30 end else 60 end,
      t_link)
    on conflict (company_id, key) where status in ('open','in_progress')
    do update set why = excluded.why, impact = excluded.impact, priority = least(p.priority, excluded.priority), updated_at = now();
  end loop;

  -- 2. Book checks that failed or need a check
  for c in select x from jsonb_array_elements(q->'checks') x where x->>'status' in ('fail','warn') loop
    k := 'book:'||(c->>'key'); keys := array_append(keys, k);
    insert into intelligence.ceo_plan_items as p (company_id, key, source, title, why, steps, metric, direction, baseline, target, impact, priority, due_on, link)
    values (p_tenant, k, 'books', 'Books: '||lower(left(c->>'title',1))||substr(c->>'title',2), c->>'finding',
      jsonb_build_array('Open the examples in Book quality and correct each entry', 'Ask whoever posts these entries to follow the fix from now on'),
      'book:'||(c->>'key'), 'up', 0, 1, nullif((c->>'impact')::numeric, 0),
      case c->>'status' when 'fail' then 5 else 50 end, current_date + case c->>'status' when 'fail' then 14 else 30 end, c->>'link')
    on conflict (company_id, key) where status in ('open','in_progress')
    do update set why = excluded.why, impact = excluded.impact, updated_at = now();
  end loop;

  -- 3. Cash shortfall in the 13-week forecast
  if (cl->>'low')::numeric < 0 then
    k := 'cash_low'; keys := array_append(keys, k);
    insert into intelligence.ceo_plan_items as p (company_id, key, source, title, why, steps, metric, direction, baseline, target, impact, priority, due_on, link)
    values (p_tenant, k, 'cash', 'Avoid the cash shortfall in the week of '||to_char((cl->>'week')::date, 'DD Mon'),
      'The 13-week forecast goes to '||intelligence.fmt((cl->>'low')::numeric)||' that week.',
      jsonb_build_array('Chase the largest overdue invoices now', 'Move non-urgent bills after that week', 'Talk to the bank about a short-term facility'),
      'cash_low', 'up', (cl->>'low')::numeric, 0, abs((cl->>'low')::numeric), 1, least((cl->>'week')::date - 7, current_date + 30), '/saas/finance')
    on conflict (company_id, key) where status in ('open','in_progress')
    do update set why = excluded.why, impact = excluded.impact, updated_at = now();
  end if;

  -- 4. Top open opportunities
  for o in select * from intelligence.opportunities where company_id = p_tenant and status in ('open','in_progress') and key is not null order by priority nulls last limit 3 loop
    k := 'opp:'||o.key; keys := array_append(keys, k);
    insert into intelligence.ceo_plan_items as p (company_id, key, source, title, why, steps, metric, direction, baseline, target, impact, priority, due_on, link)
    values (p_tenant, k, 'opportunity', o.title, o.description, '[]'::jsonb, null, null, null, null,
      coalesce(o.cash_impact, 0) + coalesce(o.annual_impact, 0), 60 + coalesce(o.priority, 5), current_date + coalesce(o.timeline_days, 60), o.link)
    on conflict (company_id, key) where status in ('open','in_progress')
    do update set why = excluded.why, impact = excluded.impact, updated_at = now();
  end loop;

  -- Items whose cause has gone close themselves
  update intelligence.ceo_plan_items set status = 'done', auto_closed = true, done_at = now(), updated_at = now()
   where company_id = p_tenant and status in ('open','in_progress') and not (key = any(keys));

  select count(*) into n from intelligence.ceo_plan_items where company_id = p_tenant and status in ('open','in_progress');
  return n;
end $$;

create or replace function analytics.ceo_plan(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  m jsonb := (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1);
  q jsonb; cl jsonb; base text := accounting.base_currency(p_tenant);
begin
  if exists (select 1 from intelligence.ceo_plan_items where company_id = p_tenant and metric like 'book:%' and status in ('open','in_progress')) then q := intelligence.book_checks(p_tenant); end if;
  if exists (select 1 from intelligence.ceo_plan_items where company_id = p_tenant and metric = 'cash_low' and status in ('open','in_progress')) then cl := intelligence.plan_cash_low(p_tenant); end if;
  return jsonb_build_object(
    'can_act', v_role in ('owner','admin'), 'base', base,
    'built_at', (select max(updated_at) from intelligence.ceo_plan_items where company_id = p_tenant),
    'members', coalesce((select jsonb_agg(jsonb_build_object('id', tm.user_id, 'email', u.email) order by u.email) from public.tenant_members tm join auth.users u on u.id = tm.user_id where tm.tenant_id = p_tenant), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(x order by (x->>'status') in ('done','dropped'), (x->>'priority')::int, x->>'due_on') from (
      select jsonb_build_object('id', p.id, 'key', p.key, 'source', p.source, 'title', p.title, 'why', p.why, 'steps', p.steps,
        'metric', p.metric, 'direction', p.direction, 'baseline', p.baseline, 'target', p.target, 'impact', p.impact,
        'priority', p.priority, 'due_on', p.due_on, 'owner', p.owner, 'owner_email', (select email from auth.users where id = p.owner),
        'status', p.status, 'auto_closed', p.auto_closed, 'link', p.link, 'done_at', p.done_at,
        'current', cur.v,
        'progress', case when p.metric is null or cur.v is null or p.target is null then null
                         when p.metric like 'book:%' then case when cur.v >= 1 then 100 else 0 end
                         when p.target = p.baseline then case when (p.direction = 'up' and cur.v >= p.target) or (p.direction = 'down' and cur.v <= p.target) then 100 else 0 end
                         else greatest(0, least(100, round((cur.v - p.baseline) / (p.target - p.baseline) * 100))) end,
        'met', case when cur.v is null or p.target is null then false
                    when p.direction = 'down' then cur.v <= p.target else cur.v >= p.target end) x
      from intelligence.ceo_plan_items p
      left join lateral (select case
          when p.metric like 'book:%' then (select case when c->>'status' = 'ok' then 1 else 0 end from jsonb_array_elements(coalesce(q->'checks','[]')) c where 'book:'||(c->>'key') = p.metric)
          when p.metric = 'cash_low' then (cl->>'low')::numeric
          when p.metric is not null then (m->>p.metric)::numeric end v) cur on true
      where p.company_id = p_tenant and (p.status in ('open','in_progress') or p.done_at > now() - interval '30 days')) z), '[]'::jsonb));
end $$;

create or replace function analytics.ceo_plan_build(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); n int;
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner or an admin can rebuild the plan' using errcode = '42501'; end if;
  n := intelligence.build_plan(p_tenant);
  return jsonb_build_object('success', true, 'open', n);
end $$;

create or replace function analytics.ceo_plan_update(p_tenant uuid, p_id uuid, p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_owner uuid;
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner or an admin can change the plan' using errcode = '42501'; end if;
  if p_patch ? 'status' and p_patch->>'status' not in ('open','in_progress','done','dropped') then raise exception 'Unknown status'; end if;
  if p_patch ? 'owner' and nullif(p_patch->>'owner','') is not null then
    v_owner := (p_patch->>'owner')::uuid;
    if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = v_owner) then raise exception 'The owner must be in this company'; end if;
  end if;
  update intelligence.ceo_plan_items set
    status = coalesce(p_patch->>'status', status),
    owner = case when p_patch ? 'owner' then v_owner else owner end,
    due_on = case when p_patch ? 'due_on' then nullif(p_patch->>'due_on','')::date else due_on end,
    done_at = case when p_patch->>'status' = 'done' then now() when p_patch->>'status' in ('open','in_progress') then null else done_at end,
    auto_closed = case when p_patch ? 'status' then false else auto_closed end,
    updated_at = now()
  where id = p_id and company_id = p_tenant;
  if not found then raise exception 'That action is gone'; end if;
  return jsonb_build_object('success', true);
end $$;

-- Build every company's plan once now, and nightly after the refresh
select intelligence.build_plan(t) from (select distinct company_id t from intelligence.company_snapshots) z;
create or replace function intelligence.refresh_all()
returns int language plpgsql security definer set search_path = '' as $$
declare t uuid; n int := 0;
begin
  for t in select distinct tenant_id from accounting.journal_lines loop
    begin perform intelligence.refresh_company(t); perform intelligence.build_plan(t); n := n+1;
    exception when others then raise warning 'intelligence refresh failed for %: %', t, sqlerrm; end;
  end loop;
  perform intelligence.refresh_peer_stats();
  perform intelligence.rebuild_department_tables();
  return n;
end $$;

revoke all on function intelligence.build_plan(uuid), intelligence.plan_cash_low(uuid), intelligence.refresh_all() from public, anon, authenticated;
revoke all on function analytics.ceo_plan(uuid), analytics.ceo_plan_build(uuid), analytics.ceo_plan_update(uuid, uuid, jsonb) from public, anon;
grant execute on function analytics.ceo_plan(uuid), analytics.ceo_plan_build(uuid), analytics.ceo_plan_update(uuid, uuid, jsonb) to authenticated;

-- 937b (applied): plan steps split from an alert's advice start with a capital and drop the trailing full stop;
-- rebuilding refreshes steps too.
