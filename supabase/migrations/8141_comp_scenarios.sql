-- 8141 Pay scenarios ("what if we...").
--
-- Model a pay change before running a review cycle: a general raise %, a different % for chosen departments, lifting
-- everyone below their band minimum up to it, and stopping raises at the band maximum. The result shows the new payroll,
-- the extra cost per year and per month, the cost by department, and who changes most. Scenarios can be saved and
-- compared. Nothing is applied to anyone's pay: to make it real, run a review cycle (082) with the chosen budget.
--
-- Rules, in this order, per current employee (annual pay from comp.people):
--   1. new = annual x (1 + pct / 100), where pct is the department's own % if set, else the general %
--   2. if lift_to_min and the band minimum is above new, new = band minimum
--   3. if cap_at_max and new is above the band maximum, new = max(annual, band maximum) (nobody is cut)
-- Access: reading needs payroll access (comp.require_payroll); saving and deleting need HR (comp.require_hr).

create table if not exists comp.scenarios (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  name        text not null check (length(btrim(name)) between 1 and 120),
  raise_pct   numeric(6,2) not null default 0 check (raise_pct between -50 and 100),
  dept_pct    jsonb not null default '{}'::jsonb check (jsonb_typeof(dept_pct) = 'object'),
  lift_to_min boolean not null default false,
  cap_at_max  boolean not null default false,
  note        text check (note is null or length(note) <= 500),
  created_by  uuid references auth.users(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists ix_comp_scenarios_tenant on comp.scenarios (tenant_id, created_at desc);
alter table comp.scenarios enable row level security;
revoke all on comp.scenarios from public, anon, authenticated;
drop policy if exists comp_scenarios_member_read on comp.scenarios;
create policy comp_scenarios_member_read on comp.scenarios for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = scenarios.tenant_id and m.user_id = auth.uid()));
-- No direct table grant: the screen goes through the functions below, which check payroll access.

-- The model. No role check: callers check.
create or replace function comp.sc8141_compute(p_tenant uuid, p_raise numeric, p_dept jsonb, p_lift boolean, p_cap boolean)
returns jsonb language sql stable security definer set search_path to '' as $$
  with r as (
    select x.employee_id, x.name, x.job_title, coalesce(nullif(btrim(x.department), ''), 'No department') dept,
           x.annual, x.band_min, x.band_max,
           coalesce((p_dept->>coalesce(nullif(btrim(x.department), ''), 'No department'))::numeric, p_raise, 0) pct
      from comp.people(p_tenant) x
     where (x.end_date is null or x.end_date >= current_date) and coalesce(x.annual, 0) > 0),
  a as (select r.*, round(r.annual * (1 + r.pct / 100), 2) step1 from r),
  b as (select a.*, case when p_lift and a.band_min is not null and a.band_min > a.step1 then a.band_min else a.step1 end step2 from a),
  c as (select b.*, case when p_cap and b.band_max is not null and b.step2 > b.band_max then greatest(b.annual, b.band_max) else b.step2 end new_pay,
               (p_lift and b.band_min is not null and b.band_min > b.step1) lifted,
               (p_cap and b.band_max is not null and b.step2 > b.band_max) capped
          from b)
  select jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'people', count(*), 'current', coalesce(round(sum(annual), 2), 0), 'new', coalesce(round(sum(new_pay), 2), 0),
    'extra', coalesce(round(sum(new_pay - annual), 2), 0), 'extra_month', coalesce(round(sum(new_pay - annual) / 12, 2), 0),
    'extra_pct', round(100 * sum(new_pay - annual) / nullif(sum(annual), 0), 2),
    'lifted', count(*) filter (where lifted), 'capped', count(*) filter (where capped),
    'departments', coalesce((select jsonb_agg(jsonb_build_object('name', d.dept, 'people', d.n, 'current', d.cur, 'new', d.nw,
                     'extra', d.nw - d.cur, 'pct', d.pct) order by d.nw - d.cur desc)
                   from (select dept, count(*) n, round(sum(annual), 2) cur, round(sum(new_pay), 2) nw, max(pct) pct
                           from c group by dept) d), '[]'::jsonb),
    'top', coalesce((select jsonb_agg(t.j) from (
              select jsonb_build_object('employee_id', employee_id, 'name', name, 'job_title', job_title, 'department', dept,
                     'current', annual, 'new', new_pay, 'change', new_pay - annual,
                     'why', concat_ws('; ', pct || '% raise', case when lifted then 'lifted to band minimum' end,
                                      case when capped then 'stopped at band maximum' end)) j
                from c order by new_pay - annual desc, name limit 15) t), '[]'::jsonb))
    from c
$$;

create or replace function comp.sc8141_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform comp.require_payroll(p_tenant);
  return jsonb_build_object(
    'departments', coalesce((select jsonb_agg(distinct coalesce(nullif(btrim(x.department), ''), 'No department'))
                               from comp.people(p_tenant) x where x.end_date is null or x.end_date >= current_date), '[]'::jsonb),
    'scenarios', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'raise_pct', s.raise_pct,
                    'dept_pct', s.dept_pct, 'lift_to_min', s.lift_to_min, 'cap_at_max', s.cap_at_max, 'note', s.note,
                    'updated_at', s.updated_at,
                    'result', comp.sc8141_compute(p_tenant, s.raise_pct, s.dept_pct, s.lift_to_min, s.cap_at_max))
                    order by s.updated_at desc)
                   from (select * from comp.scenarios where tenant_id = p_tenant order by updated_at desc limit 20) s), '[]'::jsonb));
end $$;

-- Try a scenario without saving it
create or replace function comp.sc8141_preview(p_tenant uuid, p_raise numeric, p_dept jsonb, p_lift boolean, p_cap boolean)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform comp.require_payroll(p_tenant);
  if p_raise is null or p_raise < -50 or p_raise > 100 then raise exception 'The raise must be between -50%% and 100%%'; end if;
  if p_dept is not null and jsonb_typeof(p_dept) <> 'object' then raise exception 'Department raises are not valid'; end if;
  return comp.sc8141_compute(p_tenant, p_raise, coalesce(p_dept, '{}'::jsonb), coalesce(p_lift, false), coalesce(p_cap, false));
end $$;

create or replace function comp.sc8141_save(p_tenant uuid, p_id uuid, p_name text, p_raise numeric, p_dept jsonb,
                                            p_lift boolean, p_cap boolean, p_note text)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid := p_id; k text; v jsonb; v_clean jsonb := '{}'::jsonb;
begin
  perform comp.require_hr(p_tenant);
  if nullif(btrim(p_name), '') is null then raise exception 'Give the scenario a name'; end if;
  if p_raise is null or p_raise < -50 or p_raise > 100 then raise exception 'The raise must be between -50%% and 100%%'; end if;
  if p_dept is not null and jsonb_typeof(p_dept) = 'object' then
    for k, v in select * from jsonb_each(p_dept) loop
      if jsonb_typeof(v) <> 'number' or (v::text)::numeric < -50 or (v::text)::numeric > 100 then
        raise exception 'The raise for % must be between -50%% and 100%%', k;
      end if;
      v_clean := v_clean || jsonb_build_object(left(k, 120), v);
    end loop;
  end if;
  if v_id is null then
    if (select count(*) from comp.scenarios where tenant_id = p_tenant) >= 50 then
      raise exception 'You have 50 saved scenarios. Delete one first.';
    end if;
    insert into comp.scenarios (tenant_id, name, raise_pct, dept_pct, lift_to_min, cap_at_max, note, created_by)
    values (p_tenant, btrim(p_name), round(p_raise, 2), v_clean, coalesce(p_lift, false), coalesce(p_cap, false),
            nullif(btrim(left(p_note, 500)), ''), auth.uid())
    returning id into v_id;
  else
    update comp.scenarios set name = btrim(p_name), raise_pct = round(p_raise, 2), dept_pct = v_clean,
           lift_to_min = coalesce(p_lift, false), cap_at_max = coalesce(p_cap, false),
           note = nullif(btrim(left(p_note, 500)), ''), updated_at = now()
     where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Scenario not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function comp.sc8141_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform comp.require_hr(p_tenant);
  delete from comp.scenarios where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Scenario not found'; end if;
end $$;

revoke all on function comp.sc8141_compute(uuid, numeric, jsonb, boolean, boolean) from public, anon, authenticated;
revoke all on function comp.sc8141_list(uuid), comp.sc8141_preview(uuid, numeric, jsonb, boolean, boolean),
  comp.sc8141_save(uuid, uuid, text, numeric, jsonb, boolean, boolean, text), comp.sc8141_delete(uuid, uuid) from public, anon;
grant execute on function comp.sc8141_list(uuid), comp.sc8141_preview(uuid, numeric, jsonb, boolean, boolean),
  comp.sc8141_save(uuid, uuid, text, numeric, jsonb, boolean, boolean, text), comp.sc8141_delete(uuid, uuid) to authenticated;
