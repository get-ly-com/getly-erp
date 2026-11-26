-- 977k: Consulting toolkit grows from 24 to 49 frameworks, in three new families as well as the first three.
-- Filled from the books (13): Ansoff, scenarios, OKRs, Pareto 80/20, break-even, cash conversion cycle, customer
-- lifetime value, zero-based budget, DuPont, ABC/XYZ stock, PDCA, RFM segments, risk heat map.
-- Started from the books, finished by people (12): Porter's generic strategies, Blue Ocean ERRC, Business Model Canvas,
-- Value Proposition Canvas, fishbone, FMEA, lean 8 wastes, Theory of Constraints, Kano, customer journey,
-- stakeholder map, Kotter's 8 steps. Fixed rules only; no AI, no outside data.

alter table intelligence.framework_catalog drop constraint if exists framework_catalog_family_check;
alter table intelligence.framework_catalog add constraint framework_catalog_family_check
  check (family in ('strategy','problem','operations','finance','customers','people'));

insert into intelligence.framework_catalog (key, family, name, purpose, how, layout, sections, x_label, y_label, x_mid, y_mid, sort, team) values
('ansoff','strategy','Ansoff matrix','Choose where growth comes from: existing or new products, to existing or new customers.',
 'Sales of the last 6 months are split by whether the product line and the customer are new (first sold in the last 6 months) or established.',
 'quad','[{"key":"penetration","label":"Market penetration: same products, same customers"},{"key":"product_dev","label":"Product development: new products, same customers"},{"key":"market_dev","label":"Market development: same products, new customers"},{"key":"diversification","label":"Diversification: new products, new customers"}]',null,null,null,null,72,false),
('generic_strategies','strategy','Porter''s generic strategies','Decide how you win: lowest cost, being different, or serving a niche.',
 'Your prices against the competitors you track and how many customers you serve suggest where you sit. Pick one; the middle is the worst place.',
 'quad','[{"key":"cost","label":"Cost leadership"},{"key":"differentiation","label":"Differentiation"},{"key":"cost_focus","label":"Cost focus (niche)"},{"key":"diff_focus","label":"Differentiation focus (niche)"}]',null,null,null,null,74,false),
('blue_ocean','strategy','Blue Ocean ERRC grid','Stand apart by changing what you offer: eliminate, reduce, raise, create.',
 'Started from where competitors are strong (do not fight there) and weak (raise it). Add what customers would pay for that nobody offers.',
 'columns','[{"key":"eliminate","label":"Eliminate"},{"key":"reduce","label":"Reduce"},{"key":"raise","label":"Raise"},{"key":"create","label":"Create"}]',null,null,null,null,76,false),
('bmc','strategy','Business Model Canvas','The whole business on one page: who you serve, what you offer, how money comes in and goes out.',
 'Customers, suppliers, products, costs and people are filled from the books. Add value proposition, channels and relationships.',
 'columns','[{"key":"partners","label":"Key partners"},{"key":"activities","label":"Key activities"},{"key":"resources","label":"Key resources"},{"key":"value","label":"Value proposition"},{"key":"relationships","label":"Customer relationships"},{"key":"channels","label":"Channels"},{"key":"segments","label":"Customer segments"},{"key":"costs","label":"Cost structure"},{"key":"revenue","label":"Revenue streams"}]',null,null,null,null,78,false),
('vpc','strategy','Value Proposition Canvas','Check that what you sell fits what customers are trying to get done.',
 'Left: the customer''s jobs, pains and gains. Right: your products, pain relievers and gain creators. Every pain should have a reliever.',
 'columns','[{"key":"jobs","label":"Customer jobs"},{"key":"pains","label":"Pains"},{"key":"gains","label":"Gains"},{"key":"products","label":"Products and services"},{"key":"relievers","label":"Pain relievers"},{"key":"creators","label":"Gain creators"}]',null,null,null,null,79,true),
('scenarios','strategy','Scenario planning','See what happens to profit and cash if sales fall or rise.',
 'Base case is the last 12 months. Worst case: sales 20% lower with costs that move with sales falling too. Best case: sales 30% higher.',
 'columns','[{"key":"worst","label":"Worst case"},{"key":"base","label":"Base case"},{"key":"best","label":"Best case"}]',null,null,null,null,80,false),
('okr','strategy','OKRs','Set a few objectives and the measurable results that prove them.',
 'Started from the goals you set in Analytics and the biggest gaps in your numbers. One objective, three to five key results each.',
 'tree','[{"key":"node","label":"Objectives and key results"}]',null,null,null,null,82,false),
('pareto','finance','Pareto 80/20','Find the few customers and products that bring most of the sales.',
 'Customers and product lines from the last 12 months, biggest first, with the running share. Those inside the first 80% are marked.',
 'columns','[{"key":"customers","label":"Customers"},{"key":"products","label":"Product lines"}]',null,null,null,null,310,false),
('break_even','finance','Break-even analysis','Know the sales a month you need before you make any profit.',
 'Expense accounts are split by name into costs that move with sales (stock, materials, freight, commission) and fixed costs. Break-even = fixed costs ÷ contribution margin.',
 'columns','[{"key":"fixed","label":"Fixed costs a month"},{"key":"variable","label":"Costs that move with sales"},{"key":"result","label":"Break-even"}]',null,null,null,null,320,false),
('ccc','finance','Cash conversion cycle','See how many days your cash is tied up between paying suppliers and getting paid.',
 'Days to get paid + days stock sits − days you take to pay suppliers, from receivables, stock value and payables.',
 'columns','[{"key":"dso","label":"Days to get paid"},{"key":"dio","label":"Days stock sits"},{"key":"dpo","label":"Days to pay suppliers"},{"key":"cycle","label":"Cash cycle"}]',null,null,null,null,330,false),
('clv','finance','Customer lifetime value','Know what a customer is worth, so you know what you can spend to win one.',
 'Average order × orders a year × margin × expected years, from invoices over the last 12 months. Repeat rate sets the expected years.',
 'columns','[{"key":"inputs","label":"Inputs"},{"key":"value","label":"Lifetime value"},{"key":"top","label":"Most valuable customers"}]',null,null,null,null,340,false),
('zbb','finance','Zero-based budget','Justify every cost from zero: keep, question or cut.',
 'Each expense account of the last 12 months is sorted by name: core costs to keep, discretionary costs to question, fees and penalties to cut.',
 'columns','[{"key":"keep","label":"Keep: core to the business"},{"key":"question","label":"Question: justify or trim"},{"key":"cut","label":"Cut: avoidable"}]',null,null,null,null,350,false),
('dupont','finance','DuPont analysis','Understand why the return on the owners'' money is what it is.',
 'Return on equity = net margin × asset turnover × equity multiplier, from the ledger: profit and sales of 12 months, assets and equity today.',
 'tree','[{"key":"node","label":"Return on equity"}]',null,null,null,null,360,false),
('abc_xyz','operations','ABC/XYZ stock analysis','Focus stock effort where the value is, and plan by how steadily items sell.',
 'A = items making the first 80% of sales value, B = next 15%, C = the rest. X/Y/Z = steady, uneven or erratic monthly sales.',
 'columns','[{"key":"a","label":"A: top 80% of value"},{"key":"b","label":"B: next 15%"},{"key":"c","label":"C: last 5%"}]',null,null,null,null,265,false),
('fishbone','operations','Fishbone (Ishikawa)','Find the causes of one problem, grouped so none is missed.',
 'The problem is started from your weakest measure. Add causes under each heading, then pick the two or three that matter most.',
 'columns','[{"key":"people","label":"People"},{"key":"process","label":"Process"},{"key":"materials","label":"Materials"},{"key":"methods","label":"Methods and rules"},{"key":"machines","label":"Systems and tools"},{"key":"environment","label":"Environment"}]',null,null,null,null,252,true),
('fmea','operations','FMEA (what could fail)','Rank what could go wrong by severity, how often and how hard it is to spot.',
 'Each failure gets severity, occurrence and detection from 1 to 10; risk priority = S × O × D. Started from the risks in your books.',
 'table','[{"key":"failure","label":"Failure modes"}]',null,null,null,null,254,true),
('lean_wastes','operations','Lean: 8 wastes','Spot waste: defects, overproduction, waiting, unused talent, transport, inventory, motion, extra processing.',
 'Credit notes, slow stock, late payments and overtime from the books fill the wastes they show. Add what you see on the floor.',
 'columns','[{"key":"defects","label":"Defects"},{"key":"overproduction","label":"Overproduction"},{"key":"waiting","label":"Waiting"},{"key":"talent","label":"Unused talent"},{"key":"transport","label":"Transport"},{"key":"inventory","label":"Inventory"},{"key":"motion","label":"Motion"},{"key":"processing","label":"Extra processing"}]',null,null,null,null,256,true),
('pdca','operations','PDCA (Kaizen)','Improve in small loops: plan, do, check, act.',
 'Started from the top move in the Strategic Review: plan it, do the first step, check the measure, then make it standard or adjust.',
 'columns','[{"key":"plan","label":"Plan"},{"key":"do","label":"Do"},{"key":"check","label":"Check"},{"key":"act","label":"Act"}]',null,null,null,null,258,true),
('toc','operations','Theory of Constraints','Find the one bottleneck that limits the whole business and work on that first.',
 'The constraint is suggested from your numbers (cash, collections, people or demand). Then the five steps: identify, exploit, subordinate, elevate, repeat.',
 'columns','[{"key":"identify","label":"Identify"},{"key":"exploit","label":"Exploit"},{"key":"subordinate","label":"Subordinate"},{"key":"elevate","label":"Elevate"},{"key":"repeat","label":"Repeat"}]',null,null,null,null,259,true),
('rfm','customers','RFM customer segments','Group customers by how recently, how often and how much they buy.',
 'From invoices of the last 12 months: champions, loyal, new, at risk and lost. Each segment gets its own next step.',
 'columns','[{"key":"champions","label":"Champions"},{"key":"loyal","label":"Loyal"},{"key":"new","label":"New"},{"key":"at_risk","label":"At risk"},{"key":"lost","label":"Lost"}]',null,null,null,null,410,false),
('kano','customers','Kano model','Sort features into must-haves, the more-the-better ones, and delighters.',
 'Ask customers how they would feel with and without each feature. Fix every missing must-have before adding delighters.',
 'columns','[{"key":"must","label":"Must-be"},{"key":"performance","label":"Performance (more is better)"},{"key":"delighters","label":"Delighters"},{"key":"indifferent","label":"Indifferent"}]',null,null,null,null,420,true),
('journey','customers','Customer journey map','Walk the customer''s path and find where they wait, drop off or complain.',
 'Quote, order, delivery and invoice, payment and repeat purchase, with the times and rates the books show at each step.',
 'columns','[{"key":"quote","label":"Quote"},{"key":"order","label":"Order"},{"key":"deliver","label":"Delivery and invoice"},{"key":"pay","label":"Payment"},{"key":"repeat","label":"Repeat"}]',null,null,null,null,430,false),
('stakeholders','people','Stakeholder map','Know who to manage closely, keep satisfied, keep informed or just watch.',
 'Customers and suppliers are placed by how much of your sales or spend they are; your team by role. Move anyone you know better.',
 'matrix','[{"key":"item","label":"Stakeholders"}]','Interest (1-9)','Power (1-9)',5,5,510,true),
('kotter','people','Kotter''s 8 steps','Lead a change so it sticks.',
 'Urgency is started from the Strategic Review''s answer. Work down the steps; most changes fail at steps 1, 4 and 8.',
 'columns','[{"key":"urgency","label":"1. Create urgency"},{"key":"coalition","label":"2. Build a guiding team"},{"key":"vision","label":"3. Form the vision"},{"key":"communicate","label":"4. Communicate it"},{"key":"obstacles","label":"5. Remove obstacles"},{"key":"wins","label":"6. Short-term wins"},{"key":"build","label":"7. Build on the change"},{"key":"anchor","label":"8. Anchor it in the culture"}]',null,null,null,null,520,true),
('risk_heatmap','people','Risk heat map','See every risk at once by how likely it is and how much it would hurt.',
 'Risks from your books (cash, customers, suppliers, people, overdue money) placed by likelihood and impact from 1 to 5. Top right first.',
 'matrix','[{"key":"item","label":"Risks"}]','Likelihood (1-5)','Impact (1-5)',3,3,530,false)
on conflict (key) do update set family = excluded.family, name = excluded.name, purpose = excluded.purpose, how = excluded.how, layout = excluded.layout,
  sections = excluded.sections, x_label = excluded.x_label, y_label = excluded.y_label, x_mid = excluded.x_mid, y_mid = excluded.y_mid, sort = excluded.sort, team = excluded.team;

-- ---------------------------------------------------------------- the rules
create or replace function intelligence.fw_suggest_new(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  m jsonb := coalesce((select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1), '{}'::jsonb);
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  res jsonb := '[]'::jsonb; r record; v numeric; v2 numeric; v3 numeric; t text; n int; total numeric; run numeric;
  rev12 numeric; exp12 numeric; var12 numeric; cust12 int; inv12 int;
  runway numeric := (m->>'cash_runway_months')::numeric; dso numeric := (m->>'dso_days')::numeric; margin numeric := (m->>'net_margin_pct')::numeric;
  topshare numeric := (m->>'top_customer_share_pct')::numeric; overdue numeric := (m->>'ar_overdue_pct')::numeric;
  cash numeric := (m->>'cash_balance')::numeric; burn numeric := (m->>'monthly_burn')::numeric;
  varpat text := 'cost of|cogs|material|purchase|stock|inventory|commission|freight|shipping|deliver|courier|packag|merchant|card fee|subcontract';
  j jsonb;
begin
  select coalesce(sum(l.credit - l.debit) filter (where a.type = 'revenue'), 0), coalesce(sum(l.debit - l.credit) filter (where a.type = 'expense'), 0),
         coalesce(sum(l.debit - l.credit) filter (where a.type = 'expense' and a.name ~* varpat), 0)
    into rev12, exp12, var12
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and je.entry_date > current_date - 365;
  select count(distinct coalesce(customer_id::text, customer_name)), count(*) into cust12, inv12 from accounting.invoices
   where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;

  if p_key = 'ansoff' then
    for r in
      with li as (
        select coalesce(i.customer_id::text, i.customer_name) cust, coalesce(nullif(btrim(x->>'description'), ''), 'Other') line,
               coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0) * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), 1) amt,
               coalesce(i.invoice_date, i.created_at::date) d
        from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
        where i.tenant_id = p_tenant and i.status in ('sent','partial','paid')),
      firsts as (select line, min(d) fl from li group by line), firstc as (select cust, min(d) fc from li group by cust)
      select case when f.fl > current_date - 182 then (case when c.fc > current_date - 182 then 'diversification' else 'product_dev' end)
                  else (case when c.fc > current_date - 182 then 'market_dev' else 'penetration' end) end q,
             sum(li.amt) amt, count(distinct li.cust) custs, count(distinct li.line) lines
      from li join firsts f on f.line = li.line join firstc c on c.cust = li.cust
      where li.d > current_date - 182 group by 1 loop
      total := coalesce(total, 0) + r.amt;
      res := res || intelligence.fw_s(r.q, intelligence.fmt(r.amt) || ' ' || base || ' of sales in 6 months',
        r.custs || ' customer(s), ' || r.lines || ' product line(s).', 'Invoices, last 6 months', round(r.amt, 2));
    end loop;
    if coalesce(total, 0) > 0 then
      res := (select jsonb_agg(e || jsonb_build_object('note', (e->>'note') || ' ' || round((e->>'score')::numeric / total * 100) || '% of the period''s sales.')) from jsonb_array_elements(res) e);
    end if;

  elsif p_key = 'generic_strategies' then
    select percentile_cont(0.5) within group (order by their_price), max(our_price), count(*) into v, v2, n
      from intelligence.competitors where tenant_id = p_tenant and their_price > 0;
    t := case when v2 is null or v is null then null when v2 <= v * 0.9 then 'cost' when v2 >= v * 1.15 then 'differentiation' else 'middle' end;
    if t = 'middle' then
      res := res || intelligence.fw_s('differentiation', 'Warning: priced in the middle', 'Your price is within 15% of the middle competitor price (' || intelligence.fmt(v) || ' ' || base || '). Neither cheapest nor clearly better is the riskiest place: choose one.', 'Your competitor list');
    elsif t is not null then
      res := res || intelligence.fw_s(t, case t when 'cost' then 'You compete on price' else 'You charge a premium' end,
        'Your price ' || intelligence.fmt(v2) || ' against a middle competitor price of ' || intelligence.fmt(v) || ' ' || base || ' across ' || n || ' competitor price(s).', 'Your competitor list');
    end if;
    if cust12 < 25 and cust12 > 0 then res := res || intelligence.fw_s(case when t = 'cost' then 'cost_focus' else 'diff_focus' end, cust12 || ' customers in 12 months', 'A small, specific customer base points to a focus strategy: know them better than anyone.', 'Invoices'); end if;
    if (select count(*) from intelligence.competitors where tenant_id = p_tenant) = 0 then
      res := res || intelligence.fw_s('differentiation', 'Add competitors and prices to place yourself', 'Enter them in the Strategy card of the CEO view; this board then shows where you sit.', 'Drafted');
    end if;

  elsif p_key = 'blue_ocean' then
    for r in select name, strengths, weaknesses from intelligence.competitors where tenant_id = p_tenant limit 6 loop
      if nullif(r.weaknesses, '') is not null then res := res || intelligence.fw_s('raise', 'Raise: ' || left(r.weaknesses, 120), 'Where ' || r.name || ' is weak.', 'Your competitor list'); end if;
      if nullif(r.strengths, '') is not null then res := res || intelligence.fw_s('reduce', 'Do not fight on: ' || left(r.strengths, 110), r.name || ' is strong here; compete elsewhere.', 'Your competitor list'); end if;
    end loop;
    for r in select a.name, sum(l.debit - l.credit) amt from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
             where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365 and a.name ~* 'subscription|travel|entertain|consult|advert|software|membership'
             group by a.name having sum(l.debit - l.credit) > 0 order by 2 desc limit 2 loop
      res := res || intelligence.fw_s('eliminate', 'Question: ' || r.name, intelligence.fmt(r.amt) || ' ' || base || ' a year. Does any customer notice it?', 'Expense accounts');
    end loop;

  elsif p_key = 'bmc' then
    for r in select vd.name, sum(coalesce(b.base_amount, b.amount)) amt from accounting.bills b join accounting.vendors vd on vd.id = b.vendor_id
             where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date > current_date - 365 group by vd.name order by 2 desc limit 3 loop
      res := res || intelligence.fw_s('partners', r.name, intelligence.fmt(r.amt) || ' ' || base || ' bought in 12 months.', 'Bills');
    end loop;
    for r in select coalesce(customer_name, 'No name') c, sum(coalesce(base_amount, amount)) amt from accounting.invoices
             where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365 group by 1 order by 2 desc limit 3 loop
      res := res || intelligence.fw_s('segments', r.c, intelligence.fmt(r.amt) || ' ' || base || ' in 12 months.', 'Invoices');
    end loop;
    if cust12 > 3 then res := res || intelligence.fw_s('segments', 'and ' || (cust12 - 3) || ' more customers', null, 'Invoices'); end if;
    for r in select line, coalesce(recent,0) + coalesce(prior,0) amt from intelligence.fw_lines(p_tenant) limit 4 loop
      res := res || intelligence.fw_s('revenue', r.line, intelligence.fmt(r.amt) || ' ' || base || ' in 12 months.', 'Invoice lines');
    end loop;
    for r in select a.name, sum(l.debit - l.credit) amt from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
             where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365 group by a.name having sum(l.debit - l.credit) > 0 order by 2 desc limit 4 loop
      res := res || intelligence.fw_s('costs', r.name, intelligence.fmt(r.amt) || ' ' || base || ', ' || round(r.amt / nullif(exp12, 0) * 100) || '% of costs.', 'Expense accounts');
    end loop;
    v := (m->>'headcount')::numeric;
    if v > 0 then res := res || intelligence.fw_s('resources', v || ' people', 'From HR records.', 'HR'); end if;

  elsif p_key = 'scenarios' then
    v := greatest(exp12 - var12, 0);   -- fixed costs a year
    for r in select * from (values ('worst', 'Sales 20% lower', 0.8), ('base', 'Last 12 months', 1.0), ('best', 'Sales 30% higher', 1.3)) x(sec, lbl, f) loop
      v2 := rev12 * r.f - (v + var12 * r.f);            -- profit
      v3 := case when cash is null then null when v2 >= 0 then null else round(cash / (-v2 / 12), 1) end;  -- months of cash if it keeps losing
      res := res || intelligence.fw_s(r.sec, r.lbl, 'Sales ' || intelligence.fmt(rev12 * r.f) || ', costs ' || intelligence.fmt(v + var12 * r.f) || ' ' || base || '.', 'Ledger, 12 months', round(rev12 * r.f, 0))
                 || intelligence.fw_s(r.sec, case when v2 >= 0 then 'Profit ' else 'Loss ' end || intelligence.fmt(abs(v2)) || ' ' || base || ' a year',
                      case when v3 is null then 'Cash is not running down in this case.' else 'Cash lasts about ' || v3 || ' months.' end, 'Ledger and cash', round(v2, 0));
    end loop;

  elsif p_key = 'okr' then
    if exists (select 1 from analytics.goals where tenant_id = p_tenant and month >= date_trunc('month', current_date)::date - interval '1 month') then
      res := res || intelligence.fw_s('node', 'Hit this quarter''s targets', 'From the goals set in Analytics.', 'Goals');
      for r in select metric, target, month from analytics.goals where tenant_id = p_tenant and month >= date_trunc('month', current_date)::date - interval '1 month' order by month, metric limit 5 loop
        res := res || intelligence.fw_s('node', replace(initcap(replace(r.metric, '_', ' ')), 'Pct', '%') || ': ' || intelligence.fmt(r.target) || ' by ' || to_char(r.month, 'Mon YYYY'), null, 'Goals', r.target, null, 'Hit this quarter''s targets');
      end loop;
    end if;
    if runway is not null and runway < 6 then
      res := res || intelligence.fw_s('node', 'Make the business safe on cash', null, 'Measures')
        || intelligence.fw_s('node', 'Months of cash from ' || round(runway, 1) || ' to 6', null, 'Measures', 6, null, 'Make the business safe on cash');
      if dso is not null and dso > 35 then res := res || intelligence.fw_s('node', 'Days to get paid from ' || round(dso) || ' to 30', null, 'Measures', 30, null, 'Make the business safe on cash'); end if;
      if overdue is not null and overdue > 10 then res := res || intelligence.fw_s('node', 'Overdue receivables from ' || overdue || '% to under 10%', null, 'Measures', 10, null, 'Make the business safe on cash'); end if;
    end if;
    if margin is not null and margin < 10 then
      res := res || intelligence.fw_s('node', 'Make every sale profitable', null, 'Measures')
        || intelligence.fw_s('node', 'Net margin from ' || margin || '% to above 0%', null, 'Measures', 0, null, 'Make every sale profitable');
    end if;

  elsif p_key = 'pareto' then
    select sum(coalesce(base_amount, amount)) into total from accounting.invoices
     where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;
    run := 0; n := 0;
    for r in select coalesce(customer_name, 'No name') c, sum(coalesce(base_amount, amount)) amt from accounting.invoices
             where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365 group by 1 order by 2 desc limit 15 loop
      run := run + r.amt; n := n + 1;
      res := res || intelligence.fw_s('customers', r.c, round(r.amt / nullif(total, 0) * 100, 1) || '% of sales; running total ' || round(run / nullif(total, 0) * 100) || '%'
        || case when run - r.amt < total * 0.8 then ' · in the top 80%' else '' end, 'Invoices', round(r.amt / nullif(total, 0) * 100, 1), round(run / nullif(total, 0) * 100, 1), null,
        jsonb_build_object('top80', run - r.amt < total * 0.8));
    end loop;
    select sum(coalesce(recent,0) + coalesce(prior,0)) into total from intelligence.fw_lines(p_tenant);
    run := 0;
    for r in select line, coalesce(recent,0) + coalesce(prior,0) amt from intelligence.fw_lines(p_tenant) loop
      run := run + r.amt;
      res := res || intelligence.fw_s('products', r.line, round(r.amt / nullif(total, 0) * 100, 1) || '% of line sales; running total ' || round(run / nullif(total, 0) * 100) || '%'
        || case when run - r.amt < total * 0.8 then ' · in the top 80%' else '' end, 'Invoice lines', round(r.amt / nullif(total, 0) * 100, 1), round(run / nullif(total, 0) * 100, 1), null,
        jsonb_build_object('top80', run - r.amt < total * 0.8));
    end loop;

  elsif p_key = 'break_even' then
    v := greatest(exp12 - var12, 0) / 12;                     -- fixed a month
    v2 := case when rev12 > 0 then (rev12 - var12) / rev12 end; -- contribution margin
    for r in select a.name, sum(l.debit - l.credit) amt, a.name ~* varpat isvar from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
             join accounting.accounts a on a.id = l.account_id where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365
             group by a.name having sum(l.debit - l.credit) > 0 order by 2 desc limit 12 loop
      res := res || intelligence.fw_s(case when r.isvar then 'variable' else 'fixed' end, r.name, intelligence.fmt(r.amt / 12) || ' ' || base || ' a month.', 'Expense accounts', round(r.amt / 12, 0));
    end loop;
    if v2 is not null and v2 > 0 then
      res := res || intelligence.fw_s('result', 'Break-even sales: ' || intelligence.fmt(v / v2) || ' ' || base || ' a month', 'Fixed costs ' || intelligence.fmt(v) || ' a month ÷ contribution margin ' || round(v2 * 100, 1) || '%.', 'Ledger', round(v / v2, 0))
        || intelligence.fw_s('result', 'Sales now: ' || intelligence.fmt(rev12 / 12) || ' ' || base || ' a month', case when rev12 / 12 >= v / v2 then 'Above break-even by ' || intelligence.fmt(rev12 / 12 - v / v2) || '.' else 'Short of break-even by ' || intelligence.fmt(v / v2 - rev12 / 12) || ' a month.' end, 'Ledger', round(rev12 / 12, 0));
    elsif rev12 > 0 then
      res := res || intelligence.fw_s('result', 'No break-even at today''s prices', 'Costs that move with sales are higher than sales, so every extra sale loses money. Fix prices or buying costs first.', 'Ledger');
    end if;

  elsif p_key = 'ccc' then
    select sum(coalesce(base_amount, amount) - coalesce(base_settled, amount_paid, 0)) into v2 from accounting.bills
     where tenant_id = p_tenant and status in ('open','partial');
    select sum(coalesce(base_amount, amount)) into total from accounting.bills where tenant_id = p_tenant and status <> 'void' and bill_date > current_date - 365;
    select sum(coalesce(stock_value, quantity * avg_cost, 0)) into v3 from inventory.items where tenant_id = p_tenant;
    t := null;
    if dso is not null then res := res || intelligence.fw_s('dso', round(dso) || ' days', 'Receivables against sales per day.', 'CEO view measures', round(dso)); end if;
    if coalesce(v3, 0) > 0 and var12 > 0 then res := res || intelligence.fw_s('dio', round(v3 / (var12 / 365)) || ' days', 'Stock worth ' || intelligence.fmt(v3) || ' ' || base || ' against cost of sales per day.', 'Stock and ledger', round(v3 / (var12 / 365))); end if;
    if coalesce(total, 0) > 0 then res := res || intelligence.fw_s('dpo', round(coalesce(v2, 0) / (total / 365)) || ' days', 'Unpaid bills ' || intelligence.fmt(coalesce(v2, 0)) || ' ' || base || ' against purchases per day.', 'Bills', round(coalesce(v2, 0) / (total / 365))); end if;
    v := coalesce(round(dso), 0) + coalesce(case when coalesce(v3, 0) > 0 and var12 > 0 then round(v3 / (var12 / 365)) end, 0) - coalesce(case when coalesce(total, 0) > 0 then round(coalesce(v2, 0) / (total / 365)) end, 0);
    if dso is not null then
      res := res || intelligence.fw_s('cycle', v || ' days', 'Cash is tied up for about ' || v || ' days per sale. Each day shorter frees about ' || intelligence.fmt(rev12 / 365) || ' ' || base || '.', 'Worked out', v);
    end if;

  elsif p_key = 'clv' then
    if inv12 > 0 and cust12 > 0 then
      v := rev12 / inv12;                                   -- average order
      v2 := inv12::numeric / cust12;                        -- orders a customer a year
      select count(*) filter (where k > 1)::numeric / nullif(count(*), 0) into v3 from (
        select count(*) k from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
        group by coalesce(customer_id::text, customer_name)) z;  -- repeat rate
      total := case when rev12 > 0 then greatest((rev12 - var12) / rev12, 0.05) else 0.05 end;   -- gross margin, 5% floor
      run := least(5, 1 / greatest(1 - coalesce(v3, 0), 0.2));  -- expected years
      res := res || intelligence.fw_s('inputs', 'Average order ' || intelligence.fmt(v) || ' ' || base, null, 'Invoices', round(v, 2))
        || intelligence.fw_s('inputs', round(v2, 1) || ' orders a customer a year', null, 'Invoices', round(v2, 2))
        || intelligence.fw_s('inputs', 'Gross margin ' || round(total * 100, 1) || '%', 'Sales less costs that move with sales (5% floor).', 'Ledger', round(total * 100, 1))
        || intelligence.fw_s('inputs', round(coalesce(v3, 0) * 100) || '% of customers buy again', 'Sets expected life at ' || round(run, 1) || ' years (capped at 5).', 'Invoices', round(coalesce(v3, 0) * 100))
        || intelligence.fw_s('value', 'Lifetime value: ' || intelligence.fmt(v * v2 * total * run) || ' ' || base || ' of gross profit', 'Spend less than about a third of this to win a customer.', 'Worked out', round(v * v2 * total * run, 0));
      for r in select coalesce(customer_name, 'No name') c, sum(coalesce(base_amount, amount)) amt, count(*) k from accounting.invoices
               where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365 group by 1 order by 2 desc limit 5 loop
        res := res || intelligence.fw_s('top', r.c, intelligence.fmt(r.amt) || ' ' || base || ' from ' || r.k || ' invoice(s) in 12 months.', 'Invoices', round(r.amt, 0));
      end loop;
    end if;

  elsif p_key = 'zbb' then
    for r in select a.name, sum(l.debit - l.credit) amt from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
             join accounting.accounts a on a.id = l.account_id where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365
             group by a.name having sum(l.debit - l.credit) > 0 order by 2 desc limit 20 loop
      t := case when r.name ~* 'penalt|late fee|fine|interest|bank charge|overdraft|write.?off|bad debt' then 'cut'
                when r.name ~* 'subscription|software|travel|entertain|meal|consult|advert|marketing|membership|donation|gift|training|phone|mobile' then 'question'
                else 'keep' end;
      res := res || intelligence.fw_s(t, r.name, intelligence.fmt(r.amt) || ' ' || base || ' a year, ' || round(r.amt / nullif(exp12, 0) * 100, 1) || '% of costs.', 'Expense accounts, 12 months', round(r.amt, 0));
    end loop;

  elsif p_key = 'dupont' then
    select sum(case when a.type = 'asset' then l.debit - l.credit else 0 end), sum(case when a.type = 'equity' then l.credit - l.debit else 0 end)
      into v, v2 from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id where l.tenant_id = p_tenant;
    -- equity includes this year's result until it is closed
    v2 := coalesce(v2, 0) + (select coalesce(sum(case when a.type = 'revenue' then l.credit - l.debit when a.type = 'expense' then l.credit - l.debit else 0 end), 0)
                             from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id where l.tenant_id = p_tenant);
    if coalesce(v, 0) > 0 and rev12 > 0 then
      res := res || intelligence.fw_s('node', 'Return on equity: ' || case when v2 > 0 then round((rev12 - exp12) / v2 * 100, 1) || '%' else 'equity is negative' end,
             'Profit ' || intelligence.fmt(rev12 - exp12) || ' ' || base || ' on equity of ' || intelligence.fmt(v2) || '.', 'Ledger', case when v2 > 0 then round((rev12 - exp12) / v2 * 100, 1) end)
        || intelligence.fw_s('node', 'Net margin ' || round((rev12 - exp12) / rev12 * 100, 1) || '%', 'Profit ÷ sales: how much of each sale is kept.', 'Ledger', round((rev12 - exp12) / rev12 * 100, 1), null, 'Return on equity', '{"op":"x"}')
        || intelligence.fw_s('node', 'Asset turnover ' || round(rev12 / v, 2) || '×', 'Sales ÷ assets (' || intelligence.fmt(v) || ' ' || base || '): how hard the assets work.', 'Ledger', round(rev12 / v, 2), null, 'Return on equity', '{"op":"x"}')
        || intelligence.fw_s('node', 'Equity multiplier ' || case when v2 > 0 then round(v / v2, 2) || '×' else 'n/a' end, 'Assets ÷ equity: how much is funded by debt and suppliers.', 'Ledger', case when v2 > 0 then round(v / v2, 2) end, null, 'Return on equity', '{"op":"x"}');
    end if;

  elsif p_key = 'abc_xyz' then
    for r in
      with s as (
        select it.name, date_trunc('month', coalesce(i.invoice_date, i.created_at::date)) mo,
               sum(coalesce((x->>'quantity')::numeric, 1)) qty, sum(coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0)) amt
        from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
        join inventory.items it on it.tenant_id = p_tenant and (it.id::text = x->>'item_id' or (nullif(x->>'item_id', '') is null and lower(btrim(it.name)) = lower(btrim(x->>'description'))))
        where i.tenant_id = p_tenant and i.status in ('sent','partial','paid') and coalesce(i.invoice_date, i.created_at::date) > current_date - 365
        group by 1, 2),
      per as (select name, sum(amt) amt, coalesce(stddev_pop(qty) / nullif(avg(qty), 0), 0) cv, count(*) months from s group by name),
      ranked as (select per.*, sum(amt) over (order by amt desc rows unbounded preceding) - amt before, sum(amt) over () tot from per)
      select name, amt, cv, months, case when before < tot * 0.8 then 'a' when before < tot * 0.95 then 'b' else 'c' end cls,
             case when months >= 3 and cv < 0.5 then 'X' when months >= 2 and cv < 1 then 'Y' else 'Z' end xyz, tot
      from ranked order by amt desc limit 30 loop
      res := res || intelligence.fw_s(r.cls, r.name, round(r.amt / nullif(r.tot, 0) * 100, 1) || '% of item sales · ' || r.xyz || ' ('
        || case r.xyz when 'X' then 'steady' when 'Y' then 'uneven' else 'erratic or new' end || ', sold in ' || r.months || ' month(s))', 'Invoices and stock items',
        round(r.amt, 0), null, null, jsonb_build_object('xyz', r.xyz));
    end loop;

  elsif p_key = 'fishbone' then
    t := case when runway < 3 then 'Cash running out' when dso > 45 then 'Customers pay late' when margin < 0 then 'Losing money on sales' when overdue > 20 then 'Too much overdue money' end;
    if t is not null then
      res := res || intelligence.fw_s('process', 'Problem: ' || t, 'Started from your weakest measure. Add causes under each heading.', 'Measures');
      if t in ('Customers pay late', 'Too much overdue money', 'Cash running out') then
        res := res || intelligence.fw_s('process', 'Invoices go out days after delivery', 'Check: date delivered against date invoiced.', 'Drafted')
          || intelligence.fw_s('methods', 'No written payment terms or reminders', null, 'Drafted')
          || intelligence.fw_s('people', 'Nobody owns chasing payments', 'See the RACI board.', 'Drafted');
      else
        res := res || intelligence.fw_s('materials', 'Buying costs rose faster than prices', 'See the Cost cut report.', 'Drafted')
          || intelligence.fw_s('methods', 'Discounts given without a rule', 'See the Pricing report.', 'Drafted');
      end if;
    end if;

  elsif p_key = 'fmea' then
    if runway is not null and runway < 6 then res := res || intelligence.fw_s('failure', 'Cash runs out before sales recover', 'Effect: cannot pay staff or suppliers.', 'Measures', 9, case when runway < 3 then 8 else 5 end, null, '{"d":3}'); end if;
    if topshare >= 25 then res := res || intelligence.fw_s('failure', 'Biggest customer leaves', 'One customer is ' || topshare || '% of sales.', 'Invoices', 8, 4, null, '{"d":6}'); end if;
    if overdue > 20 then res := res || intelligence.fw_s('failure', 'Overdue invoices are never paid', overdue || '% of receivables overdue.', 'Measures', 6, 5, null, '{"d":4}'); end if;
    if (select count(*) from public.tenant_members where tenant_id = p_tenant and role in ('owner','admin')) <= 1 then
      res := res || intelligence.fw_s('failure', 'The one person who runs the system is away', 'Only one owner/admin login.', 'Team', 7, 3, null, '{"d":7}');
    end if;
    res := res || intelligence.fw_s('failure', 'A bill is paid twice', 'Duplicate bills are checked in the Cost cut report.', 'Drafted', 4, 2, null, '{"d":5}');

  elsif p_key = 'lean_wastes' then
    begin
      j := analytics.cash_diagnostic(p_tenant);
      for r in select x->>'key' k, x->>'title' title, (x->>'money')::numeric amt from jsonb_array_elements(coalesce(j->'findings', '[]')) x where coalesce((x->>'money')::numeric, 0) > 0 loop
        t := case r.k when 'slow_stock' then 'inventory' when 'profit_leak' then 'defects' when 'late_customers' then 'waiting' when 'early_bills' then 'processing' end;
        if t is not null then res := res || intelligence.fw_s(t, r.title, intelligence.fmt(r.amt) || ' ' || base || '.', 'Cash and profit diagnostic', round(r.amt, 0)); end if;
      end loop;
    exception when others then null; end;
    begin
      j := analytics.staff_structure(p_tenant);
      if coalesce((j->'totals'->>'overtime_12m')::numeric, 0) > 0 then
        res := res || intelligence.fw_s('motion', 'Overtime ' || intelligence.fmt((j->'totals'->>'overtime_12m')::numeric) || ' ' || base || ' in 12 months', 'Often a sign of rework or poor flow.', 'Staff', round((j->'totals'->>'overtime_12m')::numeric, 0));
      end if;
    exception when others then null; end;

  elsif p_key = 'pdca' then
    if coalesce(current_setting('getly.in_review', true), '') = '1' then return res; end if;
    begin
      perform set_config('getly.in_review', '1', true);
      j := analytics.toolkit_report(p_tenant);
      perform set_config('getly.in_review', '', true);
      select x into j from jsonb_array_elements(j->'recommendations') x where x->>'funding' is null order by (x->>'rank')::int limit 1;
      if j is not null then
        res := res || intelligence.fw_s('plan', j->>'title', j->>'why', 'Strategic Review')
          || intelligence.fw_s('do', coalesce(j->'steps'->>0, 'First step'), 'Owner: ' || coalesce(j->>'owner', 'Owner') || '.', 'Strategic Review')
          || intelligence.fw_s('check', coalesce(j->>'kpi', 'Measure') || ': ' || coalesce(j->>'target', 'target'), 'Check after ' || coalesce(j->>'weeks', '6') || ' weeks.', 'Strategic Review')
          || intelligence.fw_s('act', 'If the target is met, make it the standard way; if not, adjust and run the loop again', null, 'Drafted');
      end if;
    exception when others then perform set_config('getly.in_review', '', true); end;

  elsif p_key = 'toc' then
    t := case when runway < 3 then 'Cash' when dso > 45 or overdue > 30 then 'Collecting money' when coalesce((m->>'revenue_growth_pct')::numeric, 0) < -10 then 'Demand: not enough orders'
              when margin < 0 then 'Price and buying costs' else null end;
    if t is not null then
      res := res || intelligence.fw_s('identify', 'Constraint: ' || t, 'The one thing limiting the business right now, from your numbers.', 'Measures')
        || intelligence.fw_s('exploit', case t when 'Cash' then 'Collect every overdue invoice and stop non-essential spending' when 'Collecting money' then 'Chase the oldest and largest overdue invoices first' when 'Demand: not enough orders' then 'Win back customers who bought before' else 'Stop selling below cost' end, null, 'Drafted')
        || intelligence.fw_s('subordinate', 'Make every other decision serve the constraint for the next 30 days', null, 'Drafted')
        || intelligence.fw_s('elevate', case t when 'Cash' then 'Arrange a finance line' when 'Collecting money' then 'Shorter terms and card payment on every invoice' when 'Demand: not enough orders' then 'A repeatable offer and one new sales channel' else 'Raise prices and re-quote suppliers' end, null, 'Drafted')
        || intelligence.fw_s('repeat', 'When this stops being the limit, find the next one', null, 'Drafted');
    end if;

  elsif p_key = 'rfm' then
    for r in
      with c as (
        select coalesce(customer_name, 'No name') cust, current_date - max(coalesce(invoice_date, created_at::date)) rec, count(*) f, sum(coalesce(base_amount, amount)) amt,
               min(coalesce(invoice_date, created_at::date)) first_d
        from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
        group by 1)
      select cust, rec, f, amt, case when first_d > current_date - 60 and f = 1 then 'new' when rec <= 45 and f >= 3 then 'champions' when rec <= 90 and f >= 2 then 'loyal'
                                     when rec > 180 then 'lost' when f >= 2 then 'at_risk' when rec <= 90 then 'new' else 'at_risk' end seg
      from c order by amt desc limit 40 loop
      res := res || intelligence.fw_s(r.seg, r.cust, 'Last bought ' || r.rec || ' days ago · ' || r.f || ' invoice(s) · ' || intelligence.fmt(r.amt) || ' ' || base || '.', 'Invoices, 12 months', round(r.amt, 0), r.rec);
    end loop;

  elsif p_key = 'journey' then
    select avg(coalesce(paid_at::date, null) - coalesce(invoice_date, created_at::date)) filter (where paid_at is not null) into v from accounting.invoices
     where tenant_id = p_tenant and status = 'paid' and coalesce(invoice_date, created_at::date) > current_date - 365;
    if v is not null then res := res || intelligence.fw_s('pay', 'Paid ' || round(v) || ' days after the invoice on average', case when v > 30 then 'Longer than most terms: remind earlier and make paying easy.' else 'Healthy.' end, 'Invoices', round(v)); end if;
    if overdue is not null then res := res || intelligence.fw_s('pay', overdue || '% of what customers owe is overdue', null, 'Measures', overdue); end if;
    select count(*) filter (where k > 1)::numeric / nullif(count(*), 0) into v from (
      select count(*) k from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
      group by coalesce(customer_id::text, customer_name)) z;
    if v is not null then res := res || intelligence.fw_s('repeat', round(v * 100) || '% of customers bought more than once', case when v < 0.4 then 'Most buy once: follow up after the first order.' else 'A solid repeat base.' end, 'Invoices', round(v * 100)); end if;
    begin
      select count(*), count(*) filter (where status in ('accepted','won','converted','invoiced')) into n, inv12 from crm.quotes where tenant_id = p_tenant and created_at > now() - interval '365 days';
      if n > 0 then res := res || intelligence.fw_s('quote', n || ' quotes in 12 months, ' || round(inv12::numeric / n * 100) || '% won', null, 'CRM quotes', round(inv12::numeric / n * 100)); end if;
    exception when others then null; end;

  elsif p_key = 'stakeholders' then
    select sum(coalesce(base_amount, amount)) into total from accounting.invoices
     where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;
    for r in select coalesce(customer_name, 'No name') c, sum(coalesce(base_amount, amount)) amt from accounting.invoices
             where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365 group by 1 order by 2 desc limit 5 loop
      v := round(least(9, greatest(2, 2 + r.amt / nullif(total, 0) * 20)), 1);
      res := res || intelligence.fw_s('item', r.c, 'Customer: ' || round(r.amt / nullif(total, 0) * 100) || '% of sales.', 'Invoices', 6, v);
    end loop;
    select sum(coalesce(base_amount, amount)) into total from accounting.bills where tenant_id = p_tenant and status <> 'void' and bill_date > current_date - 365;
    for r in select vd.name, sum(coalesce(b.base_amount, b.amount)) amt from accounting.bills b join accounting.vendors vd on vd.id = b.vendor_id
             where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date > current_date - 365 group by vd.name order by 2 desc limit 3 loop
      v := round(least(9, greatest(2, 2 + r.amt / nullif(total, 0) * 10)), 1);
      res := res || intelligence.fw_s('item', r.name, 'Supplier: ' || round(r.amt / nullif(total, 0) * 100) || '% of purchases.', 'Bills', 4, v);
    end loop;
    for r in select intelligence.member_name(user_id) who, role from public.tenant_members where tenant_id = p_tenant order by created_at limit 5 loop
      res := res || intelligence.fw_s('item', coalesce(r.who, 'Team member'), 'Team: ' || r.role || '.', 'Team', 8, case r.role when 'owner' then 9 when 'admin' then 7 when 'accountant' then 5 else 3 end);
    end loop;

  elsif p_key = 'kotter' then
    if coalesce(current_setting('getly.in_review', true), '') = '1' then return res; end if;
    begin
      perform set_config('getly.in_review', '1', true);
      j := analytics.toolkit_report(p_tenant);
      perform set_config('getly.in_review', '', true);
      if j->>'governing_thought' is not null then res := res || intelligence.fw_s('urgency', j->>'governing_thought', 'From the Strategic Review: say this out loud to the team.', 'Strategic Review'); end if;
    exception when others then perform set_config('getly.in_review', '', true); end;

  elsif p_key = 'risk_heatmap' then
    if runway is not null and runway < 6 then res := res || intelligence.fw_s('item', 'Running out of cash', 'Cash covers ' || round(runway, 1) || ' months.', 'Measures', case when runway < 3 then 5 else 3 end, 5); end if;
    if topshare >= 25 then res := res || intelligence.fw_s('item', 'Losing the biggest customer', 'One customer is ' || topshare || '% of sales.', 'Invoices', 2, case when topshare >= 40 then 5 else 4 end); end if;
    if overdue > 20 then res := res || intelligence.fw_s('item', 'Overdue invoices go bad', overdue || '% of receivables are overdue.', 'Measures', 3, 3); end if;
    if margin < 0 then res := res || intelligence.fw_s('item', 'Losses continue', 'Net margin ' || margin || '%.', 'Measures', 4, 4); end if;
    select max(s.amt) / nullif(sum(s.amt), 0) into v from (select sum(coalesce(base_amount, amount)) amt from accounting.bills where tenant_id = p_tenant and status <> 'void' and bill_date > current_date - 365 group by vendor_id) s;
    if v >= 0.5 then res := res || intelligence.fw_s('item', 'Main supplier fails or raises prices', 'One supplier is ' || round(v * 100) || '% of purchases.', 'Bills', 2, 4); end if;
    if (select count(*) from public.tenant_members where tenant_id = p_tenant and role in ('owner','admin')) <= 1 then
      res := res || intelligence.fw_s('item', 'Key person unavailable', 'Only one owner/admin login.', 'Team', 2, 3);
    end if;
  end if;
  return res;
end $$;
revoke all on function intelligence.fw_suggest_new(uuid,text) from public, anon, authenticated;

-- wire the new rules in beside the DMADV ones
create or replace function intelligence.fw_suggest_more(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare res jsonb := '[]'::jsonb; oneoff numeric; total numeric;
begin
  if p_key = 'dmadv' then
    select sum(coalesce(recent,0) + coalesce(prior,0)) filter (where line = 'One-off sales'), sum(coalesce(recent,0) + coalesce(prior,0))
      into oneoff, total from intelligence.fw_lines(p_tenant);
    if coalesce(total, 0) > 0 and oneoff / total > 0.4 then
      res := jsonb_build_array(
        intelligence.fw_s('d', 'Design a repeatable offer from your one-off jobs', 'One-off jobs are ' || round(oneoff / total * 100) || '% of sales. A fixed-price offer is easier to sell, price and plan.', 'Invoice lines'),
        intelligence.fw_s('m', 'Baseline: ' || round(oneoff / total * 100) || '% of sales are one-off', 'Track the share of sales from repeat products every month.', 'Invoice lines'),
        intelligence.fw_s('a', 'List what the one-off customers actually bought', 'Group last year''s one-off jobs by what was delivered; find the three that come up most.', 'Drafted'),
        intelligence.fw_s('de', 'Package the top three as stock items with fixed prices', 'Add them as products so every sale is tracked by product.', 'Drafted'),
        intelligence.fw_s('v', 'Verify: repeat products above 60% of sales in six months', 'Review monthly; drop any offer nobody buys twice.', 'Drafted'));
    end if;
    return res;
  end if;
  return intelligence.fw_suggest_new(p_tenant, p_key);
end $$;
revoke all on function intelligence.fw_suggest_more(uuid,text) from public, anon, authenticated;

-- the report counts however many frameworks the catalog holds; the role test checks all of them
do $$
declare d text := pg_get_functiondef('analytics.toolkit_report(uuid)'::regprocedure);
begin
  d := replace(d, $q$'frameworks_total', 24,$q$, $q$'frameworks_total', (select count(*) from intelligence.framework_catalog),$q$);
  execute d;
  d := pg_get_functiondef('sysadmin.role_tests_toolkit(uuid,uuid,uuid,uuid,integer,text)'::regprocedure);
  d := replace(d, $q$jsonb_array_length(j->'frameworks') = 24$q$, $q$jsonb_array_length(j->'frameworks') = (select count(*) from intelligence.framework_catalog)$q$);
  d := replace(d, 'owner does not see all 24 frameworks', 'owner does not see every framework');
  execute d;
end $$;
revoke all on function analytics.toolkit_report(uuid) from public, anon;
grant execute on function analytics.toolkit_report(uuid) to authenticated;
revoke all on function sysadmin.role_tests_toolkit(uuid,uuid,uuid,uuid,integer,text) from public, anon, authenticated;

notify pgrst, 'reload schema';
