-- 7410 Returns not sent back.
--
-- A return to supplier is raised as a draft: the goods are picked out to go back, but until someone ships it the stock
-- stays on the shelf, the bill is not reduced and no credit note is asked for. This lists every draft return still
-- sitting in stock, how long it has waited, the credit it is holding up, and whether the goods are still there to send.
--
-- Reuses what exists (no new tables, read only, never changes a return, item, supplier or stock record):
--   inventory.supplier_returns (status 'draft') and inventory.supplier_return_lines: the same rows the Returns to supplier
--     page lists as "Ready to ship". Shipping stays a person's step (inventory.ship_supplier_return).
--   inventory.stock_levels at the return's location (or the main location when none was set): if fewer units are on hand
--     than the return needs, the goods were sold or used since, and the return cannot go out as raised.
--   accounting.bills: the credit is the return value in base currency (quantity x unit cost x bill exchange rate, the same
--     amount ship_supplier_return would credit). A bill already paid means the supplier owes a refund, not a deduction;
--     a voided bill means the return can no longer be shipped and should be cancelled.
-- Once a return is shipped it leaves this list and 6570 (supplier credit note chaser) follows its credit note.
-- Stages by days since the return was raised: under 7 "recent", 7 to 29 "waiting", 30 or more "stuck".
-- Who can see it: anyone who can read purchasing and stock (procure.require_read), as on the Returns to supplier page.
-- Rules only, no AI.

create or replace function inventory.rtv7410_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_waiting constant int := 7;
  c_stuck constant int := 30;
  c_limit constant int := 100;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_main uuid := (select l.id from inventory.locations l where l.tenant_id = p_tenant and l.is_main limit 1);
  v_tot jsonb; v_items jsonb; v_vendors jsonb; v_sentence text;
  v_n int; v_credit numeric; v_stock numeric; v_n_late int; v_credit_late numeric; v_short int; v_paid int; v_void int; v_oldest int;
begin
  with lines as (
    select s.id as return_id, sl.item_id, sl.quantity, sl.unit_cost,
           coalesce(i.avg_cost, 0) as avg_cost,
           case when coalesce(s.location_id, v_main) is null then null
                else coalesce((select st.quantity from inventory.stock_levels st
                      where st.item_id = sl.item_id and st.location_id = coalesce(s.location_id, v_main)
                        and st.tenant_id = p_tenant), 0) end as on_hand
    from inventory.supplier_returns s
    join inventory.supplier_return_lines sl on sl.return_id = s.id and sl.tenant_id = p_tenant
    left join inventory.items i on i.id = sl.item_id and i.tenant_id = p_tenant
    where s.tenant_id = p_tenant and s.status = 'draft'
  ), per_return as (
    select return_id, count(*) as line_count, sum(quantity) as units,
           sum(quantity * unit_cost) as value, sum(quantity * avg_cost) as stock_value,
           count(*) filter (where on_hand is not null and on_hand < quantity) as short_lines
    from lines group by return_id
  ), base as (
    select s.id, inventory.rtv_ref(s.number) as ref, s.reason, b.id as bill_id, b.bill_number, b.status as bill_status,
           coalesce(s.vendor_id, b.vendor_id) as vendor_id, coalesce(v.name, 'Unknown supplier') as vendor,
           coalesce(loc.name, 'Main location') as location,
           s.created_at::date as raised_on, greatest(p_today - s.created_at::date, 0) as days,
           p.line_count, p.units, p.short_lines,
           round(p.value * coalesce(b.exchange_rate, 1), 2) as credit,
           round(p.stock_value, 2) as stock_value,
           case
             when b.status = 'void' then 'The bill was voided, so this return cannot be shipped. Cancel it or raise it on the right bill.'
             when p.short_lines > 0 then 'Fewer units are on hand than the return needs: the goods were sold or used since it was raised.'
             when b.status = 'paid' then 'The bill is already paid, so ask the supplier for a refund as well as the credit note.'
           end as note
    from inventory.supplier_returns s
    join per_return p on p.return_id = s.id
    join accounting.bills b on b.id = s.bill_id and b.tenant_id = p_tenant
    left join accounting.vendors v on v.id = coalesce(s.vendor_id, b.vendor_id)
    left join inventory.locations loc on loc.id = coalesce(s.location_id, v_main)
    where s.tenant_id = p_tenant and s.status = 'draft'
  ), tmp as (
    select base.*, case when days >= c_stuck then 'stuck' when days >= c_waiting then 'waiting' else 'recent' end as stage from base
  )
  select count(*), coalesce(sum(credit), 0), coalesce(sum(stock_value), 0),
         count(*) filter (where stage <> 'recent'), coalesce(sum(credit) filter (where stage <> 'recent'), 0),
         count(*) filter (where short_lines > 0), count(*) filter (where bill_status = 'paid'),
         count(*) filter (where bill_status = 'void'), coalesce(max(days), 0),
         coalesce((select jsonb_agg(to_jsonb(x) order by x.days desc, x.credit desc)
                     from (select * from tmp order by days desc, credit desc limit c_limit) x), '[]'::jsonb),
         coalesce((select jsonb_agg(to_jsonb(g) order by g.credit desc)
                     from (select vendor_id, vendor, count(*) as returns, round(sum(credit), 2) as credit,
                                  max(days) as oldest_days
                             from tmp group by vendor_id, vendor order by 4 desc limit 10) g), '[]'::jsonb)
    into v_n, v_credit, v_stock, v_n_late, v_credit_late, v_short, v_paid, v_void, v_oldest, v_items, v_vendors
    from tmp;

  v_tot := jsonb_build_object('count', v_n, 'credit', round(v_credit, 2), 'stock_value', round(v_stock, 2),
    'late_count', v_n_late, 'late_credit', round(v_credit_late, 2), 'short_count', v_short,
    'paid_bill_count', v_paid, 'void_bill_count', v_void, 'oldest_days', v_oldest);

  v_sentence := case
    when v_n = 0 then 'Every return to a supplier has been shipped. Nothing is waiting on the shelf.'
    else concat_ws(' ',
      format('%s return%s raised but not sent back, holding up %s of credit.', v_n, case when v_n = 1 then '' else 's' end,
        to_char(v_credit, 'FM999,999,999,990')),
      case when v_n_late > 0 then format('%s waited %s days or more (oldest %s days).', v_n_late, c_waiting, v_oldest) end,
      case when v_short > 0 then format('%s no longer %s the goods on hand.', v_short, case when v_short = 1 then 'has' else 'have' end) end,
      case when v_void > 0 then format('%s sit%s on a voided bill.', v_void, case when v_void = 1 then 's' else '' end) end) end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'waiting_after_days', c_waiting, 'stuck_after_days', c_stuck,
    'totals', v_tot, 'vendors', v_vendors, 'items', v_items, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function inventory.returns_not_sent_back(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return inventory.rtv7410_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once a week while returns 7 days old or more are still on the shelf.
create or replace function inventory.rtv7410_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct s.tenant_id from inventory.supplier_returns s
     where s.status = 'draft' and s.created_at < now() - interval '7 days'
  loop
    begin
      g := inventory.rtv7410_build(t.tenant_id, current_date);
      if (g->'totals'->>'late_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->'totals'->>'late_count') || ' return' || case when (g->'totals'->>'late_count') = '1' then '' else 's' end || ' to supplier not sent back',
               g->>'sentence', '/dashboard/inventory/supplier-returns#not-sent-back', 'rtv7410:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function inventory.rtv7410_build(uuid, date), inventory.rtv7410_notify_all() from public, anon, authenticated;
revoke all on function inventory.returns_not_sent_back(uuid) from public, anon;
grant execute on function inventory.returns_not_sent_back(uuid) to authenticated;

select cron.schedule('returns-not-sent-back-daily', '33 15 * * *', 'select inventory.rtv7410_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'returns-not-sent-back-daily');
