-- 6980 One-order customers.
--
-- Most lost customers are lost after the FIRST order: they bought once and nobody asked them back. This lists the
-- customers who have exactly one order day (accounting.invoices: sent, partly paid and paid ones) and when to follow up.
-- The follow-up date is the company's own normal wait before a second order: the middle gap between first and second
-- order day among its customers who did come back (needs 5 of them; otherwise 30 days), kept between 7 and 120 days.
--   soon  - not at the follow-up date yet (shown with the date, so a thank-you can go out)
--   now   - past the follow-up date and under 2x it: the best time to ask for the second order
--   cold  - 2x or more: a last try
-- Customers newer than 7 days or older than 365 days are left out, and so is anyone with a draft invoice newer than
-- their order (a second order is on its way). The card also shows the repeat rate: of the customers whose first order
-- was 30 to 365 days ago, how many came back.
--
-- No overlap: the churn radar (5600) needs 4+ orders and reorder due (6600) needs 3+, so neither ever sees a
-- one-order customer. Same mark / task / notification shape as those two. Rules only, no AI. One small table.
-- Owners, admins and accountants (analytics.ceo_role).

create table if not exists analytics.fo6980_marks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null,
  state text not null check (state in ('contacted', 'snoozed', 'ignore')),
  until date,
  note text check (note is null or length(note) <= 500),
  marked_by uuid not null, marked_at timestamptz not null default now(),
  primary key (tenant_id, customer_id),
  check ((state = 'snoozed') = (until is not null))
);
alter table analytics.fo6980_marks enable row level security;
revoke all on analytics.fo6980_marks from public, anon, authenticated;

-- Rule thresholds in one place
create or replace function analytics.fo6980_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"min_age_days":7,"max_age_days":365,"default_wait":30,"min_wait":7,"max_wait":120,"min_returners":5,"cold":2.0}'::jsonb
$$;

-- Order days per customer (one row per customer and day), shared by the scan and the stats
create or replace function analytics.fo6980_days(p_tenant uuid)
returns table (customer_id uuid, od date, amt numeric, n int)
language sql stable security definer set search_path to '' as $$
  with d as (
    select i.customer_id, i.invoice_date od, sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)) amt
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.customer_id is not null
      and i.status in ('sent', 'partial', 'paid') and i.invoice_date <= current_date
    group by 1, 2
  )
  select d.customer_id, d.od, d.amt, (row_number() over (partition by d.customer_id order by d.od))::int from d
$$;

-- The company's normal wait before a second order, and its repeat rate
create or replace function analytics.fo6980_stats(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  with r as (select analytics.fo6980_rules() j),
  d as (select * from analytics.fo6980_days(p_tenant)),
  f as (select customer_id, max(od) filter (where n = 1) first_od, max(od) filter (where n = 2) second_od from d group by 1),
  w as (select count(*) returners, percentile_cont(0.5) within group (order by second_od - first_od) mid
        from f where second_od is not null and first_od > current_date - 730),
  c as (select count(*) cohort, count(*) filter (where second_od is not null) came_back
        from f where first_od between current_date - 365 and current_date - 30)
  select jsonb_build_object(
    'wait', case when w.returners >= (r.j->>'min_returners')::int
                 then least(greatest(round(w.mid)::int, (r.j->>'min_wait')::int), (r.j->>'max_wait')::int)
                 else (r.j->>'default_wait')::int end,
    'wait_from', case when w.returners >= (r.j->>'min_returners')::int then 'yours' else 'default' end,
    'returners', w.returners, 'cohort', c.cohort, 'came_back', c.came_back,
    'repeat_rate', case when c.cohort > 0 then round(100.0 * c.came_back / c.cohort, 1) end)
  from w, c, r
$$;

-- The scan itself (no login check: called by the checked wrappers and by the daily job)
create or replace function analytics.fo6980_scan(p_tenant uuid)
returns table (customer_id uuid, name text, email text, phone text, first_order date, order_value numeric, days_since int,
               follow_up_on date, stage text, owed numeric, mark text, mark_on date, action text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.fo6980_rules() j),
  st as (select (analytics.fo6980_stats(p_tenant)->>'wait')::int wait),
  d as (select * from analytics.fo6980_days(p_tenant)),
  one as (select customer_id, max(od) od, max(amt) amt from d group by customer_id having count(*) = 1),
  bal as (
    select i.customer_id, sum(i.base_amount - i.base_settled) owed
    from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial') group by 1
  ),
  x as (
    select c.id customer_id, c.name, c.email, c.phone, one.od first_order, round(one.amt, 2) order_value,
           (current_date - one.od) days_since, one.od + st.wait follow_up_on,
           case when current_date < one.od + st.wait then 'soon'
                when current_date - one.od >= st.wait * (r.j->>'cold')::numeric then 'cold' else 'now' end stage,
           round(greatest(coalesce(bal.owed, 0), 0), 2) owed,
           m.state mark, m.marked_at::date mark_on, m.until
    from one cross join st cross join r
    join accounting.customers c on c.id = one.customer_id and c.tenant_id = p_tenant and c.is_active
    left join bal on bal.customer_id = one.customer_id
    left join analytics.fo6980_marks m on m.tenant_id = p_tenant and m.customer_id = one.customer_id
    where (current_date - one.od) between (r.j->>'min_age_days')::int and (r.j->>'max_age_days')::int
      and not exists (select 1 from accounting.invoices dr where dr.tenant_id = p_tenant and dr.customer_id = one.customer_id
                        and dr.status = 'draft' and dr.created_at::date >= one.od)
  )
  select x.customer_id, x.name, x.email, x.phone, x.first_order, x.order_value, x.days_since, x.follow_up_on, x.stage,
         x.owed, case when x.mark = 'contacted' then x.mark end, case when x.mark = 'contacted' then x.mark_on end,
         case
           when x.owed > 0 then 'Their first invoice is still open. Check they were happy and help them settle it, then ask about the next order.'
           when x.mark = 'contacted' then 'Already contacted. If nothing comes in a week, follow up once more.'
           when x.stage = 'soon' then 'Send a thank-you and ask how the first order went. Follow up for a second order on '
                || to_char(x.follow_up_on, 'FMDD Mon') || '.'
           when x.stage = 'now' then 'Call or message now: ask how it went and offer to repeat their order of about '
                || round(x.order_value) || '.'
           else 'It has been a while. One last friendly try with a reason to come back, then let it go.'
         end
  from x
  where coalesce(x.mark, '') <> 'ignore'
    and not coalesce(x.mark = 'snoozed' and x.until > current_date, false)
$$;

-- What the screen shows: follow up now first, then cold, then soon; biggest first orders first
create or replace function analytics.one_order_customers(p_tenant uuid, p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return (
    with s as (select *, case stage when 'now' then 1 when 'cold' then 2 else 3 end so from analytics.fo6980_scan(p_tenant)),
    top as (select * from s order by so, order_value desc, days_since desc limit least(greatest(coalesce(p_limit, 30), 1), 200))
    select jsonb_build_object(
      'base', accounting.base_currency(p_tenant),
      'stats', analytics.fo6980_stats(p_tenant),
      'total', (select count(*) from s),
      'value', coalesce((select sum(order_value) from s where stage <> 'soon'), 0),
      'by_stage', (select jsonb_build_object('soon', count(*) filter (where stage = 'soon'),
                                             'now', count(*) filter (where stage = 'now'),
                                             'cold', count(*) filter (where stage = 'cold')) from s),
      'customers', coalesce((select jsonb_agg(to_jsonb(top) - 'so' order by top.so, top.order_value desc, top.days_since desc) from top), '[]'::jsonb)));
end $$;

-- Mark one: contacted, snoozed for N days, or never flag
create or replace function analytics.fo6980_mark(p_tenant uuid, p_customer uuid, p_state text, p_days int default null, p_note text default null)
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
  insert into analytics.fo6980_marks (tenant_id, customer_id, state, until, note, marked_by)
  values (p_tenant, p_customer, p_state, case when p_state = 'snoozed' then current_date + p_days end,
          left(nullif(btrim(p_note), ''), 500), (select auth.uid()))
  on conflict (tenant_id, customer_id) do update set state = excluded.state, until = excluded.until, note = excluded.note,
    marked_by = excluded.marked_by, marked_at = now();
  return analytics.one_order_customers(p_tenant);
end $$;

-- Put the follow-up on the user's own activity list, due on the follow-up date (tomorrow if that has passed)
create or replace function analytics.fo6980_task(p_tenant uuid, p_customer uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare c record;
begin
  perform analytics.ceo_role(p_tenant);
  select * into c from analytics.fo6980_scan(p_tenant) s where s.customer_id = p_customer;
  if not found then raise exception 'That customer is not on the list' using errcode = 'P0002'; end if;
  insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
  values (p_tenant, 'task', left('Ask ' || c.name || ' for a second order', 200),
          c.action || E'\nFirst and only order ' || to_char(c.first_order, 'FMDD Mon YYYY') || ' (' || c.days_since
            || E' days ago).\nFrom One-order customers.',
          greatest(c.follow_up_on, current_date + 1), (select auth.uid()), (select auth.uid()));
  return analytics.fo6980_mark(p_tenant, p_customer, 'contacted', null, 'Follow-up task created');
end $$;

-- Daily (p_only: one company, for testing): tell owners about the biggest new customers who reached the follow-up date (three a day, once per customer)
create or replace function analytics.fo6980_tick(p_only uuid default null)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int; v_base text;
begin
  for t in select distinct i.tenant_id from accounting.invoices i
           where i.invoice_date > current_date - 365 and i.status in ('sent', 'partial', 'paid')
             and (p_only is null or i.tenant_id = p_only) loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t), 'USD');
      for r in select * from analytics.fo6980_scan(t) c where c.stage = 'now' and c.mark is null
               order by c.order_value desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left('Ask ' || r.name || ' for a second order', 200),
               left(r.name || ' ordered once, ' || r.days_since || ' days ago (about ' || round(r.order_value) || ' ' || v_base
                    || E'), and has not been back.\n' || r.action, 2000),
               '/dashboard/crm#one-order', 'fo6980:' || r.customer_id || ':' || r.first_order, 'insights'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'one-order customers % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.fo6980_rules(), analytics.fo6980_days(uuid), analytics.fo6980_stats(uuid),
  analytics.fo6980_scan(uuid), analytics.fo6980_tick(uuid) from public, anon, authenticated;
revoke all on function analytics.one_order_customers(uuid, int), analytics.fo6980_mark(uuid, uuid, text, int, text),
  analytics.fo6980_task(uuid, uuid) from public, anon;
grant execute on function analytics.one_order_customers(uuid, int), analytics.fo6980_mark(uuid, uuid, text, int, text),
  analytics.fo6980_task(uuid, uuid) to authenticated;

select cron.schedule('one-order-customers-daily', '24 13 * * *', 'select analytics.fo6980_tick()')
 where not exists (select 1 from cron.job where jobname = 'one-order-customers-daily');
