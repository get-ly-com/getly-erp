-- 8320 Project portfolio: score, rank and steer every project and proposal in one place.
--
-- Competitor gap (register section 37, Portfolio Management): portfolio scoring and prioritisation, portfolio
-- dashboards, capacity vs demand, investment buckets, stage gates and portfolio risk.
--
--   item         one proposal or running project in the portfolio, optionally linked to projects.projects.
--   score        0-100, a weighted sum of five 1-5 ratings: value, fit with goals, urgency, low risk (6 - risk) and
--                low effort (6 - effort). Weights are set per company (default 3,3,2,1,1). Every score comes with a
--                "Why?" list that shows each rating, its weight and the points it added. Rules only, no AI.
--   bucket       an investment bucket (for example "Grow", "Run", "Fix") with a target share of total cost.
--                The dashboard compares the actual share of approved and running cost with the target.
--   stage gate   ordered steps (for example Idea, Business case, Build, Launch). A gate decision (go, hold, stop)
--                is logged; go moves the item to the next gate (approved after the last), hold pauses, stop drops.
--   capacity     hours the team can give the portfolio each month (a company setting) against the hours that
--                approved and running items need, spread evenly over their months. Next 12 months.
--   risk         per item: high when its own risk rating is 4-5, its end month has passed while still running, or
--                the linked project is over budget or at risk in the 5860 profit guard (when present); medium when
--                the rating is 3 or the linked project is on watch; low otherwise.
--
-- Reused: projects.projects, projects.require_member, projects.is_manager, projects.pg_project (5860, optional),
-- accounting.base_currency. Everyone in the company can read; only managers can change. Undo:
-- supabase/rollback/8320_project_portfolio_down.sql

create table if not exists projects.pf_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  monthly_capacity_hours numeric not null default 640 check (monthly_capacity_hours >= 0),
  w_value int not null default 3 check (w_value between 0 and 5),
  w_fit int not null default 3 check (w_fit between 0 and 5),
  w_urgency int not null default 2 check (w_urgency between 0 and 5),
  w_risk int not null default 1 check (w_risk between 0 and 5),
  w_effort int not null default 1 check (w_effort between 0 and 5),
  updated_at timestamptz not null default now()
);

create table if not exists projects.pf_buckets (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 80),
  target_pct numeric not null default 0 check (target_pct between 0 and 100),
  created_at timestamptz not null default now(),
  unique (tenant_id, name)
);

create table if not exists projects.pf_gates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  position int not null check (position between 1 and 20),
  name text not null check (length(trim(name)) between 1 and 80),
  checklist text check (length(checklist) <= 2000),
  created_at timestamptz not null default now(),
  unique (tenant_id, position)
);

create table if not exists projects.pf_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  title text not null check (length(trim(title)) between 1 and 200),
  description text check (length(description) <= 4000),
  project_id uuid references projects.projects(id) on delete set null,
  bucket_id uuid references projects.pf_buckets(id) on delete set null,
  gate_id uuid references projects.pf_gates(id) on delete set null,
  status text not null default 'proposed' check (status in ('proposed', 'approved', 'running', 'paused', 'done', 'dropped')),
  value_rating int not null default 3 check (value_rating between 1 and 5),
  fit_rating int not null default 3 check (fit_rating between 1 and 5),
  urgency_rating int not null default 3 check (urgency_rating between 1 and 5),
  risk_rating int not null default 3 check (risk_rating between 1 and 5),
  effort_rating int not null default 3 check (effort_rating between 1 and 5),
  cost numeric not null default 0 check (cost >= 0),
  hours_needed numeric not null default 0 check (hours_needed >= 0),
  start_month date,
  end_month date,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (end_month is null or start_month is null or end_month >= start_month)
);
create index if not exists pf_items_tenant_idx on projects.pf_items (tenant_id, status);

create table if not exists projects.pf_gate_log (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  item_id uuid not null references projects.pf_items(id) on delete cascade,
  gate_id uuid references projects.pf_gates(id) on delete set null,
  gate_name text,
  decision text not null check (decision in ('go', 'hold', 'stop')),
  note text check (length(note) <= 2000),
  decided_by uuid default auth.uid(),
  decided_at timestamptz not null default now()
);
create index if not exists pf_gate_log_item_idx on projects.pf_gate_log (tenant_id, item_id, decided_at desc);

-- Read: members of the company. Write: only through the functions below.
do $$
declare t text;
begin
  foreach t in array array['pf_settings', 'pf_buckets', 'pf_gates', 'pf_items', 'pf_gate_log'] loop
    execute format('alter table projects.%I enable row level security', t);
    execute format('drop policy if exists %I on projects.%I', t || '_read', t);
    execute format('create policy %I on projects.%I for select to authenticated using (exists (
      select 1 from public.tenant_members m where m.tenant_id = %I.tenant_id and m.user_id = auth.uid()))', t || '_read', t, t);
    execute format('revoke all on projects.%I from public, anon, authenticated', t);
    execute format('grant select on projects.%I to authenticated', t);
  end loop;
end $$;

create or replace function projects.pf_require_manager(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then
    raise exception 'Only managers can change the portfolio' using errcode = '42501';
  end if;
end $$;

-- Settings, with defaults when none are saved.
create or replace function projects.pf_cfg(p_tenant uuid)
returns projects.pf_settings language plpgsql stable security definer set search_path to '' as $$
declare s projects.pf_settings;
begin
  select * into s from projects.pf_settings where tenant_id = p_tenant;
  if not found then
    s.tenant_id := p_tenant; s.monthly_capacity_hours := 640;
    s.w_value := 3; s.w_fit := 3; s.w_urgency := 2; s.w_risk := 1; s.w_effort := 1;
  end if;
  return s;
end $$;

-- Linked project's profit guard verdict, or null when 5860 is not applied or the project is not active.
create or replace function projects.pf_verdict(p_tenant uuid, p_project uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  if p_project is null or to_regprocedure('projects.pg_project(uuid,uuid)') is null then return null; end if;
  execute 'select projects.pg_project($1, $2)' into r using p_tenant, p_project;
  return r->>'verdict';
exception when others then
  return null;
end $$;

-- One scored row per item, with the Why? list and the risk level. No role check (callers do it).
create or replace function projects.pf_scored(p_tenant uuid)
returns table (item jsonb) language plpgsql stable security definer set search_path to '' as $$
declare s projects.pf_settings := projects.pf_cfg(p_tenant);
        wsum int := greatest(s.w_value + s.w_fit + s.w_urgency + s.w_risk + s.w_effort, 1);
        m0 date := date_trunc('month', current_date)::date;
begin
  return query
  with b as (
    select i.*, pb.name bucket_name, g.name gate_name, g.position gate_pos, pp.name project_name,
           projects.pf_verdict(p_tenant, i.project_id) verdict
      from projects.pf_items i
      left join projects.pf_buckets pb on pb.id = i.bucket_id
      left join projects.pf_gates g on g.id = i.gate_id
      left join projects.projects pp on pp.id = i.project_id and pp.tenant_id = p_tenant
     where i.tenant_id = p_tenant),
  sc as (
    select b.*,
      round(100.0 * (s.w_value * b.value_rating + s.w_fit * b.fit_rating + s.w_urgency * b.urgency_rating
                     + s.w_risk * (6 - b.risk_rating) + s.w_effort * (6 - b.effort_rating)) / (5 * wsum))::int score,
      (b.status = 'running' and b.end_month is not null and b.end_month < m0) late,
      case when b.risk_rating >= 4 or b.verdict in ('over', 'at_risk')
                or (b.status = 'running' and b.end_month is not null and b.end_month < m0) then 'high'
           when b.risk_rating = 3 or b.verdict = 'watch' then 'medium' else 'low' end risk_level
      from b)
  select jsonb_build_object(
    'id', sc.id, 'title', sc.title, 'description', sc.description, 'status', sc.status,
    'project_id', sc.project_id, 'project_name', sc.project_name, 'bucket_id', sc.bucket_id, 'bucket_name', sc.bucket_name,
    'gate_id', sc.gate_id, 'gate_name', sc.gate_name, 'gate_position', sc.gate_pos,
    'value_rating', sc.value_rating, 'fit_rating', sc.fit_rating, 'urgency_rating', sc.urgency_rating,
    'risk_rating', sc.risk_rating, 'effort_rating', sc.effort_rating, 'cost', sc.cost, 'hours_needed', sc.hours_needed,
    'start_month', sc.start_month, 'end_month', sc.end_month, 'score', sc.score, 'risk_level', sc.risk_level,
    'project_verdict', sc.verdict,
    'why', jsonb_build_array(
      jsonb_build_object('label', 'Value', 'rating', sc.value_rating, 'weight', s.w_value, 'points', round(100.0 * s.w_value * sc.value_rating / (5 * wsum), 1)),
      jsonb_build_object('label', 'Fit with goals', 'rating', sc.fit_rating, 'weight', s.w_fit, 'points', round(100.0 * s.w_fit * sc.fit_rating / (5 * wsum), 1)),
      jsonb_build_object('label', 'Urgency', 'rating', sc.urgency_rating, 'weight', s.w_urgency, 'points', round(100.0 * s.w_urgency * sc.urgency_rating / (5 * wsum), 1)),
      jsonb_build_object('label', 'Low risk', 'rating', 6 - sc.risk_rating, 'weight', s.w_risk, 'points', round(100.0 * s.w_risk * (6 - sc.risk_rating) / (5 * wsum), 1)),
      jsonb_build_object('label', 'Low effort', 'rating', 6 - sc.effort_rating, 'weight', s.w_effort, 'points', round(100.0 * s.w_effort * (6 - sc.effort_rating) / (5 * wsum), 1))),
    'risk_reasons', to_jsonb(array_remove(array[
      case when sc.risk_rating >= 3 then 'Rated ' || sc.risk_rating || ' of 5 for risk' end,
      case sc.verdict when 'over' then 'Linked project is over budget' when 'at_risk' then 'Linked project is heading over budget'
                      when 'watch' then 'Linked project budget is on watch' end,
      case when sc.late then 'Still running after its planned end month' end]::text[], null)))
  from sc;
end $$;

-- Months between two month starts, inclusive.
create or replace function projects.pf_month_span(p_from date, p_to date)
returns int language sql immutable set search_path to '' as $$
  select ((extract(year from p_to) - extract(year from p_from)) * 12 + extract(month from p_to) - extract(month from p_from))::int + 1
$$;

-- The dashboard: ranked items, buckets, capacity vs demand, risk summary, gates, settings.
create or replace function projects.pf_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s projects.pf_settings; v_items jsonb; v_buckets jsonb; v_months jsonb; v_gates jsonb; v_total numeric;
        m0 date := date_trunc('month', current_date)::date;
begin
  perform projects.require_member(p_tenant);
  s := projects.pf_cfg(p_tenant);
  select coalesce(jsonb_agg(x.item order by (x.item->>'score')::int desc, x.item->>'title'), '[]'::jsonb) into v_items
    from projects.pf_scored(p_tenant) x;

  select coalesce(sum((j->>'cost')::numeric), 0) into v_total
    from jsonb_array_elements(v_items) j where j->>'status' in ('approved', 'running');

  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'target_pct', b.target_pct,
           'cost', c.cost, 'items', c.n,
           'actual_pct', case when v_total > 0 then round(100 * c.cost / v_total, 1) else 0 end) order by b.name), '[]'::jsonb)
    into v_buckets
    from projects.pf_buckets b
    left join lateral (select coalesce(sum((j->>'cost')::numeric), 0) cost, count(j) n from jsonb_array_elements(v_items) j
                        where j->>'bucket_id' = b.id::text and j->>'status' in ('approved', 'running')) c on true
   where b.tenant_id = p_tenant;

  -- Demand: each approved or running item's hours spread evenly over its months (no dates: all in this month).
  with it as (
    select (j->>'hours_needed')::numeric h,
           coalesce((j->>'start_month')::date, m0) sm,
           coalesce((j->>'end_month')::date, (j->>'start_month')::date, m0) em
      from jsonb_array_elements(v_items) j
     where j->>'status' in ('approved', 'running') and (j->>'hours_needed')::numeric > 0),
  sp as (select it.*, projects.pf_month_span(it.sm, greatest(it.em, it.sm)) months from it),
  mon as (select (m0 + make_interval(months => g))::date m from generate_series(0, 11) g)
  select jsonb_agg(jsonb_build_object('month', mon.m, 'capacity', s.monthly_capacity_hours,
           'demand', round(coalesce(d.h, 0), 1), 'over', coalesce(d.h, 0) > s.monthly_capacity_hours) order by mon.m)
    into v_months
    from mon
    left join lateral (select sum(sp.h / sp.months) h from sp where mon.m between sp.sm and greatest(sp.em, sp.sm)) d on true;

  select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'position', g.position, 'name', g.name, 'checklist', g.checklist,
           'items', (select count(*) from projects.pf_items i where i.gate_id = g.id and i.status not in ('done', 'dropped')))
           order by g.position), '[]'::jsonb)
    into v_gates from projects.pf_gates g where g.tenant_id = p_tenant;

  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'is_manager', projects.is_manager(p_tenant),
    'settings', jsonb_build_object('monthly_capacity_hours', s.monthly_capacity_hours, 'w_value', s.w_value, 'w_fit', s.w_fit,
                                   'w_urgency', s.w_urgency, 'w_risk', s.w_risk, 'w_effort', s.w_effort),
    'items', v_items, 'buckets', v_buckets, 'months', coalesce(v_months, '[]'::jsonb), 'gates', v_gates,
    'totals', jsonb_build_object(
      'items', jsonb_array_length(v_items),
      'proposed', (select count(*) from jsonb_array_elements(v_items) j where j->>'status' = 'proposed'),
      'active', (select count(*) from jsonb_array_elements(v_items) j where j->>'status' in ('approved', 'running')),
      'active_cost', v_total,
      'high_risk', (select count(*) from jsonb_array_elements(v_items) j
                     where j->>'risk_level' = 'high' and j->>'status' in ('approved', 'running', 'paused')),
      'high_risk_cost', (select coalesce(sum((j->>'cost')::numeric), 0) from jsonb_array_elements(v_items) j
                          where j->>'risk_level' = 'high' and j->>'status' in ('approved', 'running')),
      'avg_score', (select round(avg((j->>'score')::int)) from jsonb_array_elements(v_items) j where j->>'status' not in ('done', 'dropped')),
      'over_months', (select count(*) from jsonb_array_elements(coalesce(v_months, '[]'::jsonb)) j where (j->>'over')::boolean)));
end $$;

create or replace function projects.pf_save_item(p_tenant uuid, p_item jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid := nullif(p_item->>'id', '')::uuid; v_project uuid := nullif(p_item->>'project_id', '')::uuid;
        v_bucket uuid := nullif(p_item->>'bucket_id', '')::uuid; v_gate uuid := nullif(p_item->>'gate_id', '')::uuid;
        v_start date := date_trunc('month', nullif(p_item->>'start_month', '')::date)::date;
        v_end date := date_trunc('month', nullif(p_item->>'end_month', '')::date)::date;
begin
  perform projects.pf_require_manager(p_tenant);
  if v_project is not null and not exists (select 1 from projects.projects where id = v_project and tenant_id = p_tenant) then
    raise exception 'Project not found' using errcode = 'P0002'; end if;
  if v_bucket is not null and not exists (select 1 from projects.pf_buckets where id = v_bucket and tenant_id = p_tenant) then
    raise exception 'Bucket not found' using errcode = 'P0002'; end if;
  if v_gate is null and v_id is null then
    select id into v_gate from projects.pf_gates where tenant_id = p_tenant order by position limit 1;
  elsif v_gate is not null and not exists (select 1 from projects.pf_gates where id = v_gate and tenant_id = p_tenant) then
    raise exception 'Stage not found' using errcode = 'P0002'; end if;
  if v_id is null then
    insert into projects.pf_items (tenant_id, title, description, project_id, bucket_id, gate_id, status, value_rating, fit_rating,
                                   urgency_rating, risk_rating, effort_rating, cost, hours_needed, start_month, end_month)
    values (p_tenant, trim(p_item->>'title'), nullif(trim(p_item->>'description'), ''), v_project, v_bucket, v_gate,
            coalesce(nullif(p_item->>'status', ''), 'proposed'),
            coalesce((p_item->>'value_rating')::int, 3), coalesce((p_item->>'fit_rating')::int, 3),
            coalesce((p_item->>'urgency_rating')::int, 3), coalesce((p_item->>'risk_rating')::int, 3),
            coalesce((p_item->>'effort_rating')::int, 3), coalesce(nullif(p_item->>'cost', '')::numeric, 0),
            coalesce(nullif(p_item->>'hours_needed', '')::numeric, 0), v_start, v_end)
    returning id into v_id;
  else
    update projects.pf_items set title = trim(p_item->>'title'), description = nullif(trim(p_item->>'description'), ''),
           project_id = v_project, bucket_id = v_bucket, gate_id = v_gate,
           status = coalesce(nullif(p_item->>'status', ''), status),
           value_rating = coalesce((p_item->>'value_rating')::int, value_rating),
           fit_rating = coalesce((p_item->>'fit_rating')::int, fit_rating),
           urgency_rating = coalesce((p_item->>'urgency_rating')::int, urgency_rating),
           risk_rating = coalesce((p_item->>'risk_rating')::int, risk_rating),
           effort_rating = coalesce((p_item->>'effort_rating')::int, effort_rating),
           cost = coalesce(nullif(p_item->>'cost', '')::numeric, 0),
           hours_needed = coalesce(nullif(p_item->>'hours_needed', '')::numeric, 0),
           start_month = v_start, end_month = v_end, updated_at = now()
     where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Item not found' using errcode = 'P0002'; end if;
  end if;
  return v_id;
end $$;

create or replace function projects.pf_delete_item(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.pf_require_manager(p_tenant);
  delete from projects.pf_items where id = p_id and tenant_id = p_tenant;
end $$;

-- Stage gate decision: go moves to the next gate (approved after the last), hold pauses, stop drops.
create or replace function projects.pf_gate_decide(p_tenant uuid, p_item uuid, p_decision text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare i projects.pf_items; g projects.pf_gates; nxt uuid;
begin
  perform projects.pf_require_manager(p_tenant);
  if p_decision is null or p_decision not in ('go', 'hold', 'stop') then
    raise exception 'Decision must be go, hold or stop' using errcode = '22023'; end if;
  select * into i from projects.pf_items where id = p_item and tenant_id = p_tenant for update;
  if not found then raise exception 'Item not found' using errcode = 'P0002'; end if;
  select * into g from projects.pf_gates where id = i.gate_id and tenant_id = p_tenant;
  insert into projects.pf_gate_log (tenant_id, item_id, gate_id, gate_name, decision, note)
  values (p_tenant, i.id, g.id, g.name, p_decision, nullif(trim(p_note), ''));
  if p_decision = 'go' then
    select id into nxt from projects.pf_gates where tenant_id = p_tenant and position > coalesce(g.position, 0) order by position limit 1;
    update projects.pf_items set gate_id = coalesce(nxt, gate_id),
           status = case when nxt is null and status in ('proposed', 'paused') then 'approved'
                         when status = 'paused' then 'proposed' else status end,
           updated_at = now()
     where id = i.id;
  elsif p_decision = 'hold' then
    update projects.pf_items set status = 'paused', updated_at = now() where id = i.id;
  else
    update projects.pf_items set status = 'dropped', updated_at = now() where id = i.id;
  end if;
  return jsonb_build_object('next_gate', nxt);
end $$;

create or replace function projects.pf_gate_history(p_tenant uuid, p_item uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform projects.require_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('gate', l.gate_name, 'decision', l.decision, 'note', l.note, 'at', l.decided_at)
                                    order by l.decided_at desc)
                     from projects.pf_gate_log l where l.tenant_id = p_tenant and l.item_id = p_item), '[]'::jsonb);
end $$;

create or replace function projects.pf_save_bucket(p_tenant uuid, p_id uuid, p_name text, p_target numeric)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v uuid := p_id;
begin
  perform projects.pf_require_manager(p_tenant);
  if v is null then
    insert into projects.pf_buckets (tenant_id, name, target_pct) values (p_tenant, trim(p_name), coalesce(p_target, 0)) returning id into v;
  else
    update projects.pf_buckets set name = trim(p_name), target_pct = coalesce(p_target, 0) where id = v and tenant_id = p_tenant;
    if not found then raise exception 'Bucket not found' using errcode = 'P0002'; end if;
  end if;
  return v;
end $$;

create or replace function projects.pf_delete_bucket(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.pf_require_manager(p_tenant);
  delete from projects.pf_buckets where id = p_id and tenant_id = p_tenant;
end $$;

create or replace function projects.pf_save_gate(p_tenant uuid, p_id uuid, p_position int, p_name text, p_checklist text)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v uuid := p_id;
begin
  perform projects.pf_require_manager(p_tenant);
  if v is null then
    insert into projects.pf_gates (tenant_id, position, name, checklist)
    values (p_tenant, p_position, trim(p_name), nullif(trim(p_checklist), '')) returning id into v;
  else
    update projects.pf_gates set position = p_position, name = trim(p_name), checklist = nullif(trim(p_checklist), '')
     where id = v and tenant_id = p_tenant;
    if not found then raise exception 'Stage not found' using errcode = 'P0002'; end if;
  end if;
  return v;
end $$;

create or replace function projects.pf_delete_gate(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.pf_require_manager(p_tenant);
  delete from projects.pf_gates where id = p_id and tenant_id = p_tenant;
end $$;

create or replace function projects.pf_save_settings(p_tenant uuid, p_settings jsonb)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.pf_require_manager(p_tenant);
  insert into projects.pf_settings (tenant_id, monthly_capacity_hours, w_value, w_fit, w_urgency, w_risk, w_effort, updated_at)
  values (p_tenant, coalesce((p_settings->>'monthly_capacity_hours')::numeric, 640),
          coalesce((p_settings->>'w_value')::int, 3), coalesce((p_settings->>'w_fit')::int, 3),
          coalesce((p_settings->>'w_urgency')::int, 2), coalesce((p_settings->>'w_risk')::int, 1),
          coalesce((p_settings->>'w_effort')::int, 1), now())
  on conflict (tenant_id) do update set monthly_capacity_hours = excluded.monthly_capacity_hours, w_value = excluded.w_value,
     w_fit = excluded.w_fit, w_urgency = excluded.w_urgency, w_risk = excluded.w_risk, w_effort = excluded.w_effort,
     updated_at = now();
end $$;

-- Starter buckets and stages in one click (only fills what is empty).
create or replace function projects.pf_seed_defaults(p_tenant uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.pf_require_manager(p_tenant);
  if not exists (select 1 from projects.pf_buckets where tenant_id = p_tenant) then
    insert into projects.pf_buckets (tenant_id, name, target_pct)
    values (p_tenant, 'Grow the business', 50), (p_tenant, 'Run the business', 35), (p_tenant, 'Fix and comply', 15);
  end if;
  if not exists (select 1 from projects.pf_gates where tenant_id = p_tenant) then
    insert into projects.pf_gates (tenant_id, position, name, checklist)
    values (p_tenant, 1, 'Idea', 'Problem written down. Rough size of the prize.'),
           (p_tenant, 2, 'Business case', 'Cost, hours and payback agreed. Owner named.'),
           (p_tenant, 3, 'Build', 'Plan and budget signed off. Team has room.'),
           (p_tenant, 4, 'Launch', 'Ready to use. Benefits will be checked.');
  end if;
end $$;

revoke all on function projects.pf_require_manager(uuid), projects.pf_cfg(uuid), projects.pf_verdict(uuid, uuid),
  projects.pf_scored(uuid), projects.pf_month_span(date, date) from public, anon, authenticated;
revoke all on function projects.pf_overview(uuid), projects.pf_save_item(uuid, jsonb), projects.pf_delete_item(uuid, uuid),
  projects.pf_gate_decide(uuid, uuid, text, text), projects.pf_gate_history(uuid, uuid),
  projects.pf_save_bucket(uuid, uuid, text, numeric), projects.pf_delete_bucket(uuid, uuid),
  projects.pf_save_gate(uuid, uuid, int, text, text), projects.pf_delete_gate(uuid, uuid),
  projects.pf_save_settings(uuid, jsonb), projects.pf_seed_defaults(uuid) from public, anon;
grant execute on function projects.pf_overview(uuid), projects.pf_save_item(uuid, jsonb), projects.pf_delete_item(uuid, uuid),
  projects.pf_gate_decide(uuid, uuid, text, text), projects.pf_gate_history(uuid, uuid),
  projects.pf_save_bucket(uuid, uuid, text, numeric), projects.pf_delete_bucket(uuid, uuid),
  projects.pf_save_gate(uuid, uuid, int, text, text), projects.pf_delete_gate(uuid, uuid),
  projects.pf_save_settings(uuid, jsonb), projects.pf_seed_defaults(uuid) to authenticated;

notify pgrst, 'reload schema';
