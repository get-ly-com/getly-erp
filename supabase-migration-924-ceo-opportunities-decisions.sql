-- 924: CEO view, Opportunities and Decisions
-- Applied to the database as 924_ceo_opportunities_decisions + 924b (cost creep measured against sales growth,
-- runway context says when funding is needed) + 924c (auto flag on items the books closed). This file is the end state.
--
-- Both come from the company's own books with plain rules, recomputed in intelligence.refresh_company
-- (nightly 02:15 UTC and on "Recalculate now"). Nothing is invented: each item stores the numbers it came from.
--
-- Opportunities (intelligence.opportunities, one row per key, status kept across refreshes):
--   collect_overdue    overdue receivables, cash in                              confidence 0.7
--   faster_payment     days to get paid above 45, cash freed at 45 days          confidence 0.5
--   cost_creep:<acct>  expense account growing >15% faster than sales (top 3)    confidence 0.6
--   win_back           customers who bought in the last year but not 90 days     confidence 0.25 (a quarter won back)
-- Decisions (intelligence.decision_engine, one open row per key; decided rows are kept as history):
--   runway        when runway < 6 months: collect half the overdue / cut costs 15% / both, with new runway
--   cut_costs     when margin < 5%: cut each of the 3 largest cost accounts by 20%, with new margin
--   chase         when over 15% of receivables are overdue: the 3 largest overdue customers
--   concentration when one customer is over 30% of sales: three ways to spread the risk

alter table intelligence.opportunities
  add column if not exists key text,
  add column if not exists cash_impact numeric,
  add column if not exists detail jsonb not null default '{}'::jsonb,
  add column if not exists link text,
  add column if not exists updated_at timestamptz not null default now(),
  add column if not exists changed_by uuid,
  add column if not exists changed_at timestamptz;
create unique index if not exists opportunities_key_uq on intelligence.opportunities(company_id, key);

alter table intelligence.decision_engine
  add column if not exists key text,
  add column if not exists context text,
  add column if not exists status text not null default 'open',
  add column if not exists chosen_option text,
  add column if not exists note text,
  add column if not exists decided_by uuid,
  add column if not exists decided_at timestamptz,
  add column if not exists updated_at timestamptz not null default now();
create unique index if not exists decision_open_key_uq on intelligence.decision_engine(company_id, key) where status = 'open';

create or replace function intelligence.detect_opportunities(p_tenant uuid, m jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare keys text[] := '{}'; r record; v numeric; n int := 0; top jsonb; sales_ratio numeric;
begin
  -- Sales growth over the same two 90-day windows: a cost only counts as creeping if it grew faster than sales
  select case when sum(case when je.entry_date <= current_date-90 then l.credit-l.debit else 0 end) > 0
              then sum(case when je.entry_date > current_date-90 then l.credit-l.debit else 0 end)
                 / sum(case when je.entry_date <= current_date-90 then l.credit-l.debit else 0 end) else 1 end
    into sales_ratio
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
  join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and a.type = 'revenue' and je.entry_date > current_date-180 and je.entry_date <= current_date;
  sales_ratio := greatest(coalesce(sales_ratio, 1), 1);

  -- Upsert keeps the status someone set (in progress, done, dismissed); only the numbers move
  -- 1. Overdue receivables
  v := coalesce((m->>'ar_overdue')::numeric, 0);
  if v > 0 then
    keys := array_append(keys, 'collect_overdue');
    insert into intelligence.opportunities as o (company_id, key, title, description, category, cash_impact, annual_impact, confidence_level, timeline_days, link, detail, status)
    values (p_tenant, 'collect_overdue', 'Collect overdue invoices',
      'Customers are past their due date. Statements and a call to the largest ones usually bring most of it in within a month.',
      'cash', round(v,2), null, 0.7, 30, '/saas/accounting/invoices',
      jsonb_build_object('overdue', v, 'outstanding', m->'ar_outstanding', 'overdue_pct', m->'ar_overdue_pct'), 'open')
    on conflict (company_id, key) do update set cash_impact = excluded.cash_impact, detail = excluded.detail, updated_at = now(),
      status = case when o.status = 'done' then 'open' else o.status end;
  end if;

  -- 2. Customers slow to pay: cash released if days to get paid came down to 45
  v := coalesce((m->>'dso_days')::numeric, 0);
  if v > 45 and coalesce((m->>'revenue_30d')::numeric, 0) > 0 then
    keys := array_append(keys, 'faster_payment');
    insert into intelligence.opportunities as o (company_id, key, title, description, category, cash_impact, confidence_level, timeline_days, link, detail, status)
    values (p_tenant, 'faster_payment', 'Get paid faster',
      'Shorter payment terms on new invoices and an early-payment discount bring cash in sooner.',
      'cash', round((v-45)/30 * (m->>'revenue_30d')::numeric, 2), 0.5, 90, '/saas/accounting/invoices',
      jsonb_build_object('dso_days', v, 'target_days', 45), 'open')
    on conflict (company_id, key) do update set cash_impact = excluded.cash_impact, detail = excluded.detail, updated_at = now();
  end if;

  -- 3. Cost accounts growing more than 15% faster than sales (last 90 days against the 90 before), top 3 by money
  for r in
    select a.id, a.code, a.name,
           sum(case when je.entry_date > current_date-90 then l.debit-l.credit else 0 end)/3 recent,
           sum(case when je.entry_date <= current_date-90 then l.debit-l.credit else 0 end)/3 prior
    from accounting.journal_lines l
    join accounting.journal_entries je on je.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date-180 and je.entry_date <= current_date
    group by a.id, a.code, a.name
    having sum(case when je.entry_date <= current_date-90 then l.debit-l.credit else 0 end) > 0
       and sum(case when je.entry_date > current_date-90 then l.debit-l.credit else 0 end)
         > 1.15 * sales_ratio * sum(case when je.entry_date <= current_date-90 then l.debit-l.credit else 0 end)
    order by (sum(case when je.entry_date > current_date-90 then l.debit-l.credit else 0 end)
            - sum(case when je.entry_date <= current_date-90 then l.debit-l.credit else 0 end)) desc
    limit 3
  loop
    keys := array_append(keys, ('cost_creep:'||r.id));
    insert into intelligence.opportunities as o (company_id, key, title, description, category, annual_impact, monthly_impact, confidence_level, timeline_days, link, detail, status)
    values (p_tenant, 'cost_creep:'||r.id, 'Bring '||r.name||' back to its earlier level',
      r.name||' ('||r.code||') rose from '||round(r.prior)||' to '||round(r.recent)||' a month. Check what changed and renegotiate or stop it.',
      'cost', round((r.recent-r.prior)*12, 2), round(r.recent-r.prior, 2), 0.6, 60, '/saas/accounting/reports',
      jsonb_build_object('account', r.name, 'code', r.code, 'monthly_before', round(r.prior,2), 'monthly_now', round(r.recent,2)), 'open')
    on conflict (company_id, key) do update set title = excluded.title, description = excluded.description,
      annual_impact = excluded.annual_impact, monthly_impact = excluded.monthly_impact, detail = excluded.detail, updated_at = now();
  end loop;

  -- 4. Customers who bought in the last year but not in the last 90 days
  select count(*), coalesce(sum(s),0), jsonb_agg(jsonb_build_object('name', nm, 'sales_12m', round(s,2), 'last', last_date) order by s desc)
    filter (where rn <= 5)
    into n, v, top
  from (select nm, s, last_date, row_number() over (order by s desc) rn from (
          select coalesce(c.name, i.customer_name, 'Unnamed') nm,
                 sum(coalesce(i.base_amount, i.amount)) s, max(coalesce(i.invoice_date, i.created_at::date)) last_date
          from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
          where i.tenant_id = p_tenant and i.status not in ('void','draft')
            and coalesce(i.invoice_date, i.created_at::date) > current_date-365
          group by coalesce(i.customer_id::text, i.customer_name), coalesce(c.name, i.customer_name, 'Unnamed')
          having max(coalesce(i.invoice_date, i.created_at::date)) <= current_date-90) x) y;
  if n > 0 and v > 0 then
    keys := array_append(keys, 'win_back');
    insert into intelligence.opportunities as o (company_id, key, title, description, category, annual_impact, confidence_level, timeline_days, link, detail, status)
    values (p_tenant, 'win_back', 'Win back '||n||' quiet customer'||case when n=1 then '' else 's' end,
      'They bought in the last year but nothing in 90 days. A call or an offer usually wins back about a quarter of that business.',
      'sales', round(v*0.25, 2), 0.25, 60, '/saas/crm',
      jsonb_build_object('customers', n, 'sales_12m', round(v,2), 'top', top), 'open')
    on conflict (company_id, key) do update set title = excluded.title, annual_impact = excluded.annual_impact, detail = excluded.detail, updated_at = now();
  end if;
  n := 0;

  -- Items whose cause has gone are closed as done by the books, unless someone dismissed them
  update intelligence.opportunities set status = 'done', changed_at = now(), changed_by = null, updated_at = now()
   where company_id = p_tenant and key is not null and not (key = any(keys)) and status in ('open','in_progress');

  -- Rank: expected money (profit for a year, plus a tenth of one-off cash) times confidence
  update intelligence.opportunities o set priority = x.rk
    from (select id, row_number() over (order by (coalesce(annual_impact,0) + coalesce(cash_impact,0)*0.1) * coalesce(confidence_level,0.5) desc) rk
          from intelligence.opportunities where company_id = p_tenant and status in ('open','in_progress')) x
   where o.id = x.id;
  select count(*) into n from intelligence.opportunities where company_id = p_tenant and status in ('open','in_progress');
  return n;
end $$;

-- A question decided or dismissed in the last 30 days is not asked again until then
create or replace function intelligence.decision_snoozed(p_tenant uuid, p_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from intelligence.decision_engine where company_id = p_tenant and key = p_key
                 and status in ('decided','dismissed') and decided_at > now() - interval '30 days');
$$;

create or replace function intelligence.build_decisions(p_tenant uuid, m jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare
  keys text[] := '{}'; opts jsonb; rec text; ctx text; r record;
  cash numeric := coalesce((m->>'cash_balance')::numeric, 0);
  burn numeric := coalesce((m->>'monthly_burn')::numeric, 0);
  overdue_amt numeric := coalesce((m->>'ar_overdue')::numeric, 0);
  rev numeric := coalesce((m->>'revenue_30d')::numeric, 0);
  cost numeric := coalesce((m->>'expenses_30d')::numeric, 0);
  runway numeric := (m->>'cash_runway_months')::numeric;
  margin numeric := (m->>'net_margin_pct')::numeric;
  top_share numeric := (m->>'top_customer_share_pct')::numeric;
  n int;
begin
  -- 1. Runway
  if runway is not null and runway < 6 and burn > 0 then
    keys := array_append(keys, 'runway');
    opts := jsonb_build_array(
      jsonb_build_object('id','collect','label','Collect half of the overdue invoices',
        'effect', round((cash + overdue_amt*0.5)/burn, 1), 'effect_label', 'months of runway', 'detail', 'Brings in about '||round(overdue_amt*0.5)||' within a month.'),
      jsonb_build_object('id','cut','label','Cut monthly costs by 15%',
        'effect', round(cash/(burn*0.85), 1), 'effect_label', 'months of runway', 'detail', 'Saves about '||round(burn*0.15)||' a month.'),
      jsonb_build_object('id','both','label','Do both',
        'effect', round((cash + overdue_amt*0.5)/(burn*0.85), 1), 'effect_label', 'months of runway', 'detail', 'The fastest way back above 6 months.'),
      jsonb_build_object('id','credit','label','Arrange a credit line or new funding',
        'effect', null, 'effect_label', 'depends on the amount', 'detail', 'Buys time, but costs interest or ownership.'));
    rec := case when (cash + overdue_amt*0.5)/burn >= 6 then 'collect' when cash/(burn*0.85) >= 6 then 'cut' else 'both' end;
    ctx := 'Cash covers '||runway||' months at the current spend of '||round(burn)||' a month. Target: 6 months.'
      || case when (cash + overdue_amt*0.5)/(burn*0.85) < 6
              then ' Even doing both only reaches '||round((cash + overdue_amt*0.5)/(burn*0.85), 1)||' months, so plan funding as well.' else '' end;
    if not intelligence.decision_snoozed(p_tenant, 'runway') then
      insert into intelligence.decision_engine as d (company_id, key, decision_question, context, options, recommended_option, action_items, status)
      values (p_tenant, 'runway', 'How do we get cash runway back above 6 months?', ctx, opts, rec,
        jsonb_build_array('Send statements to every overdue customer today', 'List costs that can stop this month', 'Talk to the bank before runway falls below 3 months'), 'open')
      on conflict (company_id, key) where status = 'open' do update set context = excluded.context, options = excluded.options,
        recommended_option = excluded.recommended_option, updated_at = now();
    end if;
  end if;

  -- 2. Margin: which cost to cut first
  if margin is not null and margin < 5 and rev > 0 then
    select jsonb_agg(jsonb_build_object('id', id::text, 'label', 'Cut '||name||' by 20%',
             'effect', round((rev - (cost - amt*0.2))/rev*100, 1), 'effect_label', '% margin',
             'detail', name||' cost '||round(amt)||' in the last 30 days; 20% less saves about '||round(amt*0.2*12)||' a year.') order by amt desc),
           (array_agg(id::text order by amt desc))[1]
      into opts, rec
    from (select a.id, a.name, sum(l.debit-l.credit) amt
          from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
          join accounting.accounts a on a.id = l.account_id
          where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date-30 and je.entry_date <= current_date
          group by a.id, a.name having sum(l.debit-l.credit) > 0 order by 3 desc limit 3) x;
    if opts is not null then
      keys := array_append(keys, 'cut_costs');
      if not intelligence.decision_snoozed(p_tenant, 'cut_costs') then
        insert into intelligence.decision_engine as d (company_id, key, decision_question, context, options, recommended_option, action_items, status)
        values (p_tenant, 'cut_costs', 'Which cost should we cut first?',
          'Margin is '||margin||'% (sales '||round(rev)||', costs '||round(cost)||' in 30 days). Target: 5%.', opts, rec,
          jsonb_build_array('Ask the owner of that cost what it buys and what stops if it goes', 'Get one cheaper quote', 'Decide by the end of the week'), 'open')
        on conflict (company_id, key) where status = 'open' do update set context = excluded.context, options = excluded.options,
          recommended_option = excluded.recommended_option, updated_at = now();
      end if;
    end if;
  end if;

  -- 3. Overdue: who to chase first
  if coalesce((m->>'ar_overdue_pct')::numeric, 0) > 15 then
    select jsonb_agg(jsonb_build_object('id', k, 'label', 'Call '||nm,
             'effect', round(o,2), 'effect_label', 'overdue',
             'detail', cnt||' invoice'||case when cnt=1 then '' else 's' end||', oldest '||days||' days late.') order by o desc),
           (array_agg(k order by o desc))[1]
      into opts, rec
    from (select coalesce(i.customer_id::text, i.customer_name) k, coalesce(c.name, i.customer_name, 'Unnamed') nm,
                 sum(greatest(i.amount-coalesce(i.amount_paid,0)-coalesce(i.amount_credited,0),0)) o, count(*) cnt,
                 max(current_date - i.due_date) days
          from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
          where i.tenant_id = p_tenant and i.status in ('sent','partial') and i.due_date < current_date
          group by 1, 2 having sum(greatest(i.amount-coalesce(i.amount_paid,0)-coalesce(i.amount_credited,0),0)) > 0
          order by 3 desc limit 3) x;
    if opts is not null then
      keys := array_append(keys, 'chase');
      if not intelligence.decision_snoozed(p_tenant, 'chase') then
        insert into intelligence.decision_engine as d (company_id, key, decision_question, context, options, recommended_option, action_items, status)
        values (p_tenant, 'chase', 'Who should we chase first?',
          round(overdue_amt)||' is overdue ('||(m->>'ar_overdue_pct')||'% of what customers owe). Target: under 15%.', opts, rec,
          jsonb_build_array('Call before emailing', 'Agree a date and an amount, then confirm it in writing', 'Hold new orders for anyone more than 60 days late'), 'open')
        on conflict (company_id, key) where status = 'open' do update set context = excluded.context, options = excluded.options,
          recommended_option = excluded.recommended_option, updated_at = now();
      end if;
    end if;
  end if;

  -- 4. One customer carries too much of the business
  if top_share is not null and top_share > 30 then
    keys := array_append(keys, 'concentration');
    if not intelligence.decision_snoozed(p_tenant, 'concentration') then
      insert into intelligence.decision_engine as d (company_id, key, decision_question, context, options, recommended_option, action_items, status)
      values (p_tenant, 'concentration', 'How do we depend less on one customer?',
        'Your biggest customer is '||top_share||'% of the last 12 months'' sales. Target: under 30%.',
        jsonb_build_array(
          jsonb_build_object('id','contract','label','Lock in the big customer with a longer agreement','effect',null,'effect_label','protects today''s sales','detail','Lowers the risk of losing them; does not reduce the share.'),
          jsonb_build_object('id','win_back','label','Win back quiet customers','effect',null,'effect_label','see Opportunities','detail','Customers who already know you are the quickest new sales.'),
          jsonb_build_object('id','new','label','Set a monthly target for new-customer sales','effect',null,'effect_label','spreads the risk over time','detail','Slower, but the only lasting fix.')),
        'contract',
        jsonb_build_array('Book a review meeting with the big customer', 'Pick five quiet customers to call this week'), 'open')
      on conflict (company_id, key) where status = 'open' do update set context = excluded.context, updated_at = now();
    end if;
  end if;

  -- Open questions whose cause has gone are closed; decided ones stay as history
  update intelligence.decision_engine set status = 'resolved', updated_at = now()
   where company_id = p_tenant and status = 'open' and key is not null and not (key = any(keys));
  select count(*) into n from intelligence.decision_engine where company_id = p_tenant and status = 'open';
  return n;
end $$;

-- refresh_company from DB migration 840, plus opportunities and decisions at the end
create or replace function intelligence.refresh_company(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d date; m jsonb; k text; alerts int; opps int; decs int;
begin
  for d in select (date_trunc('month', current_date) - (g||' month')::interval - interval '1 day')::date from generate_series(0,11) g
           union all select current_date loop
    m := intelligence.compute_metrics(p_tenant, d);
    insert into intelligence.company_snapshots(company_id, snapshot_date, metrics, calculated_metrics)
      values (p_tenant, d, m, jsonb_build_object('source','general_ledger','computed_at',now()))
      on conflict (company_id, snapshot_date) do update set metrics=excluded.metrics, calculated_metrics=excluded.calculated_metrics;
    for k in select jsonb_object_keys(m) loop
      insert into intelligence.metric_history(company_id, metric_name, metric_value, recorded_date)
        values (p_tenant, k, (m->>k)::numeric, d)
        on conflict (company_id, metric_name, recorded_date) do update set metric_value=excluded.metric_value;
    end loop;
  end loop;

  update intelligence.metric_history h set
    trend_percent_change = case when x.prev<>0 then round((h.metric_value-x.prev)/abs(x.prev)*100,1) end,
    trend_direction = case when x.prev is null then 'flat' when h.metric_value>x.prev then 'up' when h.metric_value<x.prev then 'down' else 'flat' end,
    predicted_next_month = case when x.n3>=3 then round(h.metric_value + x.slope,2) end,
    confidence_level = case when x.n3>=3 then 0.5 end
  from (select id, lag(metric_value) over w prev,
          count(*) over (partition by metric_name order by recorded_date rows 2 preceding) n3,
          (metric_value - lag(metric_value,2) over w)/2 slope
        from intelligence.metric_history where company_id=p_tenant
        window w as (partition by metric_name order by recorded_date)) x
  where h.id=x.id;

  m := intelligence.compute_metrics(p_tenant, current_date);
  alerts := intelligence.evaluate_alerts(p_tenant, m);
  opps := intelligence.detect_opportunities(p_tenant, m);
  decs := intelligence.build_decisions(p_tenant, m);
  return jsonb_build_object('tenant',p_tenant,'new_alerts',alerts,'opportunities',opps,'decisions',decs);
end $$;

revoke all on function intelligence.detect_opportunities(uuid, jsonb), intelligence.build_decisions(uuid, jsonb), intelligence.decision_snoozed(uuid, text),
  intelligence.refresh_company(uuid) from public, anon, authenticated;

-- API: overview now carries opportunities and decisions
create or replace function analytics.ceo_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object(
    'role', v_role,
    'can_act', v_role in ('owner','admin'),
    'base', accounting.base_currency(p_tenant),
    'as_of', (select max(snapshot_date) from intelligence.company_snapshots where company_id = p_tenant),
    'computed_at', (select max((calculated_metrics->>'computed_at')::timestamptz) from intelligence.company_snapshots where company_id = p_tenant),
    'metrics', (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1),
    'prev', (select metrics from intelligence.company_snapshots where company_id = p_tenant
               and snapshot_date < (select max(snapshot_date) from intelligence.company_snapshots where company_id = p_tenant)
             order by snapshot_date desc limit 1),
    'trend', coalesce((select jsonb_agg(jsonb_build_object(
               'date', snapshot_date,
               'revenue', metrics->'revenue_30d', 'expenses', metrics->'expenses_30d',
               'profit', metrics->'net_profit_30d', 'cash', metrics->'cash_balance') order by snapshot_date)
             from intelligence.company_snapshots where company_id = p_tenant), '[]'::jsonb),
    'forecast', coalesce((select jsonb_object_agg(metric_name, jsonb_build_object('next', predicted_next_month, 'direction', trend_direction, 'change', trend_percent_change))
             from (select distinct on (metric_name) metric_name, predicted_next_month, trend_direction, trend_percent_change
                   from intelligence.metric_history where company_id = p_tenant order by metric_name, recorded_date desc) h), '{}'::jsonb),
    'alerts', coalesce((select jsonb_agg(jsonb_build_object(
               'id', id, 'level', alert_level, 'metric', metric_name, 'issue', threshold_violated,
               'value', current_value, 'target', target_value, 'impact', financial_impact,
               'action', recommended_action, 'status', status, 'since', triggered_at, 'acknowledged_at', acknowledged_at)
             order by case alert_level when 'RED' then 0 else 1 end, financial_impact desc nulls last)
             from intelligence.real_time_alerts where company_id = p_tenant and status in ('active','acknowledged')), '[]'::jsonb),
    'resolved', coalesce((select jsonb_agg(x order by x->>'resolved_at' desc) from (
               select jsonb_build_object('id', id, 'level', alert_level, 'metric', metric_name, 'issue', threshold_violated, 'resolved_at', resolved_at) x
               from intelligence.real_time_alerts where company_id = p_tenant and status = 'resolved'
               order by resolved_at desc limit 10) r), '[]'::jsonb),
    'opportunities', coalesce((select jsonb_agg(jsonb_build_object(
               'id', id, 'key', key, 'title', title, 'description', description, 'category', category,
               'cash', cash_impact, 'annual', annual_impact, 'confidence', confidence_level, 'days', timeline_days,
               'link', link, 'detail', detail, 'status', status, 'priority', priority, 'changed_at', changed_at, 'auto', (status = 'done' and changed_by is null))
             order by case when status in ('open','in_progress') then 0 else 1 end, priority nulls last, updated_at desc)
             from intelligence.opportunities where company_id = p_tenant and key is not null
               and (status in ('open','in_progress') or coalesce(changed_at, updated_at) > now() - interval '30 days')), '[]'::jsonb),
    'decisions', coalesce((select jsonb_agg(jsonb_build_object(
               'id', d.id, 'key', d.key, 'question', d.decision_question, 'context', d.context, 'options', d.options,
               'recommended', d.recommended_option, 'actions', d.action_items, 'status', d.status,
               'chosen', d.chosen_option, 'note', d.note, 'decided_at', d.decided_at,
               'decided_by', (select u.email from auth.users u where u.id = d.decided_by))
             order by case d.status when 'open' then 0 else 1 end, coalesce(d.decided_at, d.updated_at) desc)
             from intelligence.decision_engine d where d.company_id = p_tenant and d.key is not null
               and (d.status = 'open' or (d.status in ('decided','dismissed') and d.decided_at > now() - interval '90 days'))), '[]'::jsonb)
  );
end $$;

create or replace function analytics.ceo_opportunity_status(p_tenant uuid, p_id uuid, p_status text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  if v_role not in ('owner','admin') then
    raise exception 'Only the owner and admins can change opportunities' using errcode = '42501';
  end if;
  if p_status not in ('open','in_progress','done','dismissed') then
    raise exception 'Status must be open, in_progress, done or dismissed';
  end if;
  update intelligence.opportunities set status = p_status, changed_by = (select auth.uid()), changed_at = now(), updated_at = now()
   where id = p_id and company_id = p_tenant;
  if not found then raise exception 'That opportunity is gone'; end if;
  return jsonb_build_object('success', true);
end $$;

-- p_status: decided (with p_option), dismissed, or open (reopen a decision taken in error)
create or replace function analytics.ceo_decide(p_tenant uuid, p_id uuid, p_status text, p_option text default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_opts jsonb; v_key text;
begin
  if v_role not in ('owner','admin') then
    raise exception 'Only the owner and admins can record decisions' using errcode = '42501';
  end if;
  select options, key into v_opts, v_key from intelligence.decision_engine where id = p_id and company_id = p_tenant;
  if v_key is null then raise exception 'That decision is gone'; end if;
  if p_status = 'decided' then
    if p_option is null or not exists (select 1 from jsonb_array_elements(v_opts) o where o->>'id' = p_option) then
      raise exception 'Pick one of the options';
    end if;
  elsif p_status = 'open' then
    if exists (select 1 from intelligence.decision_engine where company_id = p_tenant and key = v_key and status = 'open' and id <> p_id) then
      raise exception 'A newer version of this question is already open';
    end if;
  elsif p_status <> 'dismissed' then
    raise exception 'Status must be decided, dismissed or open';
  end if;
  update intelligence.decision_engine
     set status = p_status,
         chosen_option = case when p_status = 'decided' then p_option end,
         note = case when p_status = 'open' then note else nullif(trim(left(coalesce(p_note, ''), 2000)), '') end,
         decided_by = case when p_status = 'open' then null else (select auth.uid()) end,
         decided_at = case when p_status = 'open' then null else now() end,
         updated_at = now()
   where id = p_id and company_id = p_tenant;
  return jsonb_build_object('success', true);
end $$;

revoke all on function analytics.ceo_opportunity_status(uuid, uuid, text), analytics.ceo_decide(uuid, uuid, text, text, text) from public, anon;
grant execute on function analytics.ceo_opportunity_status(uuid, uuid, text), analytics.ceo_decide(uuid, uuid, text, text, text) to authenticated;

-- Fill them in for every company now (the nightly job keeps them current)
select intelligence.refresh_all();

-- 924d (applied separately): thousands separators in generated text, honest "Do both" wording.
-- Applied by patching the two functions above in place: every `||round(x)` in their text became
-- `||intelligence.fmt(x)` and the "Do both" detail became 'Both together: the biggest effect of the first three.'
create or replace function intelligence.fmt(v numeric, d int default 0)
returns text language sql immutable set search_path = '' as $$
  select to_char(round(v, d), case when d > 0 then 'FM999,999,999,990.' || repeat('0', d) else 'FM999,999,999,990' end);
$$;
