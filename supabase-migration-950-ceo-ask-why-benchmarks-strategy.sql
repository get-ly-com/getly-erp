-- 950: closing three CEO-view gaps with rules, no AI
--
-- 1. Benchmarks. Peer comparison still needs 5 real companies (intelligence.peer_stats). Until then every measure
--    shows a published rule-of-thumb line (intelligence.reference_lines, sector rows first) labelled as such, and
--    how many active companies share the industry so far. analytics.ceo_benchmarks gains 'reference' and 'peers'.
-- 2. Root cause. Rules say what moved; people say why. intelligence.why_questions holds a question about one cause,
--    sent to one team member (in-app notification), answered with a reason type and a sentence. The answers sit next to
--    the rule explanation and add up to a 12-month record of business reasons.
--    API: analytics.ceo_why_people, ceo_ask_why, ceo_why_questions, ceo_answer_why, ceo_why_dismiss, my_why_questions.
-- 3. Strategy. Competitors, their prices and market facts are typed in by the owner (no outside data, no AI), then
--    fixed rules compare them with the books: price position, market share, growth against the market, threats,
--    concentration and stale inputs. API: analytics.ceo_strategy, ceo_competitor_save/delete, ceo_market_fact_save/delete.

-- ---------------------------------------------------------------- 1. Benchmarks
create table if not exists intelligence.reference_lines (
  metric text not null, sector text, good numeric not null, act numeric not null, higher_is_better boolean not null,
  basis text not null, unique nulls not distinct (metric, sector));
alter table intelligence.reference_lines enable row level security;

insert into intelligence.reference_lines(metric, sector, good, act, higher_is_better, basis) values
  ('net_margin_pct', null, 10, 0, true, 'Common small-business line: 10% net margin is healthy, below 0% is a loss'),
  ('revenue_growth_pct', null, 5, 0, true, 'Rule of thumb: sales should at least outpace inflation; below 0% is shrinking'),
  ('cash_runway_months', null, 6, 3, true, 'Common cash-cover rule: 3 to 6 months of costs in the bank'),
  ('top_customer_share_pct', null, 20, 40, false, 'Concentration rule of thumb: no single customer above 20% of sales'),
  ('ar_overdue_pct', null, 5, 20, false, 'Common credit-control practice')
on conflict (metric, sector) do nothing;

-- days to get paid and overdue share: reuse the sector lines already kept in explain.thresholds
insert into intelligence.reference_lines(metric, sector, good, act, higher_is_better, basis)
select 'dso_days', t.sector, t.good, t.act, false, initcap(left(t.basis, 1)) || substr(t.basis, 2)
from explain.thresholds t where t.pattern like 'dso|%'
on conflict (metric, sector) do nothing;
insert into intelligence.reference_lines(metric, sector, good, act, higher_is_better, basis)
select 'ar_overdue_pct', t.sector, t.good, t.act, false, initcap(left(t.basis, 1)) || substr(t.basis, 2)
from explain.thresholds t where t.pattern ~ '^(arrears|overdue)' and t.sector is not null
on conflict (metric, sector) do nothing;

create or replace function analytics.ceo_benchmarks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  m jsonb := (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1);
  v_code text := (select code from core.tenant_industry where tenant_id = p_tenant);
  v_sector text := (select i.pack->>'sector' from accounting.industry_packs i where i.code = v_code);
  v_peers jsonb;
begin
  -- active companies (sales in the last 90 days, snapshot this week) by group; never names, only counts
  with latest as (
    select distinct on (s.company_id) s.company_id from intelligence.company_snapshots s
    where s.snapshot_date > current_date - 7 order by s.company_id, s.snapshot_date desc),
  active as (
    select l.company_id, t.code, i.pack->>'sector' sector from latest l
    left join core.tenant_industry t on t.tenant_id = l.company_id
    left join accounting.industry_packs i on i.code = t.code
    where exists (select 1 from accounting.journal_lines jl join accounting.journal_entries je on je.id = jl.entry_id
                  join accounting.accounts a on a.id = jl.account_id
                  where jl.tenant_id = l.company_id and a.type = 'revenue' and je.entry_date > current_date - 90))
  select jsonb_build_object('industry', count(*) filter (where code = v_code), 'sector', count(*) filter (where sector = v_sector),
                            'all', count(*), 'needed', 5)
    into v_peers from active;

  return jsonb_build_object(
    'industry', v_code, 'sector', v_sector, 'peers', v_peers,
    'computed_at', (select max(computed_at) from intelligence.peer_stats),
    'metrics', coalesce((
      select jsonb_agg(jsonb_build_object('metric', k.metric, 'higher_is_better', k.up, 'you', (m->>k.metric)::numeric,
               'group', ps.group_type, 'group_key', ps.group_key, 'n', ps.n,
               'p25', round(ps.p25, 1), 'p50', round(ps.p50, 1), 'p75', round(ps.p75, 1),
               'quartile', case when (m->>k.metric) is null or ps.n is null then null
                                when k.up then case when (m->>k.metric)::numeric >= ps.p75 then 'top' when (m->>k.metric)::numeric >= ps.p50 then 'upper' when (m->>k.metric)::numeric >= ps.p25 then 'lower' else 'bottom' end
                                else case when (m->>k.metric)::numeric <= ps.p25 then 'top' when (m->>k.metric)::numeric <= ps.p50 then 'upper' when (m->>k.metric)::numeric <= ps.p75 then 'lower' else 'bottom' end end,
               'reference', case when rl.metric is null then null else jsonb_build_object(
                  'good', rl.good, 'act', rl.act, 'basis', rl.basis, 'sector', rl.sector,
                  'verdict', case when (m->>k.metric) is null then null
                                  when rl.higher_is_better then case when (m->>k.metric)::numeric >= rl.good then 'good' when (m->>k.metric)::numeric < rl.act then 'act' else 'watch' end
                                  else case when (m->>k.metric)::numeric <= rl.good then 'good' when (m->>k.metric)::numeric >= rl.act then 'act' else 'watch' end end) end)
             order by k.n)
      from (values (1,'net_margin_pct',true),(2,'revenue_growth_pct',true),(3,'cash_runway_months',true),(4,'dso_days',false),
                   (5,'ar_overdue_pct',false),(6,'top_customer_share_pct',false),(7,'revenue_per_employee_annual',true)) k(n, metric, up)
      left join lateral (
        select * from intelligence.peer_stats s
        where s.metric = k.metric and ((s.group_type = 'industry' and s.group_key = v_code) or (s.group_type = 'sector' and s.group_key = v_sector) or s.group_type = 'all')
        order by case s.group_type when 'industry' then 0 when 'sector' then 1 else 2 end limit 1) ps on true
      left join lateral (
        select * from intelligence.reference_lines r where r.metric = k.metric and (r.sector is null or r.sector = v_sector)
        order by r.sector nulls last limit 1) rl on true), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- 2. Ask why
create table if not exists intelligence.why_questions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  metric text not null,
  cause text,
  question text not null check (length(question) between 5 and 1000),
  asked_by uuid not null,
  assigned_to uuid not null,
  status text not null default 'open' check (status in ('open','answered','dismissed')),
  reason_type text check (reason_type in ('lost_customer','new_customer','price_change','volume_change','one_off','timing',
                                          'seasonal','staffing','supplier_cost','data_error','other')),
  answer text check (length(answer) <= 2000),
  answered_by uuid,
  answered_at timestamptz,
  created_at timestamptz not null default now());
create index if not exists why_questions_tenant on intelligence.why_questions(tenant_id, status, created_at desc);
create index if not exists why_questions_assignee on intelligence.why_questions(assigned_to, status);
alter table intelligence.why_questions enable row level security;

create or replace function intelligence.why_reason_label(p text)
returns text language sql immutable set search_path = '' as $$
  select case p when 'lost_customer' then 'Lost or smaller customer' when 'new_customer' then 'New or bigger customer'
    when 'price_change' then 'Price change' when 'volume_change' then 'More or fewer orders' when 'one_off' then 'One-off'
    when 'timing' then 'Timing (booked early or late)' when 'seasonal' then 'Seasonal' when 'staffing' then 'Staffing'
    when 'supplier_cost' then 'Supplier cost' when 'data_error' then 'Data entry error' when 'other' then 'Other' end $$;

create or replace function intelligence.member_name(p_user uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), nullif(u.raw_user_meta_data->>'name', ''), u.email)
  from auth.users u where u.id = p_user $$;

-- People who can be asked: every member of the company
create or replace function analytics.ceo_why_people(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', tm.user_id, 'name', intelligence.member_name(tm.user_id), 'role', tm.role)
                   order by intelligence.member_name(tm.user_id))
                   from public.tenant_members tm where tm.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function analytics.ceo_ask_why(p_tenant uuid, p_metric text, p_assignee uuid, p_question text, p_cause text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_id uuid; v_q text := btrim(coalesce(p_question, ''));
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner and admins can send questions' using errcode = '42501'; end if;
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = p_assignee) then
    raise exception 'That person is not in this company' using errcode = '22023';
  end if;
  if length(v_q) < 5 then raise exception 'Write the question first' using errcode = '22023'; end if;
  insert into intelligence.why_questions(tenant_id, metric, cause, question, asked_by, assigned_to)
  values (p_tenant, left(p_metric, 60), left(nullif(btrim(p_cause), ''), 500), left(v_q, 1000), auth.uid(), p_assignee)
  returning id into v_id;
  if p_assignee <> auth.uid() then
    insert into crm.notifications(tenant_id, user_id, title, body, link, dedupe_key, category, created_at)
    values (p_tenant, p_assignee, coalesce(intelligence.member_name(auth.uid()), 'The owner') || ' asked you why a number moved',
            left(v_q, 300), '/saas/analytics/why', 'why:' || v_id, null, now());
  end if;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function intelligence.why_row(q intelligence.why_questions)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', q.id, 'metric', q.metric, 'cause', q.cause, 'question', q.question, 'status', q.status,
    'asked_by', intelligence.member_name(q.asked_by), 'assigned_to', intelligence.member_name(q.assigned_to), 'assigned_id', q.assigned_to,
    'reason_type', q.reason_type, 'reason', intelligence.why_reason_label(q.reason_type), 'answer', q.answer,
    'answered_by', intelligence.member_name(q.answered_by), 'answered_at', q.answered_at, 'created_at', q.created_at,
    'mine', q.assigned_to = auth.uid()) $$;

-- CEO view: questions (optionally for one measure) plus the 12-month record of reasons
create or replace function analytics.ceo_why_questions(p_tenant uuid, p_metric text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object(
    'can_ask', v_role in ('owner','admin'),
    'questions', coalesce((select jsonb_agg(intelligence.why_row(q) order by (q.status = 'open') desc, q.created_at desc)
       from (select * from intelligence.why_questions q where q.tenant_id = p_tenant and q.status <> 'dismissed'
               and (p_metric is null or q.metric = p_metric) order by q.created_at desc limit 100) q), '[]'::jsonb),
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('reason_type', reason_type, 'reason', intelligence.why_reason_label(reason_type), 'count', n) order by n desc)
       from (select reason_type, count(*) n from intelligence.why_questions
             where tenant_id = p_tenant and status = 'answered' and answered_at > now() - interval '12 months'
               and (p_metric is null or metric = p_metric) group by reason_type) r), '[]'::jsonb));
end $$;

-- Anyone in the company: the questions sent to them
create or replace function analytics.my_why_questions(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if access.base_role(p_tenant, (select auth.uid())) is null then raise exception 'Not a member of this company' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(intelligence.why_row(q) order by (q.status = 'open') desc, q.created_at desc)
    from (select * from intelligence.why_questions q where q.tenant_id = p_tenant and q.assigned_to = auth.uid() and q.status <> 'dismissed'
          order by q.created_at desc limit 100) q), '[]'::jsonb);
end $$;

create or replace function analytics.ceo_answer_why(p_tenant uuid, p_id uuid, p_reason_type text, p_answer text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare q intelligence.why_questions; v_role text := access.base_role(p_tenant, (select auth.uid()));
begin
  select * into q from intelligence.why_questions where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Question not found' using errcode = 'P0002'; end if;
  if q.assigned_to <> auth.uid() and coalesce(v_role, '') not in ('owner','admin') then
    raise exception 'Only the person asked, the owner or an admin can answer' using errcode = '42501';
  end if;
  if intelligence.why_reason_label(p_reason_type) is null then raise exception 'Pick a reason' using errcode = '22023'; end if;
  if length(btrim(coalesce(p_answer, ''))) < 3 then raise exception 'Write a short answer' using errcode = '22023'; end if;
  update intelligence.why_questions set status = 'answered', reason_type = p_reason_type, answer = left(btrim(p_answer), 2000),
    answered_by = auth.uid(), answered_at = now() where id = p_id;
  if q.asked_by <> auth.uid() then
    insert into crm.notifications(tenant_id, user_id, title, body, link, dedupe_key, category, created_at)
    values (p_tenant, q.asked_by, coalesce(intelligence.member_name(auth.uid()), 'Someone') || ' answered your question',
            intelligence.why_reason_label(p_reason_type) || ': ' || left(btrim(p_answer), 250), '/saas/analytics/ceo', 'why-answer:' || p_id, null, now());
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function analytics.ceo_why_dismiss(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner and admins can withdraw questions' using errcode = '42501'; end if;
  update intelligence.why_questions set status = 'dismissed' where id = p_id and tenant_id = p_tenant and status = 'open';
  return jsonb_build_object('ok', found);
end $$;

-- ---------------------------------------------------------------- 3. Strategy
create table if not exists intelligence.competitors (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  name text not null check (length(name) between 1 and 200),
  website text check (length(website) <= 300),
  product text check (length(product) <= 200),
  their_price numeric check (their_price >= 0),
  our_price numeric check (our_price >= 0),
  strengths text check (length(strengths) <= 1000),
  weaknesses text check (length(weaknesses) <= 1000),
  threat smallint not null default 3 check (threat between 1 and 5),
  source text check (length(source) <= 300),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now());
create index if not exists competitors_tenant on intelligence.competitors(tenant_id);
alter table intelligence.competitors enable row level security;

create table if not exists intelligence.market_facts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  kind text not null check (kind in ('market_size','market_growth_pct','customers_in_market','note')),
  label text not null check (length(label) between 1 and 200),
  value numeric,
  source text check (length(source) <= 300),
  as_of date not null default current_date,
  updated_by uuid,
  updated_at timestamptz not null default now());
create index if not exists market_facts_tenant on intelligence.market_facts(tenant_id);
alter table intelligence.market_facts enable row level security;

create or replace function analytics.ceo_strategy(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  m jsonb := coalesce((select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1), '{}'::jsonb);
  base text := accounting.base_currency(p_tenant);
  f jsonb := '[]'::jsonb;
  rev12 numeric; mkt numeric; mgrowth numeric; growth numeric := (m->>'revenue_growth_pct')::numeric;
  margin numeric := (m->>'net_margin_pct')::numeric; topshare numeric := (m->>'top_customer_share_pct')::numeric;
  r record; med numeric; diff numeric; n int; v_good numeric;
begin
  -- sales over the last 12 months straight from the ledger
  select coalesce(sum(l.credit - l.debit), 0) into rev12
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and a.type = 'revenue' and je.entry_date > current_date - 365;

  -- price position per product, against the middle competitor price
  for r in select coalesce(nullif(c.product, ''), 'Main offer') product, count(*) n,
                  percentile_cont(0.5) within group (order by c.their_price)::numeric med, max(c.our_price) ours
           from intelligence.competitors c where c.tenant_id = p_tenant and c.their_price > 0
           group by 1 loop
    if r.ours is null or r.ours = 0 then
      f := f || jsonb_build_object('area','Pricing','tone','info','title', r.product || ': add your own price',
        'text', r.n || ' competitor price' || case when r.n = 1 then '' else 's' end || ' recorded (middle ' || intelligence.fmt(r.med) || ' ' || base || '), but not yours, so nothing can be compared.');
      continue;
    end if;
    diff := round((r.ours - r.med) / nullif(r.med, 0) * 100, 1);
    if diff <= -10 and coalesce(margin, 0) < 10 then
      f := f || jsonb_build_object('area','Pricing','tone','good','title', r.product || ': room to raise prices',
        'text', 'You charge ' || intelligence.fmt(r.ours) || ', ' || abs(diff) || '% below the middle competitor price (' || intelligence.fmt(r.med) || ') while your net margin is '
          || coalesce(margin::text || '%', 'unknown') || '. A 5% rise on the same orders adds about ' || intelligence.fmt(rev12 * 0.05) || ' ' || base || ' a year.',
        'value', round(rev12 * 0.05, 2));
    elsif diff <= -10 then
      f := f || jsonb_build_object('area','Pricing','tone','info','title', r.product || ': cheapest in the market',
        'text', 'You are ' || abs(diff) || '% below the middle price with a healthy margin. That is a deliberate choice only if low price is how you win; otherwise test a small rise.');
    elsif diff >= 15 then
      f := f || jsonb_build_object('area','Pricing','tone', case when coalesce(growth, 0) < 0 then 'warn' else 'info' end, 'title', r.product || ': priced above the market',
        'text', 'You charge ' || diff || '% above the middle competitor price.' || case when coalesce(growth, 0) < 0
          then ' Sales are falling (' || growth || '%), so ask customers you lost whether price was the reason.' else ' Sales are holding, so customers see the difference. Keep the reason visible in your sales material.' end);
    else
      f := f || jsonb_build_object('area','Pricing','tone','ok','title', r.product || ': priced in line',
        'text', 'Within about 10% of the middle competitor price (' || intelligence.fmt(r.med) || ' ' || base || ').');
    end if;
  end loop;

  -- strong, cheaper competitors
  for r in select c.name, c.product, c.their_price, c.our_price from intelligence.competitors c
           where c.tenant_id = p_tenant and c.threat >= 4 and c.their_price > 0 and c.our_price > c.their_price
           order by c.threat desc, c.their_price limit 3 loop
    f := f || jsonb_build_object('area','Competition','tone','warn','title', r.name || ' is a serious, cheaper rival',
      'text', 'You rated them a high threat and they charge ' || intelligence.fmt(r.their_price) || ' against your ' || intelligence.fmt(r.our_price)
        || coalesce(' for ' || nullif(r.product, ''), '') || '. Decide whether to match, explain the gap, or move to customers they do not serve.');
  end loop;

  -- market share
  select value into mkt from intelligence.market_facts where tenant_id = p_tenant and kind = 'market_size' and value > 0 order by as_of desc limit 1;
  if mkt is not null and rev12 > 0 then
    f := f || jsonb_build_object('area','Market','tone','info','title', 'You hold about ' || round(rev12 / mkt * 100, 2) || '% of your market',
      'text', 'Your last 12 months of sales (' || intelligence.fmt(rev12) || ' ' || base || ') against the market size you entered (' || intelligence.fmt(mkt) || '). '
        || case when rev12 / mkt < 0.01 then 'Below 1%, growth comes from winning customers, not from the market growing.'
                when rev12 / mkt > 0.2 then 'Above 20%, further growth needs new products or new areas.' else 'Room to grow by taking share.' end);
  end if;

  -- growth against the market
  select value into mgrowth from intelligence.market_facts where tenant_id = p_tenant and kind = 'market_growth_pct' order by as_of desc limit 1;
  if mgrowth is not null and growth is not null then
    f := f || jsonb_build_object('area','Market', 'tone', case when growth < mgrowth then 'warn' else 'good' end,
      'title', case when growth < mgrowth then 'Growing slower than your market' else 'Growing faster than your market' end,
      'text', 'Your sales moved ' || growth || '% against the 30 days before; you entered market growth of ' || mgrowth || '% a year. '
        || 'Monthly sales swing, so read this over three months before acting.');
  end if;

  -- concentration
  if topshare is not null then
    select good into v_good from intelligence.reference_lines where metric = 'top_customer_share_pct' and sector is null;
    if topshare >= 40 then
      f := f || jsonb_build_object('area','Customers','tone','warn','title','One customer is ' || topshare || '% of sales',
        'text','Losing them would cut sales by that much. Any strategy should include winning customers who look like them, so no single customer is above ' || v_good || '%.');
    end if;
  end if;

  -- goals set on Analytics → Goals for this month
  for r in select g.metric, g.target, (m->>g.metric)::numeric actual from analytics.goals g
           where g.tenant_id = p_tenant and g.month = date_trunc('month', current_date)::date and m ? g.metric loop
    f := f || jsonb_build_object('area','Goals', 'tone', case when r.actual >= r.target then 'good' else 'warn' end,
      'title', initcap(replace(replace(r.metric, '_pct', ''), '_', ' ')) || ': ' || r.actual || ' against a goal of ' || r.target,
      'text', case when r.actual >= r.target then 'On track this month.' else 'Behind the goal set for this month.' end);
  end loop;

  -- inputs that need attention
  select count(*) into n from intelligence.competitors where tenant_id = p_tenant and updated_at < now() - interval '180 days';
  if n > 0 then
    f := f || jsonb_build_object('area','Inputs','tone','info','title', n || ' competitor record' || case when n = 1 then ' is' else 's are' end || ' over 6 months old',
      'text','Prices move. Check them again so the comparisons stay fair.');
  end if;
  if not exists (select 1 from intelligence.competitors where tenant_id = p_tenant) then
    f := f || jsonb_build_object('area','Inputs','tone','info','title','Add your main competitors',
      'text','Name 3 to 5 competitors and what they charge for your main offer. Price and threat checks start as soon as one is in.');
  end if;
  if mkt is null then
    f := f || jsonb_build_object('area','Inputs','tone','info','title','Add your market size',
      'text','A yearly figure from a trade body, government statistics or your own count of customers times spend. It turns your sales into a market share.');
  end if;

  return jsonb_build_object(
    'base', base, 'can_edit', v_role in ('owner','admin'), 'sales_12m', round(rev12, 2),
    'competitors', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'website', c.website, 'product', c.product,
        'their_price', c.their_price, 'our_price', c.our_price, 'strengths', c.strengths, 'weaknesses', c.weaknesses, 'threat', c.threat,
        'source', c.source, 'updated_at', c.updated_at) order by c.threat desc, c.name) from intelligence.competitors c where c.tenant_id = p_tenant), '[]'::jsonb),
    'facts', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'label', x.label, 'value', x.value, 'source', x.source, 'as_of', x.as_of)
        order by x.kind, x.as_of desc) from intelligence.market_facts x where x.tenant_id = p_tenant), '[]'::jsonb),
    'findings', f);
end $$;

create or replace function analytics.ceo_competitor_save(p_tenant uuid, p_row jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_id uuid := nullif(p_row->>'id', '')::uuid;
  v_name text := btrim(coalesce(p_row->>'name', ''));
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner and admins can edit strategy inputs' using errcode = '42501'; end if;
  if v_name = '' then raise exception 'Give the competitor a name' using errcode = '22023'; end if;
  if v_id is null then
    insert into intelligence.competitors(tenant_id, name, website, product, their_price, our_price, strengths, weaknesses, threat, source, updated_by)
    values (p_tenant, left(v_name, 200), left(nullif(btrim(p_row->>'website'), ''), 300), left(nullif(btrim(p_row->>'product'), ''), 200),
            nullif(p_row->>'their_price', '')::numeric, nullif(p_row->>'our_price', '')::numeric,
            left(nullif(btrim(p_row->>'strengths'), ''), 1000), left(nullif(btrim(p_row->>'weaknesses'), ''), 1000),
            coalesce(nullif(p_row->>'threat', '')::smallint, 3), left(nullif(btrim(p_row->>'source'), ''), 300), auth.uid())
    returning id into v_id;
  else
    update intelligence.competitors set name = left(v_name, 200), website = left(nullif(btrim(p_row->>'website'), ''), 300),
      product = left(nullif(btrim(p_row->>'product'), ''), 200), their_price = nullif(p_row->>'their_price', '')::numeric,
      our_price = nullif(p_row->>'our_price', '')::numeric, strengths = left(nullif(btrim(p_row->>'strengths'), ''), 1000),
      weaknesses = left(nullif(btrim(p_row->>'weaknesses'), ''), 1000), threat = coalesce(nullif(p_row->>'threat', '')::smallint, 3),
      source = left(nullif(btrim(p_row->>'source'), ''), 300), updated_by = auth.uid(), updated_at = now()
    where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Competitor not found' using errcode = 'P0002'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function analytics.ceo_competitor_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner and admins can edit strategy inputs' using errcode = '42501'; end if;
  delete from intelligence.competitors where id = p_id and tenant_id = p_tenant;
  return jsonb_build_object('ok', found);
end $$;

create or replace function analytics.ceo_market_fact_save(p_tenant uuid, p_row jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_id uuid := nullif(p_row->>'id', '')::uuid;
  v_kind text := coalesce(nullif(p_row->>'kind', ''), 'note'); v_label text := btrim(coalesce(p_row->>'label', ''));
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner and admins can edit strategy inputs' using errcode = '42501'; end if;
  if v_kind not in ('market_size','market_growth_pct','customers_in_market','note') then raise exception 'Unknown kind of fact' using errcode = '22023'; end if;
  if v_label = '' then raise exception 'Describe the fact' using errcode = '22023'; end if;
  if v_kind <> 'note' and nullif(p_row->>'value', '') is null then raise exception 'Enter a number' using errcode = '22023'; end if;
  if v_id is null then
    insert into intelligence.market_facts(tenant_id, kind, label, value, source, as_of, updated_by)
    values (p_tenant, v_kind, left(v_label, 200), nullif(p_row->>'value', '')::numeric, left(nullif(btrim(p_row->>'source'), ''), 300),
            coalesce(nullif(p_row->>'as_of', '')::date, current_date), auth.uid()) returning id into v_id;
  else
    update intelligence.market_facts set kind = v_kind, label = left(v_label, 200), value = nullif(p_row->>'value', '')::numeric,
      source = left(nullif(btrim(p_row->>'source'), ''), 300), as_of = coalesce(nullif(p_row->>'as_of', '')::date, current_date),
      updated_by = auth.uid(), updated_at = now() where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Fact not found' using errcode = 'P0002'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function analytics.ceo_market_fact_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner and admins can edit strategy inputs' using errcode = '42501'; end if;
  delete from intelligence.market_facts where id = p_id and tenant_id = p_tenant;
  return jsonb_build_object('ok', found);
end $$;

-- ---------------------------------------------------------------- grants: callable by signed-in users only
do $$
declare f text;
begin
  foreach f in array array[
    'analytics.ceo_benchmarks(uuid)', 'analytics.ceo_why_people(uuid)', 'analytics.ceo_ask_why(uuid,text,uuid,text,text)',
    'analytics.ceo_why_questions(uuid,text)', 'analytics.my_why_questions(uuid)', 'analytics.ceo_answer_why(uuid,uuid,text,text)',
    'analytics.ceo_why_dismiss(uuid,uuid)', 'analytics.ceo_strategy(uuid)', 'analytics.ceo_competitor_save(uuid,jsonb)',
    'analytics.ceo_competitor_delete(uuid,uuid)', 'analytics.ceo_market_fact_save(uuid,jsonb)', 'analytics.ceo_market_fact_delete(uuid,uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  foreach f in array array['intelligence.why_reason_label(text)', 'intelligence.member_name(uuid)', 'intelligence.why_row(intelligence.why_questions)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
