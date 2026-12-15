-- 7100 Broken pay promises.
--
-- Collections (1101, 20261123000001_collections_chase) already records promises to pay in accounting.payment_promises
-- and its checker (accounting.coll_check_promises) marks each one kept or broken. The chase list uses the broken count
-- only to rank today's calls. This answers the owner's question behind it: "which customers promised to pay by a date
-- and did not, how much is short, and who does it again and again?"
--
-- Rules (no AI):
--   broken    a promise the checker marked 'broken', or an 'open' promise whose date plus the company's grace days
--             (collection_settings.promise_grace_days, default 1, the same grace the checker uses) has passed and the
--             checker has not run yet. Cancelled promises are left out.
--   short     amount promised - amount received by the time it broke (payment_promises.received).
--   repeat    a customer with 2 or more broken promises in the last 365 days.
-- Report only: nothing is written to promises, customers or invoices. Read access: owners, admins and accountants
-- (analytics.ceo_role), like the other money cards. Function prefix pb7100_ is unique to this block.

create or replace function analytics.pb7100_build(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_grace int := coalesce((select s.promise_grace_days from accounting.collection_settings s where s.tenant_id = p_tenant), 1);
  v_cur text := accounting.base_currency(p_tenant);
  v_since date := p_today - 365;
  v_rows jsonb;
  v_tot jsonb;
begin
  with pr as (
    select p.id, p.customer_id, p.promised_date, p.amount, p.received, p.status,
           (p.status = 'broken' or (p.status = 'open' and p_today > p.promised_date + v_grace)) as is_broken
      from accounting.payment_promises p
     where p.tenant_id = p_tenant and p.status <> 'cancelled' and p.promised_date >= v_since and p.promised_date <= p_today
  ), cust as (
    select pr.customer_id,
           count(*) filter (where is_broken) as broken,
           count(*) filter (where status = 'kept') as kept,
           coalesce(sum(amount) filter (where is_broken), 0) as promised,
           coalesce(sum(greatest(amount - received, 0)) filter (where is_broken), 0) as short,
           max(promised_date) filter (where is_broken) as last_broken_on,
           count(*) filter (where is_broken and status = 'open') as not_checked
      from pr group by pr.customer_id
    having count(*) filter (where is_broken) > 0
  ), owed as (
    select i.customer_id, sum(i.base_amount - i.base_settled) as owed
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial') and i.customer_id in (select customer_id from cust)
     group by i.customer_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'customer_id', c.customer_id, 'customer', cu.name,
           'broken', c.broken, 'kept', c.kept, 'repeat', c.broken >= 2,
           'promised', round(c.promised, 2), 'short', round(c.short, 2),
           'owed_now', round(coalesce(o.owed, 0), 2),
           'last_broken_on', c.last_broken_on, 'days_since', p_today - c.last_broken_on,
           'not_checked', c.not_checked)
         order by c.broken desc, c.short desc, cu.name), '[]'::jsonb),
         jsonb_build_object(
           'customers', count(*), 'repeat_customers', count(*) filter (where c.broken >= 2),
           'broken', coalesce(sum(c.broken), 0), 'short', round(coalesce(sum(c.short), 0), 2),
           'kept', coalesce(sum(c.kept), 0))
    into v_rows, v_tot
    from cust c
    join accounting.customers cu on cu.id = c.customer_id
    left join owed o on o.customer_id = c.customer_id;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'since', v_since, 'grace_days', v_grace,
    'totals', v_tot,
    'kept_all', (select count(*) from accounting.payment_promises p where p.tenant_id = p_tenant and p.status = 'kept'
                  and p.promised_date between v_since and p_today),
    'customers', v_rows);
end $$;

-- What the card calls
create or replace function analytics.pb7100_breaks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.pb7100_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once per customer each time a repeat breaker (2+ in a year) breaks another promise.
create or replace function analytics.pb7100_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; c jsonb; n int := 0; k int;
begin
  for t in
    select distinct p.tenant_id from accounting.payment_promises p
     where p.status in ('broken', 'open') and p.promised_date >= current_date - 365 and p.promised_date < current_date
  loop
    begin
      g := analytics.pb7100_build(t.tenant_id, current_date);
      for c in select * from jsonb_array_elements(g->'customers') loop
        continue when not (c->>'repeat')::boolean;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s broke %s pay promises', c->>'customer', c->>'broken'),
               format('%s promised %s %s in the last year and did not pay on time; %s %s is still short. They owe %s %s now.',
                      c->>'customer', g->>'currency', to_char((c->>'promised')::numeric, 'FM999,999,999,990'),
                      g->>'currency', to_char((c->>'short')::numeric, 'FM999,999,999,990'),
                      g->>'currency', to_char((c->>'owed_now')::numeric, 'FM999,999,999,990')),
               '/dashboard/accounting/collections#ptp-breaks',
               'pb7100:' || (c->>'customer_id') || ':' || (c->>'broken') || ':' || (c->>'last_broken_on'), 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k; -- new notifications only
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.pb7100_build(uuid, date), analytics.pb7100_notify_all() from public, anon, authenticated;
revoke all on function analytics.pb7100_breaks(uuid) from public, anon;
grant execute on function analytics.pb7100_breaks(uuid) to authenticated;

select cron.schedule('ptp-breaks-daily', '0 14 * * *', 'select analytics.pb7100_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'ptp-breaks-daily');
