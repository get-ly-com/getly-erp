-- 977m: Strategic Review and toolkit, round 6
--  1. New money moves from the 977k frameworks: cut stock days (cash conversion cycle), win back at-risk customers
--     (RFM), follow up first orders (repeat rate / lifetime value), review discretionary costs (zero-based budget,
--     excluding the three biggest costs already covered). Two scorecard lines: sales against break-even, cash cycle.
--  2. BCG and nine-box carry gross margin per line where profit pools knows the stock cost; the nine-box strength
--     moves with margin against the company's typical margin. Lines without a stock cost say so.
--  3. SCQA's answer and the Pyramid's top line are drafted from the Strategic Review's governing thought.
--     Blue Ocean, Value Proposition Canvas, Kano and STAR get starter prompts (questions to answer, not answers).
--  4. Review cache: analytics.toolkit_report_cached returns the review built in the last 12 hours, or builds and keeps
--     a new one; any board change clears it. The page shows when it was built and can rebuild on demand.

-- ---------------------------------------------------------------- 1. more money moves
create or replace function intelligence.review_new_recs(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  res jsonb := '[]'::jsonb; base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  rev12 numeric; var12 numeric; stock numeric; days numeric; r record; v numeric; v2 numeric; n int; cust12 int; inv12 int; rep numeric; margin numeric := 0.3;
  varpat text := 'cost of|cogs|material|purchase|stock|inventory|commission|freight|shipping|deliver|courier|packag|merchant|card fee|subcontract';
begin
  select coalesce(sum(l.credit - l.debit) filter (where a.type = 'revenue'), 0), coalesce(sum(l.debit - l.credit) filter (where a.type = 'expense' and a.name ~* varpat), 0)
    into rev12, var12
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and je.entry_date > current_date - 365;
  if rev12 > 0 then margin := greatest((rev12 - var12) / rev12, 0.05); end if;

  -- stock days down to 60
  select sum(coalesce(stock_value, quantity * avg_cost, 0)) into stock from inventory.items where tenant_id = p_tenant;
  if coalesce(stock, 0) > 0 and var12 > 0 then
    days := stock / (var12 / 365);
    if days > 90 then
      res := res || jsonb_build_object('key', 'stock_days', 'title', 'Bring stock down from ' || round(days) || ' to 60 days',
        'why', 'Stock worth ' || intelligence.fmt(stock) || ' ' || base || ' covers ' || round(days) || ' days of sales at cost. Holding 60 days frees the rest.',
        'profit', 0, 'cash', round(stock - 60 * var12 / 365, 0), 'effort', 2, 'weeks', 12, 'confidence', 'medium', 'horizon', 'h1', 'owner', 'Owner',
        'steps', jsonb_build_array('Stop reordering C items (see ABC/XYZ)', 'Sell slow stock at a small discount or return it to suppliers', 'Set reorder levels from real monthly sales'),
        'kpi', 'Days stock sits', 'target', '60 days', 'frameworks', jsonb_build_array('Cash conversion cycle','ABC/XYZ stock analysis','Lean: 8 wastes'),
        'assumption', 'Cash freed = stock value − 60 days of cost of sales (includes the slow stock in the Cash and profit diagnostic, so the two overlap).', 'link', '/dashboard/analytics/framework-report?f=ccc', 'source', 'Cash conversion cycle');
    end if;
  end if;

  -- at-risk customers (bought twice or more, not in 90-180 days)
  select count(*), coalesce(sum(amt), 0) into n, v from (
    select sum(coalesce(base_amount, amount)) amt, count(*) f, current_date - max(coalesce(invoice_date, created_at::date)) rec
    from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
    group by coalesce(customer_id::text, customer_name)) c where (rec between 91 and 180 and f >= 2) or (rec > 90 and amt > 0 and f = 1 and rec <= 180);
  if n > 0 and v > 0 then
    res := res || jsonb_build_object('key', 'win_back', 'title', 'Win back ' || n || ' customer' || case when n = 1 then '' else 's' end || ' who stopped buying',
      'why', 'They bought ' || intelligence.fmt(v) || ' ' || base || ' in the last year but nothing in the last 3 months. A call now usually wins some back.',
      'profit', round(v * 0.3 * margin, 0), 'cash', 0, 'effort', 1, 'weeks', 4, 'confidence', 'medium', 'horizon', 'h1', 'owner', 'Owner',
      'steps', jsonb_build_array('Call each one this week and ask what changed', 'Offer a reason to come back, not just a discount', 'Note why they left on the customer record'),
      'kpi', 'At-risk customers', 'target', 'Half won back', 'frameworks', jsonb_build_array('RFM customer segments','Customer journey map'),
      'assumption', 'Winning back 30% of their past sales at your gross margin.', 'link', '/dashboard/analytics/framework-report?f=rfm', 'source', 'RFM customer segments');
  end if;

  -- repeat rate up to 40%
  select count(*), sum(k), count(*) filter (where k > 1)::numeric / nullif(count(*), 0) into cust12, inv12, rep from (
    select count(*) k from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365
    group by coalesce(customer_id::text, customer_name)) z;
  if cust12 >= 5 and rep < 0.4 and inv12 > 0 then
    v := (0.4 - rep) * cust12 * (rev12 / inv12) * margin;
    res := res || jsonb_build_object('key', 'repeat', 'title', 'Turn more first orders into repeat customers',
      'why', 'Only ' || round(rep * 100) || '% of customers bought more than once. Each repeat order is worth about ' || intelligence.fmt(rev12 / inv12) || ' ' || base || '.',
      'profit', round(v, 0), 'cash', 0, 'effort', 1, 'weeks', 8, 'confidence', 'medium', 'horizon', 'h1', 'owner', 'Owner',
      'steps', jsonb_build_array('Follow up every first order within two weeks', 'Offer the obvious next purchase', 'Ask for a review or referral when they are happy'),
      'kpi', 'Customers who buy again', 'target', '40%', 'frameworks', jsonb_build_array('Customer lifetime value','Customer journey map','RFM customer segments'),
      'assumption', 'Repeat rate rises to 40%, each extra repeat customer places one more average order at your gross margin.', 'link', '/dashboard/analytics/framework-report?f=clv', 'source', 'Customer lifetime value');
  end if;

  -- discretionary and avoidable costs outside the three biggest
  select coalesce(sum(case when x.cut then x.amt else x.amt * 0.2 end), 0), coalesce(string_agg(x.name, ', '), '') into v, base
  from (select a.name, sum(l.debit - l.credit) amt, a.name ~* 'penalt|late fee|fine|interest|bank charge|overdraft|write.?off|bad debt' cut,
               row_number() over (order by sum(l.debit - l.credit) desc) rn
        from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
        where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 365
        group by a.name having sum(l.debit - l.credit) > 0) x
  where x.rn > 3 and (x.cut or x.name ~* 'subscription|software|travel|entertain|meal|consult|advert|marketing|membership|donation|gift|training|phone|mobile');
  if v >= 1 then
    res := res || jsonb_build_object('key', 'zbb', 'title', 'Question every discretionary cost',
      'why', 'Costs to justify or cut: ' || base || '.', 'profit', round(v, 0), 'cash', 0, 'effort', 1, 'weeks', 4, 'confidence', 'medium', 'horizon', 'h1', 'owner', 'Accountant',
      'steps', jsonb_build_array('For each, ask: would we pay for this if we started today?', 'Cancel what nobody can defend', 'Stop all fees, penalties and interest that can be avoided'),
      'kpi', 'Discretionary costs', 'target', '−20%', 'frameworks', jsonb_build_array('Zero-based budget','Lean: 8 wastes'),
      'assumption', '20% off discretionary costs and all avoidable fees; the three biggest costs are counted in their own move.', 'link', '/dashboard/analytics/framework-report?f=zbb', 'source', 'Zero-based budget');
  end if;
  return res;
end $$;
revoke all on function intelligence.review_new_recs(uuid) from public, anon, authenticated;

-- scorecard lines: break-even and cash cycle
create or replace function intelligence.review_extra_kpis(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare res jsonb := '[]'::jsonb; s jsonb; be numeric; now_ numeric; cyc numeric;
begin
  s := intelligence.fw_suggest_new(p_tenant, 'break_even');
  select (e->>'score')::numeric into be from jsonb_array_elements(s) e where e->>'title' like 'Break-even sales:%';
  select (e->>'score')::numeric into now_ from jsonb_array_elements(s) e where e->>'title' like 'Sales now:%';
  if be is not null and now_ is not null and be > 0 then
    res := res || jsonb_build_object('view', 'Financial', 'name', 'Sales as % of break-even', 'value', round(now_ / be * 100, 1), 'unit', '%', 'line', 100,
      'status', case when now_ >= be then 'good' else 'act' end);
  end if;
  s := intelligence.fw_suggest_new(p_tenant, 'ccc');
  select (e->>'score')::numeric into cyc from jsonb_array_elements(s) e where e->>'section' = 'cycle';
  if cyc is not null then
    res := res || jsonb_build_object('view', 'Process', 'name', 'Cash conversion cycle', 'value', cyc, 'unit', 'days', 'line', 60,
      'status', case when cyc <= 60 then 'good' else 'act' end);
  end if;
  return res;
end $$;
revoke all on function intelligence.review_extra_kpis(uuid) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('analytics.toolkit_report(uuid)'::regprocedure);
begin
  if position('review_new_recs' in d) = 0 then
    d := replace(d, $q$  inits := inits || intelligence.review_extra_recs(p_tenant);$q$,
                    $q$  inits := inits || intelligence.review_extra_recs(p_tenant) || intelligence.review_new_recs(p_tenant);$q$);
    d := replace(d, $q$  assume := jsonb_build_array($q$, $q$  kpis := kpis || intelligence.review_extra_kpis(p_tenant);
  assume := jsonb_build_array($q$);
    if position('review_new_recs' in d) = 0 or position('review_extra_kpis' in d) = 0 then raise exception 'report patch did not apply'; end if;
    execute d;
  end if;
end $$;
revoke all on function analytics.toolkit_report(uuid) from public, anon;
grant execute on function analytics.toolkit_report(uuid) to authenticated;

-- ---------------------------------------------------------------- 2. margin per line in BCG and nine-box
create or replace function intelligence.framework_suggest_lines(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  res jsonb := '[]'::jsonb; r record; top numeric; v numeric; v2 numeric; isnew boolean; total numeric;
  pools jsonb := '{}'::jsonb; typical numeric; mg numeric; j jsonb;
begin
  -- gross margin per product from profit pools, where a stock cost is known (keyed by lower-case name)
  begin
    j := analytics.ceo_profit_pools(p_tenant);
    typical := (j->>'typical_margin_pct')::numeric;
    select coalesce(jsonb_object_agg(lower(p->>'name'), (p->>'margin_pct')::numeric), '{}'::jsonb) into pools
      from jsonb_array_elements(coalesce(j->'products', '[]')) p where p->>'margin_pct' is not null;
  exception when others then null; end;
  select max(coalesce(l.recent,0) + coalesce(l.prior,0)) into top from intelligence.fw_lines(p_tenant) l where l.line <> 'One-off sales';
  for r in select * from intelligence.fw_lines(p_tenant) loop
    total := coalesce(r.recent,0) + coalesce(r.prior,0);
    isnew := coalesce(r.prior, 0) = 0;
    mg := (pools->>lower(r.line))::numeric;
    if p_key = 'bcg' then
      v := round(least(total / nullif(top, 0), 2), 2);
      v2 := case when isnew then 10 else round((coalesce(r.recent,0) - r.prior) / r.prior * 100, 1) end;
      res := res || intelligence.fw_s('line', r.line,
        intelligence.fmt(total) || ' ' || base || ' in 12 months, ' || r.customers || ' customer(s), '
        || coalesce('gross margin ' || round(mg, 1) || '%. ', 'margin unknown (no stock cost). ')
        || case when isnew then 'New: no sales in the 6 months before, so growth cannot be measured yet. Placed on the middle line.'
                when v >= 0.5 and v2 >= 10 then 'Star: keep investing.' when v >= 0.5 then 'Cash cow: protect margin, fund others.'
                when v2 >= 10 then 'Question mark: back it or drop it.' else 'Dog: fix, bundle or stop.' end,
        'Invoice lines, last 6 months against the 6 before; margin from profit pools', v, v2, null,
        jsonb_strip_nulls(jsonb_build_object('new', case when isnew then true end, 'margin', mg)));
    else
      v := round(least(9, greatest(1, 1 + 6 * least(total / nullif(top, 0), 1) + least(r.customers, 10) * 0.2
             + case when mg is not null and typical is not null then (mg - typical) / 20 else 0 end)), 1);
      v2 := case when isnew then 5 else round(least(9, greatest(1, 5 + ((coalesce(r.recent,0) - r.prior) / r.prior * 100) / 10)), 1) end;
      res := res || intelligence.fw_s('line', r.line,
        'Strength from your share of sales, number of customers'
        || case when mg is not null then ' and gross margin (' || round(mg, 1) || '% against a typical ' || round(typical, 1) || '%)' else ' (margin unknown: no stock cost)' end
        || '; attractiveness from sales growth'
        || case when isnew then ' (new line, set to the middle until there is a year to compare)' else '' end
        || '. Adjust both with what you know of the market.',
        'Invoice lines, last 12 months; margin from profit pools', v, v2, null,
        jsonb_strip_nulls(jsonb_build_object('new', case when isnew then true end, 'margin', mg)));
    end if;
  end loop;
  return res;
end $$;
revoke all on function intelligence.framework_suggest_lines(uuid,text) from public, anon, authenticated;

-- the old nine-box note text still marks rule-made items (refresh recognises both wordings)
create or replace function intelligence.fw_is_auto(p_key text, p_note text, p_extra jsonb)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce((p_extra->>'auto')::boolean, false)
      or (p_key = 'bcg' and coalesce(p_note, '') ~ ' in 12 months, [0-9]+ customer\(s\)[.,] ')
      or (p_key = 'ge_nine_box' and coalesce(p_note, '') like 'Strength from your share of sales%') $$;
revoke all on function intelligence.fw_is_auto(text,text,jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------- 3. answers from the review; prompts for empty boards
create or replace function intelligence.fw_suggestions(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare res jsonb; g text; r jsonb;
begin
  res := (case when p_key in ('bcg','ge_nine_box') then intelligence.framework_suggest_lines(p_tenant, p_key)
               else intelligence.framework_suggest(p_tenant, p_key) end) || intelligence.fw_suggest_more(p_tenant, p_key);
  if p_key in ('scqa','pyramid') and coalesce(current_setting('getly.in_review', true), '') <> '1' then
    begin
      perform set_config('getly.in_review', '1', true);
      r := analytics.toolkit_report(p_tenant);
      perform set_config('getly.in_review', '', true);
      g := r->>'governing_thought';
    exception when others then perform set_config('getly.in_review', '', true); end;
    if g is not null then
      if p_key = 'scqa' then
        res := res || intelligence.fw_s('a', g, 'The Strategic Review''s answer. Edit it into your own words.', 'Strategic Review');
      else
        res := (select jsonb_agg(case when e->>'title' = 'Our recommendation' then e || jsonb_build_object('note', g, 'basis', 'Strategic Review') else e end)
                from jsonb_array_elements(res) e);
      end if;
    end if;
  end if;
  return coalesce(res, '[]'::jsonb);
end $$;
revoke all on function intelligence.fw_suggestions(uuid,text) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('intelligence.fw_suggest_new(uuid,text)'::regprocedure);
begin
  if position('Prompt: ask your customers' in d) = 0 then
    d := replace(d, $q$  elsif p_key = 'risk_heatmap' then$q$,
    $q$  elsif p_key = 'vpc' then
    for r in select line from intelligence.fw_lines(p_tenant) where line <> 'One-off sales' limit 3 loop
      res := res || intelligence.fw_s('jobs', 'What job does "' || r.line || '" do for the customer?', 'Prompt: ask your customers, then replace this with their words.', 'Prompt');
    end loop;
    res := res || intelligence.fw_s('pains', 'What annoys customers before, during or after buying?', 'Prompt: ask your customers. Late delivery, unclear prices and slow replies are common answers.', 'Prompt');

  elsif p_key = 'kano' then
    for r in select line from intelligence.fw_lines(p_tenant) where line <> 'One-off sales' limit 3 loop
      res := res || intelligence.fw_s('must', 'Would customers walk away if "' || r.line || '" were missing or late?', 'Prompt: ask your customers. If yes, it is a must-be; if they would only like it, move it.', 'Prompt');
    end loop;

  elsif p_key = 'star' then
    res := res || intelligence.fw_s('s', 'Pick a recent win or a problem you solved', 'Prompt: write what the situation was, then fill task, action and result.', 'Prompt');

  elsif p_key = 'risk_heatmap' then$q$);
    d := replace(d, $q$  elsif p_key = 'blue_ocean' then
    for r in select name, strengths, weaknesses from intelligence.competitors where tenant_id = p_tenant limit 6 loop$q$,
    $q$  elsif p_key = 'blue_ocean' then
    res := res || intelligence.fw_s('create', 'What would customers pay for that nobody offers?', 'Prompt: ask your three best customers what they wish someone would do for them.', 'Prompt');
    if (select sum(coalesce(recent,0) + coalesce(prior,0)) filter (where line = 'One-off sales') / nullif(sum(coalesce(recent,0) + coalesce(prior,0)), 0) from intelligence.fw_lines(p_tenant)) > 0.4 then
      res := res || intelligence.fw_s('create', 'A fixed-price package of your most common one-off job', 'Most of your sales are one-off jobs; a clear package is easy to buy and hard to compare.', 'Invoice lines');
    end if;
    for r in select name, strengths, weaknesses from intelligence.competitors where tenant_id = p_tenant limit 6 loop$q$);
    if position('Prompt: ask your customers' in d) = 0 or position('What would customers pay for that nobody offers' in d) = 0 then raise exception 'prompt patch did not apply'; end if;
    execute d;
  end if;
end $$;
revoke all on function intelligence.fw_suggest_new(uuid,text) from public, anon, authenticated;

-- ---------------------------------------------------------------- 4. review cache
create table if not exists intelligence.review_cache (
  tenant_id uuid primary key,
  built_at timestamptz not null default now(),
  report jsonb not null);
alter table intelligence.review_cache enable row level security;

create or replace function analytics.toolkit_report_cached(p_tenant uuid, p_refresh boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare c intelligence.review_cache; r jsonb;
begin
  if intelligence.fw_access(p_tenant) <> 'full' then
    raise exception 'The board report uses the company''s books; only the owner, admins and accountants can open it' using errcode = '42501';
  end if;
  select * into c from intelligence.review_cache where tenant_id = p_tenant;
  if not p_refresh and c.tenant_id is not null and c.built_at > now() - interval '12 hours' then
    return c.report || jsonb_build_object('built_at', c.built_at, 'cached', true);
  end if;
  r := analytics.toolkit_report(p_tenant);
  insert into intelligence.review_cache (tenant_id, built_at, report) values (p_tenant, now(), r)
    on conflict (tenant_id) do update set built_at = excluded.built_at, report = excluded.report;
  return r || jsonb_build_object('built_at', now(), 'cached', false);
end $$;
revoke all on function analytics.toolkit_report_cached(uuid,boolean) from public, anon;
grant execute on function analytics.toolkit_report_cached(uuid,boolean) to authenticated;

-- any board change makes the cached review out of date
create or replace function intelligence.review_cache_clear()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from intelligence.review_cache where tenant_id = coalesce(new.tenant_id, old.tenant_id);
  return null;
end $$;
revoke all on function intelligence.review_cache_clear() from public, anon, authenticated;
drop trigger if exists review_cache_clear on intelligence.framework_items;
create trigger review_cache_clear after insert or update or delete on intelligence.framework_items
  for each row execute function intelligence.review_cache_clear();

notify pgrst, 'reload schema';
