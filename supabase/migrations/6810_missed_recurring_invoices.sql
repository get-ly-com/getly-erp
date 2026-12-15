-- 6810 Missed recurring invoices.
--
-- The sales-side twin of 6650 (missing monthly bills). Some customers are billed every month (retainers, cleaning
-- contracts, rent, support plans). If one of them has not been invoiced yet this month by the usual day, that money is
-- not in this month's sales and will not be collected on time. This lists those customers with the amount to expect.
--
-- Rules (all from existing tables; nothing new is stored):
--   - An invoice counts when its status is not draft or void. The month is the month of invoice_date
--     (created_at when invoice_date is empty).
--   - A customer is "billed monthly" when invoices landed in at least 3 of the last 4 whole months.
--   - Usual day = the median of the first invoice day of each of those months (capped to the length of this month).
--   - Missed = no counted invoice dated this month, and today is later than the usual day.
--   - Expected amount = the median monthly total of the months that had invoices, in base currency (base_amount).
--   - Inactive customers are left out.
--   - Subscriptions (billing.subscriptions, billed by their own daily job): a customer with an active monthly subscription
--     whose next_billing_date is still ahead is skipped, because that run will make the invoice. An active or past_due
--     monthly subscription whose next_billing_date has already passed with no invoice this month is listed too, even
--     without 3 months of history (source 'subscription', expected amount = its mrr when there is no history).
--   - A draft invoice dated this month is shown as "draft not sent" rather than hidden: the money is still not billed.
--   - has_template marks customers with an active accounting.recurring_invoices template, so the owner knows to check
--     that template rather than raise the invoice by hand.
-- Related but different: 6600 customer reorder due works on each customer's own order gap (any rhythm) and is about
-- orders; this is calendar-month billing that the company itself is expected to raise. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.rm6810_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := date_trunc('month', p_today)::date;
  v_next date := (date_trunc('month', p_today) + interval '1 month')::date;
  v_hist date := (v_from - interval '4 months')::date;
  v_dim int := extract(day from (v_next - 1))::int;
  v_dom int := extract(day from p_today)::int;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_rows jsonb; v_total numeric; v_n int;
begin
  with inv as (
    select i.customer_id, coalesce(i.invoice_date, i.created_at::date) d, coalesce(i.base_amount, i.amount, 0) amt, i.status
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.customer_id is not null
       and coalesce(i.invoice_date, i.created_at::date) >= v_hist
       and coalesce(i.invoice_date, i.created_at::date) < v_next
  ), m as (
    select customer_id, date_trunc('month', d)::date mon, sum(amt) total, min(extract(day from d))::int first_day
      from inv where status not in ('draft', 'void') and d < v_from
     group by customer_id, date_trunc('month', d)
  ), habit as (
    select customer_id, count(*)::int months,
           percentile_disc(0.5) within group (order by first_day)::int usual_day,
           percentile_cont(0.5) within group (order by total)::numeric expected
      from m group by customer_id having count(*) >= 3
  ), sub as (
    select s.customer_id, min(s.next_billing_date) next_date, sum(coalesce(s.mrr, 0)) mrr,
           bool_or(s.next_billing_date >= p_today) ahead
      from billing.subscriptions s
     where s.tenant_id = p_tenant and s.customer_id is not null
       and s.status in ('active', 'past_due') and s.interval_unit = 'month' and coalesce(s.interval_count, 1) = 1
       and (s.end_date is null or s.end_date >= v_from)
     group by s.customer_id
  ), cand as (
    select coalesce(h.customer_id, s.customer_id) customer_id, h.months, h.usual_day, h.expected,
           s.next_date, s.mrr, coalesce(s.ahead, false) sub_ahead,
           case when h.customer_id is null then 'subscription' else 'habit' end src
      from habit h full join sub s on s.customer_id = h.customer_id
     where (h.customer_id is not null and least(h.usual_day, v_dim) < v_dom)
        or (s.customer_id is not null and s.next_date < p_today)
  ), missed as (
    select c.*, cu.name,
           coalesce(c.expected, c.mrr, 0) amount,
           case when c.src = 'habit' then least(c.usual_day, v_dim) else extract(day from greatest(c.next_date, v_from))::int end due_day,
           exists (select 1 from inv x where x.customer_id = c.customer_id and x.status = 'draft' and x.d >= v_from) has_draft,
           exists (select 1 from accounting.recurring_invoices r
                    where r.tenant_id = p_tenant and r.customer_id = c.customer_id and r.is_active
                      and (r.end_date is null or r.end_date >= v_from)) has_template,
           (select max(x.d) from accounting.invoices i2, lateral (select coalesce(i2.invoice_date, i2.created_at::date) d) x
             where i2.tenant_id = p_tenant and i2.customer_id = c.customer_id and i2.status not in ('draft', 'void')) last_invoice
      from cand c
      join accounting.customers cu on cu.id = c.customer_id and cu.tenant_id = p_tenant and coalesce(cu.is_active, true)
     where not c.sub_ahead
       and not exists (select 1 from inv x where x.customer_id = c.customer_id and x.status not in ('draft', 'void') and x.d >= v_from)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'customer_id', customer_id, 'customer', name, 'source', src, 'months_billed', months,
           'usual_day', due_day, 'days_late', greatest(v_dom - due_day, 0),
           'expected_amount', round(amount, 2), 'last_invoice_date', last_invoice,
           'has_draft', has_draft, 'has_template', has_template) order by amount desc), '[]'::jsonb),
         coalesce(sum(amount), 0), count(*)::int
    into v_rows, v_total, v_n
    from missed where amount > 0;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'month', v_from, 'count', v_n,
    'expected_total', round(v_total, 2), 'customers', v_rows,
    'sentence', case when v_n = 0 then 'Every customer you bill monthly has already been invoiced this month.'
      else format('%s customer%s you bill most months %s not been invoiced yet this month. About %s %s is not billed yet.',
                  v_n, case when v_n = 1 then '' else 's' end, case when v_n = 1 then 'has' else 'have' end,
                  to_char(v_total, 'FM999,999,999,990'), v_cur) end);
end $$;

-- What the card calls
create or replace function analytics.rm6810_missed_recurring(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.rm6810_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month, from day 5, when monthly customers are still not invoiced.
create or replace function analytics.rm6810_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  if extract(day from current_date) < 5 then return 0; end if;
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m2.tenant_id
                     and coalesce(i.invoice_date, i.created_at::date) >= current_date - 130)
  loop
    begin
      g := analytics.rm6810_build(t.tenant_id, current_date);
      if (g->>'count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->>'count') || ' monthly customer' || case when (g->>'count')::int = 1 then '' else 's' end || ' not invoiced yet',
               g->>'sentence', '/dashboard/accounting#missed-recurring', 'rm6810:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.rm6810_build(uuid, date), analytics.rm6810_notify_all() from public, anon, authenticated;
revoke all on function analytics.rm6810_missed_recurring(uuid) from public, anon;
grant execute on function analytics.rm6810_missed_recurring(uuid) to authenticated;

select cron.schedule('missed-recurring-invoices-daily', '33 12 * * *', 'select analytics.rm6810_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'missed-recurring-invoices-daily');
