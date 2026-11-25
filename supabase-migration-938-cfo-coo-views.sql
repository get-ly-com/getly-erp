-- 938: CFO view and COO view (same depth as the CEO view)
--
-- intelligence.ops_metrics(p_tenant): operations numbers (orders stuck, hours to ship, production yield and late
--   orders, field jobs overdue, old tickets, late supplier orders, items to reorder, slow stock value, no-shows).
-- intelligence.fin_metrics(p_tenant): finance numbers (cash, runway, 13-week low, DSO/DPO/DIO and cash cycle, working
--   capital, margins, overdue in and out, net sales tax for 90 days, book score).
-- analytics.cfo_overview / analytics.coo_overview: those numbers plus a rule-based "needs attention" list each.
-- build_plan gets operations actions ('ops:<metric>', target 0), measured live by ceo_plan, so the COO has a plan too.

create or replace function intelligence.ops_metrics(p_tenant uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'orders_stuck', (select count(*) from commerce.orders where tenant_id = p_tenant and shipped_at is null and cancelled_at is null and paid_at is not null and paid_at < now() - interval '2 days'),
    'fulfilment_hours', (select round((avg(extract(epoch from (shipped_at - coalesce(paid_at, created_at))) / 3600))::numeric, 1) from commerce.orders where tenant_id = p_tenant and shipped_at > now() - interval '30 days'),
    'orders_30d', (select count(*) from commerce.orders where tenant_id = p_tenant and created_at > now() - interval '30 days'),
    'production_late', (select count(*) from mfg.orders where tenant_id = p_tenant and due_date < current_date and done_at is null and coalesce(status,'') not in ('done','cancelled')),
    'yield_pct', (select round(sum(coalesce(produced,0)) / nullif(sum(coalesce(produced,0)) + sum(coalesce(scrapped,0)), 0) * 100, 1) from mfg.orders where tenant_id = p_tenant and created_at > now() - interval '90 days'),
    'jobs_overdue', (select count(*) from field.jobs where tenant_id = p_tenant and completed_at is null and cancelled_at is null and resolve_due < now()),
    'first_time_fix_pct', (select round(count(*) filter (where first_time_fix)::numeric / nullif(count(*) filter (where completed_at is not null), 0) * 100) from field.jobs where tenant_id = p_tenant and created_at > now() - interval '90 days'),
    'tickets_old', (select count(*) from chat.tickets where tenant_id = p_tenant and solved_at is null and closed_at is null and created_at < now() - interval '7 days'),
    'sla_misses_30d', (select count(*) from chat.tickets where tenant_id = p_tenant and created_at > now() - interval '30 days' and first_response_due_at is not null and coalesce(first_responded_at, now()) > first_response_due_at),
    'pos_overdue', (select count(*) from accounting.purchase_orders po where po.tenant_id = p_tenant and coalesce(po.supplier_promised_date, po.expected_date) < current_date
                      and coalesce(po.status,'') not in ('received','closed','cancelled','rejected','draft') and not exists (select 1 from procure.receipts r where r.po_id = po.id)),
    'reorder_items', (select count(*) from inventory.items where tenant_id = p_tenant and reorder_level > 0 and coalesce(quantity,0) <= reorder_level),
    'slow_stock_value', (select round(coalesce(sum(coalesce(i.stock_value, i.quantity*coalesce(i.avg_cost,0))),0), 2) from inventory.items i where i.tenant_id = p_tenant and coalesce(i.quantity,0) > 0
                           and not exists (select 1 from inventory.movements mv where mv.item_id = i.id and mv.change < 0 and mv.created_at > now() - interval '90 days')),
    'noshow_pct_30d', (select round(count(*) filter (where attendance in ('no_show','noshow','absent'))::numeric / nullif(count(*), 0) * 100, 1) from scheduler.bookings where tenant_id = p_tenant and starts_at between now() - interval '30 days' and now())
  ));
$$;

create or replace function intelligence.fin_metrics(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m jsonb := (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1);
  wc jsonb := intelligence.role_report(p_tenant, 'working_capital'); cl jsonb := intelligence.plan_cash_low(p_tenant); r jsonb := '{}'::jsonb; x jsonb; gm numeric; tax numeric; ap_over numeric;
begin
  for x in select e from jsonb_array_elements(coalesce(wc->'rows','[]')) e loop
    r := r || jsonb_build_object(case x->>'measure' when 'Days to get paid (DSO)' then 'dso' when 'Days to pay suppliers (DPO)' then 'dpo' when 'Days of stock (DIO)' then 'dio'
                                   when 'Cash cycle' then 'cycle' when 'Working capital tied up' then 'wc' when 'You owe suppliers' then 'ap' when 'Stock on hand' then 'stock' else 'x_'||md5(x->>'measure') end, x->>'value');
  end loop;
  select round(sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end - case when a.type = 'expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%') then l.debit - l.credit else 0 end)
               / nullif(sum(case when a.type = 'revenue' then l.credit - l.debit else 0 end), 0) * 100, 1),
         sum(case when a.type = 'liability' and (a.name ilike '%output%' or a.name ilike '%vat payable%' or a.name ilike '%gst payable%' or a.name ilike '%sales tax%') then l.credit - l.debit else 0 end)
       - sum(case when a.type = 'asset' and (a.name ilike '%input%' or a.name ilike '%vat recoverable%' or a.name ilike '%gst receivable%') then l.debit - l.credit else 0 end)
    into gm, tax
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and je.entry_date > current_date - 90;
  select coalesce(sum(greatest(amount - coalesce(amount_paid,0), 0)),0) into ap_over from accounting.bills where tenant_id = p_tenant and status in ('open','partial') and due_date < current_date;
  return jsonb_strip_nulls(jsonb_build_object(
    'cash', m->'cash_balance', 'runway', m->'cash_runway_months', 'burn', m->'monthly_burn',
    'cash_low', cl->'low', 'cash_low_week', cl->'week',
    'revenue_30d', m->'revenue_30d', 'profit_30d', m->'net_profit_30d', 'net_margin', m->'net_margin_pct', 'gross_margin_90d', gm,
    'ar', m->'ar_outstanding', 'ar_overdue', m->'ar_overdue', 'ar_overdue_pct', m->'ar_overdue_pct', 'ap_overdue', round(ap_over,2),
    'tax_net_90d', round(coalesce(tax,0),2), 'book_score', (intelligence.book_checks(p_tenant)->'score'))
    || r);
end $$;

create or replace function analytics.cfo_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); f jsonb := intelligence.fin_metrics(p_tenant); att jsonb := '[]'::jsonb; base text := accounting.base_currency(p_tenant);
begin
  if (f->>'cash_low')::numeric < 0 then att := att || jsonb_build_object('tone','danger','flag','Urgent','text','Cash goes to '||intelligence.fmt((f->>'cash_low')::numeric)||' in the week of '||to_char((f->>'cash_low_week')::date,'DD Mon')||' on the 13-week forecast.','link','/saas/finance'); end if;
  if (f->>'runway')::numeric < 3 then att := att || jsonb_build_object('tone','danger','flag','Urgent','text','Runway is '||(f->>'runway')||' months at the current spend.','link','/saas/finance');
  elsif (f->>'runway')::numeric < 6 then att := att || jsonb_build_object('tone','warn','flag','Watch','text','Runway is '||(f->>'runway')||' months; aim for 6.','link','/saas/finance'); end if;
  if (f->>'ar_overdue_pct')::numeric > 30 then att := att || jsonb_build_object('tone','danger','flag','Urgent','text',(f->>'ar_overdue_pct')||'% of what customers owe is overdue ('||intelligence.fmt((f->>'ar_overdue')::numeric)||').','link','/saas/accounting/invoices'); end if;
  if (f->>'ap_overdue')::numeric > 0 then att := att || jsonb_build_object('tone','warn','flag','Watch','text',intelligence.fmt((f->>'ap_overdue')::numeric)||' of supplier bills are past due.','link','/saas/accounting/bills'); end if;
  if (f->>'net_margin')::numeric < 0 then att := att || jsonb_build_object('tone','danger','flag','Urgent','text','Net margin is '||(f->>'net_margin')||'% over the last 30 days.','link','/saas/accounting/reports'); end if;
  if (f->>'book_score')::numeric < 90 then att := att || jsonb_build_object('tone','warn','flag','Books','text','Book quality is '||(f->>'book_score')||' / 100: fix it before the numbers go to the board or the bank.','link','/saas/analytics/reports'); end if;
  return jsonb_build_object('base', base, 'metrics', f, 'attention', att, 'can_act', v_role in ('owner','admin'));
end $$;

create or replace function analytics.coo_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); o jsonb := intelligence.ops_metrics(p_tenant); att jsonb := '[]'::jsonb; base text := accounting.base_currency(p_tenant);
begin
  if (o->>'orders_stuck')::int > 0 then att := att || jsonb_build_object('tone','danger','flag','Urgent','text',(o->>'orders_stuck')||' paid orders are more than 2 days old and not shipped.','link','/saas/shop'); end if;
  if (o->>'production_late')::int > 0 then att := att || jsonb_build_object('tone','danger','flag','Urgent','text',(o->>'production_late')||' production orders are past their due date.','link','/saas/manufacturing'); end if;
  if (o->>'jobs_overdue')::int > 0 then att := att || jsonb_build_object('tone','danger','flag','Urgent','text',(o->>'jobs_overdue')||' field jobs are past their resolve-by time.','link','/saas/field'); end if;
  if (o->>'pos_overdue')::int > 0 then att := att || jsonb_build_object('tone','warn','flag','Watch','text',(o->>'pos_overdue')||' purchase orders are late from suppliers.','link','/saas/inventory'); end if;
  if (o->>'reorder_items')::int > 0 then att := att || jsonb_build_object('tone','warn','flag','Watch','text',(o->>'reorder_items')||' items are at or below their reorder level.','link','/saas/inventory'); end if;
  if (o->>'tickets_old')::int > 0 then att := att || jsonb_build_object('tone','warn','flag','Watch','text',(o->>'tickets_old')||' support tickets have been open more than a week.','link','/saas/chat'); end if;
  if (o->>'yield_pct')::numeric < 95 then att := att || jsonb_build_object('tone','warn','flag','Watch','text','Production yield is '||(o->>'yield_pct')||'%.','link','/saas/manufacturing'); end if;
  if (o->>'noshow_pct_30d')::numeric > 5 then att := att || jsonb_build_object('tone','warn','flag','Watch','text',(o->>'noshow_pct_30d')||'% of bookings in the last 30 days were no-shows.','link','/saas/scheduler'); end if;
  if (o->>'slow_stock_value')::numeric > 0 then att := att || jsonb_build_object('tone','warn','flag','Watch','text',intelligence.fmt((o->>'slow_stock_value')::numeric)||' of stock has not moved out in 90 days.','link','/saas/inventory'); end if;
  return jsonb_build_object('base', base, 'metrics', o, 'attention', att, 'can_act', v_role in ('owner','admin'));
end $$;

-- Operations actions in the 90-day plan
do $mig$
declare src text;
begin
  src := pg_get_functiondef('intelligence.build_plan(uuid)'::regprocedure);
  src := replace(src, $a$  update intelligence.ceo_plan_items set status = 'done', auto_closed = true, done_at = now(), updated_at = now()$a$,
$a$  declare om jsonb := intelligence.ops_metrics(p_tenant); okey text; ot text; ol text; od int;
  begin
    foreach okey in array array['orders_stuck','production_late','jobs_overdue','pos_overdue','reorder_items','tickets_old'] loop
      if coalesce((om->>okey)::numeric, 0) > 0 then
        ot := case okey when 'orders_stuck' then 'Ship every paid order within 2 days' when 'production_late' then 'Clear late production orders'
                when 'jobs_overdue' then 'Clear field jobs past their resolve-by time' when 'pos_overdue' then 'Get late supplier orders delivered'
                when 'reorder_items' then 'Reorder items at or below their reorder level' else 'Close support tickets older than a week' end;
        ol := case okey when 'orders_stuck' then '/saas/shop' when 'production_late' then '/saas/manufacturing' when 'jobs_overdue' then '/saas/field'
                when 'pos_overdue' then '/saas/inventory' when 'reorder_items' then '/saas/inventory' else '/saas/chat' end;
        od := case okey when 'orders_stuck' then 7 when 'jobs_overdue' then 7 when 'tickets_old' then 14 else 30 end;
        k := 'ops:'||okey; keys := array_append(keys, k);
        insert into intelligence.ceo_plan_items as p (company_id, key, source, title, why, steps, metric, direction, baseline, target, impact, priority, due_on, link)
        values (p_tenant, k, 'ops', ot, (om->>okey)||' right now. Target: none.', '[]'::jsonb, 'ops:'||okey, 'down', (om->>okey)::numeric, 0, null,
                case okey when 'orders_stuck' then 15 when 'jobs_overdue' then 15 when 'production_late' then 20 else 45 end, current_date + od, ol)
        on conflict (company_id, key) where status in ('open','in_progress') do update set why = excluded.why, updated_at = now();
      end if;
    end loop;
  end;

  update intelligence.ceo_plan_items set status = 'done', auto_closed = true, done_at = now(), updated_at = now()$a$);
  if position('ops_metrics' in src) = 0 then raise exception 'build_plan patch did not apply'; end if;
  execute src;

  src := pg_get_functiondef('analytics.ceo_plan(uuid)'::regprocedure);
  src := replace(src, $a$  q jsonb; cl jsonb; base text := accounting.base_currency(p_tenant);$a$,
                      $a$  q jsonb; cl jsonb; om jsonb; base text := accounting.base_currency(p_tenant);$a$);
  src := replace(src, $a$  return jsonb_build_object($a$, $a$  if exists (select 1 from intelligence.ceo_plan_items where company_id = p_tenant and metric like 'ops:%' and status in ('open','in_progress')) then om := intelligence.ops_metrics(p_tenant); end if;
  return jsonb_build_object($a$);
  src := replace(src, $a$          when p.metric = 'cash_low' then (cl->>'low')::numeric$a$, $a$          when p.metric = 'cash_low' then (cl->>'low')::numeric
          when p.metric like 'ops:%' then coalesce((om->>substr(p.metric, 5))::numeric, 0)$a$);
  if position($a$p.metric like 'ops:%'$a$ in src) = 0 then raise exception 'ceo_plan patch did not apply'; end if;
  execute src;
end $mig$;

alter table intelligence.ceo_plan_items drop constraint if exists ceo_plan_items_source_check;
select intelligence.build_plan(t) from (select distinct company_id t from intelligence.company_snapshots) z;

revoke all on function intelligence.ops_metrics(uuid), intelligence.fin_metrics(uuid), intelligence.build_plan(uuid) from public, anon, authenticated;
revoke all on function analytics.cfo_overview(uuid), analytics.coo_overview(uuid), analytics.ceo_plan(uuid) from public, anon;
grant execute on function analytics.cfo_overview(uuid), analytics.coo_overview(uuid), analytics.ceo_plan(uuid) to authenticated;

-- Applied as 938 + 938b-938e. 938c: yield used integer division (fixed with ::numeric); 'Customers owe you' maps to
-- ar_text. 938e: singular wording in the COO attention list ("1 purchase order is late").
-- 938f (applied): attention amounts carry the currency ("186 USD of stock ..."); ops plan items say "Target: 0.".
