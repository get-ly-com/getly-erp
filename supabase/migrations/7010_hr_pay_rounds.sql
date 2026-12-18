-- 7010 Pay rounds: manager budgets, manager proposals and approval up the chain.
-- Builds on the existing compensation module (comp.cycles, comp.proposals, comp.grades, comp.bands).
-- Adds: a budget per manager per cycle, a per-proposal approval route, and RPCs that let line managers
-- propose rises for their own team inside their budget. Approved rises are saved as dated changes
-- through hr.employment_change_save.

create table if not exists hr.pay_round_budgets (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  cycle_id uuid not null references comp.cycles(id) on delete cascade,
  manager_employee_id uuid not null references hr.employees(id) on delete cascade,
  amount numeric not null check (amount >= 0 and amount < 10000000000),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  unique (cycle_id, manager_employee_id)
);

create table if not exists hr.pay_round_route (
  proposal_id uuid primary key references comp.proposals(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  approver_employee_id uuid references hr.employees(id) on delete set null,
  history jsonb not null default '[]'::jsonb,
  change_id uuid,
  updated_at timestamptz not null default now()
);

create index if not exists pay_round_budgets_tenant_idx on hr.pay_round_budgets (tenant_id, cycle_id);
create index if not exists pay_round_route_approver_idx on hr.pay_round_route (tenant_id, approver_employee_id);

alter table hr.pay_round_budgets enable row level security;
alter table hr.pay_round_route enable row level security;
revoke all on hr.pay_round_budgets, hr.pay_round_route from anon, authenticated;

-- Yearly pay of a proposal row at a given amount
create or replace function hr.pr_annual(p_pay_type text, p_amount numeric, p_hours numeric)
returns numeric language sql immutable set search_path = '' as $$
  select case when lower(coalesce(p_pay_type, '')) = 'hourly'
    then coalesce(p_amount, 0) * coalesce(nullif(p_hours, 0), 40) * 52
    else coalesce(p_amount, 0) end;
$$;

-- True when the caller is the given employee or sits above them in the chain
create or replace function hr.pr_is_me_or_above(p_tenant uuid, p_employee uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from hr.employees e where e.id = p_employee and e.tenant_id = p_tenant
                   and e.user_id = auth.uid() and auth.uid() is not null)
      or comp.in_chain(p_tenant, p_employee);
$$;

-- Raise spent by a manager in a cycle (yearly increase over all their direct proposals)
create or replace function hr.pr_spent(p_cycle uuid, p_manager uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce(sum(hr.pr_annual(p.pay_type, p.new_amount, p.hours_per_week)
                    - hr.pr_annual(p.pay_type, p.current_amount, p.hours_per_week)), 0)
  from comp.proposals p where p.cycle_id = p_cycle and p.manager_employee_id = p_manager
    and p.status <> 'rejected';
$$;

-- List of rounds the caller can work on
create or replace function hr.pay_round_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := hr.my_employee_id(p_tenant); v_hr boolean := hr.is_manager(p_tenant);
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'status', c.status, 'budget_pct', c.budget_pct,
             'effective_date', c.effective_date, 'due_date', c.due_date) order by c.created_at desc)
    from comp.cycles c
    where c.tenant_id = p_tenant and c.status in ('planning', 'approved', 'closed')
      and (v_hr or exists (select 1 from comp.proposals p where p.cycle_id = c.id
                             and (p.manager_employee_id = v_me or hr.pr_is_me_or_above(p_tenant, p.manager_employee_id))))
  ), '[]'::jsonb);
end $$;

-- One round: the caller's budgets, proposals they can see, with band and position in band
create or replace function hr.pay_round_board(p_tenant uuid, p_cycle uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := hr.my_employee_id(p_tenant); v_hr boolean := hr.is_manager(p_tenant); c comp.cycles;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  select * into c from comp.cycles where id = p_cycle and tenant_id = p_tenant;
  if not found then raise exception 'That pay round was not found'; end if;
  return jsonb_build_object(
    'cycle', jsonb_build_object('id', c.id, 'name', c.name, 'status', c.status, 'budget_pct', c.budget_pct,
                                'effective_date', c.effective_date),
    'is_hr', v_hr, 'me', v_me,
    'budgets', coalesce((
      select jsonb_agg(jsonb_build_object('manager_id', b.manager_employee_id,
               'manager', trim(m.first_name || ' ' || coalesce(m.last_name, '')), 'amount', b.amount,
               'spent', hr.pr_spent(p_cycle, b.manager_employee_id)) order by m.first_name)
      from hr.pay_round_budgets b join hr.employees m on m.id = b.manager_employee_id
      where b.cycle_id = p_cycle and (v_hr or hr.pr_is_me_or_above(p_tenant, b.manager_employee_id))), '[]'::jsonb),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'employee', trim(e.first_name || ' ' || coalesce(e.last_name, '')),
               'job_title', e.job_title, 'manager_id', p.manager_employee_id, 'status', p.status,
               'pay_type', p.pay_type, 'current_amount', p.current_amount, 'new_amount', p.new_amount,
               'merit_pct', p.merit_pct, 'comment', p.comment, 'rating', p.rating,
               'grade', g.name, 'band_min', bd.min_amount, 'band_mid', bd.mid_amount, 'band_max', bd.max_amount,
               'position_now', case when bd.max_amount > bd.min_amount then round(100 * (p.current_annual - bd.min_amount) / (bd.max_amount - bd.min_amount)) end,
               'position_new', case when bd.max_amount > bd.min_amount then round(100 * (hr.pr_annual(p.pay_type, p.new_amount, p.hours_per_week) - bd.min_amount) / (bd.max_amount - bd.min_amount)) end,
               'approver_id', r.approver_employee_id,
               'approver', trim(a.first_name || ' ' || coalesce(a.last_name, '')),
               'can_edit', c.status = 'planning' and p.status = 'draft' and (v_hr or p.manager_employee_id = v_me),
               'can_decide', c.status = 'planning' and p.status = 'submitted' and (v_hr or r.approver_employee_id = v_me),
               'history', coalesce(r.history, '[]'::jsonb), 'last_error', p.last_error)
             order by e.first_name)
      from comp.proposals p
      join hr.employees e on e.id = p.employee_id
      left join comp.grades g on g.id = coalesce(p.new_grade_id, p.grade_id)
      left join comp.bands bd on bd.grade_id = g.id
      left join hr.pay_round_route r on r.proposal_id = p.id
      left join hr.employees a on a.id = r.approver_employee_id
      where p.cycle_id = p_cycle
        and (v_hr or p.manager_employee_id = v_me or hr.pr_is_me_or_above(p_tenant, p.manager_employee_id)
             or r.approver_employee_id = v_me)), '[]'::jsonb));
end $$;

-- HR: set budgets for every manager from the round's budget percent (keeps any amount already set)
create or replace function hr.pay_round_budgets_fill(p_tenant uuid, p_cycle uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare c comp.cycles; v_n integer;
begin
  if not hr.is_manager(p_tenant) then raise exception 'Only HR can set pay round budgets' using errcode = '42501'; end if;
  select * into c from comp.cycles where id = p_cycle and tenant_id = p_tenant;
  if not found or c.status <> 'planning' then raise exception 'Start the round before setting budgets'; end if;
  insert into hr.pay_round_budgets (tenant_id, cycle_id, manager_employee_id, amount, updated_by)
    select p_tenant, p_cycle, p.manager_employee_id, round(sum(p.current_annual) * c.budget_pct / 100, 2), auth.uid()
    from comp.proposals p where p.cycle_id = p_cycle and p.manager_employee_id is not null
    group by p.manager_employee_id
  on conflict (cycle_id, manager_employee_id) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- HR: change one manager's budget
create or replace function hr.pay_round_budget_save(p_tenant uuid, p_cycle uuid, p_manager uuid, p_amount numeric)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not hr.is_manager(p_tenant) then raise exception 'Only HR can set pay round budgets' using errcode = '42501'; end if;
  if p_amount is null or p_amount < 0 then raise exception 'Enter a budget of zero or more'; end if;
  if not exists (select 1 from comp.cycles where id = p_cycle and tenant_id = p_tenant and status = 'planning') then
    raise exception 'Budgets can only change while the round is open';
  end if;
  if p_amount < hr.pr_spent(p_cycle, p_manager) then
    raise exception 'This manager has already proposed more than that';
  end if;
  insert into hr.pay_round_budgets (tenant_id, cycle_id, manager_employee_id, amount, updated_by)
    values (p_tenant, p_cycle, p_manager, round(p_amount, 2), auth.uid())
  on conflict (cycle_id, manager_employee_id) do update set amount = excluded.amount, updated_by = auth.uid(), updated_at = now();
end $$;

-- Manager (or HR): propose a rise in percent for one person
create or replace function hr.pay_round_propose(p_tenant uuid, p_proposal uuid, p_pct numeric, p_comment text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare pr comp.proposals; v_me uuid := hr.my_employee_id(p_tenant); v_hr boolean := hr.is_manager(p_tenant);
        v_budget numeric; v_spent numeric;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  select p.* into pr from comp.proposals p join comp.cycles c on c.id = p.cycle_id
    where p.id = p_proposal and p.tenant_id = p_tenant and c.status = 'planning' for update of p;
  if not found then raise exception 'Rises can only be proposed while the round is open'; end if;
  if not v_hr and (v_me is null or pr.manager_employee_id is distinct from v_me) then
    raise exception 'Only this person''s manager can propose their rise' using errcode = '42501';
  end if;
  if pr.status <> 'draft' then raise exception 'This rise has been sent for approval and cannot be changed'; end if;
  if p_pct is null or p_pct < 0 or p_pct > 50 then raise exception 'Enter a rise between 0 and 50 percent'; end if;
  if length(coalesce(p_comment, '')) > 500 then raise exception 'Keep the note under 500 characters'; end if;

  update comp.proposals set merit_pct = round(p_pct, 2), new_amount = round(current_amount * (1 + p_pct / 100), 2),
      comment = nullif(btrim(p_comment), ''), updated_by = auth.uid(), updated_at = now()
    where id = p_proposal;

  select amount into v_budget from hr.pay_round_budgets where cycle_id = pr.cycle_id and manager_employee_id = pr.manager_employee_id;
  v_spent := hr.pr_spent(pr.cycle_id, pr.manager_employee_id);
  if v_budget is null then raise exception 'HR has not set a budget for this team yet'; end if;
  if v_spent > v_budget then
    raise exception 'This goes over the team budget (% of % used)', round(v_spent, 2), round(v_budget, 2);
  end if;
  return jsonb_build_object('spent', v_spent, 'budget', v_budget);
end $$;

-- Next approver above an employee, skipping anyone without a manager
create or replace function hr.pr_next_up(p_tenant uuid, p_employee uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select manager_id from hr.employees where id = p_employee and tenant_id = p_tenant;
$$;

-- Manager: send all of their draft rises for approval
create or replace function hr.pay_round_submit(p_tenant uuid, p_cycle uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_me uuid := hr.my_employee_id(p_tenant); v_n integer := 0; pr record; v_up uuid;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  if v_me is null then raise exception 'Your user is not linked to a person in HR' using errcode = '42501'; end if;
  if not exists (select 1 from comp.cycles where id = p_cycle and tenant_id = p_tenant and status = 'planning') then
    raise exception 'This round is not open';
  end if;
  for pr in select * from comp.proposals where cycle_id = p_cycle and manager_employee_id = v_me and status = 'draft' for update loop
    v_up := hr.pr_next_up(p_tenant, v_me);
    update comp.proposals set status = case when v_up is null then 'approved' else 'submitted' end,
        submitted_by = auth.uid(), submitted_at = now() where id = pr.id;
    insert into hr.pay_round_route (proposal_id, tenant_id, approver_employee_id, history)
      values (pr.id, p_tenant, v_up, jsonb_build_array(jsonb_build_object('at', now(), 'by', v_me, 'step', 'sent')))
    on conflict (proposal_id) do update set approver_employee_id = excluded.approver_employee_id,
        history = hr.pay_round_route.history || excluded.history, updated_at = now();
    v_n := v_n + 1;
  end loop;
  if v_n = 0 then raise exception 'There are no draft rises to send'; end if;
  return v_n;
end $$;

-- Approver (or HR): approve moves the rise one step up; the top of the chain makes it final.
-- Send back returns it to the manager as a draft.
create or replace function hr.pay_round_decide(p_tenant uuid, p_proposal uuid, p_approve boolean, p_note text)
returns text language plpgsql security definer set search_path = '' as $$
declare pr comp.proposals; r hr.pay_round_route; v_me uuid := hr.my_employee_id(p_tenant);
        v_hr boolean := hr.is_manager(p_tenant); v_up uuid; v_status text;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  select p.* into pr from comp.proposals p join comp.cycles c on c.id = p.cycle_id
    where p.id = p_proposal and p.tenant_id = p_tenant and c.status = 'planning' and p.status = 'submitted' for update of p;
  if not found then raise exception 'This rise is not waiting for approval'; end if;
  select * into r from hr.pay_round_route where proposal_id = p_proposal for update;
  if not v_hr and (v_me is null or r.approver_employee_id is distinct from v_me) then
    raise exception 'This rise is waiting for someone else' using errcode = '42501';
  end if;
  if not coalesce(p_approve, false) and nullif(btrim(p_note), '') is null then
    raise exception 'Say why you are sending it back';
  end if;

  if coalesce(p_approve, false) then
    -- HR approving skips the rest of the chain
    v_up := case when v_hr and (v_me is null or r.approver_employee_id is distinct from v_me) then null
                 else hr.pr_next_up(p_tenant, r.approver_employee_id) end;
    v_status := case when v_up is null then 'approved' else 'submitted' end;
  else
    v_up := null; v_status := 'draft';
  end if;

  update comp.proposals set status = v_status, updated_by = auth.uid(), updated_at = now() where id = p_proposal;
  update hr.pay_round_route set approver_employee_id = v_up, updated_at = now(),
      history = history || jsonb_build_array(jsonb_build_object('at', now(), 'by', v_me,
        'step', case when p_approve then 'approved' else 'sent_back' end, 'note', left(nullif(btrim(p_note), ''), 300)))
    where proposal_id = p_proposal;
  return v_status;
end $$;

-- HR: save every approved rise as a dated pay change, then close the round
create or replace function hr.pay_round_apply(p_tenant uuid, p_cycle uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c comp.cycles; pr record; v_res jsonb; v_ok integer := 0; v_failed integer := 0;
begin
  if not hr.is_manager(p_tenant) then raise exception 'Only HR can apply a pay round' using errcode = '42501'; end if;
  select * into c from comp.cycles where id = p_cycle and tenant_id = p_tenant for update;
  if not found or c.status <> 'planning' then raise exception 'Only an open round can be applied'; end if;
  if exists (select 1 from comp.proposals where cycle_id = p_cycle and status in ('draft', 'submitted')) then
    raise exception 'Some rises are still waiting. Approve or reject them first.';
  end if;

  for pr in select * from comp.proposals where cycle_id = p_cycle and status = 'approved' loop
    begin
      if pr.new_amount is distinct from pr.current_amount then
        v_res := hr.employment_change_save(p_tenant, pr.employee_id, jsonb_build_object(
          'effective_from', c.effective_date, 'reason', 'pay_change', 'pay_amount', pr.new_amount,
          'pay_type', case when lower(coalesce(pr.pay_type, '')) = 'hourly' then 'hourly' else 'salary' end,
          'note', left(c.name || coalesce(': ' || pr.comment, ''), 500)));
        update hr.pay_round_route set change_id = (v_res->>'id')::uuid, updated_at = now() where proposal_id = pr.id;
      end if;
      update comp.proposals set status = 'applied', applied_at = now(), last_error = null where id = pr.id;
      v_ok := v_ok + 1;
    exception when others then
      update comp.proposals set last_error = left(sqlerrm, 300) where id = pr.id;
      v_failed := v_failed + 1;
    end;
  end loop;

  update comp.cycles set status = case when v_failed = 0 then 'closed' else 'approved' end,
      approved_by = auth.uid(), approved_at = now() where id = p_cycle;
  return jsonb_build_object('applied', v_ok, 'failed', v_failed);
end $$;

-- HR: reject one rise outright (it is left out of the round)
create or replace function hr.pay_round_reject(p_tenant uuid, p_proposal uuid, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not hr.is_manager(p_tenant) then raise exception 'Only HR can leave a rise out' using errcode = '42501'; end if;
  update comp.proposals p set status = 'rejected', comment = coalesce(nullif(btrim(p_note), ''), p.comment), updated_at = now()
    from comp.cycles c where c.id = p.cycle_id and c.status = 'planning' and p.id = p_proposal and p.tenant_id = p_tenant
      and p.status in ('draft', 'submitted', 'approved');
  if not found then raise exception 'This rise cannot be left out now'; end if;
end $$;

revoke all on function hr.pr_annual(text, numeric, numeric), hr.pr_is_me_or_above(uuid, uuid), hr.pr_spent(uuid, uuid),
  hr.pr_next_up(uuid, uuid) from public, anon, authenticated;
revoke all on function hr.pay_round_list(uuid), hr.pay_round_board(uuid, uuid), hr.pay_round_budgets_fill(uuid, uuid),
  hr.pay_round_budget_save(uuid, uuid, uuid, numeric), hr.pay_round_propose(uuid, uuid, numeric, text),
  hr.pay_round_submit(uuid, uuid), hr.pay_round_decide(uuid, uuid, boolean, text), hr.pay_round_apply(uuid, uuid),
  hr.pay_round_reject(uuid, uuid, text) from public, anon;
grant execute on function hr.pay_round_list(uuid), hr.pay_round_board(uuid, uuid), hr.pay_round_budgets_fill(uuid, uuid),
  hr.pay_round_budget_save(uuid, uuid, uuid, numeric), hr.pay_round_propose(uuid, uuid, numeric, text),
  hr.pay_round_submit(uuid, uuid), hr.pay_round_decide(uuid, uuid, boolean, text), hr.pay_round_apply(uuid, uuid),
  hr.pay_round_reject(uuid, uuid, text) to authenticated;
