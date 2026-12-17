-- 6366: Spend analysis (Procurement gap register, HIGH priority).
-- Deterministic reporting over existing accounting.bills / accounting.vendors / accounting.accounts
-- (chart of accounts = spend category) and, where a tenant has one, procure.catalogues as the
-- approved-vendor-per-category signal. No new storage: every function reads live data, nothing is
-- cached or persisted, so there is nothing to keep in sync and nothing to migrate back out beyond
-- dropping the functions.
--
-- Access: owner, admin, accountant, viewer only (viewer is read-only here too -- nothing in this
-- migration writes). Any other role (manager, staff, sales, ...) is refused.

create or replace function accounting.spend_role(p_tenant uuid)
returns text
language plpgsql
stable security definer
set search_path to ''
as $function$
declare v_role text;
begin
  if (select auth.uid()) is null then
    raise exception 'Please sign in' using errcode = '42501';
  end if;
  select m.role into v_role from public.tenant_members m
   where m.tenant_id = p_tenant and m.user_id = (select auth.uid()) limit 1;
  if v_role is null or v_role not in ('owner', 'admin', 'accountant', 'viewer') then
    raise exception 'Only owners, admins, accountants and viewers can see spend analysis' using errcode = '42501';
  end if;
  return v_role;
end $function$;

-- Shared base: paid/open/partial bills in [p_from, p_to], one row per bill line, carrying the
-- vendor, the spend category (chart-of-accounts entry on the line, falling back to the bill's own
-- account when a line has none) and the cost centre.
create or replace function accounting.spend_lines(p_tenant uuid, p_from date, p_to date)
returns table (
  bill_id uuid, vendor_id uuid, account_id uuid, cost_center_id uuid, amount numeric, bill_date date
)
language sql
stable security definer
set search_path to ''
as $function$
  select b.id, b.vendor_id,
         coalesce(nullif(li->>'account_id', '')::uuid, null) as account_id,
         nullif(li->>'cost_center_id', '')::uuid as cost_center_id,
         coalesce((li->>'amount')::numeric, 0) as amount,
         b.bill_date
    from accounting.bills b
    cross join lateral jsonb_array_elements(coalesce(b.line_items, '[]'::jsonb)) li
   where b.tenant_id = p_tenant
     and b.status in ('open', 'partial', 'paid')
     and b.bill_date >= p_from and b.bill_date <= p_to
$function$;

-- 1. Spend categorised by vendor, by category (GL account) and by cost centre, over a period.
create or replace function accounting.spend_summary(p_tenant uuid, p_from date, p_to date)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  v_cur text;
  v_total numeric;
  v_out jsonb;
begin
  perform accounting.spend_role(p_tenant);
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a valid date range' using errcode = '22023';
  end if;
  v_cur := accounting.base_currency(p_tenant);

  with lines as (select * from accounting.spend_lines(p_tenant, p_from, p_to)),
  tot as (select coalesce(sum(amount), 0) t from lines)
  select jsonb_build_object(
    'currency', v_cur, 'from', p_from, 'to', p_to,
    'total_spend', round((select t from tot), 2),
    'by_vendor', (select coalesce(jsonb_agg(jsonb_build_object(
        'vendor_id', x.vendor_id, 'vendor', v.name, 'spend', round(x.spend, 2),
        'share_pct', case when (select t from tot) > 0 then round(100 * x.spend / (select t from tot), 1) end)
        order by x.spend desc), '[]'::jsonb)
      from (select vendor_id, sum(amount) spend from lines where vendor_id is not null group by vendor_id) x
      left join accounting.vendors v on v.id = x.vendor_id and v.tenant_id = p_tenant),
    'by_category', (select coalesce(jsonb_agg(jsonb_build_object(
        'account_id', x.account_id, 'category', a.name, 'spend', round(x.spend, 2),
        'share_pct', case when (select t from tot) > 0 then round(100 * x.spend / (select t from tot), 1) end,
        'vendors', x.vendors)
        order by x.spend desc), '[]'::jsonb)
      from (select account_id, sum(amount) spend, count(distinct vendor_id) vendors
              from lines where account_id is not null group by account_id) x
      left join accounting.accounts a on a.id = x.account_id and a.tenant_id = p_tenant),
    'by_cost_center', (select coalesce(jsonb_agg(jsonb_build_object(
        'cost_center_id', x.cost_center_id, 'cost_center', c.name, 'spend', round(x.spend, 2),
        'share_pct', case when (select t from tot) > 0 then round(100 * x.spend / (select t from tot), 1) end)
        order by x.spend desc), '[]'::jsonb)
      from (select cost_center_id, sum(amount) spend from lines where cost_center_id is not null group by cost_center_id) x
      left join accounting.cost_centers c on c.id = x.cost_center_id and c.tenant_id = p_tenant),
    'uncategorised_spend', round(coalesce((select sum(amount) from lines where account_id is null), 0), 2)
  ) into v_out;

  return v_out;
end $function$;

-- 2. Vendor concentration: how much of spend sits with the top N vendors (a procurement risk
-- signal -- single points of failure, loss of negotiating leverage).
create or replace function accounting.spend_vendor_concentration(p_tenant uuid, p_from date, p_to date, p_top_n integer default 5)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare v_total numeric; v_top numeric; v_out jsonb;
begin
  perform accounting.spend_role(p_tenant);
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a valid date range' using errcode = '22023';
  end if;
  if coalesce(p_top_n, 0) < 1 then
    raise exception 'Choose at least one vendor' using errcode = '22023';
  end if;

  with lines as (select * from accounting.spend_lines(p_tenant, p_from, p_to)),
  by_vendor as (select vendor_id, sum(amount) spend from lines where vendor_id is not null group by vendor_id),
  ranked as (select *, row_number() over (order by spend desc) rn from by_vendor),
  tot as (select coalesce(sum(spend), 0) t from by_vendor)
  select jsonb_build_object(
    'from', p_from, 'to', p_to, 'top_n', p_top_n,
    'total_spend', round((select t from tot), 2),
    'vendor_count', (select count(*) from by_vendor),
    'top_n_spend', round(coalesce((select sum(spend) from ranked where rn <= p_top_n), 0), 2),
    'top_n_share_pct', case when (select t from tot) > 0
      then round(100 * coalesce((select sum(spend) from ranked where rn <= p_top_n), 0) / (select t from tot), 1) end,
    'top_vendors', (select coalesce(jsonb_agg(jsonb_build_object(
        'vendor_id', r.vendor_id, 'vendor', v.name, 'spend', round(r.spend, 2),
        'share_pct', case when (select t from tot) > 0 then round(100 * r.spend / (select t from tot), 1) end)
        order by r.spend desc), '[]'::jsonb)
      from ranked r left join accounting.vendors v on v.id = r.vendor_id and v.tenant_id = p_tenant
      where r.rn <= p_top_n)
  ) into v_out;

  return v_out;
end $function$;

-- 3. Maverick spend: a bill line whose category (GL account) already has an approved vendor --
-- one with an active procure.catalogues / catalogue_items entry covering that account -- but the
-- line was bought from a *different*, non-approved vendor. Categories with no approved vendor on
-- file are left alone (nothing to compare against), so a tenant that never set up a catalogue sees
-- an empty, honest list rather than false positives.
create or replace function accounting.spend_maverick(p_tenant uuid, p_from date, p_to date)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare v_out jsonb;
begin
  perform accounting.spend_role(p_tenant);
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a valid date range' using errcode = '22023';
  end if;

  with approved as (
    select distinct ci.account_id, c.vendor_id
      from procure.catalogue_items ci
      join procure.catalogues c on c.id = ci.catalogue_id and c.tenant_id = p_tenant
     where ci.tenant_id = p_tenant and coalesce(ci.active, true) and coalesce(c.active, true)
       and ci.account_id is not null
  ),
  approved_categories as (select distinct account_id from approved),
  lines as (select * from accounting.spend_lines(p_tenant, p_from, p_to))
  select jsonb_build_object(
    'from', p_from, 'to', p_to,
    'categories_with_approved_vendors', (select count(*) from approved_categories),
    'flagged_count', (select count(*) from lines l join approved_categories ac on ac.account_id = l.account_id
        where not exists (select 1 from approved a where a.account_id = l.account_id and a.vendor_id = l.vendor_id)),
    'flagged_spend', round(coalesce((select sum(l.amount) from lines l join approved_categories ac on ac.account_id = l.account_id
        where not exists (select 1 from approved a where a.account_id = l.account_id and a.vendor_id = l.vendor_id)), 0), 2),
    'flagged', (select coalesce(jsonb_agg(jsonb_build_object(
        'bill_id', l.bill_id, 'vendor_id', l.vendor_id, 'vendor', v.name,
        'account_id', l.account_id, 'category', acc.name, 'amount', round(l.amount, 2), 'bill_date', l.bill_date)
        order by l.bill_date desc, l.amount desc), '[]'::jsonb)
      from lines l
      join approved_categories ac on ac.account_id = l.account_id
      left join accounting.vendors v on v.id = l.vendor_id and v.tenant_id = p_tenant
      left join accounting.accounts acc on acc.id = l.account_id and acc.tenant_id = p_tenant
      where not exists (select 1 from approved a where a.account_id = l.account_id and a.vendor_id = l.vendor_id))
  ) into v_out;

  return v_out;
end $function$;

-- 4. Savings opportunities: categories (GL accounts) split across several vendors within the
-- period. Consolidating purchases of the same category onto fewer vendors is a classic negotiating
-- lever (volume discounts), so this flags the candidates with the underlying numbers -- it does not
-- invent a savings percentage.
create or replace function accounting.spend_savings_opportunities(p_tenant uuid, p_from date, p_to date, p_min_vendors integer default 3)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare v_out jsonb;
begin
  perform accounting.spend_role(p_tenant);
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a valid date range' using errcode = '22023';
  end if;
  if coalesce(p_min_vendors, 0) < 2 then
    raise exception 'Choose at least two vendors' using errcode = '22023';
  end if;

  with lines as (select * from accounting.spend_lines(p_tenant, p_from, p_to)),
  per_cat_vendor as (
    select account_id, vendor_id, sum(amount) spend
      from lines where account_id is not null and vendor_id is not null
     group by account_id, vendor_id
  ),
  per_cat as (
    select account_id, count(*) vendor_count, sum(spend) total_spend, max(spend) top_vendor_spend
      from per_cat_vendor group by account_id
    having count(*) >= p_min_vendors
  )
  select jsonb_build_object(
    'from', p_from, 'to', p_to, 'min_vendors', p_min_vendors,
    'opportunity_count', (select count(*) from per_cat),
    'opportunities', (select coalesce(jsonb_agg(jsonb_build_object(
        'account_id', pc.account_id, 'category', a.name,
        'vendor_count', pc.vendor_count, 'total_spend', round(pc.total_spend, 2),
        'top_vendor_share_pct', case when pc.total_spend > 0 then round(100 * pc.top_vendor_spend / pc.total_spend, 1) end,
        'vendors', (select coalesce(jsonb_agg(jsonb_build_object(
            'vendor_id', pcv.vendor_id, 'vendor', v.name, 'spend', round(pcv.spend, 2))
            order by pcv.spend desc), '[]'::jsonb)
          from per_cat_vendor pcv left join accounting.vendors v on v.id = pcv.vendor_id and v.tenant_id = p_tenant
          where pcv.account_id = pc.account_id))
        order by pc.total_spend desc), '[]'::jsonb)
      from per_cat pc left join accounting.accounts a on a.id = pc.account_id and a.tenant_id = p_tenant)
  ) into v_out;

  return v_out;
end $function$;

grant execute on function accounting.spend_role(uuid) to authenticated;
grant execute on function accounting.spend_lines(uuid, date, date) to authenticated;
grant execute on function accounting.spend_summary(uuid, date, date) to authenticated;
grant execute on function accounting.spend_vendor_concentration(uuid, date, date, integer) to authenticated;
grant execute on function accounting.spend_maverick(uuid, date, date) to authenticated;
grant execute on function accounting.spend_savings_opportunities(uuid, date, date, integer) to authenticated;
