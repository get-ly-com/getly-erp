-- 8080 Wage garnishments.
--
-- A court order, child support order, tax levy or student loan order tells the company to hold back part of a person's pay
-- and send it to someone else. This keeps the orders, works out what to hold back from a pay run, and keeps a record of
-- what was held back so the remaining balance is always known.
-- Rules (no AI):
--   * fixed orders hold back the fixed amount; percent orders hold back that % of the person's take-home pay on the run
--   * never more than the balance still owed (when the order has a total)
--   * never take take-home pay below the order's protected amount (the minimum the person must keep)
--   * several orders on one person are taken in priority order (1 first); each later order sees the take-home left after the earlier ones
-- Every line of the preview says why it is that amount. Recording does not change payslips: it is the list payroll pays out
-- to the order holders, and the balance tracker. Only people who can run payroll see or change anything.

create table if not exists hr.wage_garnishments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  kind text not null default 'court_order' check (kind in ('court_order', 'child_support', 'tax_levy', 'student_loan', 'other')),
  reference text check (length(reference) <= 100),
  payee text not null check (length(payee) between 1 and 200),
  method text not null default 'fixed' check (method in ('fixed', 'percent')),
  amount numeric(14,2) not null default 0 check (amount >= 0 and amount < 1e10),
  percent numeric(5,2) not null default 0 check (percent >= 0 and percent <= 100),
  protected_net numeric(14,2) not null default 0 check (protected_net >= 0 and protected_net < 1e10),
  total_owed numeric(14,2) check (total_owed is null or (total_owed > 0 and total_owed < 1e12)),
  priority int not null default 1 check (priority between 1 and 99),
  start_date date not null default current_date,
  end_date date,
  status text not null default 'active' check (status in ('active', 'paused', 'done', 'cancelled')),
  notes text check (length(notes) <= 2000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (end_date is null or end_date >= start_date),
  check ((method = 'fixed' and amount > 0) or (method = 'percent' and percent > 0))
);
create index if not exists wage_garnishments_tenant_idx on hr.wage_garnishments (tenant_id, employee_id);

create table if not exists hr.wage_garnishment_holds (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  garnishment_id uuid not null references hr.wage_garnishments(id) on delete cascade,
  run_id uuid not null references hr.pay_runs(id) on delete cascade,
  amount numeric(14,2) not null check (amount > 0),
  reason text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (garnishment_id, run_id)
);
create index if not exists wage_garnishment_holds_tenant_idx on hr.wage_garnishment_holds (tenant_id, run_id);

alter table hr.wage_garnishments enable row level security;
alter table hr.wage_garnishment_holds enable row level security;
revoke all on hr.wage_garnishments, hr.wage_garnishment_holds from anon, authenticated;
-- Read through RLS only for payroll people in the same company; all writes go through the functions below.
drop policy if exists wg_read on hr.wage_garnishments;
create policy wg_read on hr.wage_garnishments for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = wage_garnishments.tenant_id and m.user_id = auth.uid())
         and hr.can_run_payroll(tenant_id));
drop policy if exists wgh_read on hr.wage_garnishment_holds;
create policy wgh_read on hr.wage_garnishment_holds for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = wage_garnishment_holds.tenant_id and m.user_id = auth.uid())
         and hr.can_run_payroll(tenant_id));
grant select on hr.wage_garnishments, hr.wage_garnishment_holds to authenticated;

-- What each active order would hold back on one run. Internal: callers check the role.
create or replace function hr.wg8080_compute(p_tenant uuid, p_run uuid)
returns table (garnishment_id uuid, employee_id uuid, name text, payee text, kind text, take_home numeric,
               amount numeric, already_recorded boolean, why text)
language plpgsql stable security definer set search_path to '' as $$
#variable_conflict use_column
declare r record; v_left numeric; v_emp uuid; v_want numeric; v_bal numeric; v_room numeric; v_take numeric; v_why text;
        v_run hr.pay_runs;
begin
  select * into v_run from hr.pay_runs x where x.id = p_run and x.tenant_id = p_tenant;
  if not found then raise exception 'Pay run not found'; end if;
  v_emp := null;
  for r in
    select g.*, l.net as line_net, btrim(e.first_name || ' ' || coalesce(e.last_name, '')) as nm,
           coalesce((select sum(h.amount) from hr.wage_garnishment_holds h where h.garnishment_id = g.id and h.run_id <> p_run), 0) as held,
           (select h.amount from hr.wage_garnishment_holds h where h.garnishment_id = g.id and h.run_id = p_run) as this_run
      from hr.wage_garnishments g
      join hr.pay_lines l on l.run_id = p_run and l.employee_id = g.employee_id and l.tenant_id = p_tenant
      join hr.employees e on e.id = g.employee_id
     where g.tenant_id = p_tenant and g.status = 'active'
       and g.start_date <= v_run.period_end and (g.end_date is null or g.end_date >= v_run.period_start)
     order by g.employee_id, g.priority, g.created_at
  loop
    if v_emp is distinct from r.employee_id then v_emp := r.employee_id; v_left := coalesce(r.line_net, 0); end if;
    if r.method = 'fixed' then
      v_want := r.amount; v_why := format('Fixed order of %s.', to_char(r.amount, 'FM999,999,990.00'));
    else
      v_want := round(v_left * r.percent / 100, 2);
      v_why := format('%s%% of take-home %s.', r.percent, to_char(v_left, 'FM999,999,990.00'));
    end if;
    v_take := v_want;
    if r.total_owed is not null then
      v_bal := greatest(r.total_owed - r.held, 0);
      if v_take > v_bal then v_take := v_bal; v_why := v_why || format(' Capped at the %s still owed.', to_char(v_bal, 'FM999,999,990.00')); end if;
    end if;
    v_room := greatest(v_left - r.protected_net, 0);
    if v_take > v_room then
      v_take := v_room;
      v_why := v_why || format(' Cut so the person keeps the protected %s.', to_char(r.protected_net, 'FM999,999,990.00'));
    end if;
    v_take := round(greatest(v_take, 0), 2);
    garnishment_id := r.id; employee_id := r.employee_id; name := r.nm; payee := r.payee; kind := r.kind;
    take_home := v_left; amount := v_take; already_recorded := r.this_run is not null; why := v_why;
    return next;
    v_left := v_left - v_take;
  end loop;
end $$;

create or replace function hr.garnishments_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  return jsonb_build_object(
    'orders', coalesce((select jsonb_agg(jsonb_build_object(
        'id', g.id, 'employee_id', g.employee_id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'kind', g.kind, 'reference', g.reference, 'payee', g.payee, 'method', g.method, 'amount', g.amount, 'percent', g.percent,
        'protected_net', g.protected_net, 'total_owed', g.total_owed, 'priority', g.priority, 'start_date', g.start_date,
        'end_date', g.end_date, 'status', g.status, 'notes', g.notes,
        'held', coalesce((select sum(h.amount) from hr.wage_garnishment_holds h where h.garnishment_id = g.id), 0))
        order by g.status, e.first_name, g.priority)
      from hr.wage_garnishments g join hr.employees e on e.id = g.employee_id where g.tenant_id = p_tenant), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, ''))) order by e.first_name)
      from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'run_number', x.run_number, 'period_start', x.period_start, 'status', x.status)
        order by x.period_start desc)
      from (select * from hr.pay_runs r where r.tenant_id = p_tenant and r.status <> 'void' order by r.period_start desc limit 12) x), '[]'::jsonb));
end $$;

create or replace function hr.garnishment_save(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid := nullif(p_data->>'id', '')::uuid; v_emp uuid := nullif(p_data->>'employee_id', '')::uuid;
begin
  perform hr.require_payroll(p_tenant);
  if v_emp is null or not exists (select 1 from hr.employees e where e.id = v_emp and e.tenant_id = p_tenant) then
    raise exception 'Choose a person';
  end if;
  if v_id is null then
    insert into hr.wage_garnishments (tenant_id, employee_id, kind, reference, payee, method, amount, percent, protected_net,
                                      total_owed, priority, start_date, end_date, notes, created_by)
    values (p_tenant, v_emp, coalesce(nullif(p_data->>'kind', ''), 'court_order'), nullif(btrim(p_data->>'reference'), ''),
            btrim(coalesce(p_data->>'payee', '')), coalesce(nullif(p_data->>'method', ''), 'fixed'),
            coalesce(nullif(p_data->>'amount', '')::numeric, 0), coalesce(nullif(p_data->>'percent', '')::numeric, 0),
            coalesce(nullif(p_data->>'protected_net', '')::numeric, 0), nullif(p_data->>'total_owed', '')::numeric,
            coalesce(nullif(p_data->>'priority', '')::int, 1), coalesce(nullif(p_data->>'start_date', '')::date, current_date),
            nullif(p_data->>'end_date', '')::date, nullif(btrim(p_data->>'notes'), ''), auth.uid())
    returning id into v_id;
  else
    update hr.wage_garnishments g set employee_id = v_emp, kind = coalesce(nullif(p_data->>'kind', ''), g.kind),
      reference = nullif(btrim(p_data->>'reference'), ''), payee = btrim(coalesce(p_data->>'payee', '')),
      method = coalesce(nullif(p_data->>'method', ''), g.method), amount = coalesce(nullif(p_data->>'amount', '')::numeric, 0),
      percent = coalesce(nullif(p_data->>'percent', '')::numeric, 0), protected_net = coalesce(nullif(p_data->>'protected_net', '')::numeric, 0),
      total_owed = nullif(p_data->>'total_owed', '')::numeric, priority = coalesce(nullif(p_data->>'priority', '')::int, 1),
      start_date = coalesce(nullif(p_data->>'start_date', '')::date, g.start_date), end_date = nullif(p_data->>'end_date', '')::date,
      notes = nullif(btrim(p_data->>'notes'), ''), updated_at = now()
     where g.id = v_id and g.tenant_id = p_tenant;
    if not found then raise exception 'Order not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function hr.garnishment_set_status(p_tenant uuid, p_id uuid, p_status text)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  if p_status not in ('active', 'paused', 'done', 'cancelled') then raise exception 'Unknown status'; end if;
  update hr.wage_garnishments set status = p_status, updated_at = now() where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Order not found'; end if;
end $$;

create or replace function hr.garnishment_preview(p_tenant uuid, p_run uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  return coalesce((select jsonb_agg(to_jsonb(c)) from hr.wg8080_compute(p_tenant, p_run) c), '[]'::jsonb);
end $$;

-- Record what is held back on an approved or paid run. Lines already recorded for this run are kept as they are.
-- Orders whose balance reaches zero are marked done.
create or replace function hr.garnishment_record(p_tenant uuid, p_run uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_status text; n int; v_total numeric;
begin
  perform hr.require_payroll(p_tenant);
  select status into v_status from hr.pay_runs where id = p_run and tenant_id = p_tenant;
  if not found then raise exception 'Pay run not found'; end if;
  if v_status not in ('approved', 'paid') then raise exception 'Approve the pay run before recording what is held back'; end if;
  with ins as (
    insert into hr.wage_garnishment_holds (tenant_id, garnishment_id, run_id, amount, reason, created_by)
    select p_tenant, c.garnishment_id, p_run, c.amount, c.why, auth.uid()
      from hr.wg8080_compute(p_tenant, p_run) c where c.amount > 0 and not c.already_recorded
    on conflict (garnishment_id, run_id) do nothing
    returning amount)
  select count(*), coalesce(sum(amount), 0) into n, v_total from ins;
  update hr.wage_garnishments g set status = 'done', updated_at = now()
   where g.tenant_id = p_tenant and g.status = 'active' and g.total_owed is not null
     and g.total_owed <= (select coalesce(sum(h.amount), 0) from hr.wage_garnishment_holds h where h.garnishment_id = g.id);
  return jsonb_build_object('recorded', n, 'total', v_total);
end $$;

revoke all on function hr.wg8080_compute(uuid, uuid) from public, anon, authenticated;
revoke all on function hr.garnishments_overview(uuid), hr.garnishment_save(uuid, jsonb), hr.garnishment_set_status(uuid, uuid, text),
  hr.garnishment_preview(uuid, uuid), hr.garnishment_record(uuid, uuid) from public, anon;
grant execute on function hr.garnishments_overview(uuid), hr.garnishment_save(uuid, jsonb), hr.garnishment_set_status(uuid, uuid, text),
  hr.garnishment_preview(uuid, uuid), hr.garnishment_record(uuid, uuid) to authenticated;
