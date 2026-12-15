-- 6570 Supplier credit note chaser.
--
-- When goods go back to a supplier, or a supplier bill is rejected as wrong, the money only comes back once the supplier
-- issues a credit note. This lists every case where that credit is still missing, how long it has waited, and how much.
--
-- Reuses what exists (no new tables, read only):
--   inventory.supplier_returns (status 'shipped', credit_amount) and accounting.vendor_credits: shipping a return books a vendor
--     credit and links it in vendor_credit_id. A shipped return with no live credit (never linked, or the credit was voided) is
--     "returned, no credit note".
--   accounting.ap_bill_approvals (status 'rejected', comment) on a bill that is still unpaid: "disputed bill". It is cleared
--     when a live vendor credit dated on or after the rejection exists on that bill.
-- Stages by days waiting: under 14 days "recent" (supplier still has time, not counted as to chase), 14 to 44 "chase", 45 or more "overdue".
-- Money waiting = the credit value of returns with no credit (base currency). Disputed bills show the unpaid balance in
-- question separately and are not added to the money waiting, because the credit the supplier will agree to is not known.
-- Owners, admins and accountants only (analytics.ceo_role). Rules only, no AI.

create or replace function analytics.scn_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_chase constant int := 14;
  c_overdue constant int := 45;
  c_limit constant int := 100;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_items jsonb; v_vendors jsonb; v_tot jsonb; v_sentence text;
  v_n_ret int; v_amt_ret numeric; v_n_dis int; v_amt_dis numeric; v_n_chase int; v_amt_chase numeric; v_oldest int;
begin
  with base as (
    -- Goods shipped back with no live credit note
    select 'returned'::text as kind, inventory.rtv_ref(sr.number) as ref, b.vendor_id, coalesce(v.name, 'Unknown supplier') as vendor,
           b.id as bill_id, b.bill_number, b.status as bill_status, coalesce(b.currency, v_cur) as currency,
           coalesce(sr.shipped_on, sr.created_at::date) as since,
           greatest(p_today - coalesce(sr.shipped_on, sr.created_at::date), 0) as days,
           sr.credit_amount as amount, round(sr.credit_amount * coalesce(b.exchange_rate, 1), 2) as base_amount,
           case when b.status = 'paid' then 'The bill is already paid, so ask for a refund as well as a credit note.' end as note
    from inventory.supplier_returns sr
    join accounting.bills b on b.id = sr.bill_id and b.tenant_id = p_tenant
    left join accounting.vendors v on v.id = b.vendor_id
    where sr.tenant_id = p_tenant and sr.status = 'shipped' and coalesce(sr.credit_amount, 0) > 0 and b.status <> 'void'
      and not exists (select 1 from accounting.vendor_credits c
                       where c.id = sr.vendor_credit_id and c.tenant_id = p_tenant and c.voided_at is null)
    union all
    -- Bills rejected as wrong that are still unpaid and have no credit since
    select 'disputed', b.bill_number, b.vendor_id, coalesce(v.name, 'Unknown supplier'), b.id, b.bill_number, b.status,
           coalesce(b.currency, v_cur), a.decided_at::date, greatest(p_today - a.decided_at::date, 0),
           b.amount - coalesce(b.amount_paid, 0),
           round((b.amount - coalesce(b.amount_paid, 0)) * coalesce(b.exchange_rate, 1), 2),
           nullif(btrim(coalesce(a.comment, '')), '')
    from accounting.ap_bill_approvals a
    join accounting.bills b on b.id = a.bill_id and b.tenant_id = p_tenant
    left join accounting.vendors v on v.id = b.vendor_id
    where a.tenant_id = p_tenant and a.status = 'rejected' and a.decided_at is not null
      and b.status in ('draft', 'open', 'partial') and b.amount - coalesce(b.amount_paid, 0) > 0
      and not exists (select 1 from accounting.vendor_credits c
                       where c.bill_id = b.id and c.tenant_id = p_tenant and c.voided_at is null and c.credit_date >= a.decided_at::date)
  ), tmp as (
    select base.*, case when days >= c_overdue then 'overdue' when days >= c_chase then 'chase' else 'recent' end as stage from base
  )
  select count(*) filter (where kind = 'returned'), coalesce(sum(base_amount) filter (where kind = 'returned'), 0),
         count(*) filter (where kind = 'disputed'), coalesce(sum(base_amount) filter (where kind = 'disputed'), 0),
         count(*) filter (where kind = 'returned' and stage <> 'recent'),
         coalesce(sum(base_amount) filter (where kind = 'returned' and stage <> 'recent'), 0),
         coalesce(max(days), 0),
         coalesce((select jsonb_agg(to_jsonb(x) order by x.days desc, x.base_amount desc)
                     from (select * from tmp order by days desc, base_amount desc limit c_limit) x), '[]'::jsonb),
         coalesce((select jsonb_agg(to_jsonb(g) order by g.waiting desc, g.in_dispute desc)
                     from (select vendor_id, vendor,
                                  count(*) filter (where kind = 'returned') as returns_waiting,
                                  round(coalesce(sum(base_amount) filter (where kind = 'returned'), 0), 2) as waiting,
                                  count(*) filter (where kind = 'disputed') as disputed_bills,
                                  round(coalesce(sum(base_amount) filter (where kind = 'disputed'), 0), 2) as in_dispute,
                                  max(days) as oldest_days
                             from tmp group by vendor_id, vendor
                            order by 4 desc, 6 desc limit 10) g), '[]'::jsonb)
    into v_n_ret, v_amt_ret, v_n_dis, v_amt_dis, v_n_chase, v_amt_chase, v_oldest, v_items, v_vendors
    from tmp;

  v_tot := jsonb_build_object('returned_count', v_n_ret, 'waiting', round(v_amt_ret, 2),
    'disputed_count', v_n_dis, 'in_dispute', round(v_amt_dis, 2),
    'to_chase_count', v_n_chase, 'to_chase_amount', round(v_amt_chase, 2), 'oldest_days', v_oldest);

  v_sentence := case
    when v_n_ret = 0 and v_n_dis = 0 then 'Every return and rejected bill has its credit note. Nothing to chase.'
    else concat_ws(' ',
      case when v_n_ret > 0 then format('%s return%s sent back with no credit note: %s waiting, %s of it past %s days.',
        v_n_ret, case when v_n_ret = 1 then '' else 's' end, to_char(v_amt_ret, 'FM999,999,999,990'), to_char(v_amt_chase, 'FM999,999,999,990'), c_chase) end,
      case when v_n_dis > 0 then format('%s rejected bill%s still unpaid with no credit note (%s in question).',
        v_n_dis, case when v_n_dis = 1 then '' else 's' end, to_char(v_amt_dis, 'FM999,999,999,990')) end) end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'chase_after_days', c_chase, 'overdue_after_days', c_overdue,
    'totals', v_tot, 'vendors', v_vendors, 'items', v_items, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.supplier_credit_chaser(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.scn_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a week while credit notes past 14 days are still missing.
create or replace function analytics.scn_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from inventory.supplier_returns r where r.tenant_id = m.tenant_id and r.status = 'shipped')
  loop
    begin
      g := analytics.scn_build(t.tenant_id, current_date);
      if (g->'totals'->>'to_chase_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               (g->'totals'->>'to_chase_count') || ' supplier credit note' || case when (g->'totals'->>'to_chase_count') = '1' then '' else 's' end || ' to chase',
               g->>'sentence', '/dashboard/accounting/ap-aging#credit-chaser', 'scn:' || v_key, 'insights'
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

revoke all on function analytics.scn_build(uuid, date), analytics.scn_notify_all() from public, anon, authenticated;
revoke all on function analytics.supplier_credit_chaser(uuid) from public, anon;
grant execute on function analytics.supplier_credit_chaser(uuid) to authenticated;

select cron.schedule('supplier-credit-chaser-daily', '21 11 * * *', 'select analytics.scn_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'supplier-credit-chaser-daily');
