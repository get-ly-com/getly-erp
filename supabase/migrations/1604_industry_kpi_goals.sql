-- 1604: Your own targets for your industry numbers.
-- The "Numbers that matter" panel (core.industry_kpis, migration 449) shows real values from the company's own data.
-- This lets owners and admins set a target for each tracked number, and shows the value from about a month ago
-- (from the daily explain.kpi_history snapshots) so the team can see if it is moving the right way. Rules only, no AI.
-- Rebuilt from the Nov 26 "industry consensus / peer benchmarks" idea: that needed other companies' data (we have none)
-- and its draft took any tenant id without a membership check. Own targets give the same "how are we doing" answer
-- from the company's own goals.
-- Additive only: one new table and two new functions. Undo: supabase/rollback/1604_industry_kpi_goals_down.sql

create table if not exists core.industry_kpi_goals (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  measure text not null references core.kpi_measures(key) on delete cascade,
  target numeric not null check (target > -1000000000000 and target < 1000000000000),
  set_by uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, measure)
);

-- Read and written only through the functions below.
alter table core.industry_kpi_goals enable row level security;
revoke all on core.industry_kpi_goals from public, anon, authenticated;

-- Targets for this company, plus each measure's value from 28 to 45 days ago (latest in that window).
create or replace function core.industry_kpi_goals_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare member_role text;
begin
  perform accounting.require_member(p_tenant);
  select m.role into member_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  return jsonb_build_object(
    'can_edit', member_role in ('owner', 'admin'),
    'goals', coalesce((select jsonb_object_agg(g.measure, g.target)
      from core.industry_kpi_goals g where g.tenant_id = p_tenant), '{}'::jsonb),
    'month_ago', coalesce((select jsonb_object_agg(h.measure, h.value) from (
        select distinct on (k.measure) k.measure, k.value
        from explain.kpi_history k
        where k.tenant_id = p_tenant and k.day between current_date - 45 and current_date - 28
        order by k.measure, k.day desc) h), '{}'::jsonb));
end;
$$;

-- Set or clear (null) the target for one measure. Owners and admins only.
create or replace function core.set_industry_kpi_goal(p_tenant uuid, p_measure text, p_target numeric)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare changed int;
begin
  perform accounting.require_manager(p_tenant);
  if p_measure is null or not exists (select 1 from core.kpi_measures m where m.key = p_measure) then
    raise exception 'Choose a number to set a target for';
  end if;
  if p_target is null then
    delete from core.industry_kpi_goals g where g.tenant_id = p_tenant and g.measure = p_measure;
    get diagnostics changed = row_count;
    return jsonb_build_object('cleared', changed);
  end if;
  if p_target <= -1000000000000 or p_target >= 1000000000000 then
    raise exception 'Enter a smaller target';
  end if;
  insert into core.industry_kpi_goals (tenant_id, measure, target, set_by)
    values (p_tenant, p_measure, round(p_target, 4), auth.uid())
  on conflict (tenant_id, measure) do update
    set target = excluded.target, set_by = excluded.set_by, updated_at = now();
  return jsonb_build_object('saved', 1);
end;
$$;

revoke all on function core.industry_kpi_goals_list(uuid), core.set_industry_kpi_goal(uuid, text, numeric) from public, anon;
grant execute on function core.industry_kpi_goals_list(uuid), core.set_industry_kpi_goal(uuid, text, numeric) to authenticated;

notify pgrst, 'reload schema';
