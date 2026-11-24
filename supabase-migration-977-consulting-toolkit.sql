-- 977: Consulting toolkit. 24 consulting frameworks inside Analytics, filled from the company's own books by fixed rules.
--
-- Families: Strategy (GE-McKinsey nine-box, BCG, SWOT, PESTEL, Porter's five forces, 7S, Three horizons, VRIO, Value chain),
-- Problem solving (MECE, Issue tree, SCQA, Pyramid principle, 2x2 matrix, STAR), Operations and transformation
-- (Balanced scorecard, Influence model, KPI tree, Decision tree, Root cause analysis, DMAIC, DMADV, RACI, SIPOC).
--
-- No AI and no outside data. Each framework gets "suggestions" worked out from the ledger, invoices, bills, people,
-- competitors and market facts the owner typed in (migration 950), and the country pack that matches the base currency.
-- People keep what they want as items (intelligence.framework_items) and add their own.
--
-- API: analytics.frameworks(p_tenant)                  -> catalog + item counts
--      analytics.framework(p_tenant, p_key)            -> one framework: sections, saved items, suggestions
--      analytics.framework_item_save(p_tenant, p_row)  -> insert / update (owner, admin, accountant)
--      analytics.framework_item_delete(p_tenant, p_id)

create table if not exists intelligence.framework_catalog (
  key text primary key,
  family text not null check (family in ('strategy','problem','operations')),
  name text not null,
  purpose text not null,
  how text not null,
  layout text not null check (layout in ('quad','matrix','columns','tree','table')),
  sections jsonb not null,           -- [{key,label,hint}]
  x_label text, y_label text,        -- matrix axes
  x_mid numeric, y_mid numeric,      -- where the matrix splits
  sort int not null);
alter table intelligence.framework_catalog enable row level security;

create table if not exists intelligence.framework_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  framework text not null references intelligence.framework_catalog(key),
  section text not null check (length(section) between 1 and 40),
  parent_id uuid references intelligence.framework_items(id) on delete cascade,
  title text not null check (length(title) between 1 and 300),
  note text check (length(note) <= 2000),
  score numeric, score2 numeric,
  extra jsonb not null default '{}'::jsonb,
  sort int not null default 0,
  created_by uuid, updated_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now());
create index if not exists framework_items_tenant on intelligence.framework_items(tenant_id, framework);
alter table intelligence.framework_items enable row level security;

-- ---------------------------------------------------------------- catalog
insert into intelligence.framework_catalog (key, family, name, purpose, how, layout, sections, x_label, y_label, x_mid, y_mid, sort) values
('ge_nine_box','strategy','GE-McKinsey nine-box','Decide where to invest, hold or pull back across your product lines.',
 'Score each line 1 to 9 on how attractive its market is and how strong you are in it. Top right: invest. Bottom left: harvest or exit.',
 'matrix','[{"key":"line","label":"Product lines"}]','Your strength (1-9)','Market attractiveness (1-9)',3.5,3.5,10),
('bcg','strategy','BCG growth-share matrix','Sort product lines into stars, cash cows, question marks and dogs.',
 'Horizontal: share (here, each line''s sales against your biggest line, as no market data is held). Vertical: sales growth %.',
 'matrix','[{"key":"line","label":"Product lines"}]','Relative share (x of biggest line)','Sales growth %',0.5,10,20),
('swot','strategy','SWOT','Strengths and weaknesses inside, opportunities and threats outside.',
 'Strengths and weaknesses come from your numbers against published lines. Opportunities and threats from your strategy inputs.',
 'quad','[{"key":"s","label":"Strengths"},{"key":"w","label":"Weaknesses"},{"key":"o","label":"Opportunities"},{"key":"t","label":"Threats"}]',null,null,null,null,30),
('pestel','strategy','PESTEL','The outside forces that change your market: political, economic, social, technology, environment, legal.',
 'Economic and legal facts come from your country pack. Add what you know about the rest.',
 'columns','[{"key":"p","label":"Political"},{"key":"e","label":"Economic"},{"key":"s","label":"Social"},{"key":"t","label":"Technology"},{"key":"en","label":"Environment"},{"key":"l","label":"Legal"}]',null,null,null,null,40),
('porter','strategy','Porter''s five forces','How much power customers, suppliers, rivals, substitutes and newcomers hold over your prices.',
 'Score each force 1 (weak) to 5 (strong). Buyer and supplier power are measured from your invoices and bills.',
 'columns','[{"key":"buyers","label":"Buyer power"},{"key":"suppliers","label":"Supplier power"},{"key":"rivalry","label":"Rivalry"},{"key":"substitutes","label":"Substitutes"},{"key":"entrants","label":"New entrants"}]',null,null,null,null,50),
('seven_s','strategy','McKinsey 7S','Check that strategy, structure, systems, shared values, style, staff and skills pull the same way.',
 'Hard S''s (strategy, structure, systems) are filled from the ERP where possible. Rate each 1-5 for how well it fits the rest.',
 'columns','[{"key":"strategy","label":"Strategy"},{"key":"structure","label":"Structure"},{"key":"systems","label":"Systems"},{"key":"values","label":"Shared values"},{"key":"style","label":"Style"},{"key":"staff","label":"Staff"},{"key":"skills","label":"Skills"}]',null,null,null,null,60),
('three_horizons','strategy','Three horizons','Balance today''s core, tomorrow''s growth and the bets that come after.',
 'Horizon 1 is where most sales come from now. Horizon 2 is lines growing fast. Horizon 3 is ideas not yet selling.',
 'columns','[{"key":"h1","label":"Horizon 1: defend the core"},{"key":"h2","label":"Horizon 2: build growth"},{"key":"h3","label":"Horizon 3: new options"}]',null,null,null,null,70),
('vrio','strategy','VRIO','Test whether a resource gives a lasting edge: valuable, rare, hard to imitate, organised to use.',
 'Tick the four tests for each resource. All four: lasting edge. Missing one tells you what kind of edge it is.',
 'table','[{"key":"resource","label":"Resources and capabilities"}]',null,null,null,null,80),
('value_chain','strategy','Value chain','See where money goes across primary and support activities.',
 'Your last 12 months of expense accounts are placed into activities by their names. Move or add as needed.',
 'columns','[{"key":"inbound","label":"Inbound"},{"key":"operations","label":"Operations"},{"key":"outbound","label":"Outbound"},{"key":"marketing","label":"Marketing and sales"},{"key":"service","label":"Service"},{"key":"infrastructure","label":"Firm infrastructure"},{"key":"hr","label":"People"},{"key":"technology","label":"Technology"},{"key":"procurement","label":"Procurement"}]',null,null,null,null,90),
('mece','problem','MECE breakdown','Split a number into parts that do not overlap and add up to the whole.',
 'Each parent shows whether its children add up to it. Sales are split by customer as a start.',
 'tree','[{"key":"node","label":"Breakdown"}]',null,null,null,null,110),
('issue_tree','problem','Issue tree','Break a question into the sub-questions that answer it.',
 'Start from one question at the top. Profit is split into sales and costs from your ledger.',
 'tree','[{"key":"node","label":"Issues"}]',null,null,null,null,120),
('scqa','problem','SCQA','Frame a message: situation, complication, question, answer.',
 'Situation and complication are drafted from your numbers. Write the answer you will recommend.',
 'columns','[{"key":"s","label":"Situation"},{"key":"c","label":"Complication"},{"key":"q","label":"Question"},{"key":"a","label":"Answer"}]',null,null,null,null,130),
('pyramid','problem','Pyramid principle','Lead with the answer, then the three reasons, then the facts under each.',
 'Supporting points are drafted from the strongest rule findings about your business.',
 'tree','[{"key":"node","label":"Pyramid"}]',null,null,null,null,140),
('two_by_two','problem','2x2 matrix','Place items on two measures to see which need action.',
 'Started with customers: share of your sales against average days they pay late. Top right needs a conversation.',
 'matrix','[{"key":"item","label":"Items"}]','Share of sales %','Average days paid late',10,15,150),
('star','problem','STAR','Write up what happened: situation, task, action, result.',
 'Answered "why did this number move" questions are drafted as STAR stories.',
 'columns','[{"key":"s","label":"Situation"},{"key":"t","label":"Task"},{"key":"a","label":"Action"},{"key":"r","label":"Result"}]',null,null,null,null,160),
('balanced_scorecard','operations','Balanced scorecard','Track the business on four views: financial, customer, process, learning.',
 'Each measure shows its current value and the line it is held against.',
 'columns','[{"key":"financial","label":"Financial"},{"key":"customer","label":"Customer"},{"key":"process","label":"Internal process"},{"key":"learning","label":"Learning and growth"}]',null,null,null,null,210),
('influence_model','operations','Influence model','Change how people work with four levers.',
 'Plan actions under each lever. Formal mechanisms already in the ERP are listed.',
 'quad','[{"key":"role_model","label":"Role modelling"},{"key":"conviction","label":"Understanding and conviction"},{"key":"skills","label":"Talent and skills"},{"key":"mechanisms","label":"Formal mechanisms"}]',null,null,null,null,220),
('kpi_tree','operations','KPI tree','Show how everyday measures drive the result at the top.',
 'Profit, sales, customers and sales per customer from the last 12 months.',
 'tree','[{"key":"node","label":"KPI tree"}]',null,null,null,null,230),
('decision_tree','operations','Decision tree','Compare choices by chance and payoff.',
 'Give each outcome a chance (%) and a value. Each choice shows its expected value.',
 'tree','[{"key":"node","label":"Decision"}]',null,null,null,null,240),
('rca','operations','Root cause analysis (5 whys)','Keep asking why until you reach a cause you can fix.',
 'Problems are started from the measures that cross their action line. Add a why under each.',
 'tree','[{"key":"node","label":"Causes"}]',null,null,null,null,250),
('dmaic','operations','DMAIC','Improve an existing process: define, measure, analyse, improve, control.',
 'Define and measure are started from your weakest measure.',
 'columns','[{"key":"d","label":"Define"},{"key":"m","label":"Measure"},{"key":"a","label":"Analyse"},{"key":"i","label":"Improve"},{"key":"c","label":"Control"}]',null,null,null,null,260),
('dmadv','operations','DMADV','Design a new process: define, measure, analyse, design, verify.',
 'Use when there is no process yet to improve.',
 'columns','[{"key":"d","label":"Define"},{"key":"m","label":"Measure"},{"key":"a","label":"Analyse"},{"key":"de","label":"Design"},{"key":"v","label":"Verify"}]',null,null,null,null,270),
('raci','operations','RACI','Who is responsible, accountable, consulted and informed for each task.',
 'Common tasks are started with people from your team by role. Each task needs exactly one A.',
 'table','[{"key":"task","label":"Tasks"}]',null,null,null,null,280),
('sipoc','operations','SIPOC','Map a process from suppliers to customers.',
 'Suppliers, outputs and customers come from your bills and invoices.',
 'columns','[{"key":"s","label":"Suppliers"},{"key":"i","label":"Inputs"},{"key":"p","label":"Process"},{"key":"o","label":"Outputs"},{"key":"c","label":"Customers"}]',null,null,null,null,290)
on conflict (key) do update set family = excluded.family, name = excluded.name, purpose = excluded.purpose, how = excluded.how,
  layout = excluded.layout, sections = excluded.sections, x_label = excluded.x_label, y_label = excluded.y_label,
  x_mid = excluded.x_mid, y_mid = excluded.y_mid, sort = excluded.sort;

-- ---------------------------------------------------------------- helpers
-- sales per invoice line over two 6-month windows, in base currency
create or replace function intelligence.fw_lines(p_tenant uuid)
returns table(line text, recent numeric, prior numeric, customers int)
language sql stable security definer set search_path = '' as $$
  with li as (
    select coalesce(nullif(btrim(x->>'description'), ''), 'Other') line, i.customer_name,
           coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0)
             * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), 1) amt,
           coalesce(i.invoice_date, i.created_at::date) d
    from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
    where i.tenant_id = p_tenant and i.status in ('sent','partial','paid')
      and coalesce(i.invoice_date, i.created_at::date) > current_date - 365)
  select left(line, 120), round(sum(amt) filter (where d > current_date - 182), 2), round(sum(amt) filter (where d <= current_date - 182), 2),
         count(distinct customer_name)::int
  from li group by left(line, 120) having sum(amt) > 0 order by sum(amt) desc limit 10 $$;

create or replace function intelligence.fw_s(p_section text, p_title text, p_note text, p_basis text,
  p_score numeric default null, p_score2 numeric default null, p_parent text default null, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object('section', p_section, 'title', p_title, 'note', p_note, 'basis', p_basis,
    'score', p_score, 'score2', p_score2, 'parent', p_parent, 'extra', p_extra)) $$;

-- ---------------------------------------------------------------- suggestions by rule
create or replace function intelligence.framework_suggest(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  m jsonb := coalesce((select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1), '{}'::jsonb);
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  res jsonb := '[]'::jsonb;
  r record; v numeric; v2 numeric; top numeric; n int; t text; total numeric;
  rev12 numeric; exp12 numeric; cust12 int;
  growth numeric := (m->>'revenue_growth_pct')::numeric; margin numeric := (m->>'net_margin_pct')::numeric;
  runway numeric := (m->>'cash_runway_months')::numeric; dso numeric := (m->>'dso_days')::numeric;
  topshare numeric := (m->>'top_customer_share_pct')::numeric; overdue numeric := (m->>'ar_overdue_pct')::numeric;
  heads numeric := (m->>'headcount')::numeric; rpe numeric := (m->>'revenue_per_employee_annual')::numeric;
  cp record; strat jsonb;
begin
  select coalesce(sum(l.credit - l.debit) filter (where a.type = 'revenue'), 0), coalesce(sum(l.debit - l.credit) filter (where a.type = 'expense'), 0)
    into rev12, exp12
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and je.entry_date > current_date - 365;
  select count(distinct coalesce(customer_id::text, customer_name))::int into cust12 from accounting.invoices
   where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;

  if p_key = 'bcg' then
    select max(coalesce(recent,0) + coalesce(prior,0)) into top from intelligence.fw_lines(p_tenant);
    for r in select * from intelligence.fw_lines(p_tenant) loop
      v := round((coalesce(r.recent,0) + coalesce(r.prior,0)) / nullif(top, 0), 2);
      v2 := case when coalesce(r.prior, 0) > 0 then round((coalesce(r.recent,0) - r.prior) / r.prior * 100, 1) else 100 end;
      res := res || intelligence.fw_s('line', r.line,
        intelligence.fmt(coalesce(r.recent,0) + coalesce(r.prior,0)) || ' ' || base || ' in 12 months, ' || r.customers || ' customer(s). '
        || case when v >= 0.5 and v2 >= 10 then 'Star: keep investing.' when v >= 0.5 then 'Cash cow: protect margin, fund others.'
                when v2 >= 10 then 'Question mark: back it or drop it.' else 'Dog: fix, bundle or stop.' end,
        'Invoice lines, last 6 months against the 6 before', v, v2);
    end loop;

  elsif p_key = 'ge_nine_box' then
    select max(coalesce(recent,0) + coalesce(prior,0)) into top from intelligence.fw_lines(p_tenant);
    for r in select * from intelligence.fw_lines(p_tenant) loop
      v2 := case when coalesce(r.prior, 0) > 0 then (coalesce(r.recent,0) - r.prior) / r.prior * 100 else 50 end;
      v := round(least(9, greatest(1, 1 + 6 * (coalesce(r.recent,0) + coalesce(r.prior,0)) / nullif(top, 0) + least(r.customers, 10) * 0.2)), 1);
      v2 := round(least(9, greatest(1, 5 + v2 / 10)), 1);
      res := res || intelligence.fw_s('line', r.line,
        'Strength from your share of sales and number of customers; attractiveness from sales growth. Adjust both with what you know of the market.',
        'Invoice lines, last 12 months', v, v2);
    end loop;

  elsif p_key = 'swot' then
    if margin is not null then res := res || intelligence.fw_s(case when margin >= 10 then 's' else 'w' end,
      'Net margin ' || margin || '%', case when margin >= 10 then 'Above the 10% line most small firms aim for.' else 'Below the 10% line; costs or prices need work.' end, 'Last 30 days, ledger'); end if;
    if growth is not null then res := res || intelligence.fw_s(case when growth >= 0 then 's' else 'w' end,
      'Sales ' || case when growth >= 0 then 'growing ' else 'falling ' end || abs(growth) || '%', 'Last 30 days against the 30 before.', 'Ledger'); end if;
    if runway is not null then res := res || intelligence.fw_s(case when runway >= 6 then 's' else 'w' end,
      round(runway, 1) || ' months of cash', case when runway >= 6 then 'Room to invest.' else 'Under 6 months: protect cash first.' end, 'Cash against monthly spend'); end if;
    if dso is not null then res := res || intelligence.fw_s(case when dso <= 45 then 's' else 'w' end,
      'Customers pay in ' || round(dso) || ' days', case when dso <= 45 then 'Within the 45-day line.' else 'Over the 45-day line; cash is tied up.' end, 'Days sales outstanding'); end if;
    if topshare is not null and topshare >= 25 then res := res || intelligence.fw_s('t',
      'One customer is ' || topshare || '% of sales', 'Losing them would hurt badly. Grow others.', 'Invoices, 12 months'); end if;
    for r in select c.name, c.threat, c.strengths from intelligence.competitors c where c.tenant_id = p_tenant and c.threat >= 4 order by c.threat desc limit 4 loop
      res := res || intelligence.fw_s('t', r.name || ' (threat ' || r.threat || '/5)', coalesce(r.strengths, 'Rated a high threat.'), 'Your competitor list');
    end loop;
    for r in select c.name, c.weaknesses from intelligence.competitors c where c.tenant_id = p_tenant and nullif(c.weaknesses, '') is not null limit 3 loop
      res := res || intelligence.fw_s('o', 'Win where ' || r.name || ' is weak', r.weaknesses, 'Your competitor list');
    end loop;
    strat := intelligence.strategy_core(p_tenant);
    for r in select f from jsonb_array_elements(coalesce(strat->'findings', '[]')) f where f->>'tone' = 'good' limit 3 loop
      res := res || intelligence.fw_s('o', r.f->>'title', r.f->>'text', 'Strategy rules');
    end loop;
    for r in select f from jsonb_array_elements(coalesce(strat->'findings', '[]')) f where f->>'tone' = 'warn' limit 3 loop
      res := res || intelligence.fw_s('t', r.f->>'title', r.f->>'text', 'Strategy rules');
    end loop;
    for r in select label, value from intelligence.market_facts where tenant_id = p_tenant and kind = 'market_growth_pct' and value is not null limit 1 loop
      res := res || intelligence.fw_s(case when r.value > 0 then 'o' else 't' end, 'Market ' || case when r.value > 0 then 'growing ' else 'shrinking ' end || abs(r.value) || '% a year', r.label, 'Your market facts');
    end loop;

  elsif p_key = 'pestel' then
    select * into cp from core.country_packs where currency = base order by (code in ('US','GB','AE','SA','PK','IN','EU')) desc, code limit 1;
    if cp.code is not null then
      res := res || intelligence.fw_s('e', cp.tax_name || ' at ' || cp.tax_standard || '%', coalesce(cp.tax_note, 'Standard rate in ' || cp.name || '.'), 'Country pack ' || cp.name)
                 || intelligence.fw_s('e', 'Currency ' || cp.currency, 'Exchange-rate moves change the cost of anything bought abroad.', 'Country pack ' || cp.name)
                 || intelligence.fw_s('l', cp.tax_name || ' returns ' || coalesce(cp.tax_return_every, 'on a set cycle'),
                      coalesce('Due ' || cp.tax_return_due_days || ' days after the period ends.', 'Check the filing date.'), 'Country pack ' || cp.name)
                 || intelligence.fw_s('s', 'Working week: weekend ' || array_to_string(cp.weekend, ', '), 'Affects delivery promises and support hours.', 'Country pack ' || cp.name);
      if cp.fiscal_year_start is not null then res := res || intelligence.fw_s('l', 'Tax year starts ' || cp.fiscal_year_start, 'Plan budgets and filings to it.', 'Country pack ' || cp.name); end if;
    end if;
    for r in select label, value, kind from intelligence.market_facts where tenant_id = p_tenant limit 4 loop
      res := res || intelligence.fw_s(case when r.kind = 'note' then 's' else 'e' end, r.label, coalesce('Value ' || intelligence.fmt(r.value), null), 'Your market facts');
    end loop;

  elsif p_key = 'porter' then
    if topshare is not null then res := res || intelligence.fw_s('buyers', 'Top customer is ' || topshare || '% of sales',
      cust12 || ' customers in 12 months. ' || case when topshare >= 25 or cust12 < 10 then 'Buyers hold strong power.' else 'Power is spread out.' end,
      'Invoices', case when topshare >= 40 then 5 when topshare >= 25 then 4 when cust12 < 10 then 4 when topshare >= 10 then 3 else 2 end); end if;
    select sum(s.amt), max(s.amt), count(*) into total, top, n
      from (select vendor_id, sum(coalesce(base_amount, amount)) amt from accounting.bills where tenant_id = p_tenant and status <> 'void' and bill_date > current_date - 365 group by vendor_id) s;
    if coalesce(total, 0) > 0 then
      v := round(top / total * 100, 1);
      res := res || intelligence.fw_s('suppliers', 'Biggest supplier is ' || v || '% of spend', n || ' suppliers billed you in 12 months.', 'Bills',
        case when v >= 50 then 5 when v >= 30 then 4 when n < 5 then 4 when v >= 15 then 3 else 2 end);
    end if;
    select count(*), avg(threat) into n, v from intelligence.competitors where tenant_id = p_tenant;
    if n > 0 then res := res || intelligence.fw_s('rivalry', n || ' competitors recorded', 'Average threat ' || round(v, 1) || ' of 5.', 'Your competitor list',
      least(5, greatest(1, round((v + least(n, 10) / 2.0) / 2)))); end if;

  elsif p_key = 'seven_s' then
    select count(*) into n from public.tenant_members where tenant_id = p_tenant;
    res := res || intelligence.fw_s('staff', coalesce(heads, 0) || ' employees, ' || n || ' system users',
      coalesce('Sales per employee ' || intelligence.fmt(rpe) || ' ' || base || ' a year.', null), 'HR and team');
    select count(distinct department_id) into n from hr.employees where tenant_id = p_tenant and end_date is null;
    if n > 0 then res := res || intelligence.fw_s('structure', n || ' departments', 'From employee records.', 'HR'); end if;
    select count(*) into n from public.tenant_members where tenant_id = p_tenant and role in ('owner','admin');
    res := res || intelligence.fw_s('style', n || ' owner/admin login(s)', case when n <= 1 then 'Decisions sit with one person; plan cover.' else 'Decision rights are shared.' end, 'Team roles');
    select count(*) into n from intelligence.competitors where tenant_id = p_tenant;
    if n > 0 then res := res || intelligence.fw_s('strategy', 'Strategy inputs: ' || n || ' competitors tracked', 'From the Strategy card in the CEO view.', 'CEO view'); end if;
    res := res || intelligence.fw_s('systems', 'Get-ly ERP: ledger, invoices, bills, HR in one place', 'One source of numbers for every S.', 'ERP');

  elsif p_key = 'three_horizons' then
    select max(coalesce(recent,0) + coalesce(prior,0)) into top from intelligence.fw_lines(p_tenant);
    for r in select * from intelligence.fw_lines(p_tenant) loop
      v2 := case when coalesce(r.prior, 0) > 0 then round((coalesce(r.recent,0) - r.prior) / r.prior * 100, 1) end;
      if (coalesce(r.recent,0) + coalesce(r.prior,0)) >= top * 0.3 then
        res := res || intelligence.fw_s('h1', r.line, 'Core line' || coalesce(', growth ' || v2 || '%', '') || '.', 'Invoice lines');
      elsif coalesce(v2, 100) >= 20 then
        res := res || intelligence.fw_s('h2', r.line, coalesce('Growing ' || v2 || '%', 'New in the last 6 months') || '.', 'Invoice lines');
      end if;
    end loop;

  elsif p_key = 'vrio' then
    if dso is not null and dso <= 30 then res := res || intelligence.fw_s('resource', 'Customers who pay fast', 'Paid in ' || round(dso) || ' days.', 'Days sales outstanding', null, null, null, '{"v":true}'); end if;
    if margin is not null and margin >= 15 then res := res || intelligence.fw_s('resource', 'Pricing power', 'Net margin ' || margin || '%.', 'Ledger', null, null, null, '{"v":true}'); end if;
    for r in select * from intelligence.fw_lines(p_tenant) limit 2 loop
      res := res || intelligence.fw_s('resource', r.line, 'One of your biggest lines. Is it hard to copy?', 'Invoice lines', null, null, null, '{"v":true}');
    end loop;

  elsif p_key = 'value_chain' then
    for r in select a.name, sum(l.debit - l.credit) amt from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
             join accounting.accounts a on a.id = l.account_id
             where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365
             group by a.name having sum(l.debit - l.credit) > 0 order by 2 desc limit 15 loop
      t := case when r.name ~* 'salar|wage|payroll|staff|employee|pension|gratuity|training|recruit' then 'hr'
                when r.name ~* 'software|hosting|cloud|internet|it |computer|tech|subscription' then 'technology'
                when r.name ~* 'market|advert|promot|commission|sales' then 'marketing'
                when r.name ~* 'freight|ship|deliver|courier|transport|postage|logistic' then 'outbound'
                when r.name ~* 'cost of|cogs|material|purchase|stock|inventory' then 'inbound'
                when r.name ~* 'repair|maint|support|warrant|service' then 'service'
                when r.name ~* 'production|factory|direct|subcontract|fuel|equipment' then 'operations'
                when r.name ~* 'procure|supplier' then 'procurement'
                else 'infrastructure' end;
      res := res || intelligence.fw_s(t, r.name, intelligence.fmt(r.amt) || ' ' || base || ', ' || round(r.amt / nullif(exp12, 0) * 100, 1) || '% of costs.',
        'Expense accounts, 12 months', round(r.amt, 2));
    end loop;

  elsif p_key = 'mece' then
    res := res || intelligence.fw_s('node', 'Sales, last 12 months', 'Split by customer.', 'Ledger', round(rev12, 2));
    select sum(coalesce(base_amount, amount)) into total from accounting.invoices
      where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;
    for r in select coalesce(customer_name, 'No name') c, sum(coalesce(base_amount, amount)) amt from accounting.invoices
             where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
             group by 1 order by 2 desc limit 5 loop
      res := res || intelligence.fw_s('node', r.c, round(r.amt / nullif(total, 0) * 100, 1) || '% of invoiced sales.', 'Invoices', round(r.amt / nullif(total, 0) * rev12, 2), null, 'Sales, last 12 months');
      v := coalesce(v, 0) + r.amt;
    end loop;
    if coalesce(total, 0) > coalesce(v, 0) then
      res := res || intelligence.fw_s('node', 'All other customers', 'The rest, so the parts add up.', 'Invoices', round((total - v) / total * rev12, 2), null, 'Sales, last 12 months');
    end if;

  elsif p_key = 'issue_tree' then
    res := res || intelligence.fw_s('node', 'How do we lift profit?', 'Profit last 12 months: ' || intelligence.fmt(rev12 - exp12) || ' ' || base || '.', 'Ledger')
      || intelligence.fw_s('node', 'Can we sell more?', 'Sales ' || intelligence.fmt(rev12) || ' ' || base || ' from ' || cust12 || ' customers.', 'Ledger', null, null, 'How do we lift profit?')
      || intelligence.fw_s('node', 'More customers?', null, 'Ledger', null, null, 'Can we sell more?')
      || intelligence.fw_s('node', 'More per customer?', 'Now ' || intelligence.fmt(rev12 / nullif(cust12, 0)) || ' ' || base || ' each.', 'Ledger', null, null, 'Can we sell more?')
      || intelligence.fw_s('node', 'Higher prices?', null, 'Ledger', null, null, 'Can we sell more?')
      || intelligence.fw_s('node', 'Can we spend less?', 'Costs ' || intelligence.fmt(exp12) || ' ' || base || '.', 'Ledger', null, null, 'How do we lift profit?');
    for r in select a.name, sum(l.debit - l.credit) amt from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
             join accounting.accounts a on a.id = l.account_id
             where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365
             group by a.name having sum(l.debit - l.credit) > 0 order by 2 desc limit 3 loop
      res := res || intelligence.fw_s('node', 'Cut ' || r.name || '?', intelligence.fmt(r.amt) || ' ' || base || ' a year.', 'Expense accounts', null, null, 'Can we spend less?');
    end loop;

  elsif p_key = 'scqa' then
    res := res || intelligence.fw_s('s', 'Sales ' || intelligence.fmt(rev12) || ' ' || base || ' in 12 months, margin ' || coalesce(margin || '%', 'unknown'),
      coalesce('Cash covers ' || round(runway, 1) || ' months.', null), 'Ledger');
    t := case when runway is not null and runway < 6 then 'Cash lasts only ' || round(runway, 1) || ' months'
              when growth is not null and growth < 0 then 'Sales fell ' || abs(growth) || '% last month'
              when dso is not null and dso > 45 then 'Customers take ' || round(dso) || ' days to pay'
              when topshare is not null and topshare >= 25 then 'One customer is ' || topshare || '% of sales'
              when margin is not null and margin < 10 then 'Margin is only ' || margin || '%' end;
    if t is not null then
      res := res || intelligence.fw_s('c', t, 'The weakest measure right now.', 'Rules') || intelligence.fw_s('q', 'What should we do about it in the next 90 days?', null, 'Drafted');
    end if;

  elsif p_key = 'pyramid' then
    res := res || intelligence.fw_s('node', 'Our recommendation', 'Write the one-sentence answer here.', 'Drafted');
    strat := intelligence.strategy_core(p_tenant);
    for r in select f from jsonb_array_elements(coalesce(strat->'findings', '[]')) f order by (f->>'tone' = 'warn') desc, (f->>'tone' = 'good') desc limit 3 loop
      res := res || intelligence.fw_s('node', r.f->>'title', r.f->>'text', 'Strategy rules', null, null, 'Our recommendation');
    end loop;

  elsif p_key = 'two_by_two' then
    select sum(coalesce(base_amount, amount)) into total from accounting.invoices
      where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;
    for r in select coalesce(customer_name, 'No name') c, sum(coalesce(base_amount, amount)) amt,
               avg(greatest(0, coalesce(paid_at::date, current_date) - due_date)) filter (where due_date is not null and (paid_at is not null or due_date < current_date)) late
             from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
             group by 1 order by 2 desc limit 12 loop
      res := res || intelligence.fw_s('item', r.c, intelligence.fmt(r.amt) || ' ' || base || ' invoiced.', 'Invoices, 12 months',
        round(r.amt / nullif(total, 0) * 100, 1), round(coalesce(r.late, 0), 1));
    end loop;

  elsif p_key = 'star' then
    for r in select q.metric, q.question, q.answer, q.cause from intelligence.why_questions q where q.tenant_id = p_tenant and q.answer is not null order by q.answered_at desc limit 3 loop
      res := res || intelligence.fw_s('s', r.metric || ' moved', coalesce(r.cause, r.question), 'Answered Why? question')
                 || intelligence.fw_s('a', 'What was done', r.answer, 'Answered Why? question');
    end loop;

  elsif p_key = 'balanced_scorecard' then
    for r in select * from (values
      ('financial','Net margin %', margin, 10::numeric, true), ('financial','Sales growth %', growth, 0, true), ('financial','Months of cash', runway, 6, true),
      ('customer','Days to get paid', dso, 45, false), ('customer','Top customer share %', topshare, 25, false), ('customer','Customers in 12 months', cust12::numeric, null, true),
      ('process','Overdue share of receivables %', overdue, 20, false), ('process','Overdue bills', (m->>'ap_overdue')::numeric, null, false),
      ('learning','Employees', heads, null, true), ('learning','Sales per employee', rpe, null, true)) x(sec, name, val, line, hib) loop
      continue when r.val is null;
      res := res || intelligence.fw_s(r.sec, r.name, 'Now ' || intelligence.fmt(r.val, case when abs(r.val) < 100 then 1 else 0 end)
        || coalesce('; line ' || r.line || case when (r.hib and r.val >= r.line) or (not r.hib and r.val <= r.line) then ' (on track)' else ' (act)' end, ''),
        'CEO view measures', round(r.val, 2), r.line);
    end loop;

  elsif p_key = 'influence_model' then
    select bill_approval_limit into v from accounting.settings where tenant_id = p_tenant;
    if v is not null then res := res || intelligence.fw_s('mechanisms', 'Bills over ' || intelligence.fmt(v) || ' ' || base || ' need approval', 'Set in accounting settings.', 'ERP settings'); end if;
    select count(*) into n from intelligence.why_questions where tenant_id = p_tenant;
    if n > 0 then res := res || intelligence.fw_s('conviction', n || ' Why? questions asked', 'People explain the numbers they own.', 'CEO view'); end if;
    select count(*) into n from analytics.goals where tenant_id = p_tenant and month >= date_trunc('month', current_date)::date;
    if n > 0 then res := res || intelligence.fw_s('mechanisms', n || ' monthly goals set', 'Targets people can see.', 'Goals'); end if;

  elsif p_key = 'kpi_tree' then
    res := res || intelligence.fw_s('node', 'Profit', 'Sales minus costs, 12 months.', 'Ledger', round(rev12 - exp12, 2))
      || intelligence.fw_s('node', 'Sales', null, 'Ledger', round(rev12, 2), null, 'Profit')
      || intelligence.fw_s('node', 'Costs', null, 'Ledger', round(exp12, 2), null, 'Profit', '{"sign":-1}')
      || intelligence.fw_s('node', 'Customers', 'Invoiced in 12 months.', 'Invoices', cust12, null, 'Sales', '{"op":"x"}')
      || intelligence.fw_s('node', 'Sales per customer', null, 'Ledger', round(rev12 / nullif(cust12, 0), 2), null, 'Sales', '{"op":"x"}');
    if heads > 0 then res := res || intelligence.fw_s('node', 'Sales per employee', 'A year.', 'HR', round(rpe, 2), null, 'Sales'); end if;

  elsif p_key = 'decision_tree' then
    res := res || intelligence.fw_s('node', 'Raise prices 5%?', 'Example: replace with your own decision.', 'Drafted')
      || intelligence.fw_s('node', 'Raise', null, 'Drafted', null, null, 'Raise prices 5%?')
      || intelligence.fw_s('node', 'Customers stay', null, 'Drafted', round(rev12 * 0.05, 2), 70, 'Raise')
      || intelligence.fw_s('node', 'Lose 10% of sales', null, 'Drafted', round(rev12 * 1.05 * 0.9 - rev12, 2), 30, 'Raise')
      || intelligence.fw_s('node', 'Keep prices', null, 'Drafted', 0, 100, 'Raise prices 5%?');

  elsif p_key = 'rca' then
    for r in select * from (values
      (runway is not null and runway < 6, 'Cash runs out in ' || round(runway, 1) || ' months'),
      (growth is not null and growth < 0, 'Sales fell ' || abs(growth) || '%'),
      (dso is not null and dso > 45, 'Customers take ' || round(dso) || ' days to pay'),
      (margin is not null and margin < 10, 'Net margin only ' || margin || '%'),
      (overdue is not null and overdue > 20, overdue || '% of receivables overdue')) x(hit, title) where hit loop
      res := res || intelligence.fw_s('node', r.title, 'Add "why?" under this until you reach something you can fix.', 'Measures past their action line');
    end loop;
    for r in select q.metric, q.answer from intelligence.why_questions q where q.tenant_id = p_tenant and q.answer is not null order by q.answered_at desc limit 3 loop
      res := res || intelligence.fw_s('node', r.metric || ': ' || left(r.answer, 200), 'Answer from your team.', 'Why? answers');
    end loop;

  elsif p_key = 'dmaic' then
    t := case when dso is not null and dso > 45 then 'Getting paid' when overdue is not null and overdue > 20 then 'Collecting overdue invoices'
              when margin is not null and margin < 10 then 'Cost control' else null end;
    if t is not null then
      res := res || intelligence.fw_s('d', t, 'Your weakest process measure.', 'Rules')
        || intelligence.fw_s('m', case t when 'Getting paid' then 'Baseline: ' || round(dso) || ' days to get paid'
                                     when 'Collecting overdue invoices' then 'Baseline: ' || overdue || '% overdue'
                                     else 'Baseline: ' || margin || '% net margin' end, 'Track weekly in the CEO view.', 'CEO view');
    end if;

  elsif p_key = 'raci' then
    for r in select * from (values ('Approve supplier bills','owner','accountant'), ('Close the month','accountant','owner'),
                                   ('Chase overdue invoices','accountant','owner'), ('Run payroll','accountant','owner'), ('Set prices','owner','admin')) x(task, a, rr) loop
      res := res || intelligence.fw_s('task', r.task, null, 'Common task, people by role', null, null, null, jsonb_build_object(
        'a', (select intelligence.member_name(user_id) from public.tenant_members where tenant_id = p_tenant and role = r.a order by created_at limit 1),
        'r', coalesce((select intelligence.member_name(user_id) from public.tenant_members where tenant_id = p_tenant and role = r.rr order by created_at limit 1),
                      (select intelligence.member_name(user_id) from public.tenant_members where tenant_id = p_tenant and role = r.a order by created_at limit 1))));
    end loop;

  elsif p_key = 'sipoc' then
    for r in select vd.name, sum(coalesce(b.base_amount, b.amount)) amt from accounting.bills b join accounting.vendors vd on vd.id = b.vendor_id
             where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date > current_date - 365 group by vd.name order by 2 desc limit 5 loop
      res := res || intelligence.fw_s('s', r.name, intelligence.fmt(r.amt) || ' ' || base || ' billed in 12 months.', 'Bills');
    end loop;
    for r in select line from intelligence.fw_lines(p_tenant) limit 5 loop
      res := res || intelligence.fw_s('o', r.line, null, 'Invoice lines');
    end loop;
    for r in select coalesce(customer_name, 'No name') c, sum(coalesce(base_amount, amount)) amt from accounting.invoices
             where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
             group by 1 order by 2 desc limit 5 loop
      res := res || intelligence.fw_s('c', r.c, intelligence.fmt(r.amt) || ' ' || base || ' invoiced.', 'Invoices');
    end loop;
  end if;
  return res;
end $$;

-- ---------------------------------------------------------------- API
create or replace function analytics.frameworks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object('can_edit', v_role in ('owner','admin','accountant'), 'frameworks', coalesce((
    select jsonb_agg(jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'purpose', c.purpose,
      'items', (select count(*) from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = c.key)) order by c.sort)
    from intelligence.framework_catalog c), '[]'::jsonb));
end $$;

create or replace function analytics.framework(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); c intelligence.framework_catalog;
begin
  select * into c from intelligence.framework_catalog where key = p_key;
  if c.key is null then raise exception 'No such framework' using errcode = 'P0002'; end if;
  return jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'purpose', c.purpose, 'how', c.how, 'layout', c.layout,
    'sections', c.sections, 'x_label', c.x_label, 'y_label', c.y_label, 'x_mid', c.x_mid, 'y_mid', c.y_mid,
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'), 'can_edit', v_role in ('owner','admin','accountant'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'section', i.section, 'parent_id', i.parent_id, 'title', i.title,
        'note', i.note, 'score', i.score, 'score2', i.score2, 'extra', i.extra, 'updated_at', i.updated_at) order by i.sort, i.created_at)
      from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key), '[]'::jsonb),
    'suggestions', intelligence.framework_suggest(p_tenant, p_key));
end $$;

create or replace function analytics.framework_item_save(p_tenant uuid, p_row jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_id uuid := nullif(p_row->>'id', '')::uuid; v_parent uuid := nullif(p_row->>'parent_id', '')::uuid;
  v_fw text := p_row->>'framework';
begin
  if v_role not in ('owner','admin','accountant') then raise exception 'Only the owner, admins and accountants can edit frameworks' using errcode = '42501'; end if;
  if not exists (select 1 from intelligence.framework_catalog where key = v_fw) then raise exception 'No such framework'; end if;
  if nullif(btrim(p_row->>'title'), '') is null then raise exception 'Give it a title'; end if;
  if v_parent is not null and not exists (select 1 from intelligence.framework_items where id = v_parent and tenant_id = p_tenant and framework = v_fw) then
    raise exception 'Parent not found'; end if;
  if v_id is null then
    insert into intelligence.framework_items (tenant_id, framework, section, parent_id, title, note, score, score2, extra, sort, created_by, updated_by)
    values (p_tenant, v_fw, left(coalesce(nullif(p_row->>'section', ''), 'node'), 40), v_parent, left(btrim(p_row->>'title'), 300),
            left(nullif(btrim(p_row->>'note'), ''), 2000), nullif(p_row->>'score', '')::numeric, nullif(p_row->>'score2', '')::numeric,
            coalesce(case when jsonb_typeof(p_row->'extra') = 'object' then p_row->'extra' end, '{}'::jsonb),
            coalesce((select max(sort) + 1 from intelligence.framework_items where tenant_id = p_tenant and framework = v_fw), 0), auth.uid(), auth.uid())
    returning id into v_id;
  else
    if v_parent = v_id then raise exception 'An item cannot sit under itself'; end if;
    update intelligence.framework_items set section = left(coalesce(nullif(p_row->>'section', ''), section), 40), parent_id = v_parent,
      title = left(btrim(p_row->>'title'), 300), note = left(nullif(btrim(p_row->>'note'), ''), 2000),
      score = nullif(p_row->>'score', '')::numeric, score2 = nullif(p_row->>'score2', '')::numeric,
      extra = coalesce(case when jsonb_typeof(p_row->'extra') = 'object' then p_row->'extra' end, extra),
      updated_by = auth.uid(), updated_at = now()
    where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Item not found'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function analytics.framework_item_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  if v_role not in ('owner','admin','accountant') then raise exception 'Only the owner, admins and accountants can edit frameworks' using errcode = '42501'; end if;
  delete from intelligence.framework_items where id = p_id and tenant_id = p_tenant;
  return jsonb_build_object('ok', found);
end $$;

do $$
declare f text;
begin
  foreach f in array array['analytics.frameworks(uuid)', 'analytics.framework(uuid,text)', 'analytics.framework_item_save(uuid,jsonb)', 'analytics.framework_item_delete(uuid,uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  foreach f in array array['intelligence.fw_lines(uuid)', 'intelligence.fw_s(text,text,text,text,numeric,numeric,text,jsonb)', 'intelligence.framework_suggest(uuid,text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
