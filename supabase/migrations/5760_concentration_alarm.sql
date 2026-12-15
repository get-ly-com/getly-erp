-- 5760 Concentration alarm.
--
-- Warns when too much of the company's sales depends on a few customers, or too much of its buying on one supplier.
-- Nothing new is stored: it reads invoices (net of tax and credit notes) and bills (net of tax and supplier credits) already
-- booked, in the base currency, with the same sent / part-paid / paid rule as the Customer Value Map (5680, analytics.cv_compute)
-- and the same bill rule as the Supplier scorecard (5610: draft and void bills are left out).
--
-- For each side (customers on sales, suppliers on purchases), over the last 12 months and the 12 months before that:
--   top 1 share, top 5 share, and the Herfindahl-Hirschman index (HHI = sum of squared percentage shares, 0 to 10,000;
--   under 1,500 spread out, 1,500 to 2,500 moderate, over 2,500 concentrated, the usual competition-law bands).
-- Plus single-supplier items: stock items billed in the last 12 months by exactly one supplier (bought on 2 or more bills),
-- with how much is spent on them. The Supplier scorecard (5610) already lists backups per supplier; this does not repeat
-- that, it counts the items with no second supplier at all.
--
-- Warn when the top customer is over 25% of sales or the top supplier over 40% of purchases (strictly over; the limits are in
-- analytics.cc_limits). Too few documents (fewer than 3 in the year) gives no warning: one big invoice is not a pattern.
-- The CEO view already shows one number, the biggest customer's share of the last 30 days (top_customer_share_pct, 924);
-- this is the 12-month view with the trend, and it adds suppliers.
-- Owners, admins and accountants only (analytics.ceo_role), like the CEO view. Rules only, no AI.

-- The named constants
create or replace function analytics.cc_limits()
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object(
    'top_customer_pct', 25,      -- warn when the biggest customer is over this share of 12-month sales
    'top_supplier_pct', 40,      -- warn when the biggest supplier is over this share of 12-month purchases
    'min_documents', 3,          -- invoices (or bills) needed in the year before a warning can fire
    'hhi_moderate', 1500,        -- HHI bands
    'hhi_high', 2500,
    'min_item_bills', 2)         -- a single-supplier item must have been bought on at least this many bills
$$;

-- Net amount per customer or supplier for dates after p_from up to and including p_to (base currency, positive only)
create or replace function analytics.cc_party(p_tenant uuid, p_kind text, p_from date, p_to date)
returns table (party text, name text, amount numeric, docs int)
language sql stable security definer set search_path to '' as $$
  with cinv as (
    select i.id, coalesce(i.customer_id::text, 'n:' || lower(btrim(coalesce(i.customer_name, '')))) party,
           coalesce(nullif(btrim(i.customer_name), ''), 'Unnamed customer') cname, i.customer_id,
           coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))
             * coalesce(nullif(i.subtotal, 0), i.amount) / i.amount net
      from accounting.invoices i
     where p_kind = 'customer' and i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > p_from and coalesce(i.invoice_date, i.created_at::date) <= p_to),
  ccn as (
    select c.invoice_id, sum(coalesce(nullif(c.base_amount, 0), c.amount)) v
      from accounting.credit_notes c join cinv on cinv.id = c.invoice_id
     where c.tenant_id = p_tenant and c.voided_at is null group by c.invoice_id),
  cust as (
    select cinv.party, (array_agg(coalesce(cu.name, cinv.cname) order by cinv.id))[1] nm, count(*)::int docs,
           sum(cinv.net) - coalesce(sum(ccn.v), 0) amt
      from cinv left join ccn on ccn.invoice_id = cinv.id
      left join accounting.customers cu on cu.id = cinv.customer_id and cu.tenant_id = p_tenant
     group by cinv.party),
  sbill as (
    select b.id, b.vendor_id::text party,
           coalesce(nullif(b.base_amount, 0), b.amount * coalesce(nullif(b.exchange_rate, 0), 1))
             * coalesce(nullif(b.subtotal, 0), b.amount) / b.amount net
      from accounting.bills b
     where p_kind = 'supplier' and b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.amount > 0
       and b.bill_date > p_from and b.bill_date <= p_to),
  scr as (
    select c.bill_id, sum(coalesce(nullif(c.base_amount, 0), c.amount)) v
      from accounting.vendor_credits c join sbill on sbill.id = c.bill_id
     where c.tenant_id = p_tenant and c.voided_at is null group by c.bill_id),
  supp as (
    select sbill.party, v.name nm, count(*)::int docs, sum(sbill.net) - coalesce(sum(scr.v), 0) amt
      from sbill left join scr on scr.bill_id = sbill.id
      join accounting.vendors v on v.id = sbill.party::uuid and v.tenant_id = p_tenant
     group by sbill.party, v.name)
  select x.party, x.nm, round(x.amt, 2), x.docs
    from (select * from cust union all select * from supp) x
   where x.amt > 0
$$;

-- One side (customers or suppliers): this year, the year before, the top five, the trend and the verdict
create or replace function analytics.cc_side(p_tenant uuid, p_kind text, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_lim jsonb := analytics.cc_limits();
  v_limit numeric := case when p_kind = 'customer' then (v_lim->>'top_customer_pct')::numeric else (v_lim->>'top_supplier_pct')::numeric end;
  v_min int := (v_lim->>'min_documents')::int;
  c record; p record; v_top jsonb; v_status text; v_band text;
begin
  select coalesce(sum(amount), 0) total, coalesce(sum(docs), 0)::int docs, count(*)::int n,
         coalesce(max(amount), 0) top1,
         coalesce(sum(amount) filter (where rn <= 5), 0) top5,
         coalesce(sum(power(100 * amount / nullif(tot, 0), 2)), 0) hhi
    into c
    from (select q.*, sum(q.amount) over () tot, row_number() over (order by q.amount desc, q.party) rn
            from analytics.cc_party(p_tenant, p_kind, p_today - 365, p_today) q) z;
  select coalesce(sum(amount), 0) total, count(*)::int n,
         coalesce(max(amount), 0) top1,
         coalesce(sum(amount) filter (where rn <= 5), 0) top5,
         coalesce(sum(power(100 * amount / nullif(tot, 0), 2)), 0) hhi
    into p
    from (select q.*, sum(q.amount) over () tot, row_number() over (order by q.amount desc, q.party) rn
            from analytics.cc_party(p_tenant, p_kind, p_today - 730, p_today - 365) q) z;

  select coalesce(jsonb_agg(jsonb_build_object('name', t.name, 'amount', t.amount,
           'share_pct', round(100 * t.amount / c.total, 1),
           'prev_share_pct', case when p.total > 0 then round(100 * coalesce(pv.amount, 0) / p.total, 1) end) order by t.amount desc, t.party), '[]'::jsonb)
    into v_top
    from (select * from analytics.cc_party(p_tenant, p_kind, p_today - 365, p_today) order by amount desc, party limit 5) t
    left join analytics.cc_party(p_tenant, p_kind, p_today - 730, p_today - 365) pv on pv.party = t.party
   where c.total > 0;

  v_status := case when c.total <= 0 then 'no_data' when c.docs < v_min then 'little_data'
                   when 100 * c.top1 / c.total > v_limit then 'warn' else 'ok' end;
  v_band := case when c.total <= 0 then null when c.hhi > (v_lim->>'hhi_high')::numeric then 'concentrated'
                 when c.hhi >= (v_lim->>'hhi_moderate')::numeric then 'moderate' else 'spread out' end;

  return jsonb_build_object(
    'kind', p_kind, 'status', v_status, 'limit_pct', v_limit,
    'total', round(c.total, 2), 'parties', c.n, 'documents', c.docs,
    'top1_pct', case when c.total > 0 then round(100 * c.top1 / c.total, 1) end,
    'top5_pct', case when c.total > 0 then round(100 * c.top5 / c.total, 1) end,
    'hhi', case when c.total > 0 then round(c.hhi) end, 'hhi_band', v_band,
    'prev_total', round(p.total, 2), 'prev_parties', p.n,
    'prev_top1_pct', case when p.total > 0 then round(100 * p.top1 / p.total, 1) end,
    'prev_top5_pct', case when p.total > 0 then round(100 * p.top5 / p.total, 1) end,
    'prev_hhi', case when p.total > 0 then round(p.hhi) end,
    'top1_change', case when c.total > 0 and p.total > 0 then round(100 * c.top1 / c.total - 100 * p.top1 / p.total, 1) end,
    'top', v_top);
end $$;

-- Items bought from one supplier only: billed in the last 12 months, on at least min_item_bills bills, by exactly one supplier
create or replace function analytics.cc_single_source(p_tenant uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_min int := (analytics.cc_limits()->>'min_item_bills')::int; v_out jsonb;
begin
  with ln as (
    select b.id bill_id, b.vendor_id, x->>'item_id' item_id, btrim(coalesce(x->>'description', '')) descr, b.bill_date,
           case when x->>'amount' ~ '^-?[0-9]+(\.[0-9]+)?$' then (x->>'amount')::numeric else 0 end
             * coalesce(nullif(b.exchange_rate, 0), 1) amt
      from accounting.bills b
      cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.vendor_id is not null
       and b.bill_date > p_today - 365 and b.bill_date <= p_today and coalesce(x->>'item_id', '') <> ''),
  it as (
    select item_id, count(distinct vendor_id) vendors, count(distinct bill_id) bills, sum(amt) spend,
           (array_agg(descr order by bill_date desc))[1] descr, (array_agg(vendor_id order by bill_date desc))[1] vendor_id
      from ln group by item_id),
  tot as (select coalesce(sum(spend), 0) spend, count(*) items from it),
  one as (select * from it where vendors = 1 and bills >= v_min and spend > 0)
  select jsonb_build_object(
    'items_bought', (select items from tot),
    'single_items', (select count(*) from one),
    'single_spend', round(coalesce((select sum(spend) from one), 0), 2),
    'single_spend_pct', case when (select spend from tot) > 0 then round(100 * coalesce((select sum(spend) from one), 0) / (select spend from tot), 1) end,
    'top', (select coalesce(jsonb_agg(jsonb_build_object('item', o.descr, 'supplier', v.name, 'spend', round(o.spend, 2), 'bills', o.bills) order by o.spend desc), '[]'::jsonb)
              from (select * from one order by spend desc limit 5) o
              left join accounting.vendors v on v.id = o.vendor_id and v.tenant_id = p_tenant))
    into v_out;
  return v_out;
end $$;

-- The whole answer for one company. No role check: callers are concentration_alarm (checks) and the daily job.
create or replace function analytics.cc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  cu jsonb := analytics.cc_side(p_tenant, 'customer', p_today);
  su jsonb := analytics.cc_side(p_tenant, 'supplier', p_today);
  ss jsonb := analytics.cc_single_source(p_tenant, p_today);
  v_warn jsonb := '[]'::jsonb; v_trend text;
begin
  if cu->>'status' = 'warn' then
    v_trend := case when (cu->>'top1_change') is null then ''
                    when (cu->>'top1_change')::numeric >= 1 then format(', up %s points on the year before', cu->>'top1_change')
                    when (cu->>'top1_change')::numeric <= -1 then format(', down %s points on the year before', abs((cu->>'top1_change')::numeric))
                    else ', about the same as the year before' end;
    v_warn := v_warn || to_jsonb(format('%s is %s%% of your sales over the last 12 months (limit %s%%)%s. Losing them would take that share of sales with them.',
      cu->'top'->0->>'name', cu->>'top1_pct', (cu->>'limit_pct'), v_trend));
  end if;
  if su->>'status' = 'warn' then
    v_trend := case when (su->>'top1_change') is null then ''
                    when (su->>'top1_change')::numeric >= 1 then format(', up %s points on the year before', su->>'top1_change')
                    when (su->>'top1_change')::numeric <= -1 then format(', down %s points on the year before', abs((su->>'top1_change')::numeric))
                    else ', about the same as the year before' end;
    v_warn := v_warn || to_jsonb(format('%s is %s%% of your buying over the last 12 months (limit %s%%)%s. If they stop supplying you, find a second source first.',
      su->'top'->0->>'name', su->>'top1_pct', (su->>'limit_pct'), v_trend));
  end if;
  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'as_of', p_today,
    'customers', cu, 'suppliers', su, 'single_source', ss, 'warnings', v_warn);
end $$;

-- What the card calls
create or replace function analytics.concentration_alarm(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.cc_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month, per side, while a limit is still passed.
create or replace function analytics.concentration_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; cu jsonb; su jsonb; n int := 0; k int; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.created_at >= current_date - 60)
         or exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.created_at >= current_date - 60))
  loop
    begin
      cu := analytics.cc_side(t.tenant_id, 'customer', current_date);
      su := analytics.cc_side(t.tenant_id, 'supplier', current_date);
      if cu->>'status' = 'warn' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'One customer is ' || (cu->>'top1_pct') || '% of your sales',
               format('%s is %s%% of sales over the last 12 months (limit %s%%).', cu->'top'->0->>'name', cu->>'top1_pct', cu->>'limit_pct'),
               '/dashboard/analytics/ceo#concentration', 'concentration:customer:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
      if su->>'status' = 'warn' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'One supplier is ' || (su->>'top1_pct') || '% of your buying',
               format('%s is %s%% of purchases over the last 12 months (limit %s%%).', su->'top'->0->>'name', su->>'top1_pct', su->>'limit_pct'),
               '/dashboard/analytics/ceo#concentration', 'concentration:supplier:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.cc_limits(), analytics.cc_party(uuid, text, date, date), analytics.cc_side(uuid, text, date),
  analytics.cc_single_source(uuid, date), analytics.cc_build(uuid, date), analytics.concentration_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.concentration_alarm(uuid) from public, anon;
grant execute on function analytics.concentration_alarm(uuid) to authenticated;

select cron.schedule('concentration-alarm-daily', '45 6 * * *', 'select analytics.concentration_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'concentration-alarm-daily');
