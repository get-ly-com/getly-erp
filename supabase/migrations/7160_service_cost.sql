-- 7160 Cost to Serve.
--
-- Some customers bring a healthy margin and then eat it in support. This counts, per customer, over the last 12 months:
--   tickets   chat.tickets (helpdesk) that are not tasks and not merged into another ticket. A ticket belongs to a customer
--             through its CRM contact (crm.contacts.customer_id), else through its e-mail when exactly one customer has it.
--   visits    field.jobs completed in the window that were NOT invoiced (an invoiced visit is paid for and is already in sales).
--             Time = labour minutes, else the estimate, else CS7160_DEFAULT_MINUTES (60).
--   returns   revenue.returns received or credited. Only a handling fee is counted: the credit itself is already taken off
--             profit by the margin numbers below, so it is not counted twice.
-- and sets that against the profit the customer brought in the same 12 months, reused from intelligence.customer_profit_core
-- (the True Margin Map / Profit by customer numbers, 1108 + 5342). Matched by name the same way as the customer value map
-- (5680): a name shared by two customers gets no profit rather than a wrong one.
--
-- Cost rules (the screen can change the three prices; defaults are named here):
--   ticket cost        CS7160_TICKET_COST  = 15 a ticket
--   visit cost         CS7160_HOUR_COST    = 40 an hour of uninvoiced visit time
--   return handling    CS7160_RETURN_FEE   = 10 a return
-- Flags: 'eats_profit' = profit before serving was positive and serving turns it negative; 'heavy' = serving takes 50% or more
-- of the profit; 'loss' = already losing money before serving; 'ok' otherwise; 'no_sales' = serve costs with no sales matched.
--
-- Note: Profit by customer spreads part of the year's payroll over customers with no stock cost, so some support time is
-- already inside "shared cost" there. This screen shows the support load that is visible per customer; the card says so.
--
-- Reuse: margin from customer_profit_core (5342/1108). Complaint trends (6460) looks at products, the returns analyzer (5880)
-- at product return rates, the customer value map (5680) at future value: none of them puts support load per customer against
-- margin, so no output is shared. Report only: never changes customer, item or staff records. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role). Function prefix cs7160_ is unique to this block.

-- Per customer serve load and profit. No role check (callers: the screen RPC after its check, and the daily job).
create or replace function analytics.cs7160_compute(p_tenant uuid, p_ticket_cost numeric, p_hour_cost numeric,
                                                    p_return_fee numeric, p_today date default current_date)
returns table (customer_id uuid, name text, tickets int, visits int, visit_hours numeric, returns_n int, serve_cost numeric,
               sales numeric, profit numeric, net numeric, serve_pct numeric, flag text)
language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := p_today - 365;
  v_profit jsonb;
begin
  v_profit := intelligence.customer_profit_core(p_tenant, 12, p_today);
  return query
  with cust_email as (
    select lower(btrim(c.email)) em, min(c.id::text)::uuid id
      from accounting.customers c
     where c.tenant_id = p_tenant and coalesce(btrim(c.email), '') <> ''
     group by lower(btrim(c.email)) having count(*) = 1),
  tk as (
    select coalesce(ct.customer_id, ce.id) cid, count(*)::int n
      from chat.tickets t
      left join crm.contacts ct on ct.id = t.contact_id and ct.tenant_id = p_tenant
      left join cust_email ce on ce.em = lower(btrim(t.customer_email))
     where t.tenant_id = p_tenant and t.merged_into is null and t.type <> 'task'
       and t.created_at::date > v_from and t.created_at::date <= p_today
     group by 1),
  vs as (
    select j.customer_id cid, count(*)::int n,
           sum(coalesce(nullif(j.labour_minutes, 0), nullif(j.estimated_minutes, 0), 60))::numeric / 60 hrs
      from field.jobs j
     where j.tenant_id = p_tenant and j.status = 'completed' and j.invoice_id is null and j.customer_id is not null
       and coalesce(j.completed_at, j.updated_at)::date > v_from and coalesce(j.completed_at, j.updated_at)::date <= p_today
     group by 1),
  rt as (
    select r.customer_id cid, count(*)::int n
      from revenue.returns r
     where r.tenant_id = p_tenant and r.status in ('received', 'credited') and r.customer_id is not null
       and coalesce(r.received_on, r.requested_on, r.created_at::date) > v_from
       and coalesce(r.received_on, r.requested_on, r.created_at::date) <= p_today
     group by 1),
  ids as (select cid from tk where cid is not null union select cid from vs union select cid from rt),
  load_ as (
    select ids.cid, coalesce(tk.n, 0) tickets, coalesce(vs.n, 0) visits, coalesce(vs.hrs, 0) hrs, coalesce(rt.n, 0) rets
      from ids left join tk on tk.cid = ids.cid left join vs on vs.cid = ids.cid left join rt on rt.cid = ids.cid),
  -- same naming rule as customer_profit (5680 did the same), so each profit row maps back to one customer id
  names as (
    select i.customer_id, min(coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer')) pname
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > v_from and i.customer_id is not null
     group by i.customer_id),
  prof as (
    select x.customer, x.sales, x.profit
      from jsonb_to_recordset(coalesce(v_profit->'customers', '[]'::jsonb)) as x(customer text, sales numeric, profit numeric)),
  mrg as (
    select n.customer_id, p.sales, p.profit
      from names n join prof p on p.customer = n.pname
     where (select count(*) from names n2 where n2.pname = n.pname) = 1
       and (select count(*) from prof p2 where p2.customer = n.pname) = 1),
  calc as (
    select l.*, c.name cname, m.sales, m.profit,
           round(l.tickets * p_ticket_cost + l.hrs * p_hour_cost + l.rets * p_return_fee, 2) cost
      from load_ l
      join accounting.customers c on c.id = l.cid and c.tenant_id = p_tenant
      left join mrg m on m.customer_id = l.cid)
  select calc.cid, calc.cname, calc.tickets, calc.visits, round(calc.hrs, 1), calc.rets, calc.cost,
         calc.sales, calc.profit, round(calc.profit - calc.cost, 2),
         case when calc.profit > 0 then round(calc.cost / calc.profit * 100, 1) end,
         case when calc.profit is null then 'no_sales'
              when calc.profit <= 0 then 'loss'
              when calc.profit - calc.cost < 0 then 'eats_profit'
              when calc.cost >= calc.profit * 0.5 then 'heavy'
              else 'ok' end
    from calc
   where calc.cost > 0;
end $$;

-- What the screen reads.
create or replace function analytics.service_cost_map(p_tenant uuid, p_ticket_cost numeric default 15,
                                                      p_hour_cost numeric default 40, p_return_fee numeric default 10)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  if p_ticket_cost is null or p_hour_cost is null or p_return_fee is null
     or p_ticket_cost < 0 or p_hour_cost < 0 or p_return_fee < 0
     or p_ticket_cost > 100000 or p_hour_cost > 100000 or p_return_fee > 100000 then
    raise exception 'Costs must be between 0 and 100000' using errcode = '22023';
  end if;
  with r as (select * from analytics.cs7160_compute(p_tenant, p_ticket_cost, p_hour_cost, p_return_fee, current_date))
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'costs', jsonb_build_object('ticket', p_ticket_cost, 'hour', p_hour_cost, 'return', p_return_fee),
    'totals', jsonb_build_object(
       'customers', count(*), 'serve_cost', coalesce(round(sum(serve_cost), 2), 0),
       'tickets', coalesce(sum(tickets), 0), 'visits', coalesce(sum(visits), 0), 'returns', coalesce(sum(returns_n), 0),
       'eats_profit', count(*) filter (where flag = 'eats_profit'), 'heavy', count(*) filter (where flag = 'heavy'),
       'loss', count(*) filter (where flag = 'loss'), 'no_sales', count(*) filter (where flag = 'no_sales')),
    'customers', coalesce(jsonb_agg(jsonb_build_object(
       'id', customer_id, 'name', name, 'tickets', tickets, 'visits', visits, 'visit_hours', visit_hours, 'returns', returns_n,
       'serve_cost', serve_cost, 'sales', sales, 'profit', profit, 'net', net, 'serve_pct', serve_pct, 'flag', flag)
       order by case flag when 'eats_profit' then 1 when 'heavy' then 2 when 'loss' then 3 when 'no_sales' then 4 else 5 end,
                serve_cost desc, customer_id), '[]'::jsonb))
    into v_out from r;
  return v_out;
end $$;

-- Daily: tell owners, once a month per customer, when serving a customer turns their profit into a loss.
create or replace function analytics.cs7160_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0;
begin
  for t in
    select tenant_id from chat.tickets where created_at > now() - interval '365 days' and type <> 'task'
    union select tenant_id from field.jobs where status = 'completed' and invoice_id is null and updated_at > now() - interval '365 days'
    union select tenant_id from revenue.returns where status in ('received', 'credited') and created_at > now() - interval '365 days'
  loop
    begin
      for c in select * from analytics.cs7160_compute(t.tenant_id, 15, 40, 10, current_date) where flag = 'eats_profit' loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Costs more to serve than they bring: ' || left(c.name, 150),
               left(c.name || ' brought ' || round(c.profit) || ' profit in the last 12 months, but ' || c.tickets || ' tickets, '
                    || c.visits || ' unbilled visits and ' || c.returns_n || ' returns cost about ' || round(c.serve_cost)
                    || '. Review their price or service terms.', 2000),
               '/dashboard/analytics/customer-profit#service-cost',
               'svccost:' || c.customer_id || ':' || to_char(current_date, 'YYYY-MM'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'cs7160_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'cs7160_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.cs7160_compute(uuid, numeric, numeric, numeric, date), analytics.cs7160_tick() from public, anon, authenticated;
revoke all on function analytics.service_cost_map(uuid, numeric, numeric, numeric) from public, anon;
grant execute on function analytics.service_cost_map(uuid, numeric, numeric, numeric) to authenticated;

select cron.schedule('service-cost-daily', '18 14 * * *', 'select analytics.cs7160_tick()')
 where not exists (select 1 from cron.job where jobname = 'service-cost-daily');
