-- 977j: Strategic Review, round 3
--  1. "Add to plan": analytics.ceo_plan_add (migration 1113) accepts report 'strategic_review' and links under /dashboard
--     as well as the old /saas paths.
--  2. More sources: the review also ranks the findings of the other consulting reports (Cash and profit diagnostic,
--     Cost cut, Pricing, Staff, Growth), skipping the ones it already covers itself (late customers, concentration).
--     Each keeps its own report key, so adding it to the plan from either page updates the same plan item.
--  3. Product lines: an invoice line with no product link but a description equal to a stock item's name is grouped
--     with that product (read-only; invoices are not changed).
--  4. DMADV is drafted from the books when most sales are one-off jobs (design a repeatable offer).
--  5. Saved reviews: intelligence.review_snapshots keeps up to 36 per company; save, list and open an old one.

-- ---------------------------------------------------------------- 1. plan accepts the review
do $$
declare d text := pg_get_functiondef('analytics.ceo_plan_add(uuid,jsonb)'::regprocedure);
begin
  if position('strategic_review' in d) = 0 then
    d := replace(d, $q$rep not in ('diagnostic', 'customer_profit', 'cost_cut', 'pricing', 'staff', 'growth')$q$,
                    $q$rep not in ('diagnostic', 'customer_profit', 'cost_cut', 'pricing', 'staff', 'growth', 'strategic_review')$q$);
    d := replace(d, $q$v_link !~ '^/saas/[A-Za-z0-9/_?=&-]{0,200}$'$q$, $q$v_link !~ '^/(saas|dashboard)/[A-Za-z0-9/_?=&-]{0,200}$'$q$);
    if position('strategic_review' in d) = 0 or position('(saas|dashboard)' in d) = 0 then raise exception 'ceo_plan_add patch did not apply'; end if;
    execute d;
  end if;
end $$;

-- ---------------------------------------------------------------- 3. product lines match stock item names
create or replace function intelligence.fw_lines(p_tenant uuid)
returns table(line text, recent numeric, prior numeric, customers int)
language sql stable security definer set search_path = '' as $$
  with li as (
    select i.id inv, i.customer_name,
           nullif(btrim(x->>'description'), '') descr,
           case when x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (x->>'item_id')::uuid end item_id,
           coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0)
             * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), 1) amt,
           coalesce(i.invoice_date, i.created_at::date) d
    from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
    where i.tenant_id = p_tenant and i.status in ('sent','partial','paid')
      and coalesce(i.invoice_date, i.created_at::date) > current_date - 365),
  named as (
    select li.*, left(coalesce(it.name, li.descr, 'Other'), 120) k, it.id is not null is_item
    from li left join lateral (
      select x.id, x.name from inventory.items x
      where x.tenant_id = p_tenant and (x.id = li.item_id or (li.item_id is null and li.descr is not null and lower(btrim(x.name)) = lower(li.descr)))
      order by (x.id = li.item_id) desc limit 1) it on true),
  keys as (select k, bool_or(is_item) any_item, count(distinct inv) invoices from named group by k),
  grp as (
    select n.*, case when ky.any_item or ky.invoices >= 2 then n.k else 'One-off sales' end line
    from named n join keys ky on ky.k = n.k)
  select line, round(sum(amt) filter (where d > current_date - 182), 2), round(sum(amt) filter (where d <= current_date - 182), 2),
         count(distinct customer_name)::int
  from grp group by line having sum(amt) > 0 order by sum(amt) desc limit 10 $$;
revoke all on function intelligence.fw_lines(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- 4. more suggestions (DMADV)
create or replace function intelligence.fw_suggest_more(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare res jsonb := '[]'::jsonb; oneoff numeric; total numeric; n int;
begin
  if p_key = 'dmadv' then
    select sum(coalesce(recent,0) + coalesce(prior,0)) filter (where line = 'One-off sales'), sum(coalesce(recent,0) + coalesce(prior,0))
      into oneoff, total from intelligence.fw_lines(p_tenant);
    if coalesce(total, 0) > 0 and oneoff / total > 0.4 then
      select count(distinct customer_name) into n from accounting.invoices
       where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;
      res := jsonb_build_array(
        intelligence.fw_s('d', 'Design a repeatable offer from your one-off jobs', 'One-off jobs are ' || round(oneoff / total * 100) || '% of sales. A fixed-price offer is easier to sell, price and plan.', 'Invoice lines'),
        intelligence.fw_s('m', 'Baseline: ' || round(oneoff / total * 100) || '% of sales are one-off', 'Track the share of sales from repeat products every month.', 'Invoice lines'),
        intelligence.fw_s('a', 'List what the one-off customers actually bought', 'Group last year''s one-off jobs by what was delivered; find the three that come up most.', 'Drafted'),
        intelligence.fw_s('de', 'Package the top three as stock items with fixed prices', 'Add them as products so every sale is tracked by product.', 'Drafted'),
        intelligence.fw_s('v', 'Verify: repeat products above 60% of sales in six months', 'Review monthly; drop any offer nobody buys twice.', 'Drafted'));
    end if;
  end if;
  return res;
end $$;
revoke all on function intelligence.fw_suggest_more(uuid,text) from public, anon, authenticated;

create or replace function intelligence.fw_suggestions(p_tenant uuid, p_key text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select (case when p_key in ('bcg','ge_nine_box') then intelligence.framework_suggest_lines(p_tenant, p_key)
               else intelligence.framework_suggest(p_tenant, p_key) end) || intelligence.fw_suggest_more(p_tenant, p_key) $$;
revoke all on function intelligence.fw_suggestions(uuid,text) from public, anon, authenticated;

-- ---------------------------------------------------------------- 2. findings from the other consulting reports
create or replace function intelligence.review_extra_recs(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare res jsonb := '[]'::jsonb; j jsonb; f jsonb; margin numeric := 10;
  rec_of jsonb;
begin
  -- Cash and profit diagnostic: stock, early payments, credit notes (late customers and concentration are already covered)
  begin
    j := analytics.cash_diagnostic(p_tenant);
    for f in select x from jsonb_array_elements(coalesce(j->'findings', '[]')) x
             where x->>'key' in ('slow_stock','early_bills','profit_leak') and coalesce((x->>'money')::numeric, 0) > 0 loop
      res := res || jsonb_build_object('key', 'cd_' || (f->>'key'), 'report', 'diagnostic', 'fkey', f->>'key', 'title', f->>'title', 'why', f->>'detail',
        'profit', case when f->>'kind' = 'profit' then round((f->>'money')::numeric, 0) else 0 end,
        'cash', case when f->>'kind' = 'cash' then round((f->>'money')::numeric, 0) else 0 end,
        'effort', 1, 'weeks', 6, 'confidence', 'high', 'horizon', 'h1', 'owner', 'Accountant',
        'steps', coalesce((select jsonb_agg(s) from (select s from jsonb_array_elements(coalesce(f->'actions', '[]')) s limit 3) z), '[]'::jsonb),
        'kpi', f->>'title', 'target', 'Down to zero', 'frameworks', jsonb_build_array('Value chain','Root cause analysis'),
        'assumption', 'Worked out record by record in the Cash and profit diagnostic.', 'link', '/dashboard/analytics/diagnostic', 'source', 'Cash and profit diagnostic');
    end loop;
  exception when others then null; end;
  -- Cost cut and Pricing: every finding with money on it
  begin
    j := analytics.cost_cut_plan(p_tenant);
    for f in select x from jsonb_array_elements(coalesce(j->'findings', '[]')) x where coalesce((x->>'money')::numeric, 0) > 0 loop
      res := res || jsonb_build_object('key', 'cc_' || (f->>'key'), 'report', 'cost_cut', 'fkey', f->>'key', 'title', f->>'title', 'why', f->>'how',
        'profit', round((f->>'money')::numeric, 0), 'cash', 0, 'effort', 1, 'weeks', 6, 'confidence', 'high', 'horizon', 'h1', 'owner', 'Accountant',
        'steps', coalesce((select jsonb_agg(s) from (select s from jsonb_array_elements(coalesce(f->'actions', '[]')) s limit 3) z), '[]'::jsonb),
        'kpi', f->>'title', 'target', 'Down to zero', 'frameworks', jsonb_build_array('Value chain','SIPOC'),
        'assumption', 'Worked out bill by bill in the Cost cut report.', 'link', '/dashboard/analytics/cost-cut', 'source', 'Cost cut');
    end loop;
  exception when others then null; end;
  begin
    j := analytics.pricing_leakage(p_tenant);
    for f in select x from jsonb_array_elements(coalesce(j->'findings', '[]')) x where coalesce((x->>'money')::numeric, 0) >= 1 loop
      res := res || jsonb_build_object('key', 'pr_' || (f->>'key'), 'report', 'pricing', 'fkey', f->>'key', 'title', f->>'title', 'why', f->>'how',
        'profit', round((f->>'money')::numeric, 0), 'cash', 0, 'effort', 1, 'weeks', 6, 'confidence', 'high', 'horizon', 'h1', 'owner', 'Owner',
        'steps', coalesce((select jsonb_agg(s) from (select s from jsonb_array_elements(coalesce(f->'actions', '[]')) s limit 3) z), '[]'::jsonb),
        'kpi', f->>'title', 'target', 'Down to zero', 'frameworks', jsonb_build_array('Porter''s five forces','Decision tree'),
        'assumption', 'Worked out invoice line by line in the Pricing report.', 'link', '/dashboard/analytics/pricing', 'source', 'Pricing');
    end loop;
  exception when others then null; end;
  -- Profit pools: the typical margin, used to size growth
  begin
    j := analytics.ceo_profit_pools(p_tenant);
    margin := greatest(coalesce((j->>'typical_margin_pct')::numeric, 10), 5);
  exception when others then null; end;
  -- Staff: payroll against sales
  begin
    j := analytics.staff_structure(p_tenant);
    if coalesce((j->'totals'->>'payroll_pct_sales')::numeric, 0) > 50 and coalesce((j->'totals'->>'payroll_12m')::numeric, 0) > 0 then
      res := res || jsonb_build_object('key', 'st_payroll', 'report', 'staff', 'fkey', 'payroll_share', 'title', 'Bring payroll back in line with sales',
        'why', 'Payroll is ' || round((j->'totals'->>'payroll_pct_sales')::numeric) || '% of sales (' || intelligence.fmt((j->'totals'->>'payroll_12m')::numeric) || ' against '
          || intelligence.fmt((j->'totals'->>'sales_12m')::numeric) || '). Most small firms run between 20% and 40%.',
        'profit', round((j->'totals'->>'payroll_12m')::numeric * 0.05, 0), 'cash', 0, 'effort', 3, 'weeks', 12, 'confidence', 'low', 'horizon', 'h1', 'owner', 'Owner',
        'steps', jsonb_build_array('Hold hiring until sales per person rises', 'Match rotas and overtime to the busiest hours', 'Give each role a sales or output target'),
        'kpi', 'Payroll as % of sales', 'target', 'Under 40%', 'frameworks', jsonb_build_array('McKinsey 7S','RACI','Balanced scorecard'),
        'assumption', 'About 5% of payroll from overtime, vacancies and rotas, not redundancies.', 'link', '/dashboard/analytics/staff', 'source', 'Staff');
    end if;
  exception when others then null; end;
  -- Growth: the top move from the Growth report, sized at the typical margin
  begin
    j := analytics.growth_plan(p_tenant);
    f := j->'actions'->0;
    if f is not null and coalesce((f->>'money')::numeric, 0) > 0 then
      res := res || jsonb_build_object('key', 'gr_top', 'report', 'growth', 'fkey', 'top_move', 'title', 'Grow sales by repeating what already works',
        'why', f->>'step', 'profit', round((f->>'money')::numeric * margin / 100, 0), 'cash', 0, 'effort', 3, 'weeks', 16, 'confidence', 'low', 'horizon', 'h2', 'owner', 'Owner',
        'steps', jsonb_build_array(f->>'step', 'Give one person the target and a weekly number', 'Review what worked after 30 days'),
        'kpi', 'Sales growth', 'target', 'Up month on month', 'frameworks', jsonb_build_array('Three horizons','BCG growth-share matrix','Issue tree'),
        'assumption', 'Extra sales of ' || intelligence.fmt((f->>'money')::numeric) || ' at a ' || margin || '% margin.', 'link', '/dashboard/analytics/growth', 'source', 'Growth');
    end if;
  exception when others then null; end;
  return res;
end $$;
revoke all on function intelligence.review_extra_recs(uuid) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('analytics.toolkit_report(uuid)'::regprocedure);
begin
  if position('review_extra_recs' in d) = 0 then
    d := replace(d, $q$  select coalesce(jsonb_agg(x.i || jsonb_build_object('rank'$q$,
                    $q$  inits := inits || intelligence.review_extra_recs(p_tenant);
  select coalesce(jsonb_agg(x.i || jsonb_build_object('rank'$q$);
    if position('review_extra_recs' in d) = 0 then raise exception 'report patch did not apply'; end if;
    execute d;
  end if;
end $$;
revoke all on function analytics.toolkit_report(uuid) from public, anon;
grant execute on function analytics.toolkit_report(uuid) to authenticated;

-- ---------------------------------------------------------------- 5. saved reviews
create table if not exists intelligence.review_snapshots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  taken_at timestamptz not null default now(),
  taken_by uuid,
  report jsonb not null);
create index if not exists review_snapshots_tenant on intelligence.review_snapshots(tenant_id, taken_at desc);
alter table intelligence.review_snapshots enable row level security;

create or replace function analytics.strategic_review_save(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb := analytics.toolkit_report(p_tenant); v_id uuid; v_at timestamptz;
begin
  insert into intelligence.review_snapshots (tenant_id, taken_by, report) values (p_tenant, auth.uid(), r) returning id, taken_at into v_id, v_at;
  delete from intelligence.review_snapshots where tenant_id = p_tenant and id in (
    select id from intelligence.review_snapshots where tenant_id = p_tenant order by taken_at desc offset 36);
  return jsonb_build_object('id', v_id, 'taken_at', v_at);
end $$;

create or replace function analytics.strategic_review_history(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if intelligence.fw_access(p_tenant) <> 'full' then raise exception 'Only the owner, admins and accountants can see saved reviews' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'taken_at', s.taken_at, 'by', intelligence.member_name(s.taken_by),
      'headline_numbers', s.report->'headline_numbers', 'governing_thought', s.report->>'governing_thought',
      'recommendations', jsonb_array_length(coalesce(s.report->'recommendations', '[]'))) order by s.taken_at desc)
    from (select * from intelligence.review_snapshots where tenant_id = p_tenant order by taken_at desc limit 36) s), '[]'::jsonb);
end $$;

create or replace function analytics.strategic_review_snapshot(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb;
begin
  if intelligence.fw_access(p_tenant) <> 'full' then raise exception 'Only the owner, admins and accountants can see saved reviews' using errcode = '42501'; end if;
  select report || jsonb_build_object('saved_at', taken_at) into r from intelligence.review_snapshots where id = p_id and tenant_id = p_tenant;
  if r is null then raise exception 'Saved review not found' using errcode = 'P0002'; end if;
  return r;
end $$;

do $$
declare f text;
begin
  foreach f in array array['analytics.strategic_review_save(uuid)', 'analytics.strategic_review_history(uuid)', 'analytics.strategic_review_snapshot(uuid,uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
