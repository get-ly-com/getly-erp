-- 8071 Budget requests, with zero-based requests.
--
-- Anyone in the company can ask for budget money: an account, a year, an amount, and either one month or spread over the
-- year. Two ways to ask:
--   add to budget   one amount and a reason (the usual "a bit more than last year")
--   zero-based      start from nothing: list every item (what, how many, cost each, why it is needed). The amount is the
--                   sum of the items, never typed, and every item needs a reason.
-- A request is a draft until sent. Owners and admins decide on sent requests; nobody decides their own. Approving adds the
-- money to the latest budget for that year (accounting.budget_lines): into the chosen month, or spread evenly over 12
-- months with any rounding left in December. If the year has no budget yet, "Budget <year>" is created.
-- The department is kept on the request for reference; the money goes to the account line, as on the Budgets page.
-- Rules only, no AI. Undo: supabase/rollback/8071_budget_requests_down.sql

create table if not exists accounting.budget_requests (
  id              uuid primary key default gen_random_uuid(),
  tenant_id       uuid not null references public.tenants(id) on delete cascade,
  title           text not null check (length(trim(title)) between 1 and 160),
  fiscal_year     int not null check (fiscal_year between 2000 and 2100),
  account_id      uuid not null references accounting.accounts(id),
  cost_center_id  uuid references accounting.cost_centers(id) on delete set null,
  method          text not null default 'increment' check (method in ('increment', 'zero_based')),
  month           int check (month is null or month between 1 and 12),
  amount          numeric(14, 2) not null check (amount > 0),
  justification   text check (justification is null or length(justification) <= 2000),
  basis           jsonb not null default '[]'::jsonb check (jsonb_typeof(basis) = 'array'),
  status          text not null default 'draft' check (status in ('draft', 'sent', 'approved', 'declined')),
  requested_by    uuid references auth.users(id) on delete set null,
  created_at      timestamptz not null default now(),
  sent_at         timestamptz,
  decided_by      uuid references auth.users(id) on delete set null,
  decided_at      timestamptz,
  decision_note   text check (decision_note is null or length(decision_note) <= 1000),
  budget_id       uuid references accounting.budgets(id) on delete set null
);
create index if not exists ix_budget_requests_tenant on accounting.budget_requests (tenant_id, status);
alter table accounting.budget_requests enable row level security;
revoke all on accounting.budget_requests from public, anon, authenticated;
grant select on accounting.budget_requests to authenticated;
drop policy if exists budget_requests_read on accounting.budget_requests;
create policy budget_requests_read on accounting.budget_requests for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = (select auth.uid())));

create or replace function accounting.br8071_member(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text;
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())) then
    raise exception 'You are not a member of this company' using errcode = '42501';
  end if;
  r := access.base_role(p_tenant, (select auth.uid()));
  return coalesce(r, 'user');
end $$;

create or replace function accounting.budget_requests_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := accounting.br8071_member(p_tenant); v_me uuid := (select auth.uid()); v_decider boolean;
begin
  v_decider := v_role in ('owner', 'admin');
  return jsonb_build_object('can_decide', v_decider, 'me', v_me,
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'accounts', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'type', type) order by code), '[]'::jsonb)
                   from accounting.accounts where tenant_id = p_tenant and is_active and type in ('revenue', 'expense')),
    'departments', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) order by name), '[]'::jsonb)
                      from accounting.cost_centers where tenant_id = p_tenant and is_active),
    'requests', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'fiscal_year', r.fiscal_year,
                   'account_id', r.account_id, 'account', a.code || ' ' || a.name, 'cost_center_id', r.cost_center_id,
                   'department', c.name, 'method', r.method, 'month', r.month, 'amount', r.amount,
                   'justification', r.justification, 'basis', r.basis, 'status', r.status, 'mine', r.requested_by = v_me,
                   'created_at', r.created_at, 'sent_at', r.sent_at, 'decided_at', r.decided_at, 'decision_note', r.decision_note,
                   'can_decide', v_decider and r.status = 'sent' and r.requested_by is distinct from v_me)
                   order by case r.status when 'sent' then 0 when 'draft' then 1 else 2 end, r.created_at desc), '[]'::jsonb)
                   from accounting.budget_requests r
                   join accounting.accounts a on a.id = r.account_id
                   left join accounting.cost_centers c on c.id = r.cost_center_id
                  where r.tenant_id = p_tenant and (v_decider or v_role = 'accountant' or r.requested_by = v_me or r.status <> 'draft')));
end $$;

-- Create or update a draft; p_send = true sends it for a decision.
create or replace function accounting.budget_request_save(p_tenant uuid, p_data jsonb, p_send boolean default false)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_role text := accounting.br8071_member(p_tenant); v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_method text := coalesce(p_data->>'method', 'increment'); v_basis jsonb := '[]'::jsonb; v_amount numeric; it jsonb;
  v_account uuid := nullif(p_data->>'account_id', '')::uuid; v_cc uuid := nullif(p_data->>'cost_center_id', '')::uuid;
begin
  if v_method not in ('increment', 'zero_based') then raise exception 'Pick how the amount is worked out'; end if;
  if not exists (select 1 from accounting.accounts where id = v_account and tenant_id = p_tenant and type in ('revenue', 'expense')) then
    raise exception 'Pick an income or expense account';
  end if;
  if v_cc is not null and not exists (select 1 from accounting.cost_centers where id = v_cc and tenant_id = p_tenant) then
    raise exception 'Department not found';
  end if;
  if v_method = 'zero_based' then
    if jsonb_typeof(p_data->'basis') <> 'array' or jsonb_array_length(p_data->'basis') = 0 then
      raise exception 'A zero-based request needs at least one item';
    end if;
    if jsonb_array_length(p_data->'basis') > 100 then raise exception 'Keep it to 100 items or fewer'; end if;
    for it in select * from jsonb_array_elements(p_data->'basis') loop
      if length(trim(coalesce(it->>'item', ''))) = 0 then raise exception 'Every item needs a name'; end if;
      if length(trim(coalesce(it->>'why', ''))) = 0 then raise exception 'Say why "%" is needed', it->>'item'; end if;
      if coalesce((it->>'qty')::numeric, 0) <= 0 or coalesce((it->>'unit_cost')::numeric, -1) < 0 then
        raise exception 'Check how many and the cost each for "%"', it->>'item';
      end if;
      v_basis := v_basis || jsonb_build_array(jsonb_build_object('item', left(trim(it->>'item'), 160), 'qty', (it->>'qty')::numeric,
        'unit_cost', round((it->>'unit_cost')::numeric, 2), 'why', left(trim(it->>'why'), 500)));
    end loop;
    select round(sum((x->>'qty')::numeric * (x->>'unit_cost')::numeric), 2) into v_amount from jsonb_array_elements(v_basis) x;
  else
    v_amount := round((p_data->>'amount')::numeric, 2);
    if p_send and length(trim(coalesce(p_data->>'justification', ''))) = 0 then raise exception 'Say why the money is needed'; end if;
  end if;
  if v_amount is null or v_amount <= 0 or v_amount > 1e11 then raise exception 'The amount must be more than zero'; end if;

  if v_id is null then
    insert into accounting.budget_requests (tenant_id, title, fiscal_year, account_id, cost_center_id, method, month, amount,
      justification, basis, status, requested_by, sent_at)
    values (p_tenant, trim(p_data->>'title'), (p_data->>'fiscal_year')::int, v_account, v_cc, v_method,
      nullif(p_data->>'month', '')::int, v_amount, nullif(trim(p_data->>'justification'), ''), v_basis,
      case when p_send then 'sent' else 'draft' end, (select auth.uid()), case when p_send then now() end)
    returning id into v_id;
  else
    update accounting.budget_requests set title = trim(p_data->>'title'), fiscal_year = (p_data->>'fiscal_year')::int,
      account_id = v_account, cost_center_id = v_cc, method = v_method, month = nullif(p_data->>'month', '')::int,
      amount = v_amount, justification = nullif(trim(p_data->>'justification'), ''), basis = v_basis,
      status = case when p_send then 'sent' else 'draft' end, sent_at = case when p_send then now() end
     where id = v_id and tenant_id = p_tenant and requested_by = (select auth.uid()) and status = 'draft';
    if not found then raise exception 'Only your own drafts can be changed'; end if;
  end if;
  return v_id;
end $$;

create or replace function accounting.budget_request_withdraw(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform accounting.br8071_member(p_tenant);
  delete from accounting.budget_requests where id = p_id and tenant_id = p_tenant and requested_by = (select auth.uid())
     and status in ('draft', 'sent');
  if not found then raise exception 'Only your own drafts or undecided requests can be withdrawn'; end if;
end $$;

create or replace function accounting.budget_request_decide(p_tenant uuid, p_id uuid, p_approve boolean, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_role text := accounting.br8071_member(p_tenant); r accounting.budget_requests%rowtype; v_budget uuid;
  v_each numeric; v_last numeric;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only owners and admins can decide on budget requests' using errcode = '42501'; end if;
  select * into r from accounting.budget_requests where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Request not found'; end if;
  if r.status <> 'sent' then raise exception 'This request is not waiting for a decision'; end if;
  if r.requested_by = (select auth.uid()) then raise exception 'You cannot decide on your own request' using errcode = '42501'; end if;
  if not p_approve and length(trim(coalesce(p_note, ''))) = 0 then raise exception 'Say why it is declined'; end if;

  if p_approve then
    select id into v_budget from accounting.budgets where tenant_id = p_tenant and fiscal_year = r.fiscal_year
     order by created_at desc nulls last limit 1;
    if v_budget is null then
      insert into accounting.budgets (tenant_id, name, fiscal_year) values (p_tenant, 'Budget ' || r.fiscal_year, r.fiscal_year)
      on conflict (tenant_id, name, fiscal_year) do update set name = excluded.name
      returning id into v_budget;
    end if;
    if r.month is not null then
      insert into accounting.budget_lines (tenant_id, budget_id, account_id, month, amount)
      values (p_tenant, v_budget, r.account_id, r.month, r.amount)
      on conflict (budget_id, account_id, month) do update set amount = accounting.budget_lines.amount + excluded.amount;
    else
      v_each := trunc(r.amount / 12, 2);
      v_last := r.amount - v_each * 11;
      insert into accounting.budget_lines (tenant_id, budget_id, account_id, month, amount)
      select p_tenant, v_budget, r.account_id, mo, case when mo = 12 then v_last else v_each end from generate_series(1, 12) mo
      on conflict (budget_id, account_id, month) do update set amount = accounting.budget_lines.amount + excluded.amount;
    end if;
  end if;
  update accounting.budget_requests set status = case when p_approve then 'approved' else 'declined' end,
    decided_by = (select auth.uid()), decided_at = now(), decision_note = nullif(left(trim(p_note), 1000), ''), budget_id = v_budget
   where id = p_id;
  return jsonb_build_object('status', case when p_approve then 'approved' else 'declined' end, 'budget_id', v_budget);
end $$;

revoke all on function accounting.br8071_member(uuid) from public, anon, authenticated;
revoke all on function accounting.budget_requests_list(uuid), accounting.budget_request_save(uuid, jsonb, boolean),
  accounting.budget_request_withdraw(uuid, uuid), accounting.budget_request_decide(uuid, uuid, boolean, text) from public, anon;
grant execute on function accounting.budget_requests_list(uuid), accounting.budget_request_save(uuid, jsonb, boolean),
  accounting.budget_request_withdraw(uuid, uuid), accounting.budget_request_decide(uuid, uuid, boolean, text) to authenticated;
