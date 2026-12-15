-- 6250: OKRs with alignment, and competency labels for 360 feedback.
-- Objectives sit at company, team (department) or person level for a period, and can align under a parent
-- objective. Each has key results that move from a start value toward a target, up or down, with check-ins that
-- keep the history of values and confidence (1-10). Progress, roll-up and status are worked out by hr-service.
-- 360 feedback itself already exists (922b: hr.feedback_rounds, hr.feedback_raters, hr.feedback_results). This only
-- adds a label per rating question so the report can score by competency. Raw 360 answers stay readable by the rater
-- alone (922b policy); nothing here exposes them.
-- Tenant-scoped, with RLS through public.tenant_members. Owners and admins write; every member role can read OKRs.
-- Additive only.
-- Undo: drop function hr.okr_check_in(uuid, uuid, numeric, integer, text);
--       drop trigger okr_objectives_alignment on hr.okr_objectives; drop function hr.okr_objectives_alignment_guard();
--       drop table hr.feedback360_competencies, hr.okr_checkins, hr.okr_key_results, hr.okr_objectives;

create table if not exists hr.okr_objectives (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 1 and 200),
  description text check (char_length(description) <= 2000),
  level text not null default 'company' check (level in ('company', 'team', 'person')),
  department_id uuid references hr.departments(id) on delete set null,
  owner_employee_id uuid references hr.employees(id) on delete set null,
  -- Alignment. Deleting a parent leaves its children as top-level objectives.
  parent_id uuid references hr.okr_objectives(id) on delete set null,
  period_label text check (char_length(period_label) <= 40),
  period_start date not null,
  period_end date not null,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (period_end >= period_start),
  check (parent_id is null or parent_id <> id)
);

create index if not exists okr_objectives_tenant_period_idx on hr.okr_objectives (tenant_id, period_start, period_end);
create index if not exists okr_objectives_parent_idx on hr.okr_objectives (parent_id);
create index if not exists okr_objectives_owner_idx on hr.okr_objectives (owner_employee_id);
create index if not exists okr_objectives_department_idx on hr.okr_objectives (department_id);

create table if not exists hr.okr_key_results (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  objective_id uuid not null references hr.okr_objectives(id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 1 and 200),
  unit text check (char_length(unit) <= 30),
  direction text not null default 'up' check (direction in ('up', 'down')),
  start_value numeric not null default 0,
  target_value numeric not null,
  current_value numeric not null default 0,
  weight numeric not null default 1 check (weight > 0 and weight <= 100),
  confidence integer check (confidence between 1 and 10),
  owner_employee_id uuid references hr.employees(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((direction = 'up' and target_value >= start_value) or (direction = 'down' and target_value <= start_value))
);

create index if not exists okr_key_results_objective_idx on hr.okr_key_results (objective_id);
create index if not exists okr_key_results_tenant_idx on hr.okr_key_results (tenant_id);

create table if not exists hr.okr_checkins (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  key_result_id uuid not null references hr.okr_key_results(id) on delete cascade,
  value numeric not null,
  confidence integer check (confidence between 1 and 10),
  note text check (char_length(note) <= 1000),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists okr_checkins_key_result_idx on hr.okr_checkins (key_result_id, created_at desc);
create index if not exists okr_checkins_tenant_idx on hr.okr_checkins (tenant_id);

-- Competency label per rating question of a 360 round (922b)
create table if not exists hr.feedback360_competencies (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  round_id uuid not null references hr.feedback_rounds(id) on delete cascade,
  question_id text not null check (question_id ~ '^[A-Za-z0-9_-]{1,40}$'),
  competency text not null check (char_length(btrim(competency)) between 1 and 80),
  created_at timestamptz not null default now(),
  primary key (round_id, question_id)
);

create index if not exists feedback360_competencies_tenant_idx on hr.feedback360_competencies (tenant_id);

-- Parent must be in the same tenant and must not make a loop
create or replace function hr.okr_objectives_alignment_guard()
returns trigger
language plpgsql
set search_path to ''
as $$
declare
  v_cursor uuid := new.parent_id;
  v_tenant uuid;
  v_steps integer := 0;
begin
  if new.parent_id is null then
    return new;
  end if;

  select tenant_id into v_tenant from hr.okr_objectives where id = new.parent_id;
  if v_tenant is null or v_tenant <> new.tenant_id then
    raise exception 'Choose a parent objective from your company' using errcode = 'P0001';
  end if;

  while v_cursor is not null loop
    if v_cursor = new.id then
      raise exception 'That parent would make a loop in the alignment' using errcode = 'P0001';
    end if;
    v_steps := v_steps + 1;
    if v_steps > 1000 then
      raise exception 'The alignment is too deep or has a loop' using errcode = 'P0001';
    end if;
    select parent_id into v_cursor from hr.okr_objectives where id = v_cursor;
  end loop;

  return new;
end;
$$;

drop trigger if exists okr_objectives_alignment on hr.okr_objectives;
create trigger okr_objectives_alignment
  before insert or update of parent_id, tenant_id on hr.okr_objectives
  for each row execute function hr.okr_objectives_alignment_guard();

alter table hr.okr_objectives enable row level security;
alter table hr.okr_key_results enable row level security;
alter table hr.okr_checkins enable row level security;
alter table hr.feedback360_competencies enable row level security;

-- OKRs: every member role reads, owners and admins write
drop policy if exists okr_objectives_read on hr.okr_objectives;
create policy okr_objectives_read on hr.okr_objectives
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists okr_objectives_write on hr.okr_objectives;
create policy okr_objectives_write on hr.okr_objectives
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists okr_key_results_read on hr.okr_key_results;
create policy okr_key_results_read on hr.okr_key_results
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists okr_key_results_write on hr.okr_key_results;
create policy okr_key_results_write on hr.okr_key_results
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists okr_checkins_read on hr.okr_checkins;
create policy okr_checkins_read on hr.okr_checkins
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

-- Check-ins are history: insert only, no update or delete policy
drop policy if exists okr_checkins_insert on hr.okr_checkins;
create policy okr_checkins_insert on hr.okr_checkins
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- Competency labels: read by anyone who can read the round, written by owners and admins
drop policy if exists feedback360_competencies_read on hr.feedback360_competencies;
create policy feedback360_competencies_read on hr.feedback360_competencies
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid())
         and hr.fb_can_read_round(tenant_id, round_id));

drop policy if exists feedback360_competencies_write on hr.feedback360_competencies;
create policy feedback360_competencies_write on hr.feedback360_competencies
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

revoke all on hr.okr_objectives, hr.okr_key_results, hr.okr_checkins, hr.feedback360_competencies from public, anon;
grant select, insert, update, delete on hr.okr_objectives, hr.okr_key_results, hr.feedback360_competencies to authenticated;
grant select, insert on hr.okr_checkins to authenticated;

-- Records a check-in and moves the key result to the new value in one step. Runs as the caller, so the row
-- policies apply (owners and admins only). Raises P0001 with a plain message when not allowed.
create or replace function hr.okr_check_in(
  p_tenant uuid,
  p_key_result uuid,
  p_value numeric,
  p_confidence integer,
  p_note text
)
returns hr.okr_key_results
language plpgsql
set search_path to ''
as $$
declare
  v_row hr.okr_key_results;
begin
  if p_value is null then
    raise exception 'Enter the new value' using errcode = 'P0001';
  end if;
  if p_confidence is not null and (p_confidence < 1 or p_confidence > 10) then
    raise exception 'Confidence goes from 1 to 10' using errcode = 'P0001';
  end if;

  select * into v_row from hr.okr_key_results where id = p_key_result and tenant_id = p_tenant for update;
  if v_row.id is null then
    raise exception 'Key result not found' using errcode = 'P0001';
  end if;

  insert into hr.okr_checkins (tenant_id, key_result_id, value, confidence, note, created_by)
  values (p_tenant, p_key_result, p_value, p_confidence, nullif(btrim(p_note), ''), auth.uid());

  update hr.okr_key_results
  set current_value = p_value,
      confidence = coalesce(p_confidence, confidence),
      updated_at = now()
  where id = p_key_result and tenant_id = p_tenant
  returning * into v_row;

  if v_row.id is null then
    raise exception 'Only owners and admins can check in' using errcode = 'P0001';
  end if;

  return v_row;
end;
$$;

revoke all on function hr.okr_check_in(uuid, uuid, numeric, integer, text) from public, anon;
grant execute on function hr.okr_check_in(uuid, uuid, numeric, integer, text) to authenticated;

notify pgrst, 'reload schema';
