-- 5960 Unbilled work finder.
--
-- Money earned but not yet invoiced. Four places where work is finished and nobody has billed it:
--   job       field jobs marked completed with no live invoice. Value is what field.draft_invoice would bill: labour
--             minutes at the job type (or company) labour rate, price book lines, and parts that are not on a line.
--   time      approved billable time on time-and-materials projects with no live invoice (what projects.invoice_time
--             bills): hours x the rate on each entry, one row per project.
--   delivery  delivery notes marked delivered with no live invoice, where the sales order is not invoiced either.
--             Value is the delivery lines (quantity x unit price, before tax), converted to the base currency at the
--             latest rate on or before today.
--   quote     accepted quotes with no live invoice, no open proforma and no sales order, accepted at least N days ago
--             (N is a parameter, default 14). Value is the quote total.
-- "Live invoice" means an invoice that is not void: a voided invoice puts the work back on this list, the same rule the
-- existing invoicing screens use. Rows worth nothing (a job with no labour, lines or parts; time at a zero rate) are
-- left out, because there is nothing to bill. Each row has the customer, value, age in days (since the job was
-- completed, the delivery was made, the quote was accepted, or the oldest unbilled time) and a link to the record where
-- the invoice is created. Rows at least N days old are "late".
--
-- Overlap, reused rather than copied: the Brain agents uninvoiced_delivery and quote_to_proforma (1667) already
-- propose drafts for delivered notes, completed jobs and accepted quotes for the owner to approve. This is the
-- read-only picture across all four sources with value and age, plus unbilled project time, which they do not cover.
-- It writes nothing and uses the same filters, so a row disappears once either path creates the invoice.
-- Not included: workforce.timesheets (contractor hours the company pays for, not hours it bills).
-- Rules only, no AI. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
-- Undo: supabase/rollback/5960_unbilled_work_down.sql

-- Every unbilled row for one company (base currency). No role check: callers are unbilled_work (checks) and the daily job.
create or replace function analytics.ub_items(p_tenant uuid, p_today date default current_date, p_days int default 14)
returns table (kind text, ref_id uuid, ref text, customer text, done_on date, value numeric, age_days int, link text, detail text)
language sql stable security definer set search_path to '' as $$
  with base as (select accounting.base_currency(p_tenant) cur),
  jobs as (
    select 'job'::text kind, j.id ref_id,
      'Job ' || field.label(j.number) || ' ' || left(j.title, 60) ref,
      coalesce(nullif(ac.name, ''), nullif(j.customer_name, ''), 'No customer') customer,
      coalesce(j.completed_at, j.updated_at)::date done_on,
      round(coalesce(round(coalesce(j.labour_minutes, 0) / 60.0, 2) * coalesce(jt.labour_rate, s.labour_rate, 0), 0)
        + coalesce((select sum(l.quantity * l.unit_price) from field.job_lines l where l.job_id = j.id), 0)
        + coalesce((select sum(p.quantity * p.unit_price) from field.job_parts p
                     where p.job_id = j.id and p.line_id is null
                       and exists (select 1 from inventory.items i where i.id = p.item_id)), 0), 2) value,
      '/dashboard/field/jobs/' || j.id link,
      case when coalesce(j.labour_minutes, 0) > 0 then round(j.labour_minutes / 60.0, 1) || ' h labour' end detail
    from field.jobs j
    left join accounting.customers ac on ac.id = j.customer_id
    left join field.job_types jt on jt.id = j.job_type_id
    left join field.settings s on s.tenant_id = j.tenant_id
    where j.tenant_id = p_tenant and j.status = 'completed'
      and (j.invoice_id is null or exists (select 1 from accounting.invoices i where i.id = j.invoice_id and i.status = 'void'))
  ), time_rows as (
    select 'time'::text kind, pr.id ref_id, pr.number || ' ' || left(pr.name, 60) ref,
      coalesce(nullif(ac.name, ''), nullif(co.name, ''), 'No customer') customer,
      min(e.entry_date) done_on,
      round(sum(e.hours * coalesce(e.rate, 0)), 2) value,
      '/dashboard/projects/' || pr.id link,
      round(sum(e.hours), 1) || ' h approved, not billed' detail
    from projects.time_entries e
    join projects.projects pr on pr.id = e.project_id and pr.tenant_id = p_tenant
    left join accounting.customers ac on ac.id = pr.customer_id
    left join crm.companies co on co.id = pr.company_id
    where e.tenant_id = p_tenant and e.status = 'approved' and e.billable
      and pr.billing_type = 'time_materials'
      and (e.invoice_id is null or exists (select 1 from accounting.invoices i where i.id = e.invoice_id and i.status = 'void'))
    group by pr.id, pr.number, pr.name, ac.name, co.name
  ), deliveries as (
    select 'delivery'::text kind, d.id ref_id,
      revenue.dn_ref(d.number) || ' for order SO-' || lpad(o.number::text, 4, '0') ref,
      coalesce(nullif(ac.name, ''), 'No customer') customer,
      coalesce(d.delivered_on, d.delivered_at::date, d.created_at::date) done_on,
      round(l.total * case when upper(coalesce(nullif(o.currency, ''), b.cur)) = b.cur then 1 else fx.rate end, 2) value,
      '/dashboard/revenue/fulfilment' link,
      case when upper(coalesce(nullif(o.currency, ''), b.cur)) <> b.cur and fx.rate is null
           then 'No exchange rate for ' || upper(o.currency) end detail
    from revenue.deliveries d
    join revenue.orders o on o.id = d.order_id and o.tenant_id = p_tenant
    cross join base b
    left join accounting.customers ac on ac.id = o.customer_id
    left join lateral (select sum(round(dl.quantity * dl.unit_price, 2)) total
                         from revenue.delivery_lines dl where dl.delivery_id = d.id) l on true
    left join lateral (select x.rate from accounting.exchange_rates x
                        where x.tenant_id = p_tenant and x.currency = upper(o.currency) and x.rate_date <= p_today
                        order by x.rate_date desc limit 1) fx on true
    where d.tenant_id = p_tenant and d.status = 'delivered'
      and (d.invoice_id is null or exists (select 1 from accounting.invoices i where i.id = d.invoice_id and i.status = 'void'))
      and (o.invoice_id is null or exists (select 1 from accounting.invoices i where i.id = o.invoice_id and i.status = 'void'))
  ), quotes as (
    select 'quote'::text kind, q.id ref_id, 'Quote ' || q.quote_number ref,
      coalesce(nullif(co.name, ''), nullif(ct.name, ''), 'No customer') customer,
      coalesce(q.accepted_at, q.updated_at)::date done_on,
      round(coalesce(q.total, 0), 2) value,
      '/dashboard/crm/quote/' || q.id link,
      'Accepted, no invoice, proforma or sales order' detail
    from crm.quotes q
    left join crm.companies co on co.id = q.company_id
    left join crm.contacts ct on ct.id = q.contact_id
    where q.tenant_id = p_tenant and q.status = 'accepted'
      and (q.invoice_id is null or exists (select 1 from accounting.invoices i where i.id = q.invoice_id and i.status = 'void'))
      and not exists (select 1 from accounting.proformas f where f.tenant_id = p_tenant and f.quote_id = q.id and f.cancelled_at is null)
      and not exists (select 1 from revenue.orders o where o.tenant_id = p_tenant and o.quote_id = q.id and o.status <> 'cancelled')
      and coalesce(q.accepted_at, q.updated_at)::date <= p_today - p_days
  ), allrows as (
    select * from jobs union all select * from time_rows union all select * from deliveries union all select * from quotes
  )
  select a.kind, a.ref_id, a.ref, a.customer, a.done_on, a.value, greatest(p_today - a.done_on, 0), a.link, a.detail
    from allrows a
   where a.value is null or a.value > 0
$$;

-- The whole answer for one company. No role check: callers are unbilled_work (checks) and the daily job.
create or replace function analytics.ub_build(p_tenant uuid, p_today date default current_date, p_days int default 14)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_kinds jsonb; v_items jsonb; v_custs jsonb; v_tot numeric; v_n int; v_late numeric; v_late_n int; v_nofx int;
begin
  with r as materialized (select * from analytics.ub_items(p_tenant, p_today, p_days))
  select
    (select coalesce(sum(value), 0) from r),
    (select count(*) from r where value is not null),
    (select coalesce(sum(value) filter (where age_days >= p_days), 0) from r),
    (select count(*) from r where value is not null and age_days >= p_days),
    (select count(*) from r where value is null),
    (select coalesce(jsonb_agg(jsonb_build_object('kind', k.kind, 'label', k.label, 'count', k.n, 'value', round(k.v, 2),
              'oldest_days', k.oldest) order by k.ord), '[]'::jsonb)
       from (select x.kind, case x.kind when 'job' then 'Finished jobs' when 'time' then 'Approved time' when 'delivery' then 'Delivered, not invoiced'
                      else 'Accepted quotes' end label,
                    case x.kind when 'job' then 1 when 'time' then 2 when 'delivery' then 3 else 4 end ord,
                    count(*) n, sum(x.value) v, max(x.age_days) oldest
               from r x where x.value is not null group by x.kind) k),
    (select coalesce(jsonb_agg(jsonb_build_object('kind', t.kind, 'id', t.ref_id, 'ref', t.ref, 'customer', t.customer,
              'done_on', t.done_on, 'value', t.value, 'age_days', t.age_days, 'late', t.age_days >= p_days,
              'link', t.link, 'detail', t.detail) order by t.value desc nulls last, t.age_days desc), '[]'::jsonb)
       from (select * from r order by value desc nulls last, age_days desc limit 60) t),
    (select coalesce(jsonb_agg(jsonb_build_object('customer', c.customer, 'count', c.n, 'value', round(c.v, 2), 'oldest_days', c.oldest)
              order by c.v desc), '[]'::jsonb)
       from (select x.customer, count(*) n, sum(x.value) v, max(x.age_days) oldest
               from r x where x.value is not null group by x.customer order by sum(x.value) desc limit 8) c)
    into v_tot, v_n, v_late, v_late_n, v_nofx, v_kinds, v_items, v_custs;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', p_today, 'days', p_days,
    'total', round(v_tot, 2), 'count', v_n, 'late_total', round(v_late, 2), 'late_count', v_late_n, 'no_rate_count', v_nofx,
    'by_kind', v_kinds, 'customers', v_custs, 'items', v_items,
    'shown', least(jsonb_array_length(v_items), 60),
    'sentence', case
      when v_n = 0 then 'Nothing is waiting to be invoiced.'
      else format('%s of finished work has not been invoiced (%s item%s)%s.', to_char(v_tot, 'FM999,999,999,990') || ' ' || v_cur, v_n,
             case when v_n = 1 then '' else 's' end,
             case when v_late_n > 0 then format(', %s of it (%s) for %s days or more', to_char(v_late, 'FM999,999,999,990') || ' ' || v_cur, v_late_n, p_days) else '' end)
      end);
end $$;

-- What the card calls
create or replace function analytics.unbilled_work(p_tenant uuid, p_days int default 14)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_days is null or p_days < 1 or p_days > 365 then
    raise exception 'Choose between 1 and 365 days' using errcode = '22023';
  end if;
  return analytics.ub_build(p_tenant, current_date, p_days);
end $$;

-- Daily: tell the owners once a week while work 14 days old or more is still not invoiced.
create or replace function analytics.unbilled_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in select distinct m2.tenant_id from public.tenant_members m2 where m2.role = 'owner'
  loop
    begin
      g := analytics.ub_build(t.tenant_id, current_date, 14);
      if (g->>'late_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('%s of finished work is not invoiced', to_char((g->>'late_total')::numeric, 'FM999,999,999,990') || ' ' || (g->>'currency')),
               g->>'sentence', '/dashboard/accounting#unbilled', 'unbilled:' || v_key, 'insights'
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

revoke all on function analytics.ub_items(uuid, date, int), analytics.ub_build(uuid, date, int),
  analytics.unbilled_notify_all() from public, anon, authenticated;
revoke all on function analytics.unbilled_work(uuid, int) from public, anon;
grant execute on function analytics.unbilled_work(uuid, int) to authenticated;

select cron.schedule('unbilled-work-daily', '12 8 * * *', 'select analytics.unbilled_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'unbilled-work-daily');
