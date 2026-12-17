-- 6362: Retention risk scoring (hr-service /retention-risk). Deterministic rules only, no AI/ML.
-- Chosen as 6362 against this branch's file history (highest here was 6357_tax_authority_framework.sql);
-- the live database has moved well past this range under other wave-6 branches (up to 6790 at the time
-- this was picked), so a renumber at merge is expected — check for a collision there.
--
-- Reuses what already exists, adds only storage for saved runs and one owner/admin read:
--   tenure              hr.employees.start_date (023)
--   rating trend        hr.appraisals.manager_rating (721), last two completed cycles
--   pay vs band         hr.compensation (023) + comp.positions / comp.grades / comp.bands (081),
--                        same cross-schema read hr.pay_equity_source (6290) already does
--   time since a move   hr.mobility_moves.effective_date (mobility/marketplace), any kind; mirrors the
--                        3-year "no internal move" mark hr.mobility_overview already uses
--   manager/HR flag     no dedicated flight-risk flag exists yet, so an open, self-raised hr.cases
--                        grievance (speak-up/case register) stands in as the closest proxy
-- hr.retention_risk_source returns these to owners and admins only (42501 for anyone else): an
-- individual risk score is sensitive HR data, same restriction as pay equity. Aggregate counts only
-- (how many high/medium/low, no names) were considered for viewer/accountant but left out for now to
-- keep this simple and match pay-equity's all-or-nothing split; see the hr-service route comment.
-- Tenant-scoped, RLS through public.tenant_members. Additive only.
-- Undo: drop function hr.retention_risk_source(uuid); drop table hr.retention_risk_runs;

create table if not exists hr.retention_risk_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 120),
  headcount integer not null check (headcount >= 0),
  scored integer not null check (scored >= 0),
  high_count integer not null default 0 check (high_count >= 0),
  medium_count integer not null default 0 check (medium_count >= 0),
  low_count integer not null default 0 check (low_count >= 0),
  average_score numeric(5,1) check (average_score is null or (average_score >= 0 and average_score <= 100)),
  result jsonb not null,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists retention_risk_runs_tenant_idx on hr.retention_risk_runs (tenant_id, created_at desc);

alter table hr.retention_risk_runs enable row level security;

-- Individual scores inside: owners and admins read and write, nobody else
drop policy if exists retention_risk_runs_owner_admin on hr.retention_risk_runs;
create policy retention_risk_runs_owner_admin on hr.retention_risk_runs
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

revoke all on hr.retention_risk_runs from public, anon;
-- Saved runs are records: no update, delete only
grant select, insert, delete on hr.retention_risk_runs to authenticated;

-- Everything the score needs, for owners and admins only. Current staff only (no end date, or it is in the future).
create or replace function hr.retention_risk_source(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_currency text;
begin
  if not exists (select 1 from public.tenant_members
                 where tenant_id = p_tenant and user_id = auth.uid() and role in ('owner', 'admin')) then
    raise exception 'Only owners and admins can see retention risk' using errcode = '42501';
  end if;

  v_currency := accounting.base_currency(p_tenant);

  return jsonb_build_object(
    'currency', v_currency,
    'people', coalesce((
      select jsonb_agg(jsonb_build_object(
        'employee_id', e.id,
        'name', btrim(e.first_name || ' ' || e.last_name),
        'job_title', nullif(btrim(e.job_title), ''),
        'department_id', e.department_id,
        'department', d.name,
        'manager_id', e.manager_id,
        'start_date', e.start_date,
        'grade_id', p.grade_id,
        'pay_type', c.pay_type,
        'annual', case when c.amount is null then null
                       else round(case when c.pay_type = 'hourly' then c.amount * c.hours_per_week * 52 else c.amount end, 2) end,
        'ratings', coalesce((
          select jsonb_agg(jsonb_build_object('rating', a.manager_rating, 'submitted_at', a.manager_submitted_at))
          from (
            select manager_rating, manager_submitted_at from hr.appraisals aa
            where aa.tenant_id = e.tenant_id and aa.employee_id = e.id and aa.status = 'completed' and aa.manager_rating is not null
            order by aa.manager_submitted_at desc nulls last, aa.updated_at desc
            limit 2
          ) a
        ), '[]'::jsonb),
        'last_move_date', mv.last_move_date,
        'open_grievance', exists (
          select 1 from hr.cases cs
          where cs.tenant_id = e.tenant_id and cs.employee_id = e.id
            and cs.case_type = 'grievance' and cs.self_raised = true and cs.status = 'open'
        )
      ) order by e.id)
      from hr.employees e
      left join hr.departments d on d.id = e.department_id
      left join hr.compensation c on c.employee_id = e.id and c.tenant_id = e.tenant_id
      left join comp.positions p on p.employee_id = e.id and p.tenant_id = e.tenant_id
      left join lateral (
        select max(m.effective_date) as last_move_date from hr.mobility_moves m
        where m.tenant_id = e.tenant_id and m.employee_id = e.id
      ) mv on true
      where e.tenant_id = p_tenant
        and (e.end_date is null or e.end_date >= current_date)
    ), '[]'::jsonb),
    'bands', coalesce((
      select jsonb_agg(jsonb_build_object(
        'grade_id', g.id, 'code', g.code, 'name', g.name, 'rank', g.rank,
        'currency', b.currency, 'min', b.min_amount, 'mid', b.mid_amount, 'max', b.max_amount
      ) order by g.rank, g.code, (b.currency = v_currency) desc, b.currency)
      from comp.grades g
      join comp.bands b on b.grade_id = g.id and b.tenant_id = g.tenant_id
      where g.tenant_id = p_tenant
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function hr.retention_risk_source(uuid) from public, anon;
grant execute on function hr.retention_risk_source(uuid) to authenticated;

notify pgrst, 'reload schema';
