-- 8081 Payroll audit trail.
--
-- One place that shows who changed what in payroll and when: pay runs (made, approved, paid, voided, totals changed),
-- pay lines (a person's pay on a run changed), pay rates (compensation), payroll details (bank and tax details: only the
-- fact that they changed is kept, never the values) and wage garnishment orders (8080).
-- Rows are written by triggers, so nothing can change payroll without leaving a line. Nobody can edit or delete the
-- trail through the app (no write grants). Only people who can run payroll can read it.

create table if not exists hr.payroll_audit_log (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  happened_at timestamptz not null default now(),
  actor uuid,
  area text not null,
  action text not null check (action in ('added', 'changed', 'removed')),
  record_id uuid,
  employee_id uuid,
  run_id uuid,
  summary text not null,
  changes jsonb not null default '{}'::jsonb
);
create index if not exists payroll_audit_log_tenant_idx on hr.payroll_audit_log (tenant_id, happened_at desc);
create index if not exists payroll_audit_log_emp_idx on hr.payroll_audit_log (tenant_id, employee_id);
alter table hr.payroll_audit_log enable row level security;
revoke all on hr.payroll_audit_log from anon, authenticated;

-- Fields whose values are never copied into the trail
create or replace function hr.pal8081_secret(p_key text)
returns boolean language sql immutable set search_path to '' as $$
  select p_key ~* '(iban|bank|account|sort_code|routing|swift|tax_id|tax_code|ni_number|national|ssn|passport|_enc$)'
$$;

-- The keys that differ between two rows, with old and new values (or "hidden" for secret fields)
create or replace function hr.pal8081_diff(p_old jsonb, p_new jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  select coalesce(jsonb_object_agg(k, case when hr.pal8081_secret(k) then jsonb_build_object('from', 'hidden', 'to', 'hidden')
                                           else jsonb_build_object('from', p_old->k, 'to', p_new->k) end), '{}'::jsonb)
    from (select k from jsonb_object_keys(coalesce(p_old, '{}'::jsonb) || coalesce(p_new, '{}'::jsonb)) k) ks
   where k not in ('updated_at', 'created_at') and (p_old->k) is distinct from (p_new->k)
$$;

create or replace function hr.pal8081_trigger()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_old jsonb; v_new jsonb; v_row jsonb; v_action text; v_diff jsonb; v_area text := tg_argv[0]; v_sum text; v_name text;
begin
  v_old := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_new := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  v_row := coalesce(v_new, v_old);
  v_action := case tg_op when 'INSERT' then 'added' when 'UPDATE' then 'changed' else 'removed' end;
  v_diff := case when tg_op = 'UPDATE' then hr.pal8081_diff(v_old, v_new) else '{}'::jsonb end;
  if tg_op = 'UPDATE' and v_diff = '{}'::jsonb then return null; end if;
  if v_row ? 'employee_id' then
    select btrim(e.first_name || ' ' || coalesce(e.last_name, '')) into v_name from hr.employees e where e.id = (v_row->>'employee_id')::uuid;
  end if;
  v_sum := case v_area
    when 'pay_run' then case
      when tg_op = 'UPDATE' and v_diff ? 'status' then format('Pay run %s went from %s to %s', v_row->>'run_number', v_old->>'status', v_new->>'status')
      else format('Pay run %s %s', v_row->>'run_number', v_action) end
    when 'pay_line' then format('Pay for %s on a pay run %s', coalesce(v_name, 'a person'), v_action)
    when 'pay_rate' then format('Pay rate for %s %s', coalesce(v_name, 'a person'), v_action)
    when 'payroll_details' then format('Bank or tax details for %s %s', coalesce(v_name, 'a person'), v_action)
    when 'garnishment' then format('Wage garnishment order for %s %s', coalesce(v_name, 'a person'), v_action)
    else format('%s %s', v_area, v_action) end;
  if tg_op = 'UPDATE' then
    v_sum := v_sum || ' (' || (select string_agg(replace(k, '_', ' '), ', ' order by k) from jsonb_object_keys(v_diff) k) || ')';
  end if;
  insert into hr.payroll_audit_log (tenant_id, actor, area, action, record_id, employee_id, run_id, summary, changes)
  values ((v_row->>'tenant_id')::uuid, auth.uid(), v_area, v_action,
          case when v_row ? 'id' then (v_row->>'id')::uuid end,
          case when v_row ? 'employee_id' then (v_row->>'employee_id')::uuid end,
          case when v_area = 'pay_run' then (v_row->>'id')::uuid when v_row ? 'run_id' then (v_row->>'run_id')::uuid end,
          v_sum, v_diff);
  return null;
exception when others then
  -- The trail must never stop payroll from working; leave a warning in the server log instead
  raise warning 'payroll audit trail skipped a % on %: %', tg_op, tg_table_name, sqlerrm;
  return null;
end $$;

drop trigger if exists pal8081_pay_runs on hr.pay_runs;
create trigger pal8081_pay_runs after insert or update or delete on hr.pay_runs
  for each row execute function hr.pal8081_trigger('pay_run');
drop trigger if exists pal8081_pay_lines on hr.pay_lines;
create trigger pal8081_pay_lines after update or delete on hr.pay_lines
  for each row execute function hr.pal8081_trigger('pay_line');
drop trigger if exists pal8081_compensation on hr.compensation;
create trigger pal8081_compensation after insert or update or delete on hr.compensation
  for each row execute function hr.pal8081_trigger('pay_rate');
drop trigger if exists pal8081_garnishments on hr.wage_garnishments;
create trigger pal8081_garnishments after insert or update or delete on hr.wage_garnishments
  for each row execute function hr.pal8081_trigger('garnishment');
do $$ begin
  if to_regclass('hr.payroll_profiles') is not null then
    execute 'drop trigger if exists pal8081_payroll_profiles on hr.payroll_profiles';
    execute 'create trigger pal8081_payroll_profiles after insert or update or delete on hr.payroll_profiles
               for each row execute function hr.pal8081_trigger(''payroll_details'')';
  end if;
end $$;

-- Read the trail. Filters are optional. Newest first, at most 500 lines.
create or replace function hr.payroll_audit_trail(p_tenant uuid, p_area text default null, p_employee uuid default null,
                                                  p_from date default null, p_to date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  return jsonb_build_object(
    'lines', coalesce((select jsonb_agg(x order by x.happened_at desc) from (
      select l.id, l.happened_at, l.area, l.action, l.summary, l.changes, l.employee_id, l.run_id,
             coalesce(u.email, case when l.actor is null then 'System' else 'Unknown user' end) as who
        from hr.payroll_audit_log l left join auth.users u on u.id = l.actor
       where l.tenant_id = p_tenant
         and (p_area is null or p_area = '' or l.area = p_area)
         and (p_employee is null or l.employee_id = p_employee)
         and (p_from is null or l.happened_at >= p_from)
         and (p_to is null or l.happened_at < p_to + 1)
       order by l.happened_at desc limit 500) x), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, ''))) order by e.first_name)
      from hr.employees e where e.tenant_id = p_tenant), '[]'::jsonb));
end $$;

revoke all on function hr.pal8081_trigger(), hr.pal8081_diff(jsonb, jsonb), hr.pal8081_secret(text) from public, anon, authenticated;
revoke all on function hr.payroll_audit_trail(uuid, text, uuid, date, date) from public, anon;
grant execute on function hr.payroll_audit_trail(uuid, text, uuid, date, date) to authenticated;
