-- 8170 Purchase contracts.
--
-- Agreements with suppliers: who, from when to when, the most you agreed to spend, notice period and whether it
-- renews by itself. Spend against a contract is read from bills (accounting.bills) to that supplier inside the
-- contract dates, in base currency; nothing is entered twice. Rules, each shown as a "Why?" line:
--   * ending soon: the end date is inside the notice period (default 30 days), so there is still time to act;
--   * over the limit: billed spend inside the dates is above the agreed limit;
--   * nearly used: 90% or more of the limit is billed;
--   * ended: past the end date and not renewing.
-- Rules only, no AI. Read: anyone in the company (procure.require_read). Change: owner, admin, accountant, manager.

create table if not exists procure.purchase_contracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  vendor_id uuid not null references accounting.vendors(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 200),
  reference text check (reference is null or length(reference) <= 100),
  start_date date not null,
  end_date date not null,
  value_cap numeric(14, 2) check (value_cap is null or value_cap > 0),
  notice_days int not null default 30 check (notice_days between 0 and 365),
  auto_renews boolean not null default false,
  terms text check (terms is null or length(terms) <= 4000),
  status text not null default 'active' check (status in ('active', 'ended')),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (end_date >= start_date)
);
create index if not exists purchase_contracts_tenant_vendor on procure.purchase_contracts (tenant_id, vendor_id);

alter table procure.purchase_contracts enable row level security;
revoke all on procure.purchase_contracts from public, anon, authenticated;
grant select on procure.purchase_contracts to authenticated;
drop policy if exists purchase_contracts_read on procure.purchase_contracts;
create policy purchase_contracts_read on procure.purchase_contracts for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = purchase_contracts.tenant_id and m.user_id = auth.uid()));

-- Who may change contracts
create or replace function procure.pc8170_require_write(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text := procure.require_read(p_tenant);
begin
  if v_role not in ('owner', 'admin', 'accountant', 'manager') then
    raise exception 'Only an owner, admin, accountant or manager can change purchase contracts';
  end if;
  return v_role;
end $$;

-- Billed spend per contract (base currency), no role check: callers check
create or replace function procure.pc8170_spent(p_tenant uuid)
returns table (contract_id uuid, spent numeric, bills int)
language sql stable security definer set search_path to '' as $$
  select c.id, coalesce(sum(coalesce(b.base_amount, b.amount)), 0), count(b.id)::int
    from procure.purchase_contracts c
    left join accounting.bills b on b.tenant_id = c.tenant_id and b.vendor_id = c.vendor_id
         and b.bill_date between c.start_date and c.end_date
         and coalesce(b.status, '') not in ('void', 'cancelled', 'draft')
   where c.tenant_id = p_tenant
   group by c.id
$$;

create or replace function procure.purchase_contracts_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb; v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
begin
  perform procure.require_read(p_tenant);
  with base as (
    select c.*, v.name vendor, s.spent, s.bills, (c.end_date - current_date) days_left,
           case when c.value_cap > 0 then round(100 * s.spent / c.value_cap, 1) end used_pct
      from procure.purchase_contracts c
      join accounting.vendors v on v.id = c.vendor_id
      join procure.pc8170_spent(p_tenant) s on s.contract_id = c.id
     where c.tenant_id = p_tenant
  ), flagged as (
    select b.*,
      case
        when b.status = 'ended' then 'ended'
        when b.end_date < current_date and not b.auto_renews then 'ended'
        when b.value_cap is not null and b.spent > b.value_cap then 'over_limit'
        when b.end_date >= current_date and b.days_left <= b.notice_days then 'ending_soon'
        when b.used_pct >= 90 then 'nearly_used'
        else 'ok' end flag
      from base b
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'vendor_id', f.vendor_id, 'vendor', f.vendor, 'title', f.title, 'reference', f.reference,
      'start_date', f.start_date, 'end_date', f.end_date, 'value_cap', f.value_cap, 'notice_days', f.notice_days,
      'auto_renews', f.auto_renews, 'terms', f.terms, 'status', f.status,
      'spent', round(f.spent, 2), 'bills', f.bills, 'used_pct', f.used_pct, 'days_left', f.days_left, 'flag', f.flag,
      'why', case f.flag
        when 'over_limit' then format('Billed %s %s inside the contract dates, above the agreed limit of %s.',
                                      v_cur, to_char(f.spent, 'FM999,999,999,990'), to_char(f.value_cap, 'FM999,999,999,990'))
        when 'ending_soon' then format('Ends in %s days and the notice period is %s days. %s', f.days_left, f.notice_days,
                                       case when f.auto_renews then 'It renews by itself unless you give notice.' else 'Renew it or find another supplier.' end)
        when 'nearly_used' then format('%s%% of the agreed limit is already billed.', f.used_pct)
        when 'ended' then 'Past the end date or marked ended. Bills to this supplier are no longer covered.'
        else 'Within its dates and its limit.' end)
    order by case f.flag when 'over_limit' then 0 when 'ending_soon' then 1 when 'nearly_used' then 2 when 'ok' then 3 else 4 end,
             f.end_date), '[]'::jsonb)
    into v_rows from flagged f;
  return jsonb_build_object('currency', v_cur, 'contracts', v_rows);
end $$;

create or replace function procure.purchase_contract_save(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_vendor uuid; v_cap numeric;
begin
  perform procure.pc8170_require_write(p_tenant);
  v_vendor := nullif(p_data->>'vendor_id', '')::uuid;
  if not exists (select 1 from accounting.vendors v where v.id = v_vendor and v.tenant_id = p_tenant) then
    raise exception 'Choose a supplier';
  end if;
  if coalesce(btrim(p_data->>'title'), '') = '' then raise exception 'Give the contract a name'; end if;
  if nullif(p_data->>'start_date', '') is null or nullif(p_data->>'end_date', '') is null then
    raise exception 'Enter the start and end dates';
  end if;
  v_cap := nullif(p_data->>'value_cap', '')::numeric;
  if p_id is null then
    insert into procure.purchase_contracts (tenant_id, vendor_id, title, reference, start_date, end_date, value_cap,
                                            notice_days, auto_renews, terms)
    values (p_tenant, v_vendor, btrim(p_data->>'title'), nullif(btrim(p_data->>'reference'), ''),
            (p_data->>'start_date')::date, (p_data->>'end_date')::date, v_cap,
            coalesce(nullif(p_data->>'notice_days', '')::int, 30), coalesce((p_data->>'auto_renews')::boolean, false),
            nullif(btrim(p_data->>'terms'), ''))
    returning id into v_id;
  else
    update procure.purchase_contracts c
       set vendor_id = v_vendor, title = btrim(p_data->>'title'), reference = nullif(btrim(p_data->>'reference'), ''),
           start_date = (p_data->>'start_date')::date, end_date = (p_data->>'end_date')::date, value_cap = v_cap,
           notice_days = coalesce(nullif(p_data->>'notice_days', '')::int, 30),
           auto_renews = coalesce((p_data->>'auto_renews')::boolean, false),
           terms = nullif(btrim(p_data->>'terms'), ''), updated_at = now()
     where c.id = p_id and c.tenant_id = p_tenant
    returning c.id into v_id;
    if v_id is null then raise exception 'Not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function procure.purchase_contract_end(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform procure.pc8170_require_write(p_tenant);
  update procure.purchase_contracts c set status = 'ended', updated_at = now()
   where c.id = p_id and c.tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
end $$;

revoke all on function procure.pc8170_require_write(uuid), procure.pc8170_spent(uuid) from public, anon, authenticated;
revoke all on function procure.purchase_contracts_list(uuid), procure.purchase_contract_save(uuid, uuid, jsonb),
  procure.purchase_contract_end(uuid, uuid) from public, anon;
grant execute on function procure.purchase_contracts_list(uuid), procure.purchase_contract_save(uuid, uuid, jsonb),
  procure.purchase_contract_end(uuid, uuid) to authenticated;
