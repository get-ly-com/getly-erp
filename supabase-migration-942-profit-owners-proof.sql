-- 942: What moved profit, cost coverage, suggested owners, and the since-you-started record (rules only)
--
-- intelligence.margin_bridge(p_tenant): profit, last 90 days against the 90 before, split into exactly three parts
--   that add up: sales volume (change in sales at the old gross margin), margin rate (change in gross margin % on
--   today's sales) and overheads (change in other costs), plus the three cost accounts that grew most.
-- intelligence.cost_coverage(p_tenant): share of 12 months of sales whose cost is known. Below 60% the 90-day plan
--   gets a books action "Record costs so margins cover your sales" (metric cost_coverage_pct, target 80).
-- intelligence.suggest_owner: a member for each unowned action by area (finance -> accountant, then admin, then owner;
--   operations and the rest -> admin, then owner), the one with fewest open actions first. ceo_plan returns
--   suggested_owner / suggested_email; analytics.ceo_plan_assign_suggested assigns them all (owners and admins).
-- analytics.since_start(p_tenant): the company's key numbers when it started on Get-ly against now, plus results
--   from the plan, and a plain summary it can share. Says so when it is too soon to compare.

create or replace function intelligence.margin_bridge(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare rn numeric; rp numeric; cn numeric; cp numeric; on_ numeric; op numeric; gmn numeric; gmp numeric; vol numeric; rate numeric; ovh numeric; d numeric;
  finds text[] := '{}'; tops jsonb; base text := accounting.base_currency(p_tenant);
begin
  with l as (
    select case when je.entry_date > current_date - 90 then 'n' else 'p' end per, a.id acc, a.name, a.type,
           case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end amt,
           (a.type = 'expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%' or a.name ilike '%cogs%')) cogs
      from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
     where l.tenant_id = p_tenant and je.entry_date > current_date - 180 and je.entry_date <= current_date and a.type in ('revenue', 'expense'))
  select coalesce(sum(amt) filter (where per = 'n' and type = 'revenue'), 0), coalesce(sum(amt) filter (where per = 'p' and type = 'revenue'), 0),
         coalesce(sum(amt) filter (where per = 'n' and cogs), 0), coalesce(sum(amt) filter (where per = 'p' and cogs), 0),
         coalesce(sum(amt) filter (where per = 'n' and type = 'expense' and not cogs), 0), coalesce(sum(amt) filter (where per = 'p' and type = 'expense' and not cogs), 0)
    into rn, rp, cn, cp, on_, op from l;
  if rn = 0 and rp = 0 then return jsonb_build_object('ready', false, 'base', base); end if;
  gmn := case when rn <> 0 then (rn - cn) / rn end; gmp := case when rp <> 0 then (rp - cp) / rp else gmn end;
  vol := (rn - rp) * coalesce(gmp, 0);
  rate := (coalesce(gmn, 0) - coalesce(gmp, 0)) * rn;
  ovh := -(on_ - op);
  d := (rn - cn - on_) - (rp - cp - op);

  select jsonb_agg(x order by (x->>'change')::numeric desc) into tops from (
    select jsonb_build_object('account', a.name, 'before', round(coalesce(sum(case when je.entry_date <= current_date - 90 then l.debit - l.credit end), 0), 2),
             'now', round(coalesce(sum(case when je.entry_date > current_date - 90 then l.debit - l.credit end), 0), 2),
             'change', round(coalesce(sum(case when je.entry_date > current_date - 90 then l.debit - l.credit end), 0) - coalesce(sum(case when je.entry_date <= current_date - 90 then l.debit - l.credit end), 0), 2)) x
      from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
     where l.tenant_id = p_tenant and a.type = 'expense' and je.entry_date > current_date - 180 and je.entry_date <= current_date
     group by a.name
    having coalesce(sum(case when je.entry_date > current_date - 90 then l.debit - l.credit end), 0) - coalesce(sum(case when je.entry_date <= current_date - 90 then l.debit - l.credit end), 0) > 0
     order by 1 limit 50) z;
  tops := coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(coalesce(tops, '[]'::jsonb)) e order by (e->>'change')::numeric desc limit 3) q), '[]'::jsonb);

  finds := array_append(finds, 'Profit '||case when d >= 0 then 'rose' else 'fell' end||' by '||intelligence.fmt(abs(d))||' '||base||' against the 90 days before: sales volume '
    ||case when vol >= 0 then '+' else '-' end||intelligence.fmt(abs(vol))||', margin rate '||case when rate >= 0 then '+' else '-' end||intelligence.fmt(abs(rate))
    ||', overheads '||case when ovh >= 0 then '+' else '-' end||intelligence.fmt(abs(ovh))||'.');
  if abs(ovh) >= greatest(abs(vol), abs(rate)) and ovh < 0 then
    finds := array_append(finds, 'Overheads explain most of it: costs outside cost of sales went from '||intelligence.fmt(op)||' to '||intelligence.fmt(on_)||'.');
  elsif abs(vol) >= greatest(abs(ovh), abs(rate)) then
    finds := array_append(finds, 'Sales volume explains most of it: sales went from '||intelligence.fmt(rp)||' to '||intelligence.fmt(rn)||'.');
  elsif rate < 0 then
    finds := array_append(finds, 'The margin rate explains most of it: gross margin went from '||round(gmp * 100, 1)||'% to '||round(gmn * 100, 1)||'%. Check prices and cost of sales.');
  end if;
  if jsonb_array_length(tops) > 0 then
    finds := array_append(finds, 'Biggest cost rise: '||(tops->0->>'account')||', from '||intelligence.fmt((tops->0->>'before')::numeric)||' to '||intelligence.fmt((tops->0->>'now')::numeric)||'.');
  end if;
  if cn = 0 and cp = 0 and rn > 0 then
    finds := array_append(finds, 'No cost of sales is booked, so the margin rate cannot move here; all costs count as overheads.');
  end if;
  return jsonb_build_object('ready', true, 'base', base, 'profit_now', round(rn - cn - on_, 2), 'profit_before', round(rp - cp - op, 2), 'change', round(d, 2),
    'volume', round(vol, 2), 'rate', round(rate, 2), 'overheads', round(ovh, 2), 'sales_now', round(rn, 2), 'sales_before', round(rp, 2),
    'gm_now', round(gmn * 100, 1), 'gm_before', round(gmp * 100, 1), 'top_costs', tops, 'findings', to_jsonb(finds));
end $$;

create or replace function intelligence.cost_coverage(p_tenant uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  with l as (
    select coalesce((li->>'quantity')::numeric, 0) * coalesce((li->>'unit_price')::numeric, 0) rev, coalesce(it.avg_cost, 0) > 0 known
      from accounting.invoices i cross join jsonb_array_elements(coalesce(i.line_items, '[]'::jsonb)) li
      left join inventory.items it on it.tenant_id = p_tenant and it.id = (case when (li->>'item_id') ~ '^[0-9a-f-]{36}$' then (li->>'item_id')::uuid end)
     where i.tenant_id = p_tenant and coalesce(i.status, '') not in ('void', 'draft', 'cancelled') and coalesce(i.invoice_date, i.created_at::date) > current_date - 365
    union all
    select coalesce(ol.net, ol.quantity * ol.unit_price), coalesce(it.avg_cost, 0) > 0
      from commerce.order_lines ol join commerce.orders o on o.id = ol.order_id left join inventory.items it on it.id = ol.item_id
     where o.tenant_id = p_tenant and o.paid_at is not null and o.cancelled_at is null and o.invoice_id is null and o.created_at > now() - interval '365 days')
  select round(sum(rev) filter (where known) / nullif(sum(rev), 0) * 100, 1) from l;
$$;

create or replace function analytics.ceo_margin_bridge(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return intelligence.margin_bridge(p_tenant);
end $$;

-- Cost coverage as a plan action, measured live
do $mig$
declare src text;
begin
  src := pg_get_functiondef('intelligence.build_plan(uuid)'::regprocedure);
  src := replace(src, $a$  declare om jsonb := intelligence.ops_metrics(p_tenant); okey text; ot text; ol text; od int;$a$,
$a$  declare cov numeric := intelligence.cost_coverage(p_tenant);
  begin
    if cov is not null and cov < 60 then
      k := 'books:cost_coverage'; keys := array_append(keys, k);
      insert into intelligence.ceo_plan_items as p (company_id, key, source, title, why, steps, metric, direction, baseline, target, impact, priority, due_on, link)
      values (p_tenant, k, 'books', 'Record costs so margins cover your sales', 'Only '||cov||'% of the last 12 months of sales has a known cost, so margin and pricing advice leaves the rest out.',
              '["Set an average cost on the items you sell most", "For services, add a cost item (hours times rate) to each one", "Open Where you make money again to see the full picture"]'::jsonb,
              'cost_coverage_pct', 'up', cov, 80, null, 40, current_date + 30, '/saas/inventory')
      on conflict (company_id, key) where status in ('open','in_progress') do update set why = excluded.why, updated_at = now();
    end if;
  end;

  declare om jsonb := intelligence.ops_metrics(p_tenant); okey text; ot text; ol text; od int;$a$);
  if position('books:cost_coverage' in src) = 0 then raise exception 'build_plan cost patch did not apply'; end if;
  execute src;

  src := pg_get_functiondef('analytics.ceo_plan(uuid)'::regprocedure);
  src := replace(src, $a$          when p.metric like 'ops:%' then coalesce((om->>substr(p.metric, 5))::numeric, 0)$a$,
                      $a$          when p.metric like 'ops:%' then coalesce((om->>substr(p.metric, 5))::numeric, 0)
          when p.metric = 'cost_coverage_pct' then intelligence.cost_coverage(p_tenant)$a$);
  src := replace(src, $a$'owner_email', (select email from auth.users where id = p.owner),$a$,
                      $a$'owner_email', (select email from auth.users where id = p.owner),
        'suggested_owner', case when p.owner is null and p.status in ('open','in_progress') then intelligence.suggest_owner(p_tenant, p.source, p.metric) end,
        'suggested_email', case when p.owner is null and p.status in ('open','in_progress') then (select email from auth.users where id = intelligence.suggest_owner(p_tenant, p.source, p.metric)) end,$a$);
  if position('cost_coverage_pct' in src) = 0 or position('suggested_owner' in src) = 0 then raise exception 'ceo_plan patch did not apply'; end if;
  execute src;

  src := pg_get_functiondef('intelligence.plan_value(uuid,text)'::regprocedure);
  src := replace(src, $a$  elsif p_metric = 'cash_low' then$a$, $a$  elsif p_metric = 'cost_coverage_pct' then return intelligence.cost_coverage(p_tenant);
  elsif p_metric = 'cash_low' then$a$);
  if position('cost_coverage_pct' in src) = 0 then raise exception 'plan_value patch did not apply'; end if;
  execute src;
end $mig$;

-- Suggested owners
create or replace function intelligence.suggest_owner(p_tenant uuid, p_source text, p_metric text)
returns uuid language sql stable security definer set search_path = '' as $$
  with m as (
    select tm.user_id, access.base_role(p_tenant, tm.user_id) r from public.tenant_members tm where tm.tenant_id = p_tenant),
  area as (select case when p_metric like 'ops:%' then 'ops'
                       when p_source in ('books', 'cash') or p_metric in ('cash_runway_months','net_margin_pct','ar_overdue_pct','dso_days','cash_balance','monthly_burn','ap_overdue','cash_low','cost_coverage_pct') then 'finance'
                       else 'general' end a)
  select m.user_id from m, area
   where m.r in ('owner', 'admin', 'accountant')
   order by case when area.a = 'finance' then array_position(array['accountant','admin','owner'], m.r) else array_position(array['admin','owner','accountant'], m.r) end,
            (select count(*) from intelligence.ceo_plan_items p where p.company_id = p_tenant and p.owner = m.user_id and p.status in ('open','in_progress')), m.user_id
   limit 1;
$$;

create or replace function analytics.ceo_plan_assign_suggested(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); n int := 0; r record; who uuid;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only owners and admins can assign plan actions'; end if;
  for r in select id, source, metric from intelligence.ceo_plan_items where company_id = p_tenant and owner is null and status in ('open', 'in_progress') order by priority loop
    who := intelligence.suggest_owner(p_tenant, r.source, r.metric);
    if who is not null then update intelligence.ceo_plan_items set owner = who, updated_at = now() where id = r.id; n := n + 1; end if;
  end loop;
  return jsonb_build_object('assigned', n);
end $$;

-- Since you started on Get-ly
create or replace function analytics.since_start(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant); base text := accounting.base_currency(p_tenant);
  joined date := (select created_at::date from public.tenants where id = p_tenant);
  s_day date; s_m jsonb; n_day date; n_m jsonb; rows jsonb := '[]'::jsonb; mk text; lbl text; up_good boolean; a numeric; b numeric; better int := 0; worse int := 0;
  parts text[] := '{}'; res jsonb;
begin
  select snapshot_date, metrics into s_day, s_m from intelligence.company_snapshots where company_id = p_tenant and snapshot_date >= coalesce(joined, '1900-01-01') order by snapshot_date limit 1;
  select snapshot_date, metrics into n_day, n_m from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1;
  select jsonb_build_object('closed', count(*) filter (where closed_how <> 'dropped'), 'met', count(*) filter (where met), 'realised', round(coalesce(sum(realised_est) filter (where closed_how <> 'dropped'), 0), 2))
    into res from intelligence.plan_results where company_id = p_tenant;
  if s_day is null or n_day is null or n_day - s_day < 7 then
    return jsonb_build_object('ready', false, 'base', base, 'joined', joined, 'first', s_day, 'results', res,
      'note', 'Too soon to compare: this needs at least 7 days of history after you started on Get-ly'||case when s_day is not null then ' (first figures from '||to_char(s_day, 'DD Mon YYYY')||')' else '' end||'.');
  end if;
  foreach mk in array array['revenue_30d','net_margin_pct','cash_balance','cash_runway_months','ar_overdue_pct','dso_days','ap_overdue'] loop
    lbl := case mk when 'revenue_30d' then 'Sales, last 30 days' when 'net_margin_pct' then 'Net margin' when 'cash_balance' then 'Cash' when 'cash_runway_months' then 'Runway (months)'
             when 'ar_overdue_pct' then 'Share of receivables overdue' when 'dso_days' then 'Days to get paid' else 'Overdue to suppliers' end;
    up_good := mk in ('revenue_30d','net_margin_pct','cash_balance','cash_runway_months');
    a := (n_m->>mk)::numeric; b := (s_m->>mk)::numeric;
    if a is not null and b is not null then
      rows := rows || jsonb_build_object('key', mk, 'label', lbl, 'start', b, 'now', a, 'better', case when a = b then null when up_good then a > b else a < b end);
      if a <> b and ((up_good and a > b) or (not up_good and a < b)) then better := better + 1;
        parts := array_append(parts, lower(lbl)||' '||case when mk like '%_pct' then b||'% to '||a||'%' when mk in ('dso_days') then b||' to '||a||' days' when mk = 'cash_runway_months' then b||' to '||a||' months' else intelligence.fmt(b)||' to '||intelligence.fmt(a) end);
      elsif a <> b then worse := worse + 1; end if;
    end if;
  end loop;
  return jsonb_build_object('ready', true, 'base', base, 'joined', joined, 'start', s_day, 'now', n_day, 'rows', rows, 'better', better, 'worse', worse, 'results', res,
    'summary', 'Since '||to_char(s_day, 'DD Mon YYYY')||' on Get-ly: '||case when array_length(parts, 1) > 0 then array_to_string(parts[1:4], '; ') else 'no key number has improved yet' end
      ||'. '||coalesce(nullif((res->>'closed')::int, 0)::text||' plan actions closed, an estimated '||intelligence.fmt((res->>'realised')::numeric)||' '||base||' realised. ', '')
      ||'Figures from our own books; not every change is down to Get-ly.');
end $$;

select intelligence.build_plan(t) from (select distinct company_id t from intelligence.company_snapshots) z;

revoke all on function intelligence.margin_bridge(uuid), intelligence.cost_coverage(uuid), intelligence.suggest_owner(uuid, text, text), intelligence.build_plan(uuid), intelligence.plan_value(uuid, text) from public, anon, authenticated;
revoke all on function analytics.ceo_margin_bridge(uuid), analytics.ceo_plan_assign_suggested(uuid), analytics.since_start(uuid), analytics.ceo_plan(uuid) from public, anon;
grant execute on function analytics.ceo_margin_bridge(uuid), analytics.ceo_plan_assign_suggested(uuid), analytics.since_start(uuid), analytics.ceo_plan(uuid) to authenticated;
