-- 8900 Sales targets: who sold each invoice, a year of targets per person, and what is left to do to hit this month's.
--
-- Reused, not duplicated: targets stay in crm.targets, one row per person and month (the table behind Forecast > "Set targets",
-- Target Pace 7180 and Rep Scoreboard 5940). Quarters and years are only ways of showing those months.
--
-- What counts, for one invoice (not draft, not void), by invoice date:
--   paid      money received, less refunds and write-offs
--   forecast  what is still owed
-- Both are before tax and in the company's main currency. Target Pace 7180 counts deals won instead, so the two can differ.
--
-- Who gets the credit when nobody was chosen:
--   someone saving an invoice themselves   that person
--   an invoice made from a quote           the deal's owner, else whoever made the quote
--   a van sale                             the van's salesperson
--   a till or shop order                   the person who rang it up
--   any other automatic invoice            nobody; the report lists it as needing a salesperson (website orders are left out
--                                          of that list, since no person sold them)
-- Apply before the accounting-service and screens of the same change. Rollback: supabase/rollback/8900_sales_targets_down.sql

-- No foreign key on purpose: removing a login must not rewrite posted invoices, and old sales stay under "Former member".
alter table accounting.invoices add column if not exists salesperson_id uuid;
-- People may only write the invoice columns they are given (migration 048)
grant insert (salesperson_id), update (salesperson_id) on accounting.invoices to authenticated;
create index if not exists idx_invoices_salesperson on accounting.invoices (tenant_id, salesperson_id, invoice_date);

create table if not exists crm.target_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  default_period text not null default 'month' check (default_period in ('month', 'quarter', 'year')),
  on_track_pct numeric not null default 90,
  at_risk_pct numeric not null default 60,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  check (at_risk_pct >= 1 and at_risk_pct < on_track_pct and on_track_pct <= 100)
);
alter table crm.target_settings enable row level security;
-- Read and written only through the functions below
revoke all on crm.target_settings from public, anon, authenticated;

-- Salesperson on an invoice ---------------------------------------------------------------------------------------------

create or replace function accounting.salesperson_ok(p_tenant uuid, p_user uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = p_user)
$$;

create or replace function accounting.can_move_sales_credit(p_tenant uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce(access.base_role(p_tenant, (select auth.uid())) in ('owner', 'admin'), false)
$$;

-- Runs as the caller on purpose: current_user is 'authenticated' only when a person saves an invoice directly, and the
-- function's owner when another database function makes one.
create or replace function accounting.invoice_salesperson()
returns trigger language plpgsql set search_path to '' as $$
begin
  if tg_op = 'INSERT' and new.salesperson_id is null then
    if current_user = 'authenticated' then new.salesperson_id := auth.uid(); end if;
    return new;
  end if;
  if tg_op = 'UPDATE' and new.salesperson_id is not distinct from old.salesperson_id then return new; end if;
  -- Anyone who can edit invoices may credit one that has nobody, or give away their own. Taking it from someone else needs a manager
  if tg_op = 'UPDATE' and current_user = 'authenticated' and old.salesperson_id is not null
     and old.salesperson_id is distinct from auth.uid() and not accounting.can_move_sales_credit(new.tenant_id) then
    raise exception 'Only an owner or admin can change the salesperson once someone else has the credit' using errcode = '42501';
  end if;
  if new.salesperson_id is null then return new; end if;
  -- A deleted draft comes back as it was, even if its salesperson has left since
  if tg_op = 'INSERT' and current_user <> 'authenticated' and current_setting('core.recycle_restore', true) = 'on' then return new; end if;
  if not accounting.salesperson_ok(new.tenant_id, new.salesperson_id) then
    raise exception 'The salesperson must be someone in this company';
  end if;
  return new;
end $$;
drop trigger if exists a_salesperson on accounting.invoices;
create trigger a_salesperson before insert or update of salesperson_id on accounting.invoices
  for each row execute function accounting.invoice_salesperson();

create or replace function crm.quote_invoice_salesperson()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_who uuid;
begin
  if new.invoice_id is null or (tg_op = 'UPDATE' and new.invoice_id is not distinct from old.invoice_id) then return null; end if;
  select x.who into v_who
    from (values (1, (select d.owner_id from crm.deals d where d.id = new.deal_id and d.tenant_id = new.tenant_id)),
                 (2, new.created_by)) x(rank, who)
   where x.who is not null and accounting.salesperson_ok(new.tenant_id, x.who)
   order by x.rank limit 1;
  if v_who is not null then
    update accounting.invoices set salesperson_id = v_who
     where id = new.invoice_id and tenant_id = new.tenant_id and salesperson_id is null;
  end if;
  return null;
end $$;
drop trigger if exists zz_invoice_salesperson on crm.quotes;
create trigger zz_invoice_salesperson after insert or update of invoice_id on crm.quotes
  for each row execute function crm.quote_invoice_salesperson();

create or replace function inventory.van_sale_salesperson()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.invoice_id is not null and new.rep_user_id is not null
     and accounting.salesperson_ok(new.tenant_id, new.rep_user_id) then
    update accounting.invoices set salesperson_id = new.rep_user_id
     where id = new.invoice_id and tenant_id = new.tenant_id and salesperson_id is null;
  end if;
  return null;
end $$;
drop trigger if exists zz_invoice_salesperson on inventory.van_sales;
create trigger zz_invoice_salesperson after insert or update of invoice_id, rep_user_id on inventory.van_sales
  for each row execute function inventory.van_sale_salesperson();

create or replace function commerce.order_invoice_salesperson()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.invoice_id is not null and new.created_by is not null and accounting.salesperson_ok(new.tenant_id, new.created_by)
     and (tg_op = 'INSERT' or new.invoice_id is distinct from old.invoice_id) then
    update accounting.invoices set salesperson_id = new.created_by
     where id = new.invoice_id and tenant_id = new.tenant_id and salesperson_id is null;
  end if;
  return null;
end $$;
drop trigger if exists zz_invoice_salesperson on commerce.orders;
create trigger zz_invoice_salesperson after insert or update of invoice_id on commerce.orders
  for each row execute function commerce.order_invoice_salesperson();

-- Reading ---------------------------------------------------------------------------------------------------------------

-- Paid and still owed per invoice. No role check: only the functions below call it.
create or replace function crm.st8900_invoices(p_tenant uuid, p_from date, p_to date)
returns table (id uuid, invoice_number text, customer_name text, salesperson_id uuid, invoice_date date, due_date date,
               status text, net numeric, paid numeric, owed numeric)
language sql stable security definer set search_path to '' as $$
  select i.id, i.invoice_number, i.customer_name, i.salesperson_id, i.invoice_date, i.due_date, i.status,
         round(i.subtotal * i.exchange_rate, 2),
         case when i.status = 'draft' then 0 else round(greatest(i.amount_paid - coalesce(w.amount, 0), 0) * f.net_rate, 2) end,
         case when i.status = 'draft' then 0 else round(greatest(i.amount - i.amount_paid - i.amount_credited, 0) * f.net_rate, 2) end
    from accounting.invoices i
   cross join lateral (select coalesce(i.subtotal * i.exchange_rate / nullif(i.amount, 0), 0) net_rate) f
    left join lateral (select sum(p.amount) amount from accounting.payments p
                        where p.invoice_id = i.id and p.is_write_off and p.voided_at is null) w on true
   where i.tenant_id = p_tenant and i.status <> 'void' and i.invoice_date >= p_from and i.invoice_date < p_to
$$;

-- 'team' sees everyone, 'own' sees only themselves. Someone outside the company is refused.
create or replace function crm.st8900_scope(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null then raise exception 'You are not in this company' using errcode = '42501'; end if;
  -- Also refuses while a company rule (allowed networks, working hours, two-step sign-in) keeps this person out
  if access.gate(p_tenant, 'crm.view') = 'deny' then raise exception 'You do not have access to sales targets' using errcode = '42501'; end if;
  if r in ('owner', 'admin', 'accountant') and access.gate(p_tenant, 'accounting.view') <> 'deny' then return 'team'; end if;
  return 'own';
end $$;

create or replace function crm.sales_targets_year(p_tenant uuid, p_year int)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_scope text := crm.st8900_scope(p_tenant);
  v_me uuid := auth.uid();
  v_from date; v_to date; v_result jsonb;
begin
  if p_year is null or p_year not between 2000 and 2100 then raise exception 'Choose a year'; end if;
  v_from := make_date(p_year, 1, 1);
  v_to := make_date(p_year + 1, 1, 1);

  with inv as materialized (
    select * from crm.st8900_invoices(p_tenant, v_from, v_to) x
     where x.status <> 'draft' and (v_scope = 'team' or x.salesperson_id = v_me)
  ), tg as (
    select t.user_id, extract(month from t.month)::int as month, t.amount from crm.targets t
     where t.tenant_id = p_tenant and t.month >= v_from and t.month < v_to and (v_scope = 'team' or t.user_id = v_me)
  ), act as (
    select salesperson_id as user_id, extract(month from invoice_date)::int as month,
           sum(paid) as paid, sum(owed) as forecast, count(*) as invoices
      from inv where salesperson_id is not null group by 1, 2
  ), ppl as (
    select m.user_id, true as member from public.tenant_members m
     where m.tenant_id = p_tenant and (v_scope = 'team' or m.user_id = v_me)
    union all
    select x.user_id, false
      from (select user_id from tg where user_id is not null union select user_id from act) x
     where not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = x.user_id)
  ), nobody as (
    select * from inv where salesperson_id is null
       and not exists (select 1 from commerce.orders o where o.invoice_id = inv.id and o.tenant_id = p_tenant))
  select jsonb_build_object(
    'year', p_year, 'today', current_date, 'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'scope', v_scope, 'can_edit', access.base_role(p_tenant, v_me) in ('owner', 'admin'),
    'settings', coalesce(
      (select jsonb_build_object('default_period', s.default_period, 'on_track_pct', s.on_track_pct, 'at_risk_pct', s.at_risk_pct)
         from crm.target_settings s where s.tenant_id = p_tenant),
      jsonb_build_object('default_period', 'month', 'on_track_pct', 90, 'at_risk_pct', 60)),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('user_id', p.user_id, 'email', u.email, 'member', p.member)
                 order by p.member desc, u.email), '[]'::jsonb) from ppl p left join auth.users u on u.id = p.user_id),
    'targets', (select coalesce(jsonb_agg(to_jsonb(tg)), '[]'::jsonb) from tg),
    'actuals', (select coalesce(jsonb_agg(to_jsonb(act)), '[]'::jsonb) from act),
    'unassigned', jsonb_build_object(
      'count', (select count(*) from nobody), 'amount', (select coalesce(sum(paid + owed), 0) from nobody),
      'invoices', (select coalesce(jsonb_agg(to_jsonb(n) order by n.invoice_date desc, n.invoice_number desc), '[]'::jsonb)
                     from (select id, invoice_number, customer_name, invoice_date, paid + owed as amount from nobody
                            order by invoice_date desc, invoice_number desc limit 10) n))
  ) into v_result;
  return v_result;
end $$;

-- This month for one person: the gap, and the shortest list of real things that closes it.
--   collect  this month's invoices still owed           (already sold, turns forecast into paid)
--   send     this month's drafts                        (sold but not counted until sent)
--   close    open deals, likeliest first then biggest   (deals already invoiced are left out)
-- 'missing' is what is still needed after all of those: brand new sales.
create or replace function crm.target_plan(p_tenant uuid, p_user uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_list constant int := 5;
  v_scope text := crm.st8900_scope(p_tenant);
  v_user uuid := coalesce(p_user, auth.uid());
  v_from date := date_trunc('month', current_date)::date;
  v_to date := (date_trunc('month', current_date) + interval '1 month')::date;
  v_invoices boolean := access.gate(p_tenant, 'accounting.view') <> 'deny'; -- if not, amounts only, no customer names
  v_target numeric; v_paid numeric; v_owed numeric; v_drafts numeric; v_gap numeric; v_deals_needed numeric;
  v_collect jsonb; v_send jsonb; v_close jsonb; v_close_sum numeric;
begin
  if v_scope <> 'team' and v_user is distinct from auth.uid() then
    raise exception 'You can only see your own target' using errcode = '42501';
  end if;
  select t.amount into v_target from crm.targets t where t.tenant_id = p_tenant and t.user_id = v_user and t.month = v_from;
  if coalesce(v_target, 0) <= 0 then return jsonb_build_object('target', null); end if;

  select coalesce(sum(paid), 0), coalesce(sum(owed), 0), coalesce(sum(net) filter (where status = 'draft'), 0),
         coalesce(jsonb_agg(jsonb_build_object('id', id, 'number', invoice_number, 'customer', case when v_invoices then customer_name end, 'amount', owed,
           'due_date', due_date, 'late', coalesce(due_date < current_date, false)) order by rn)
           filter (where status <> 'draft' and owed > 0 and rn <= c_list), '[]'::jsonb),
         coalesce(jsonb_agg(jsonb_build_object('id', id, 'number', invoice_number, 'customer', case when v_invoices then customer_name end, 'amount', net) order by rn)
           filter (where status = 'draft' and rn <= c_list), '[]'::jsonb)
    into v_paid, v_owed, v_drafts, v_collect, v_send
    from (select x.*, row_number() over (partition by x.status = 'draft', x.owed > 0
                 order by coalesce(x.due_date < current_date, false) desc, greatest(x.owed, x.net) desc, x.id) rn
            from crm.st8900_invoices(p_tenant, v_from, v_to) x where x.salesperson_id = v_user) i;

  v_gap := greatest(v_target - v_paid - v_owed, 0);
  v_deals_needed := greatest(v_gap - v_drafts, 0);
  -- Take deals until the ones before already cover what is needed
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'title', title, 'amount', value, 'stage', stage, 'chance', probability,
           'expected_close', expected_close) order by rn), '[]'::jsonb), coalesce(sum(value), 0)
    into v_close, v_close_sum
    from (select d.id, d.title, d.value, s.name stage, s.probability, d.expected_close,
                 row_number() over w rn, coalesce(sum(d.value) over (w rows between unbounded preceding and 1 preceding), 0) before
            from crm.deals d join crm.stages s on s.id = d.stage_id
           where d.tenant_id = p_tenant and d.owner_id = v_user and s.kind = 'open' and d.value > 0
             and not exists (select 1 from crm.quotes q where q.deal_id = d.id and q.tenant_id = p_tenant and q.invoice_id is not null)
          window w as (order by s.probability desc nulls last, d.value desc, d.id)) x
   where rn <= c_list and before < v_deals_needed;

  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'month', v_from, 'days_left', v_to - current_date,
    'target', v_target, 'paid', v_paid, 'forecast', v_owed, 'gap', v_gap,
    'pct', round((v_paid + v_owed) * 100 / v_target, 1),
    'can_open_invoices', v_invoices,
    'collect', v_collect, 'collect_total', v_owed, 'send', v_send, 'send_total', v_drafts,
    'close', v_close, 'close_total', v_close_sum,
    'missing', greatest(v_deals_needed - v_close_sum, 0),
    'pct_if_done', round((v_paid + v_owed + v_drafts + v_close_sum) * 100 / v_target, 1));
end $$;

-- Writing ---------------------------------------------------------------------------------------------------------------

-- Replaces one year of targets, only for the people sent. p_rows: [{user_id: uuid or null for the whole company,
-- months: [12 amounts, null for none]}]. Everyone else's targets stay as they are.
create or replace function crm.save_sales_targets(p_tenant uuid, p_year int, p_rows jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  item jsonb; v_user uuid; v_amount numeric; v_cell text; v_saved int := 0; i int;
begin
  perform accounting.require_manager(p_tenant);
  if p_year is null or p_year not between 2000 and 2100 then raise exception 'Choose a year'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 500 then
    raise exception 'Send up to 500 people at a time';
  end if;
  for item in select * from jsonb_array_elements(p_rows) loop
    if jsonb_typeof(item->'months') is distinct from 'array' or jsonb_array_length(item->'months') <> 12 then
      raise exception 'Each person needs 12 months';
    end if;
    v_user := nullif(item->>'user_id', '')::uuid;
    delete from crm.targets where tenant_id = p_tenant and user_id is not distinct from v_user
       and month >= make_date(p_year, 1, 1) and month < make_date(p_year + 1, 1, 1);
    for i in 1..12 loop
      v_cell := nullif(item->'months'->>(i - 1), '');
      continue when v_cell is null;
      if v_cell !~ '^[0-9]{1,12}(\.[0-9]+)?$' then raise exception 'Enter targets from 0 up to 999,999,999,999'; end if;
      v_amount := round(v_cell::numeric, 2);
      -- Someone who left can have targets cleared, not set
      if v_user is not null and not accounting.salesperson_ok(p_tenant, v_user) then
        raise exception 'A target is for someone outside this company';
      end if;
      insert into crm.targets (tenant_id, user_id, month, amount, updated_by)
        values (p_tenant, v_user, make_date(p_year, i, 1), v_amount, auth.uid())
        on conflict (tenant_id, month, user_id) do update
          set amount = excluded.amount, updated_by = excluded.updated_by, updated_at = now();
      v_saved := v_saved + 1;
    end loop;
  end loop;
  return jsonb_build_object('saved', v_saved);
end $$;

create or replace function crm.save_target_settings(p_tenant uuid, p_default_period text, p_on_track numeric, p_at_risk numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if p_default_period is null or p_default_period not in ('month', 'quarter', 'year') then raise exception 'Choose month, quarter or year'; end if;
  if p_on_track is null or p_at_risk is null or p_at_risk < 1 or p_on_track > 100 or p_at_risk >= p_on_track then
    raise exception 'The at risk percentage must be lower than on track, and both from 1 to 100';
  end if;
  insert into crm.target_settings (tenant_id, default_period, on_track_pct, at_risk_pct, updated_by)
    values (p_tenant, p_default_period, p_on_track, p_at_risk, auth.uid())
    on conflict (tenant_id) do update set default_period = excluded.default_period, on_track_pct = excluded.on_track_pct,
      at_risk_pct = excluded.at_risk_pct, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('saved', true);
end $$;

-- Grants ----------------------------------------------------------------------------------------------------------------

revoke all on function crm.st8900_invoices(uuid, date, date), crm.st8900_scope(uuid), crm.quote_invoice_salesperson(),
  inventory.van_sale_salesperson(), commerce.order_invoice_salesperson(), accounting.salesperson_ok(uuid, uuid), accounting.can_move_sales_credit(uuid),
  accounting.invoice_salesperson(), crm.sales_targets_year(uuid, int), crm.target_plan(uuid, uuid), crm.save_sales_targets(uuid, int, jsonb),
  crm.save_target_settings(uuid, text, numeric, numeric) from public, anon, authenticated;
-- The invoice trigger runs as the person saving, so they need these
grant execute on function accounting.salesperson_ok(uuid, uuid), accounting.can_move_sales_credit(uuid), accounting.invoice_salesperson() to authenticated, service_role;
grant execute on function crm.sales_targets_year(uuid, int), crm.target_plan(uuid, uuid),
  crm.save_sales_targets(uuid, int, jsonb), crm.save_target_settings(uuid, text, numeric, numeric) to authenticated;
