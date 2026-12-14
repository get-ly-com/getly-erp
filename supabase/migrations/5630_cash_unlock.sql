-- 5630 Cash unlock: where is cash stuck, and which move frees the most of it?
-- Cash weather (5430) says when cash runs short. This lists what you can do about it and ranks it by cash freed.
-- Three places cash hides, each read from what already exists (nothing is recomputed a second way):
--   stock         planning.slow_stock (197, the markdown agent): excess stock and what clearing it at the suggested price brings in
--   receivables   accounting.open_items_at(receivable) past due date, aged 1-30 / 31-60 / 61-90 / 90+
--   suppliers     bills you paid more than 5 days before the due date (last 180 days, 2+ payments per supplier), unless
--                 that supplier has an early-payment discount in accounting.payment_terms; the open bills of those
--                 suppliers falling due in the next 30 days are the cash you can keep until the due date
-- It also reads the 13-week forecast (1646) for the lowest point, so the card can say whether the total covers the gap.
-- Rules only, no AI. The three amounts are not simulated together: stock needs sales, receivables need chasing, and
-- supplier timing is a delay, so the total is "up to", and each move says what it takes.

-- No role check: callers must already be allowed (analytics.cash_unlock) or be the weekly job.
create or replace function analytics.cash_unlock_calc(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  fc jsonb := accounting.cash_forecast_13w_detail(p_tenant);
  cur text := fc->>'currency';
  v_open numeric := coalesce((fc->>'opening_cash')::numeric, 0);
  v_min numeric := greatest(coalesce((fc->>'min_cash')::numeric, 0), 0);
  v_low numeric; v_line numeric; v_gap numeric;
  s_n int; s_tied numeric; s_free numeric; s_items jsonb;
  r_n int; r_amt numeric; r_old numeric; r_buckets jsonb; r_items jsonb;
  p_n int; p_amt numeric; p_items jsonb;
  v_moves jsonb := '[]'::jsonb; v_total numeric;
  f text := 'FM999G999G990D00';
begin
  select coalesce(min((w->>'low')::numeric), v_open) into v_low from jsonb_array_elements(coalesce(fc->'weeks', '[]'::jsonb)) w;
  v_low := least(v_low, v_open);
  v_line := case when v_min > 0 then v_min else 0 end;
  v_gap := round(greatest(v_line - v_low, 0), 2);

  -- 1. slow stock
  with s as materialized (select * from planning.slow_stock(p_tenant))
  select (select count(*) from s), (select coalesce(sum(tied_up), 0) from s), (select coalesce(sum(freed), 0) from s),
         (select coalesce(jsonb_agg(jsonb_build_object('item_id', t.item_id, 'sku', t.sku, 'name', t.name, 'excess', t.excess,
            'cover_days', t.cover_days, 'last_sale', t.last_sale, 'tied_up', t.tied_up, 'markdown_pct', t.markdown_pct,
            'new_price', t.new_price, 'freed', t.freed) order by t.freed desc), '[]'::jsonb)
            from (select * from s order by freed desc limit 8) t)
    into s_n, s_tied, s_free, s_items;

  -- 2. overdue receivables
  with o as (
    select o.doc_id, o.doc_number, o.due_date, o.base_open, current_date - o.due_date late,
           coalesce(c.name, i.customer_name) customer
      from accounting.open_items_at(p_tenant, 'receivable', current_date) o
      join accounting.invoices i on i.id = o.doc_id and i.tenant_id = p_tenant
      left join accounting.customers c on c.id = i.customer_id
     where o.base_open > 0 and o.due_date < current_date)
  select count(*), coalesce(sum(base_open), 0), coalesce(sum(base_open) filter (where late > 60), 0),
         jsonb_build_object(
           'd1_30', coalesce(sum(base_open) filter (where late between 1 and 30), 0),
           'd31_60', coalesce(sum(base_open) filter (where late between 31 and 60), 0),
           'd61_90', coalesce(sum(base_open) filter (where late between 61 and 90), 0),
           'd90_plus', coalesce(sum(base_open) filter (where late > 90), 0))
    into r_n, r_amt, r_old, r_buckets from o;
  with o as (
    select o.doc_id, o.doc_number, o.due_date, o.base_open, current_date - o.due_date late,
           coalesce(c.name, i.customer_name) customer
      from accounting.open_items_at(p_tenant, 'receivable', current_date) o
      join accounting.invoices i on i.id = o.doc_id and i.tenant_id = p_tenant
      left join accounting.customers c on c.id = i.customer_id
     where o.base_open > 0 and o.due_date < current_date)
  select coalesce(jsonb_agg(jsonb_build_object('id', t.doc_id, 'number', t.doc_number, 'customer', t.customer, 'due', t.due_date,
           'days_late', t.late, 'amount', round(t.base_open, 2)) order by t.base_open desc), '[]'::jsonb)
    into r_items from (select * from o order by base_open desc limit 8) t;

  -- 3. suppliers paid early
  with early as (
    select b.vendor_id, count(*) n, round(avg(b.due_date - p.payment_date))::int avg_early
      from accounting.payments p
      join accounting.bills b on b.id = p.bill_id and b.tenant_id = p_tenant
     where p.tenant_id = p_tenant and p.voided_at is null and p.bill_id is not null
       and p.payment_date >= current_date - 180 and b.due_date is not null
     group by b.vendor_id
    having count(*) >= 2 and avg(b.due_date - p.payment_date) >= 5
  ), keep as (
    select e.* from early e
     where not exists (
       select 1 from accounting.vendor_payment_terms vt
         join accounting.payment_terms pt on pt.id = vt.payment_term_id and pt.tenant_id = p_tenant
        where vt.tenant_id = p_tenant and vt.vendor_id = e.vendor_id and vt.is_active and coalesce(pt.discount_percent, 0) > 0)
  ), open_b as (
    select k.vendor_id, v.name vendor, k.n, k.avg_early, count(*) bills, sum(o.base_open) amount, min(o.due_date) next_due
      from keep k
      join accounting.bills b on b.vendor_id = k.vendor_id and b.tenant_id = p_tenant
      join accounting.open_items_at(p_tenant, 'payable', current_date) o on o.doc_id = b.id
      left join accounting.vendors v on v.id = k.vendor_id
     where o.base_open > 0 and o.due_date >= current_date and o.due_date <= current_date + 30
     group by k.vendor_id, v.name, k.n, k.avg_early)
  select coalesce(sum(bills), 0)::int, coalesce(sum(amount), 0),
         coalesce(jsonb_agg(jsonb_build_object('vendor_id', vendor_id, 'vendor', vendor, 'paid_early_count', n,
           'avg_days_early', avg_early, 'open_bills', bills, 'amount', round(amount, 2), 'next_due', next_due)
           order by amount desc), '[]'::jsonb)
    into p_n, p_amt, p_items from open_b;

  if s_free > 0 then
    v_moves := v_moves || jsonb_build_object('kind', 'stock', 'count', s_n, 'amount', round(s_free, 2), 'tied_up', round(s_tied, 2),
      'title', 'Clear ' || s_n || case when s_n = 1 then ' slow item' else ' slow items' end,
      'detail', to_char(s_tied, f) || ' ' || cur || ' of cost sits in stock that is not selling. Selling the excess at the suggested prices brings in '
        || to_char(s_free, f) || ' ' || cur || '.',
      'takes', 'Sales: needs customers to buy at the new prices', 'link', '/dashboard/inventory/smart-reorder', 'items', s_items);
  end if;
  if r_amt > 0 then
    v_moves := v_moves || jsonb_build_object('kind', 'receivables', 'count', r_n, 'amount', round(r_amt, 2), 'older_than_60', round(r_old, 2),
      'title', 'Collect ' || r_n || case when r_n = 1 then ' overdue invoice' else ' overdue invoices' end,
      'detail', to_char(r_amt, f) || ' ' || cur || ' is past its due date, ' || to_char(r_old, f) || ' of it by more than 60 days. Chase the biggest first.',
      'takes', 'A call or reminder per customer', 'link', '/dashboard/accounting/collections', 'buckets', r_buckets, 'items', r_items);
  end if;
  if p_amt > 0 then
    v_moves := v_moves || jsonb_build_object('kind', 'suppliers', 'count', p_n, 'amount', round(p_amt, 2),
      'title', 'Pay ' || p_n || case when p_n = 1 then ' bill' else ' bills' end || ' on the due date, not early',
      'detail', 'Your payments to these suppliers usually go out well before the due date, with no early-payment discount to earn. '
        || to_char(p_amt, f) || ' ' || cur || ' falls due in the next 30 days; keep it in the bank until the day.',
      'takes', 'Nothing but waiting: schedule payment for the due date', 'link', '/dashboard/accounting/bills', 'items', p_items);
  end if;

  select coalesce(jsonb_agg(m order by (m->>'amount')::numeric desc), '[]'::jsonb) into v_moves from jsonb_array_elements(v_moves) m;
  select coalesce(sum((m->>'amount')::numeric), 0) into v_total from jsonb_array_elements(v_moves) m;

  return jsonb_build_object('currency', cur, 'opening_cash', round(v_open, 2), 'min_cash', round(v_min, 2),
    'lowest', round(v_low, 2), 'gap', v_gap, 'tight', v_low < v_line or v_low < 0,
    'moves', v_moves, 'total', round(v_total, 2), 'covers_gap', v_total >= v_gap, 'notes', coalesce(fc->'notes', '[]'::jsonb));
end $$;

create or replace function analytics.cash_unlock(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);  -- owner, admin or accountant, or it raises
  return analytics.cash_unlock_calc(p_tenant);
end $$;

-- Mondays: when the forecast dips under the line and there is something to unlock, tell each owner once a week.
-- (Weekly because the slow stock check is the heavy part. p_only limits a run to one company, for testing.)
create or replace function analytics.cash_unlock_warn_all(p_only uuid default null)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r jsonb; top jsonb; n int := 0;
begin
  for t in
    select distinct on (m.tenant_id) m.tenant_id, m.user_id
      from public.tenant_members m
     where m.role = 'owner' and (p_only is null or m.tenant_id = p_only)
       and (exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.status in ('open', 'partial'))
            or exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.status in ('sent', 'partial')))
     order by m.tenant_id, m.user_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform set_config('request.jwt.claim.sub', t.user_id::text, true);
      r := analytics.cash_unlock_calc(t.tenant_id);
      if (r->>'tight')::boolean and (r->>'total')::numeric > 0 then
        top := r->'moves'->0;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               'Cash is tight: ' || to_char((r->>'total')::numeric, 'FM999G999G990D00') || ' ' || coalesce(r->>'currency', '') || ' can be freed',
               'Lowest forecast cash is ' || (r->>'lowest') || ' ' || coalesce(r->>'currency', '') || '. Biggest move: ' || (top->>'title')
                 || ' (' || (top->>'amount') || ').',
               '/dashboard/analytics/forecast#cash-unlock',
               'cashunlock:' || to_char(current_date, 'IYYY-IW'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function analytics.cash_unlock_calc(uuid), analytics.cash_unlock_warn_all(uuid) from public, anon, authenticated;
revoke all on function analytics.cash_unlock(uuid) from public, anon;
grant execute on function analytics.cash_unlock(uuid) to authenticated;

select cron.schedule('cash-unlock-weekly', '30 6 * * 1', 'select analytics.cash_unlock_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'cash-unlock-weekly');
