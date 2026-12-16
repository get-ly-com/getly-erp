-- 8361 Audit fieldwork checklists and sampling (Audit Management gap).
--
-- The test steps for one audit (an audit on the Audits screen, by id): what to check, how, how many items to test, how
-- many failed, and the result. Starter checklists add the usual steps for common areas so nobody starts from blank.
--
--   sample size   by how many times the control runs in the period (the population) and the risk:
--                   1 or fewer        all of them (1)
--                   2-4               2
--                   5-12  (monthly)   low 2, normal 3, high 5
--                   13-52 (weekly)    low 5, normal 10, high 15
--                   53-365 (daily)    low 20, normal 30, high 40
--                   more              low 25, normal 40, high 60
--                 never more than the population. The owner can override it; the screen shows the rule.
--   result        not_applicable stays as set; any exceptions -> exceptions; tested >= sample with none -> passed;
--                 some tested -> in_progress; else not_started.
--
-- Access through grc.am8360_access (8360). Writes go through the functions only. Rules only, no AI.

create table if not exists grc.am8361_steps (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  audit_id uuid not null,
  area text not null default '',
  step text not null check (length(trim(step)) between 1 and 500),
  method text not null default 'inspect' check (method in ('inspect', 'observe', 'ask', 'recalculate', 'confirm')),
  population int check (population >= 0),
  risk text not null default 'normal' check (risk in ('low', 'normal', 'high')),
  sample_override int check (sample_override >= 0),
  tested int not null default 0 check (tested >= 0),
  exceptions int not null default 0 check (exceptions >= 0),
  not_applicable boolean not null default false,
  note text not null default '',
  tested_by uuid,
  tested_on date,
  sort int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (exceptions <= tested)
);
create index if not exists am8361_steps_audit on grc.am8361_steps (tenant_id, audit_id, sort);

alter table grc.am8361_steps enable row level security;
drop policy if exists am8361_steps_read on grc.am8361_steps;
create policy am8361_steps_read on grc.am8361_steps for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = am8361_steps.tenant_id and m.user_id = auth.uid()));
revoke all on grc.am8361_steps from anon, public;
grant select on grc.am8361_steps to authenticated;

create or replace function grc.am8361_sample(p_population int, p_risk text)
returns int language sql immutable set search_path to '' as $$
  select case
    when p_population is null then null
    when p_population <= 1 then p_population
    else least(p_population, case
      when p_population <= 4 then 2
      when p_population <= 12 then case p_risk when 'low' then 2 when 'high' then 5 else 3 end
      when p_population <= 52 then case p_risk when 'low' then 5 when 'high' then 15 else 10 end
      when p_population <= 365 then case p_risk when 'low' then 20 when 'high' then 40 else 30 end
      else case p_risk when 'low' then 25 when 'high' then 60 else 40 end end) end
$$;

create or replace function grc.am8361_result(p_na boolean, p_sample int, p_tested int, p_exceptions int)
returns text language sql immutable set search_path to '' as $$
  select case when p_na then 'not_applicable'
              when p_exceptions > 0 then 'exceptions'
              when p_tested > 0 and p_tested >= coalesce(p_sample, 1) then 'passed'
              when p_tested > 0 then 'in_progress'
              else 'not_started' end
$$;

-- One row per step with the worked-out sample and result. No access check (callers do it).
create or replace function grc.am8361_rows(p_tenant uuid, p_audit uuid)
returns table (id uuid, area text, step text, method text, population int, risk text, rule_sample int, sample int,
               sample_override int, tested int, exceptions int, not_applicable boolean, result text, note text,
               tested_on date, sort int)
language sql stable security definer set search_path to '' as $$
  select s.id, s.area, s.step, s.method, s.population, s.risk, grc.am8361_sample(s.population, s.risk),
         coalesce(s.sample_override, grc.am8361_sample(s.population, s.risk)), s.sample_override, s.tested, s.exceptions,
         s.not_applicable,
         grc.am8361_result(s.not_applicable, coalesce(s.sample_override, grc.am8361_sample(s.population, s.risk)), s.tested, s.exceptions),
         s.note, s.tested_on, s.sort
    from grc.am8361_steps s where s.tenant_id = p_tenant and s.audit_id = p_audit
$$;

create or replace function grc.am_fieldwork(p_tenant uuid, p_audit uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text; v_out jsonb;
begin
  v_role := grc.am8360_access(p_tenant);
  select jsonb_build_object(
    'audit_id', p_audit, 'can_edit', v_role in ('owner', 'admin', 'manager', 'accountant'),
    'totals', jsonb_build_object('steps', count(*), 'done', count(*) filter (where r.result in ('passed', 'exceptions', 'not_applicable')),
        'passed', count(*) filter (where r.result = 'passed'), 'exceptions', count(*) filter (where r.result = 'exceptions'),
        'items_tested', coalesce(sum(r.tested), 0), 'items_failed', coalesce(sum(r.exceptions), 0)),
    'steps', coalesce(jsonb_agg(to_jsonb(r) order by r.area, r.sort, r.step), '[]'::jsonb))
    into v_out from grc.am8361_rows(p_tenant, p_audit) r;
  return v_out;
end $$;

create or replace function grc.am_step_save(p_tenant uuid, p_id uuid, p_audit uuid, p_area text, p_step text, p_method text,
  p_population int, p_risk text, p_sample_override int, p_tested int, p_exceptions int, p_not_applicable boolean, p_note text)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform grc.am8360_access(p_tenant, true);
  if coalesce(trim(p_step), '') = '' then raise exception 'Say what the step checks'; end if;
  if coalesce(p_exceptions, 0) > coalesce(p_tested, 0) then raise exception 'Failed items cannot be more than items tested'; end if;
  if p_id is null then
    insert into grc.am8361_steps (tenant_id, audit_id, area, step, method, population, risk, sample_override, tested, exceptions,
                                  not_applicable, note, tested_by, tested_on, sort)
    values (p_tenant, p_audit, coalesce(trim(p_area), ''), trim(p_step), coalesce(p_method, 'inspect'), p_population,
            coalesce(p_risk, 'normal'), p_sample_override, coalesce(p_tested, 0), coalesce(p_exceptions, 0),
            coalesce(p_not_applicable, false), coalesce(p_note, ''),
            case when coalesce(p_tested, 0) > 0 then auth.uid() end, case when coalesce(p_tested, 0) > 0 then current_date end,
            coalesce((select max(s.sort) + 1 from grc.am8361_steps s where s.tenant_id = p_tenant and s.audit_id = p_audit), 0))
    returning id into v_id;
  else
    update grc.am8361_steps s set area = coalesce(trim(p_area), ''), step = trim(p_step), method = coalesce(p_method, 'inspect'),
           population = p_population, risk = coalesce(p_risk, 'normal'), sample_override = p_sample_override,
           tested = coalesce(p_tested, 0), exceptions = coalesce(p_exceptions, 0), not_applicable = coalesce(p_not_applicable, false),
           note = coalesce(p_note, ''),
           tested_by = case when coalesce(p_tested, 0) <> s.tested or coalesce(p_exceptions, 0) <> s.exceptions then auth.uid() else s.tested_by end,
           tested_on = case when coalesce(p_tested, 0) <> s.tested or coalesce(p_exceptions, 0) <> s.exceptions then current_date else s.tested_on end,
           updated_at = now()
     where s.id = p_id and s.tenant_id = p_tenant returning s.id into v_id;
    if v_id is null then raise exception 'Not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function grc.am_step_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.am8360_access(p_tenant, true);
  delete from grc.am8361_steps where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
end $$;

-- Adds the usual steps for a common area. Returns how many were added (steps already there by the same text are skipped).
create or replace function grc.am_fieldwork_starter(p_tenant uuid, p_audit uuid, p_area text)
returns int language plpgsql security definer set search_path to '' as $$
declare v_steps text[]; v_label text; v_n int;
begin
  perform grc.am8360_access(p_tenant, true);
  case p_area
    when 'purchasing' then v_label := 'Buying and paying suppliers'; v_steps := array[
      'Each purchase order over the limit was approved by the right person before ordering',
      'Each supplier bill matches its order and goods received note',
      'New suppliers and bank detail changes were checked by a second person',
      'Payments went out only against approved bills'];
    when 'sales' then v_label := 'Selling and getting paid'; v_steps := array[
      'Each invoice matches a signed order or delivery',
      'Credit notes and discounts were approved',
      'Customer credit limits were set and kept to',
      'Money received was matched to the right invoice'];
    when 'payroll' then v_label := 'Payroll'; v_steps := array[
      'Every person paid is a real, current employee',
      'Pay rate changes were approved in writing',
      'Leavers were removed from payroll on time',
      'Payroll totals were checked before payment'];
    when 'cash' then v_label := 'Cash and bank'; v_steps := array[
      'Bank accounts were reconciled every month and signed off',
      'Petty cash was counted and matched the book',
      'Bank signers and online banking users are still right'];
    when 'stock' then v_label := 'Stock'; v_steps := array[
      'Stock counts were done and differences explained',
      'Stock write-offs were approved',
      'Goods in and out were recorded on the same day'];
    when 'access' then v_label := 'System access'; v_steps := array[
      'Leavers lost system access within one working day',
      'User access was reviewed at least every quarter',
      'Admin rights are held only by people who need them'];
    else raise exception 'Unknown starter checklist';
  end case;
  insert into grc.am8361_steps (tenant_id, audit_id, area, step, sort)
  select p_tenant, p_audit, v_label, s.t,
         coalesce((select max(x.sort) from grc.am8361_steps x where x.tenant_id = p_tenant and x.audit_id = p_audit), -1) + s.n::int
    from unnest(v_steps) with ordinality s(t, n)
   where not exists (select 1 from grc.am8361_steps x where x.tenant_id = p_tenant and x.audit_id = p_audit and x.step = s.t);
  get diagnostics v_n = row_count;
  return v_n;
end $$;

revoke all on function grc.am8361_sample(int, text) from public, anon;
revoke all on function grc.am8361_result(boolean, int, int, int) from public, anon;
revoke all on function grc.am8361_rows(uuid, uuid) from public, anon;
revoke all on function grc.am_fieldwork(uuid, uuid) from public, anon;
revoke all on function grc.am_step_save(uuid, uuid, uuid, text, text, text, int, text, int, int, int, boolean, text) from public, anon;
revoke all on function grc.am_step_delete(uuid, uuid) from public, anon;
revoke all on function grc.am_fieldwork_starter(uuid, uuid, text) from public, anon;
grant execute on function grc.am8361_sample(int, text) to authenticated;
grant execute on function grc.am8361_result(boolean, int, int, int) to authenticated;
grant execute on function grc.am_fieldwork(uuid, uuid) to authenticated;
grant execute on function grc.am_step_save(uuid, uuid, uuid, text, text, text, int, text, int, int, int, boolean, text) to authenticated;
grant execute on function grc.am_step_delete(uuid, uuid) to authenticated;
grant execute on function grc.am_fieldwork_starter(uuid, uuid, text) to authenticated;
