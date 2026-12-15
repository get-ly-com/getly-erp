-- 5600 Churn radar.
--
-- Every customer has their own buying rhythm: some order weekly, some every quarter. A customer who has gone quiet for
-- much longer than THEIR usual gap is slipping away, long before anyone notices, and what they were worth is the money
-- at risk. The radar reads accounting.invoices (sent, partly paid and paid ones), takes the middle gap between a
-- customer's order days, and flags the ones whose current silence is 1.5x that gap or more (and at least 14 days).
-- Each gets a plain win-back action by rule, and the owner can mark one contacted, snooze it, or say "never flag them".
-- A daily job nudges owners about the biggest quiet ones. Rules only, no AI. Reuses existing tables, adds one small one.

create table if not exists analytics.churn_marks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null,
  state text not null check (state in ('contacted', 'snoozed', 'ignore')),
  until date,
  note text check (note is null or length(note) <= 500),
  marked_by uuid not null, marked_at timestamptz not null default now(),
  primary key (tenant_id, customer_id),
  check ((state = 'snoozed') = (until is not null))
);
alter table analytics.churn_marks enable row level security;
revoke all on analytics.churn_marks from public, anon, authenticated;

-- Rule thresholds in one place
create or replace function analytics.churn_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"min_orders":4,"slipping":1.5,"late":2.5,"quiet":4,"min_days":14,"forget_after_days":540}'::jsonb
$$;

-- The scan itself (no login check: called by the checked wrappers and by the daily job)
create or replace function analytics.churn_scan(p_tenant uuid)
returns table (customer_id uuid, name text, email text, phone text, orders int, usual_gap numeric, last_order date,
               days_quiet int, ratio numeric, level text, usual_order numeric, yearly_value numeric,
               owed numeric, owed_late numeric, mark text, mark_on date, action text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.churn_rules() j),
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
           avg(amt) filter (where rn <= 5) usual_order
    from g group by customer_id
  ),
  yv as (
    select g.customer_id, sum(g.amt) yearly
    from g join s on s.customer_id = g.customer_id
    where g.od > s.last_order - 365 group by g.customer_id
  ),
  bal as (
    select i.customer_id,
           sum(i.base_amount - i.base_settled) owed,
           sum(i.base_amount - i.base_settled) filter (where i.due_date < current_date) owed_late
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial') group by i.customer_id
  ),
  x as (
    select c.id customer_id, c.name, c.email, c.phone, s.orders, round(s.usual_gap, 1) usual_gap, s.last_order,
           (current_date - s.last_order) days_quiet,
           round((current_date - s.last_order) / greatest(s.usual_gap, 7), 1) ratio,
           round(s.usual_order, 2) usual_order, round(yv.yearly, 2) yearly_value,
           round(greatest(coalesce(bal.owed, 0), 0), 2) owed, round(greatest(coalesce(bal.owed_late, 0), 0), 2) owed_late,
           m.state mark, m.marked_at::date mark_on, m.until
    from s
    join accounting.customers c on c.id = s.customer_id and c.tenant_id = p_tenant and c.is_active
    join yv on yv.customer_id = s.customer_id
    left join bal on bal.customer_id = s.customer_id
    left join analytics.churn_marks m on m.tenant_id = p_tenant and m.customer_id = s.customer_id
    cross join r
    where s.orders >= (r.j->>'min_orders')::int
      and s.usual_gap is not null
      and (current_date - s.last_order) >= (r.j->>'min_days')::int
      and (current_date - s.last_order) <= (r.j->>'forget_after_days')::int
      and (current_date - s.last_order) >= greatest(s.usual_gap, 7) * (r.j->>'slipping')::numeric
  ),
  y as (
    select x.*, case when x.ratio >= (r.j->>'quiet')::numeric then 'quiet'
                     when x.ratio >= (r.j->>'late')::numeric then 'late' else 'slipping' end level
    from x cross join r
    -- a mark only counts while there is no newer order than the mark; snoozes end on their date
    where coalesce(x.mark, '') <> 'ignore'
      and not coalesce(x.mark = 'snoozed' and x.until > current_date, false)
      and not coalesce(x.mark = 'contacted' and x.mark_on < x.last_order, false)
  )
  select y.customer_id, y.name, y.email, y.phone, y.orders, y.usual_gap, y.last_order, y.days_quiet, y.ratio, y.level,
         y.usual_order, y.yearly_value, y.owed, y.owed_late,
         case when y.mark = 'contacted' then y.mark end, case when y.mark = 'contacted' then y.mark_on end,
         case
           when y.owed_late > 0 then 'They have an unpaid invoice past its date. Sort that out kindly first, then ask how things are.'
           when y.mark = 'contacted' and y.level = 'quiet' then 'Already contacted with no order since. Try a different way (call if you wrote), or offer a reason to come back.'
           when y.mark = 'contacted' then 'Already contacted. Give it a few days, then follow up once.'
           when y.level = 'quiet' then 'Call the owner. Ask what changed, and offer something on their usual order of about '
                 || round(y.usual_order) || ' to bring them back.'
           when y.level = 'late' then 'Phone or message them this week. Ask if they need anything, and remind them of their usual order.'
           else 'Send a friendly check-in. They normally order every ' || round(y.usual_gap) || ' days and it has been ' || y.days_quiet || '.'
         end
  from y
$$;

-- What the screen shows: the biggest first, with totals and the company currency
create or replace function analytics.churn_radar(p_tenant uuid, p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return (
    with s as (select * from analytics.churn_scan(p_tenant)),
    top as (select * from s order by yearly_value desc, days_quiet desc limit least(greatest(coalesce(p_limit, 30), 1), 200))
    select jsonb_build_object(
      'base', accounting.base_currency(p_tenant),
      'total', (select count(*) from s),
      'at_risk', coalesce((select sum(yearly_value) from s), 0),
      'by_level', (select jsonb_build_object('slipping', count(*) filter (where level = 'slipping'),
                                             'late', count(*) filter (where level = 'late'),
                                             'quiet', count(*) filter (where level = 'quiet')) from s),
      'customers', coalesce((select jsonb_agg(to_jsonb(top) order by top.yearly_value desc, top.days_quiet desc) from top), '[]'::jsonb)));
  end;
$$;

-- Mark one: contacted (stays on the list, shown as followed up), snoozed for N days, or never flag
create or replace function analytics.churn_mark(p_tenant uuid, p_customer uuid, p_state text, p_days int default null, p_note text default null)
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
  insert into analytics.churn_marks (tenant_id, customer_id, state, until, note, marked_by)
  values (p_tenant, p_customer, p_state, case when p_state = 'snoozed' then current_date + p_days end,
          left(nullif(btrim(p_note), ''), 500), (select auth.uid()))
  on conflict (tenant_id, customer_id) do update set state = excluded.state, until = excluded.until, note = excluded.note,
    marked_by = excluded.marked_by, marked_at = now();
  return analytics.churn_radar(p_tenant);
end $$;

-- Put the win-back call on the owner's own activity list
create or replace function analytics.churn_task(p_tenant uuid, p_customer uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare c record;
begin
  perform analytics.ceo_role(p_tenant);
  select * into c from analytics.churn_scan(p_tenant) s where s.customer_id = p_customer;
  if not found then raise exception 'That customer is not on the radar' using errcode = 'P0002'; end if;
  insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
  values (p_tenant, 'task', left('Win back ' || c.name, 200),
          c.action || E'\nOrders about every ' || round(c.usual_gap) || ' days; last order ' || to_char(c.last_order, 'FMDD Mon YYYY')
            || ' (' || c.days_quiet || E' days ago).\nFrom the churn radar.',
          current_date + 1, (select auth.uid()), (select auth.uid()));
  return analytics.churn_mark(p_tenant, p_customer, 'contacted', null, 'Win-back task created');
end $$;

-- Daily: tell owners about the biggest customers who have gone late or quiet (three a day at most, never the same one twice)
create or replace function analytics.churn_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int; v_base text;
begin
  for t in select distinct i.tenant_id from accounting.invoices i where i.invoice_date > current_date - 540 and i.status in ('sent', 'partial', 'paid') loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t), 'USD');
      for r in select * from analytics.churn_scan(t) c where c.level in ('late', 'quiet') and c.mark is null
               order by c.yearly_value desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left(r.name || ' has gone quiet', 200),
               left(r.name || ' usually orders every ' || round(r.usual_gap) || ' days and it has been ' || r.days_quiet
                    || '. Worth about ' || round(r.yearly_value) || ' ' || v_base || E' a year.\n' || r.action, 2000),
               '/dashboard/crm#churn', 'churn:' || r.customer_id || ':' || r.last_order, 'insights'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'churn radar % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.churn_rules(), analytics.churn_scan(uuid), analytics.churn_tick() from public, anon, authenticated;
revoke all on function analytics.churn_radar(uuid, int), analytics.churn_mark(uuid, uuid, text, int, text),
  analytics.churn_task(uuid, uuid) from public, anon;
grant execute on function analytics.churn_radar(uuid, int), analytics.churn_mark(uuid, uuid, text, int, text),
  analytics.churn_task(uuid, uuid) to authenticated;

select cron.schedule('churn-radar-daily', '30 6 * * *', 'select analytics.churn_tick()')
 where not exists (select 1 from cron.job where jobname = 'churn-radar-daily');
