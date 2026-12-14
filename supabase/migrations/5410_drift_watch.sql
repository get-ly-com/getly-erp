-- 5410 Who's drifting away: customers going quiet or ordering less, by their own rhythm.
-- Rules only. Reads sent/partial/paid invoices; links drift to price rises logged in
-- analytics.price_changes (5203 / 5400); records "I contacted them" and checks if they came back.
-- (Shop "at risk" labels in 1518 work on shop orders; this works on invoices.)

create table if not exists analytics.drift_contacts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null references accounting.customers(id) on delete cascade,
  note text,
  contacted_by uuid,
  contacted_at timestamptz not null default now()
);
create index if not exists drift_contacts_cust_idx on analytics.drift_contacts (tenant_id, customer_id, contacted_at desc);
alter table analytics.drift_contacts enable row level security;
revoke all on analytics.drift_contacts from public, anon, authenticated;

-- One row per invoiced customer: rhythm, last order, value, and what is drifting.
create or replace function analytics.drift_rows(p_tenant uuid)
returns table (customer_id uuid, name text, orders int, gap_days int, last_day date, days_since int,
               year_value numeric, recent_avg numeric, usual_avg numeric, kind text)
language sql stable security definer set search_path to '' as $$
  with inv as (
    select i.customer_id, coalesce(i.invoice_date, i.created_at::date) d,
           coalesce(i.amount, 0) * coalesce(nullif(i.exchange_rate, 0), 1) amt
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null
       and coalesce(i.invoice_date, i.created_at::date) between current_date - 730 and current_date),
  days as (select customer_id, d, sum(amt) amt from inv group by 1, 2),
  gaps as (select customer_id, d, amt, d - lag(d) over (partition by customer_id order by d) gap,
                  row_number() over (partition by customer_id order by d desc) rn from days),
  per as (
    select g.customer_id, count(*)::int orders,
           percentile_cont(0.5) within group (order by g.gap) filter (where g.gap is not null) med_gap,
           max(g.d) last_day,
           sum(g.amt) filter (where g.d > current_date - 365) y1,
           sum(g.amt) filter (where g.d <= current_date - 365) y0,
           avg(g.amt) filter (where g.rn <= 3) recent_avg,
           avg(g.amt) filter (where g.rn > 3) usual_avg,
           count(*) filter (where g.rn > 3) older
      from gaps g group by g.customer_id)
  select p.customer_id, coalesce(c.name, 'Unnamed customer'), p.orders, greatest(round(p.med_gap)::int, 1), p.last_day,
         current_date - p.last_day, round(coalesce(nullif(p.y1, 0), p.y0, 0), 2),
         round(p.recent_avg, 2), round(p.usual_avg, 2),
         case
           when current_date - p.last_day > greatest(6 * p.med_gap, 365) then 'lost'
           when current_date - p.last_day > greatest(2 * p.med_gap, p.med_gap + 14) then 'quiet'
           when p.older >= 3 and p.usual_avg > 0 and p.recent_avg < 0.6 * p.usual_avg then 'smaller'
           else 'steady' end
    from per p
    left join accounting.customers c on c.id = p.customer_id and c.tenant_id = p_tenant
   where p.orders >= 3 and p.med_gap is not null and p.med_gap > 0;
$$;

create or replace function analytics.drift_watch(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  items jsonb; nudges jsonb; lost_n int; lost_amt numeric;
begin
  if access.base_role(p_tenant, (select auth.uid())) is null then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;

  with r as (select * from analytics.drift_rows(p_tenant)),
  last_contact as (
    select distinct on (dc.customer_id) dc.customer_id, dc.contacted_at, dc.note
      from analytics.drift_contacts dc where dc.tenant_id = p_tenant
     order by dc.customer_id, dc.contacted_at desc),
  rise as (
    -- a price rise on something this customer buys, in the 120 days before they slowed
    select distinct on (r.customer_id) r.customer_id, it.name item, pc.old_price, pc.new_price, pc.changed_at::date rise_day
      from r
      join analytics.price_changes pc on pc.tenant_id = p_tenant and pc.new_price > coalesce(pc.old_price, 0)
       and pc.changed_at::date between r.last_day - 120 and r.last_day + r.gap_days
      join inventory.items it on it.id = pc.item_id and it.tenant_id = p_tenant
     where r.kind in ('quiet', 'smaller')
       and exists (select 1 from analytics.price_lines_c(p_tenant) l where l.customer_id = r.customer_id and l.item_id = pc.item_id)
       and (pc.group_id is null or exists (select 1 from revenue.customer_group_members m
                                             where m.group_id = pc.group_id and m.customer_id = r.customer_id))
     order by r.customer_id, pc.changed_at desc)
  select coalesce(jsonb_agg(jsonb_build_object(
           'customer_id', r.customer_id, 'name', r.name, 'kind', r.kind,
           'gap_days', r.gap_days, 'days_since', r.days_since, 'last_day', r.last_day,
           'year_value', r.year_value,
           'why', case r.kind
              when 'quiet' then 'Usually orders every ' || r.gap_days || ' days, now ' || r.days_since || ' days since the last order'
              else 'Last 3 orders average ' || analytics.price_fmt(r.recent_avg, cur) || ', usually ' || analytics.price_fmt(r.usual_avg, cur) end,
           'price_rise', case when x.item is null then null else
              'Price of ' || x.item || ' went from ' || analytics.price_fmt(x.old_price, cur) || ' to '
              || analytics.price_fmt(x.new_price, cur) || ' on ' || to_char(x.rise_day, 'DD Mon YYYY') end,
           'contacted_at', lc.contacted_at, 'contact_note', lc.note)
         order by r.year_value desc), '[]'::jsonb)
    into items
    from r
    left join rise x on x.customer_id = r.customer_id
    left join last_contact lc on lc.customer_id = r.customer_id
   where r.kind in ('quiet', 'smaller');

  select count(*), coalesce(sum(year_value), 0) into lost_n, lost_amt
    from analytics.drift_rows(p_tenant) where kind = 'lost';

  -- did nudges work? came back = an invoice dated after the contact
  with c as (
    select distinct on (dc.customer_id) dc.customer_id, dc.contacted_at
      from analytics.drift_contacts dc where dc.tenant_id = p_tenant and dc.contacted_at > now() - interval '365 days'
     order by dc.customer_id, dc.contacted_at desc),
  o as (
    select c.customer_id,
           exists (select 1 from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = c.customer_id
                     and i.status in ('sent', 'partial', 'paid')
                     and coalesce(i.invoice_date, i.created_at::date) >= c.contacted_at::date) back
      from c)
  select jsonb_build_object('contacted', count(*), 'came_back', count(*) filter (where back)) into nudges from o;

  return jsonb_build_object(
    'currency', cur,
    'items', items,
    'at_risk', (select coalesce(sum((e->>'year_value')::numeric), 0) from jsonb_array_elements(items) e),
    'lost', jsonb_build_object('customers', lost_n, 'year_value', round(lost_amt, 2)),
    'nudges', nudges);
end;
$$;

create or replace function analytics.drift_contact(p_tenant uuid, p_customer uuid, p_note text default null)
returns uuid language plpgsql security definer set search_path to '' as $$
declare new_id uuid;
begin
  if access.base_role(p_tenant, (select auth.uid())) is null then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  if not exists (select 1 from accounting.customers c where c.id = p_customer and c.tenant_id = p_tenant) then
    raise exception 'Customer not found' using errcode = 'P0002';
  end if;
  insert into analytics.drift_contacts (tenant_id, customer_id, note, contacted_by)
  values (p_tenant, p_customer, left(nullif(btrim(coalesce(p_note, '')), ''), 300), (select auth.uid()))
  returning id into new_id;
  return new_id;
end;
$$;

revoke all on function analytics.drift_rows(uuid) from public, anon, authenticated;
revoke all on function analytics.drift_watch(uuid) from public, anon;
revoke all on function analytics.drift_contact(uuid, uuid, text) from public, anon;
grant execute on function analytics.drift_watch(uuid) to authenticated;
grant execute on function analytics.drift_contact(uuid, uuid, text) to authenticated;

notify pgrst, 'reload schema';
