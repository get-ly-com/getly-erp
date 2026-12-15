-- 7310 Customer spend drop.
--
-- Churn radar (5600) catches customers who have gone quiet. This catches the quieter leak: customers who still buy
-- (an order in the last 45 days) but are spending much less than in the same 90 days a year ago. It compares the last
-- 90 days with the same 90 days last year from accounting.invoices (sent, partly paid, paid; base currency, same
-- amount rule as 5600), and flags a drop of 40% or more where last year was a real buying spell (3+ order days).
-- Because the customer is still ordering, they never show on the churn radar, so the two never list the same person.
-- Owners can add a task, mark contacted, snooze or never flag. Rules only, no AI. Report only: no customer record is
-- changed. Adds one small marks table.

create table if not exists analytics.sd7310_marks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null,
  state text not null check (state in ('contacted', 'snoozed', 'ignore')),
  until date,
  marked_by uuid not null, marked_at timestamptz not null default now(),
  primary key (tenant_id, customer_id),
  check ((state = 'snoozed') = (until is not null))
);
alter table analytics.sd7310_marks enable row level security;
revoke all on analytics.sd7310_marks from public, anon, authenticated;

create or replace function analytics.sd7310_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"window_days":90,"active_days":45,"min_last_year_days":3,"drop":0.4,"big_drop":0.7}'::jsonb
$$;

-- The scan (no login check: used by the checked wrappers and the daily job)
create or replace function analytics.sd7310_scan(p_tenant uuid)
returns table (customer_id uuid, name text, email text, phone text, last_order date, now_spend numeric,
               last_year_spend numeric, lost numeric, drop_pct numeric, now_orders int, last_year_orders int,
               level text, mark text, mark_on date, action text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.sd7310_rules() j),
  w as (select (j->>'window_days')::int wd from r),
  inv as (
    select i.customer_id, i.invoice_date od, coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate) amt
    from accounting.invoices i cross join w
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
      and i.invoice_date <= current_date
      and (i.invoice_date > current_date - w.wd
           or i.invoice_date between (current_date - interval '1 year')::date - w.wd + 1 and (current_date - interval '1 year')::date)
  ),
  s as (
    select inv.customer_id, max(inv.od) last_order,
           coalesce(sum(amt) filter (where od > current_date - w.wd), 0) now_spend,
           coalesce(sum(amt) filter (where od <= (current_date - interval '1 year')::date), 0) ly_spend,
           count(distinct od) filter (where od > current_date - w.wd)::int now_orders,
           count(distinct od) filter (where od <= (current_date - interval '1 year')::date)::int ly_orders
    from inv cross join w group by inv.customer_id
  ),
  x as (
    select c.id customer_id, c.name, c.email, c.phone, s.last_order, round(s.now_spend, 2) now_spend,
           round(s.ly_spend, 2) ly_spend, round(s.ly_spend - s.now_spend, 2) lost,
           round(100 * (1 - s.now_spend / s.ly_spend), 1) drop_pct, s.now_orders, s.ly_orders,
           m.state mark, m.marked_at::date mark_on, m.until
    from s
    join accounting.customers c on c.id = s.customer_id and c.tenant_id = p_tenant and c.is_active
    left join analytics.sd7310_marks m on m.tenant_id = p_tenant and m.customer_id = s.customer_id
    cross join r
    where s.ly_orders >= (r.j->>'min_last_year_days')::int
      and s.ly_spend > 0
      and s.now_orders >= 1
      and s.last_order > current_date - (r.j->>'active_days')::int
      and s.now_spend <= s.ly_spend * (1 - (r.j->>'drop')::numeric)
  ),
  y as (
    select x.*, case when x.drop_pct >= 100 * (r.j->>'big_drop')::numeric then 'big' else 'down' end level
    from x cross join r
    where coalesce(x.mark, '') <> 'ignore'
      and not coalesce(x.mark = 'snoozed' and x.until > current_date, false)
  )
  select y.customer_id, y.name, y.email, y.phone, y.last_order, y.now_spend, y.ly_spend, y.lost, y.drop_pct,
         y.now_orders, y.ly_orders, y.level,
         case when y.mark = 'contacted' then y.mark end, case when y.mark = 'contacted' then y.mark_on end,
         case
           when y.mark = 'contacted' then 'Already contacted. Check their next orders before following up again.'
           when y.now_orders < y.ly_orders then 'They order less often than last year. Ask if part of their buying moved to someone else.'
           else 'They order as often but buy less each time. Ask what they stopped buying and whether price or range is the reason.'
         end
  from y
$$;

create or replace function analytics.sd7310_view(p_tenant uuid, p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return (
    with s as (select * from analytics.sd7310_scan(p_tenant)),
    top as (select * from s order by lost desc limit least(greatest(coalesce(p_limit, 30), 1), 200))
    select jsonb_build_object(
      'base', accounting.base_currency(p_tenant),
      'total', (select count(*) from s),
      'lost', coalesce((select sum(lost) from s), 0),
      'big', (select count(*) from s where level = 'big'),
      'customers', coalesce((select jsonb_agg(to_jsonb(top) order by top.lost desc) from top), '[]'::jsonb)));
end $$;

create or replace function analytics.sd7310_mark(p_tenant uuid, p_customer uuid, p_state text, p_days int default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_state not in ('contacted', 'snoozed', 'ignore') then raise exception 'Unknown mark' using errcode = '22023'; end if;
  if not exists (select 1 from accounting.customers c where c.id = p_customer and c.tenant_id = p_tenant) then
    raise exception 'Not found' using errcode = 'P0002';
  end if;
  if p_state = 'snoozed' and (p_days is null or p_days not between 1 and 365) then
    raise exception 'Snooze for 1 to 365 days' using errcode = '22023';
  end if;
  insert into analytics.sd7310_marks (tenant_id, customer_id, state, until, marked_by)
  values (p_tenant, p_customer, p_state, case when p_state = 'snoozed' then current_date + p_days end, (select auth.uid()))
  on conflict (tenant_id, customer_id) do update set state = excluded.state, until = excluded.until,
    marked_by = excluded.marked_by, marked_at = now();
  return analytics.sd7310_view(p_tenant);
end $$;

create or replace function analytics.sd7310_task(p_tenant uuid, p_customer uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare c record;
begin
  perform analytics.ceo_role(p_tenant);
  select * into c from analytics.sd7310_scan(p_tenant) s where s.customer_id = p_customer;
  if not found then raise exception 'That customer is not on the list' using errcode = 'P0002'; end if;
  insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
  values (p_tenant, 'task', left('Ask ' || c.name || ' why they buy less', 200),
          c.action || E'\nLast 90 days ' || round(c.now_spend) || ', same 90 days last year ' || round(c.last_year_spend)
            || ' (down ' || round(c.drop_pct) || E'%).\nFrom customer spend drop.',
          current_date + 1, (select auth.uid()), (select auth.uid()));
  return analytics.sd7310_mark(p_tenant, p_customer, 'contacted');
end $$;

-- Daily: tell owners about the three biggest drops not yet followed up (once per customer per month)
create or replace function analytics.sd7310_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int; v_base text;
begin
  for t in select distinct i.tenant_id from accounting.invoices i
           where i.invoice_date > current_date - 45 and i.status in ('sent', 'partial', 'paid') loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t), 'USD');
      for r in select * from analytics.sd7310_scan(t) c where c.mark is null order by c.lost desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left(r.name || ' is spending less', 200),
               left(r.name || ' spent ' || round(r.now_spend) || ' ' || v_base || ' in the last 90 days, against '
                    || round(r.last_year_spend) || ' in the same days last year (down ' || round(r.drop_pct) || E'%).\n' || r.action, 2000),
               '/dashboard/crm#spend-drop', 'spenddrop:' || r.customer_id || ':' || to_char(current_date, 'YYYY-MM'), 'insights'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'spend drop % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.sd7310_rules(), analytics.sd7310_scan(uuid), analytics.sd7310_tick() from public, anon, authenticated;
revoke all on function analytics.sd7310_view(uuid, int), analytics.sd7310_mark(uuid, uuid, text, int),
  analytics.sd7310_task(uuid, uuid) from public, anon;
grant execute on function analytics.sd7310_view(uuid, int), analytics.sd7310_mark(uuid, uuid, text, int),
  analytics.sd7310_task(uuid, uuid) to authenticated;

select cron.schedule('spend-drop-daily', '3 15 * * *', 'select analytics.sd7310_tick()')
 where not exists (select 1 from cron.job where jobname = 'spend-drop-daily');
