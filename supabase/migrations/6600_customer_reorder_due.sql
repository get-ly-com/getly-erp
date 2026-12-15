-- 6600 Customer reorder due.
--
-- Every customer has their own reorder rhythm. This reads accounting.invoices (sent, partly paid and paid ones), takes
-- the middle gap between a customer's order days, and lists the customers whose silence has now reached that gap: they
-- are due to order again. Each shows the date they were expected, how many days past it they are, and the expected
-- order value (the middle of their last five orders), so the owner can see the money waiting on a phone call.
-- Two steps: "due" (1x to under 1.5x their gap) and "overdue" (1.5x to under 2.5x). Beyond 2.5x a customer is lapsing,
-- which is the churn radar's job (5600), so they are left out here. A customer who already has a draft invoice
-- newer than their last order is on their way and is skipped. Owners can add a call task, mark contacted, snooze or
-- never flag. A daily job tells owners about the biggest steady-rhythm customers who are due. Rules only, no AI.

create table if not exists analytics.rod_marks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null,
  state text not null check (state in ('contacted', 'snoozed', 'ignore')),
  until date,
  note text check (note is null or length(note) <= 500),
  marked_by uuid not null, marked_at timestamptz not null default now(),
  primary key (tenant_id, customer_id),
  check ((state = 'snoozed') = (until is not null))
);
alter table analytics.rod_marks enable row level security;
revoke all on analytics.rod_marks from public, anon, authenticated;

-- Rule thresholds in one place
create or replace function analytics.rod_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"min_orders":3,"due":1.0,"overdue":1.5,"lapsed":2.5,"min_gap":7,"forget_after_days":540,"steady_spread":2.0}'::jsonb
$$;

-- The scan itself (no login check: called by the checked wrappers and by the daily job)
create or replace function analytics.rod_scan(p_tenant uuid)
returns table (customer_id uuid, name text, email text, phone text, orders int, usual_gap numeric, last_order date,
               expected_on date, days_over int, days_quiet int, ratio numeric, level text, rhythm text,
               expected_value numeric, mark text, mark_on date, action text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.rod_rules() j),
  inv as (
    select i.customer_id, i.invoice_date od,
           coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate) amt
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.invoice_date <= current_date
  ),
  d as (select customer_id, od, sum(amt) amt from inv group by 1, 2),
  g as (
    select customer_id, od, amt,
           od - lag(od) over (partition by customer_id order by od) gap,
           row_number() over (partition by customer_id order by od desc) rn
    from d
  ),
  s as (
    select customer_id, count(*)::int orders, max(od) last_order,
           (percentile_cont(0.5) within group (order by gap) filter (where gap is not null))::numeric usual_gap,
           (percentile_cont(0.75) within group (order by gap) filter (where gap is not null))::numeric slow_gap,
           (percentile_cont(0.5) within group (order by amt) filter (where rn <= 5))::numeric expected_value
    from g group by customer_id
  ),
  x as (
    select c.id customer_id, c.name, c.email, c.phone, s.orders, round(s.usual_gap, 1) usual_gap, s.last_order,
           s.last_order + round(greatest(s.usual_gap, (r.j->>'min_gap')::numeric))::int expected_on,
           (current_date - s.last_order) days_quiet,
           round((current_date - s.last_order) / greatest(s.usual_gap, (r.j->>'min_gap')::numeric), 2) ratio,
           case when s.slow_gap <= s.usual_gap * (r.j->>'steady_spread')::numeric then 'steady' else 'varies' end rhythm,
           round(s.expected_value, 2) expected_value,
           m.state mark, m.marked_at::date mark_on, m.until
    from s
    join accounting.customers c on c.id = s.customer_id and c.tenant_id = p_tenant and c.is_active
    left join analytics.rod_marks m on m.tenant_id = p_tenant and m.customer_id = s.customer_id
    cross join r
    where s.orders >= (r.j->>'min_orders')::int
      and s.usual_gap is not null
      and (current_date - s.last_order) <= (r.j->>'forget_after_days')::int
      and (current_date - s.last_order) >= greatest(s.usual_gap, (r.j->>'min_gap')::numeric) * (r.j->>'due')::numeric
      and (current_date - s.last_order) <  greatest(s.usual_gap, (r.j->>'min_gap')::numeric) * (r.j->>'lapsed')::numeric
      -- already on the way: a draft invoice newer than the last order
      and not exists (select 1 from accounting.invoices di
                      where di.tenant_id = p_tenant and di.customer_id = s.customer_id and di.status = 'draft'
                        and di.invoice_date >= s.last_order)
  ),
  y as (
    select x.*, case when x.ratio >= (r.j->>'overdue')::numeric then 'overdue' else 'due' end level
    from x cross join r
    -- a mark only counts while there is no newer order than the mark; snoozes end on their date
    where coalesce(x.mark, '') <> 'ignore'
      and not coalesce(x.mark = 'snoozed' and x.until > current_date, false)
      and not coalesce(x.mark = 'contacted' and x.mark_on < x.last_order, false)
  )
  select y.customer_id, y.name, y.email, y.phone, y.orders, y.usual_gap, y.last_order, y.expected_on,
         (current_date - y.expected_on), y.days_quiet, y.ratio, y.level, y.rhythm, y.expected_value,
         case when y.mark = 'contacted' then y.mark end, case when y.mark = 'contacted' then y.mark_on end,
         case
           when y.mark = 'contacted' and y.level = 'overdue' then 'Already contacted with no order since. Call rather than write, and ask what they need.'
           when y.mark = 'contacted' then 'Already contacted. Give it a few days, then follow up once.'
           when y.level = 'overdue' then 'Phone them this week. They normally reorder every ' || round(y.usual_gap)
                 || ' days and it has been ' || y.days_quiet || '. Offer their usual order of about ' || round(y.expected_value) || '.'
           else 'Send a quick message: "Time for your usual?" They normally reorder every ' || round(y.usual_gap) || ' days.'
         end
  from y
$$;

-- What the screen shows: the biggest expected order first, with totals and the company currency
create or replace function analytics.customer_reorder_due(p_tenant uuid, p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return (
    with s as (select * from analytics.rod_scan(p_tenant)),
    top as (select * from s order by expected_value desc, days_over desc limit least(greatest(coalesce(p_limit, 30), 1), 200))
    select jsonb_build_object(
      'base', accounting.base_currency(p_tenant),
      'total', (select count(*) from s),
      'at_risk', coalesce((select sum(expected_value) from s), 0),
      'by_level', (select jsonb_build_object('due', count(*) filter (where level = 'due'),
                                             'overdue', count(*) filter (where level = 'overdue')) from s),
      'customers', coalesce((select jsonb_agg(to_jsonb(top) order by top.expected_value desc, top.days_over desc) from top), '[]'::jsonb)));
  end;
$$;

-- Mark one: contacted (stays on the list, shown as followed up), snoozed for N days, or never flag
create or replace function analytics.rod_mark(p_tenant uuid, p_customer uuid, p_state text, p_days int default null, p_note text default null)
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
  insert into analytics.rod_marks (tenant_id, customer_id, state, until, note, marked_by)
  values (p_tenant, p_customer, p_state, case when p_state = 'snoozed' then current_date + p_days end,
          left(nullif(btrim(p_note), ''), 500), (select auth.uid()))
  on conflict (tenant_id, customer_id) do update set state = excluded.state, until = excluded.until, note = excluded.note,
    marked_by = excluded.marked_by, marked_at = now();
  return analytics.customer_reorder_due(p_tenant, 100);
end $$;

-- Put the reorder call on the owner's own activity list
create or replace function analytics.rod_task(p_tenant uuid, p_customer uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare c record;
begin
  perform analytics.ceo_role(p_tenant);
  select * into c from analytics.rod_scan(p_tenant) s where s.customer_id = p_customer;
  if not found then raise exception 'That customer is not due to reorder' using errcode = 'P0002'; end if;
  insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
  values (p_tenant, 'task', left('Reorder call: ' || c.name, 200),
          c.action || E'\nOrders about every ' || round(c.usual_gap) || ' days; last order ' || to_char(c.last_order, 'FMDD Mon YYYY')
            || ' (' || c.days_quiet || E' days ago).\nFrom Customer Reorder Due.',
          current_date + 1, (select auth.uid()), (select auth.uid()));
  return analytics.rod_mark(p_tenant, p_customer, 'contacted', null, 'Reorder task created');
end $$;

-- Daily: tell owners about the biggest steady customers who are due (three a day at most, never the same one twice)
create or replace function analytics.rod_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int; v_base text;
begin
  for t in select distinct i.tenant_id from accounting.invoices i where i.invoice_date > current_date - 540 and i.status in ('sent', 'partial', 'paid') loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t), 'USD');
      for r in select * from analytics.rod_scan(t) c where c.rhythm = 'steady' and c.mark is null
               order by c.expected_value desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left(r.name || ' is due to reorder', 200),
               left(r.name || ' usually orders every ' || round(r.usual_gap) || ' days and it has been ' || r.days_quiet
                    || '. Expected order about ' || round(r.expected_value) || ' ' || v_base || E'.\n' || r.action, 2000),
               '/dashboard/crm#reorder-due', 'rod:' || r.customer_id || ':' || r.last_order, 'insights'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'reorder due % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.rod_rules(), analytics.rod_scan(uuid), analytics.rod_tick() from public, anon, authenticated;
revoke all on function analytics.customer_reorder_due(uuid, int), analytics.rod_mark(uuid, uuid, text, int, text),
  analytics.rod_task(uuid, uuid) from public, anon;
grant execute on function analytics.customer_reorder_due(uuid, int), analytics.rod_mark(uuid, uuid, text, int, text),
  analytics.rod_task(uuid, uuid) to authenticated;

select cron.schedule('reorder-due-daily', '30 11 * * *', 'select analytics.rod_tick()')
 where not exists (select 1 from cron.job where jobname = 'reorder-due-daily');
