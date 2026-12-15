-- 5880 Returns analyzer.
--
-- Where does money leave through returns? This reads three places a return can be recorded and shows return rate and
-- cost by product, customer, reason and month, the worst offenders, and warns when a product's return rate doubles:
--   commerce.refunds       shop and till refunds (reason, restocked flag, stock cost put back; lines are split by product when
--                          the refund names its lines, otherwise spread over the order's lines by value)
--   revenue.returns        credited customer returns on delivered goods (return lines carry the product)
--   accounting.credit_notes  plain credit notes on invoices (not split by product), left out when a refund or a return
--                          already points at the same credit note, and when voided
-- Rate = value returned / value sold in the same period, both before tax, where sold = shop/till orders that were paid
-- (not new or cancelled) plus sent, part-paid and paid invoices that did not come from a shop order. Net cost = value
-- returned minus the stock value put back on the shelf. Amounts are summed as booked (no currency conversion for shop sales).
-- Doubled: last 30 days against the 90 days before, per product, needs at least 5 units sold in each window and 2 returns
-- lately (3 when the earlier rate was zero and the new rate is 10% or more).
--
-- Not the leak detector (5332): that one compares STAFF (refunds, discounts, cash shorts per person). This one looks at
-- the PRODUCTS, CUSTOMERS and REASONS behind returns. The two do not share output; the card never names a staff member.
-- Read only, no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view. Rules only, no AI.

-- A free-text reason becomes one of a few groups
create or replace function analytics.ra_reason(p_reason text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_reason is null or btrim(p_reason) = '' then 'No reason given'
    when p_reason ~* '(wrong (item|size|colou?r|product|grind|model|part)|incorrect (item|size|product)|not what i ordered|mix-?up|sent the wrong)' then 'Wrong item'
    when p_reason ~* '(damag|broken|defect|faulty|crack|leak|spoil|expired|not working|stopped working|torn|stain)' then 'Damaged or faulty'
    when p_reason ~* '(not as described|different from|does(n.t| not) match|poor quality|misleading|not as advertised|fake)' then 'Not as described'
    when p_reason ~* '(changed (my|his|her|their) mind|no longer (want|need)|do(n.t| not) (want|need|like)|unwanted|does(n.t| not) fit|too (big|small|large|tight|loose)|wrong fit)' then 'Changed mind or fit'
    when p_reason ~* '(late|delay|never arrived|not (delivered|received)|missing)' then 'Late or missing'
    when p_reason ~* '(duplicate|charged twice|double charge|overcharg|price (error|mistake|adjust)|billing|pricing error)' then 'Billing or price error'
    else 'Other' end
$$;

-- Every return in a date range, one row per product it touched (base split by value so totals add up)
create or replace function analytics.ra_rows(p_tenant uuid, p_from date, p_to date)
returns table (src text, ref uuid, d date, item_key text, item_name text, cust_key text, cust_name text,
               reason text, amount numeric, net_cost numeric)
language sql stable security definer set search_path to '' as $$
  with ev as (
    select 'refund'::text src, r.id ref, r.created_at::date d, o.customer_id cid,
           nullif(btrim(coalesce(c.name, o.customer_name)), '') cname, r.reason,
           r.amount * case when o.total > 0 then greatest(o.total - coalesce(o.tax, 0), 0) / o.total else 1 end amt,
           case when r.restocked then coalesce(r.stock_cost, 0) else 0 end rec,
           r.order_id, r.lines
      from commerce.refunds r
      join commerce.orders o on o.id = r.order_id and o.tenant_id = p_tenant
      left join accounting.customers c on c.id = o.customer_id and c.tenant_id = p_tenant
     where r.tenant_id = p_tenant and r.created_at::date between p_from and p_to and r.amount > 0
    union all
    select 'return', t.id, coalesce(t.received_on, t.requested_on), t.customer_id, nullif(btrim(c.name), ''), t.reason,
           t.credit_amount, coalesce(t.restock_value, 0), null::uuid, null::jsonb
      from revenue.returns t
      left join accounting.customers c on c.id = t.customer_id and c.tenant_id = p_tenant
     where t.tenant_id = p_tenant and t.status = 'credited' and t.credit_amount > 0
       and coalesce(t.received_on, t.requested_on) between p_from and p_to
    union all
    select 'credit_note', n.id, n.credit_date, i.customer_id, nullif(btrim(coalesce(c.name, i.customer_name)), ''), n.reason,
           greatest(coalesce(n.base_amount, n.amount, 0) - coalesce(n.tax_amount, 0), 0), 0, null::uuid, null::jsonb
      from accounting.credit_notes n
      left join accounting.invoices i on i.id = n.invoice_id and i.tenant_id = p_tenant
      left join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
     where n.tenant_id = p_tenant and n.voided_at is null and n.credit_date between p_from and p_to
       and coalesce(n.base_amount, n.amount, 0) > 0
       and not exists (select 1 from commerce.refunds x where x.credit_note_id = n.id and x.tenant_id = p_tenant)
       and not exists (select 1 from revenue.returns x where x.credit_note_id = n.id and x.tenant_id = p_tenant)
  ),
  parts as (
    -- refunds that name their lines
    select e.ref, coalesce(ol.item_id::text, 'n:' || lower(coalesce(l->>'name', ol.name))) ik,
           coalesce(it.name, l->>'name', ol.name) nm, greatest(coalesce((l->>'amount')::numeric, 0), 0) w
      from ev e
      cross join lateral jsonb_array_elements(case when jsonb_typeof(e.lines) = 'array' then e.lines else '[]'::jsonb end) l
      left join commerce.order_lines ol on ol.tenant_id = p_tenant
           and ol.id = case when l->>'line_id' ~ '^[0-9a-fA-F-]{36}$' then (l->>'line_id')::uuid end
      left join inventory.items it on it.id = ol.item_id and it.tenant_id = p_tenant
     where e.src = 'refund'
    union all
    -- refunds with no lines: spread over the order's lines by value
    select e.ref, coalesce(ol.item_id::text, 'n:' || lower(ol.name)), coalesce(it.name, ol.name), greatest(coalesce(ol.total, 0), 0)
      from ev e
      join commerce.order_lines ol on ol.order_id = e.order_id and ol.tenant_id = p_tenant
      left join inventory.items it on it.id = ol.item_id and it.tenant_id = p_tenant
     where e.src = 'refund' and not (jsonb_typeof(e.lines) = 'array' and jsonb_array_length(e.lines) > 0)
    union all
    -- credited returns: the return lines
    select e.ref, coalesce(rl.item_id::text, 'n:' || lower(rl.description)), coalesce(it.name, rl.description),
           greatest(coalesce(rl.quantity * rl.unit_price, 0), 0)
      from ev e
      join revenue.return_lines rl on rl.return_id = e.ref and rl.tenant_id = p_tenant
      left join inventory.items it on it.id = rl.item_id and it.tenant_id = p_tenant
     where e.src = 'return'
  ),
  shares as (
    select ref, ik, nm, w / sum(w) over (partition by ref) sh
      from (select ref, ik, nm, sum(w) w from parts where ik is not null group by ref, ik, nm) q
     where w > 0
  )
  select e.src, e.ref, e.d, coalesce(s.ik, '~'), coalesce(s.nm, 'Not split by product'),
         coalesce(e.cid::text, case when e.cname is not null then 'n:' || lower(e.cname) end), e.cname,
         analytics.ra_reason(e.reason),
         e.amt * coalesce(s.sh, 1), greatest(e.amt - e.rec, 0) * coalesce(s.sh, 1)
    from ev e left join shares s on s.ref = e.ref
$$;

-- What was sold in a date range, one row per product line (before tax)
create or replace function analytics.ra_sales(p_tenant uuid, p_from date, p_to date)
returns table (d date, item_key text, item_name text, cust_key text, cust_name text, units numeric, amount numeric)
language sql stable security definer set search_path to '' as $$
  select o.created_at::date, coalesce(ol.item_id::text, 'n:' || lower(ol.name)), coalesce(it.name, ol.name),
         coalesce(o.customer_id::text, case when nullif(btrim(o.customer_name), '') is not null then 'n:' || lower(btrim(o.customer_name)) end),
         nullif(btrim(coalesce(c.name, o.customer_name)), ''), ol.quantity::numeric, coalesce(ol.net, 0)
    from commerce.orders o
    join commerce.order_lines ol on ol.order_id = o.id and ol.tenant_id = p_tenant
    left join inventory.items it on it.id = ol.item_id and it.tenant_id = p_tenant
    left join accounting.customers c on c.id = o.customer_id and c.tenant_id = p_tenant
   where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped', 'refunded')
     and o.created_at::date between p_from and p_to
  union all
  select coalesce(i.invoice_date, i.created_at::date),
         case when l->>'item_id' ~ '^[0-9a-fA-F-]{36}$' then l->>'item_id' else 'n:' || lower(coalesce(l->>'description', '')) end,
         coalesce(it.name, l->>'description'),
         coalesce(i.customer_id::text, case when nullif(btrim(i.customer_name), '') is not null then 'n:' || lower(btrim(i.customer_name)) end),
         nullif(btrim(coalesce(c.name, i.customer_name)), ''),
         coalesce((l->>'quantity')::numeric, 0),
         coalesce((l->>'quantity')::numeric, 0) * coalesce((l->>'unit_price')::numeric, 0) * coalesce(i.exchange_rate, 1)
    from accounting.invoices i
    cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) l
    left join inventory.items it on it.id = case when l->>'item_id' ~ '^[0-9a-fA-F-]{36}$' then (l->>'item_id')::uuid end
         and it.tenant_id = p_tenant
    left join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
   where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
     and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
     and not exists (select 1 from commerce.orders o where o.invoice_id = i.id and o.tenant_id = p_tenant)
$$;

-- The whole answer for one company. No role check: callers are returns_analyzer (checks) and the daily job.
create or replace function analytics.ra_build(p_tenant uuid, p_days int default 90, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 90), 30), 365);
  v_from date := p_today - v_days + 1;
  v_pfrom date := p_today - 2 * v_days + 1;
  v_mfrom date := (date_trunc('month', p_today) - interval '5 months')::date;
  v_rec_from date := p_today - 29;
  v_base_from date := p_today - 119;
  v_low date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_out jsonb;
begin
  v_low := least(v_pfrom, v_mfrom, v_base_from);
  with r as materialized (select * from analytics.ra_rows(p_tenant, v_low, p_today)),
  s as materialized (select * from analytics.ra_sales(p_tenant, v_low, p_today)),
  tot as (
    select coalesce((select sum(amount) from r where d between v_from and p_today), 0) ret,
           coalesce((select sum(net_cost) from r where d between v_from and p_today), 0) net,
           coalesce((select count(distinct ref) from r where d between v_from and p_today), 0) ev,
           coalesce((select sum(amount) from s where d between v_from and p_today), 0) sold,
           coalesce((select sum(amount) from r where d between v_pfrom and v_from - 1), 0) pret,
           coalesce((select sum(amount) from s where d between v_pfrom and v_from - 1), 0) psold
  ),
  months as (
    select m::date mon from generate_series(v_mfrom, date_trunc('month', p_today)::date, interval '1 month') m
  ),
  by_month as (
    select jsonb_agg(jsonb_build_object('month', to_char(mo.mon, 'YYYY-MM'), 'returned', round(x.ret, 2), 'sold', round(x.sold, 2),
             'events', x.ev, 'rate_pct', case when x.sold > 0 then round(100 * x.ret / x.sold, 1) end) order by mo.mon) j
      from months mo,
      lateral (select coalesce((select sum(amount) from r where date_trunc('month', d) = mo.mon), 0) ret,
                      coalesce((select sum(amount) from s where date_trunc('month', d) = mo.mon), 0) sold,
                      coalesce((select count(distinct ref) from r where date_trunc('month', d) = mo.mon), 0) ev) x
  ),
  prod as (
    select rr.item_key, max(rr.item_name) nm, sum(rr.amount) ret, sum(rr.net_cost) net, count(distinct rr.ref) ev,
           (select coalesce(sum(units), 0) from s where s.item_key = rr.item_key and s.d between v_from and p_today) units,
           (select coalesce(sum(amount), 0) from s where s.item_key = rr.item_key and s.d between v_from and p_today) sold
      from r rr where rr.d between v_from and p_today group by rr.item_key
  ),
  prod_json as (
    select jsonb_build_object('key', item_key, 'name', nm, 'returned', round(ret, 2), 'net_cost', round(net, 2), 'events', ev,
             'units_sold', units, 'sold', round(sold, 2),
             'rate_pct', case when item_key <> '~' and sold > 0 then round(100 * ret / sold, 1) end) j, ret, item_key, ev, units, sold
      from prod
  ),
  cust as (
    select rr.cust_key, max(rr.cust_name) nm, sum(rr.amount) ret, sum(rr.net_cost) net, count(distinct rr.ref) ev,
           (select coalesce(sum(amount), 0) from s where s.cust_key = rr.cust_key and s.d between v_from and p_today) sold
      from r rr where rr.d between v_from and p_today and rr.cust_key is not null group by rr.cust_key
  ),
  reasons as (
    select reason, sum(amount) ret, sum(net_cost) net, count(distinct ref) ev
      from r where d between v_from and p_today group by reason
  ),
  dbl as (
    select p.item_key, max(p.nm) nm, p.rret, p.rev, p.bret, coalesce(sl.ru, 0) ru, coalesce(sl.rs, 0) rs, coalesce(sl.bu, 0) bu, coalesce(sl.bs, 0) bs
      from (select item_key, max(item_name) nm,
                   sum(amount) filter (where d >= v_rec_from) rret, count(distinct ref) filter (where d >= v_rec_from) rev,
                   coalesce(sum(amount) filter (where d < v_rec_from), 0) bret
              from r where d >= v_base_from and item_key <> '~' group by item_key) p
      left join lateral (select sum(units) filter (where d >= v_rec_from) ru, sum(amount) filter (where d >= v_rec_from) rs,
                                sum(units) filter (where d < v_rec_from) bu, sum(amount) filter (where d < v_rec_from) bs
                           from s where s.item_key = p.item_key and d >= v_base_from) sl on true
     where p.rret > 0
     group by p.item_key, p.rret, p.rev, p.bret, sl.ru, sl.rs, sl.bu, sl.bs
  ),
  dbl_hit as (
    select item_key, nm, round(100 * rret / rs, 1) rec_rate, round(100 * bret / bs, 1) base_rate, rev, round(rret, 2) rret, ru,
           case when bret > 0 then 'doubled' else 'new' end kind
      from dbl
     where rs > 0 and bs > 0 and ru >= 5 and bu >= 5 and rev >= 2
       and ((bret > 0 and rret / rs >= 2 * bret / bs)
         or (bret = 0 and rev >= 3 and rret / rs >= 0.10))
  )
  select jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'from', v_from, 'to', p_today,
    'returned', round(t.ret, 2), 'net_cost', round(t.net, 2), 'events', t.ev, 'sold', round(t.sold, 2),
    'rate_pct', case when t.sold > 0 then round(100 * t.ret / t.sold, 1) end,
    'prior_rate_pct', case when t.psold > 0 then round(100 * t.pret / t.psold, 1) end,
    'prior_returned', round(t.pret, 2),
    'by_month', coalesce((select j from by_month), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(j order by ret desc) from (select j, ret from prod_json order by ret desc limit 8) q), '[]'::jsonb),
    'worst_products', coalesce((select jsonb_agg(j order by (j->>'rate_pct')::numeric desc)
        from (select j from prod_json where item_key <> '~' and ev >= 2 and units >= 5 and sold > 0
              order by ret / sold desc limit 5) q), '[]'::jsonb),
    'by_customer', coalesce((select jsonb_agg(jsonb_build_object('key', cust_key, 'name', nm, 'returned', round(ret, 2),
        'net_cost', round(net, 2), 'events', ev, 'sold', round(sold, 2),
        'rate_pct', case when sold > 0 then round(100 * ret / sold, 1) end) order by ret desc)
        from (select * from cust order by ret desc limit 8) q), '[]'::jsonb),
    'by_reason', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'returned', round(ret, 2), 'net_cost', round(net, 2),
        'events', ev, 'share_pct', case when t.ret > 0 then round(100 * ret / t.ret, 1) end) order by ret desc) from reasons), '[]'::jsonb),
    'doubled', coalesce((select jsonb_agg(jsonb_build_object('key', item_key, 'name', nm, 'kind', kind, 'recent_rate_pct', rec_rate,
        'earlier_rate_pct', base_rate, 'recent_returns', rev, 'recent_returned', rret) order by rec_rate desc) from dbl_hit), '[]'::jsonb)
  ) into v_out from tot t;
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.returns_analyzer(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ra_build(p_tenant, p_days, current_date);
end $$;

-- Daily: tell the owners once a month per product when its return rate has doubled.
create or replace function analytics.returns_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; h jsonb; n int := 0; c int; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from commerce.refunds r where r.tenant_id = m.tenant_id and r.created_at >= current_date - 30)
         or exists (select 1 from revenue.returns r where r.tenant_id = m.tenant_id and r.status = 'credited'
                     and coalesce(r.received_on, r.requested_on) >= current_date - 30)
         or exists (select 1 from accounting.credit_notes r where r.tenant_id = m.tenant_id and r.credit_date >= current_date - 30))
  loop
    begin
      g := analytics.ra_build(t.tenant_id, 90, current_date);
      for h in select * from jsonb_array_elements(g->'doubled') loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when h->>'kind' = 'new' then 'Returns started on ' || (h->>'name') else 'Return rate doubled on ' || (h->>'name') end,
               format('%s: %s%% of sales came back in the last 30 days (%s returns), against %s%% before.',
                      h->>'name', h->>'recent_rate_pct', h->>'recent_returns', h->>'earlier_rate_pct'),
               '/dashboard/inventory/profit#returns', 'returns:double:' || (h->>'key') || ':' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics c = row_count;
        n := n + c;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ra_reason(text), analytics.ra_rows(uuid, date, date), analytics.ra_sales(uuid, date, date),
  analytics.ra_build(uuid, int, date), analytics.returns_notify_all() from public, anon, authenticated;
revoke all on function analytics.returns_analyzer(uuid, int) from public, anon;
grant execute on function analytics.returns_analyzer(uuid, int) to authenticated;

select cron.schedule('returns-analyzer-daily', '46 7 * * *', 'select analytics.returns_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'returns-analyzer-daily');
