-- 941: Strategy, proof, people and deeper personalisation (rules only, no AI)
--
-- Strategy   intelligence.profit_pools / analytics.ceo_profit_pools: where the company makes and loses money over 12
--            months, by product and by customer (invoices plus shop orders not invoiced, cost from item average cost):
--            the products that earn most of the gross profit, products sold below cost, big sellers at thin margins,
--            customer dependency, how much of sales has no cost recorded, and four costed strategic options (reprice
--            thin-margin products to the median, fix or stop loss-makers, grow the best earner, reduce dependency).
-- Proof      intelligence.plan_results: every 90-day plan action that closes is written down with where it started,
--            where it ended, whether it met its target and an estimate of the money realised, so results build up on
--            their own. analytics.plan_results also shows results across companies once 5 companies have them; until
--            then it says so instead of inventing a figure.
-- People     analytics.review_pack: the weekly operating review: what moved, actions due and overdue by owner,
--            actions with no owner, results this week, and an agenda written by rules. intelligence.plan_nudge_tick
--            (cron Mondays 07:00 UTC) reminds owners of overdue actions and tells owners/admins about unowned ones.
-- Personal   analytics.ops_cause and the CFO/COO attention lists use the industry's words (Patients, Guests, VAT/GST)
--            and, for overdue invoices, the country's e-invoicing system and required invoice details.

-- ---------- Strategy: profit pools ----------
create or replace function intelligence.profit_pools(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  base text := accounting.base_currency(p_tenant);
  prods jsonb; custs jsonb; finds text[] := '{}'; opts jsonb := '[]'::jsonb;
  rev_total numeric; costed_rev numeric; gp_costed numeric; n_costed int; med numeric; k int; v numeric; w numeric; x numeric; r record;
begin
  create temp table if not exists _pp_lines (customer text, name text, qty numeric, rev numeric, cost numeric) on commit drop;
  truncate _pp_lines;
  insert into _pp_lines
  select coalesce(nullif(trim(i.customer_name), ''), 'Unnamed'),
         coalesce(it.name, nullif(trim(li->>'description'), ''), 'Other'),
         coalesce((li->>'quantity')::numeric, 0),
         coalesce((li->>'quantity')::numeric, 0) * coalesce((li->>'unit_price')::numeric, 0) * coalesce(i.base_amount / nullif(i.amount, 0), 1),
         case when it.avg_cost > 0 then coalesce((li->>'quantity')::numeric, 0) * it.avg_cost end
    from accounting.invoices i cross join jsonb_array_elements(coalesce(i.line_items, '[]'::jsonb)) li
    left join inventory.items it on it.tenant_id = p_tenant and it.id = (case when (li->>'item_id') ~ '^[0-9a-f-]{36}$' then (li->>'item_id')::uuid end)
   where i.tenant_id = p_tenant and coalesce(i.status, '') not in ('void', 'draft', 'cancelled')
     and coalesce(i.invoice_date, i.created_at::date) > current_date - 365;
  insert into _pp_lines
  select coalesce(nullif(trim(o.customer_name), ''), 'Walk-in'), coalesce(it.name, l.name, 'Other'), l.quantity, coalesce(l.net, l.quantity * l.unit_price),
         case when it.avg_cost > 0 then l.quantity * it.avg_cost end
    from commerce.order_lines l join commerce.orders o on o.id = l.order_id left join inventory.items it on it.id = l.item_id
   where o.tenant_id = p_tenant and o.paid_at is not null and o.cancelled_at is null and o.invoice_id is null and o.created_at > now() - interval '365 days';

  select sum(rev), sum(rev) filter (where cost is not null), sum(rev - cost) filter (where cost is not null) into rev_total, costed_rev, gp_costed from _pp_lines;
  if coalesce(rev_total, 0) <= 0 then
    return jsonb_build_object('base', base, 'ready', false, 'note', 'No sales in the last 12 months to analyse yet.');
  end if;

  create temp table if not exists _pp_prod (name text, rev numeric, qty numeric, cost numeric, costed boolean) on commit drop;
  truncate _pp_prod;
  insert into _pp_prod select name, sum(rev), sum(qty), sum(cost), bool_and(cost is not null) from _pp_lines group by name having sum(rev) > 0;
  select count(*) filter (where costed), percentile_cont(0.5) within group (order by (rev - cost) / rev * 100) filter (where costed)
    into n_costed, med from _pp_prod;

  select jsonb_agg(jsonb_build_object('name', name, 'revenue', round(rev, 2), 'qty', qty, 'cost', round(cost, 2),
           'gross_profit', case when costed then round(rev - cost, 2) end, 'margin_pct', case when costed then round((rev - cost) / rev * 100, 1) end,
           'share_pct', round(rev / rev_total * 100, 1)) order by rev desc)
    into prods from (select * from _pp_prod order by rev desc limit 12) z;
  select jsonb_agg(jsonb_build_object('name', customer, 'revenue', round(rev, 2), 'share_pct', round(rev / rev_total * 100, 1),
           'margin_pct', case when crev > 0 then round(cgp / crev * 100, 1) end) order by rev desc)
    into custs from (select customer, sum(rev) rev, sum(rev) filter (where cost is not null) crev, sum(rev - cost) filter (where cost is not null) cgp
                       from _pp_lines group by customer order by sum(rev) desc limit 10) z;

  -- Findings
  if n_costed >= 5 and gp_costed > 0 then
    k := ceil(n_costed * 0.2);
    select sum(gp) into v from (select rev - cost gp from _pp_prod where costed order by rev - cost desc limit k) z;
    finds := array_append(finds, k||' of '||n_costed||' products with a known cost ('||round(k::numeric / n_costed * 100)||'%) earn '||round(v / gp_costed * 100)||'% of the gross profit.');
  end if;
  select count(*), coalesce(sum(rev - cost), 0) into k, v from _pp_prod where costed and rev - cost < 0;
  if k > 0 then finds := array_append(finds, k||' product'||case when k = 1 then ' was' else 's were' end||' sold below cost over 12 months, losing '||intelligence.fmt(-v)||' '||base||'.'); end if;
  for r in select name, rev, (rev - cost) / rev * 100 m from _pp_prod where costed and rev / rev_total >= 0.15 and (rev - cost) / rev * 100 < med - 10 order by rev desc limit 1 loop
    finds := array_append(finds, r.name||' is '||round(r.rev / rev_total * 100)||'% of sales at a '||round(r.m)||'% margin, against a typical '||round(med)||'% across your products: price is the first lever here.');
  end loop;
  v := (custs->0->>'share_pct')::numeric; x := (custs->0->>'margin_pct')::numeric;
  if v >= 25 then
    finds := array_append(finds, (custs->0->>'name')||' is '||round(v)||'% of sales: losing them would cut sales by that much overnight.'
      || case when x is not null and gp_costed is not null and costed_rev > 0 and x < gp_costed / costed_rev * 100 - 5 then ' They also buy at a lower margin than average ('||round(x)||'% against '||round(gp_costed / costed_rev * 100)||'%).' else '' end);
  end if;
  w := (rev_total - coalesce(costed_rev, 0)) / rev_total * 100;
  if w >= 20 then finds := array_append(finds, round(w)||'% of sales has no cost recorded (services, or items without an average cost), so margins above leave it out.'); end if;

  -- Options, each costed on 12 months of sales
  if med is not null then
    select sum(rev * (med - (rev - cost) / rev * 100) / 100), sum(rev * med / 100) * 0.1 into v, w from _pp_prod where costed and (rev - cost) / rev * 100 < med;
    if v > 0 then opts := opts || jsonb_build_object('key', 'reprice', 'title', 'Reprice thin-margin products to your typical '||round(med)||'% margin',
        'impact', round(v, 2), 'assumption', 'If volumes hold. Every 10% of their volume lost takes back about '||intelligence.fmt(w)||' '||base||'.', 'risk', 'medium'); end if;
  end if;
  select coalesce(-sum(rev - cost), 0) into v from _pp_prod where costed and rev - cost < 0;
  if v > 0 then opts := opts || jsonb_build_object('key', 'loss_makers', 'title', 'Fix or stop the products you sell below cost', 'impact', round(v, 2),
      'assumption', 'Price them to at least break even, or stop selling them.', 'risk', 'low'); end if;
  for r in select name, rev - cost gp from _pp_prod where costed and rev - cost > 0 order by (rev - cost) / rev desc, rev desc limit 1 loop
    opts := opts || jsonb_build_object('key', 'grow_best', 'title', 'Sell 20% more of '||r.name||', your highest-margin product', 'impact', round(r.gp * 0.2, 2),
      'assumption', 'At today''s price and cost.', 'risk', 'low');
  end loop;
  if (custs->0->>'share_pct')::numeric >= 30 then
    opts := opts || jsonb_build_object('key', 'dependency', 'title', 'Bring '||(custs->0->>'name')||' below 25% of sales', 'impact', null,
      'assumption', 'Not a gain but a risk cut: '||intelligence.fmt((custs->0->>'revenue')::numeric)||' '||base||' of yearly sales rests on one customer.', 'risk', 'high');
  end if;

  return jsonb_build_object('base', base, 'ready', true, 'revenue', round(rev_total, 2), 'costed_revenue', round(coalesce(costed_rev, 0), 2),
    'gross_profit_costed', round(coalesce(gp_costed, 0), 2), 'typical_margin_pct', round(med, 1),
    'products', coalesce(prods, '[]'::jsonb), 'customers', coalesce(custs, '[]'::jsonb), 'findings', to_jsonb(finds), 'options', opts);
end $$;

create or replace function analytics.ceo_profit_pools(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); r jsonb := intelligence.profit_pools(p_tenant); ctx jsonb := intelligence.company_context(p_tenant);
begin
  return r || jsonb_build_object(
    'findings', coalesce((select jsonb_agg(intelligence.personalise(f, ctx) order by o) from jsonb_array_elements_text(coalesce(r->'findings', '[]'::jsonb)) with ordinality q(f, o)), '[]'::jsonb),
    'options', coalesce((select jsonb_agg(e || jsonb_build_object('title', intelligence.personalise(e->>'title', ctx), 'assumption', intelligence.personalise(e->>'assumption', ctx)) order by o)
                         from jsonb_array_elements(coalesce(r->'options', '[]'::jsonb)) with ordinality q(e, o)), '[]'::jsonb));
end $$;

-- ---------- Proof: results ledger ----------
create table if not exists intelligence.plan_results (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  item_id uuid not null unique,
  key text not null, title text not null, source text, metric text, direction text,
  baseline numeric, target numeric, final numeric, met boolean not null default false,
  impact_est numeric, realised_est numeric, closed_how text not null, closed_at timestamptz not null default now()
);
alter table intelligence.plan_results enable row level security;
create index if not exists plan_results_company on intelligence.plan_results(company_id, closed_at desc);

create or replace function intelligence.plan_value(p_tenant uuid, p_metric text)
returns numeric language plpgsql stable security definer set search_path = '' as $$
begin
  if p_metric is null then return null; end if;
  if p_metric like 'book:%' then
    return (select case when c->>'status' = 'ok' then 1 else 0 end from jsonb_array_elements(coalesce(intelligence.book_checks(p_tenant)->'checks', '[]')) c where 'book:'||(c->>'key') = p_metric);
  elsif p_metric = 'cash_low' then return (intelligence.plan_cash_low(p_tenant)->>'low')::numeric;
  elsif p_metric like 'ops:%' then return coalesce((intelligence.ops_metrics(p_tenant)->>substr(p_metric, 5))::numeric, 0);
  else return ((select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1)->>p_metric)::numeric;
  end if;
end $$;

create or replace function intelligence.plan_result_capture()
returns trigger language plpgsql security definer set search_path = '' as $$
declare fin numeric; met boolean; prog numeric;
begin
  fin := intelligence.plan_value(new.company_id, new.metric);
  met := case when fin is null or new.target is null then false when new.direction = 'down' then fin <= new.target else fin >= new.target end;
  prog := case when met then 1 when fin is null or new.target is null or new.baseline is null or new.target = new.baseline then 0
               else greatest(0, least(1, (fin - new.baseline) / (new.target - new.baseline))) end;
  insert into intelligence.plan_results (company_id, item_id, key, title, source, metric, direction, baseline, target, final, met, impact_est, realised_est, closed_how, closed_at)
  values (new.company_id, new.id, new.key, new.title, new.source, new.metric, new.direction, new.baseline, new.target, fin, met, new.impact,
          case when new.impact is not null then round(new.impact * prog, 2) end,
          case when new.status = 'dropped' then 'dropped' when new.auto_closed then 'closed by the books' else 'marked done' end, coalesce(new.done_at, now()))
  on conflict (item_id) do update set final = excluded.final, met = excluded.met, realised_est = excluded.realised_est, closed_how = excluded.closed_how, closed_at = excluded.closed_at;
  return new;
end $$;

drop trigger if exists plan_result_capture on intelligence.ceo_plan_items;
create trigger plan_result_capture after update of status on intelligence.ceo_plan_items
  for each row when (new.status in ('done', 'dropped') and old.status is distinct from new.status)
  execute function intelligence.plan_result_capture();

insert into intelligence.plan_results (company_id, item_id, key, title, source, metric, direction, baseline, target, final, met, impact_est, realised_est, closed_how, closed_at)
select p.company_id, p.id, p.key, p.title, p.source, p.metric, p.direction, p.baseline, p.target, v.fin,
       coalesce(case when p.direction = 'down' then v.fin <= p.target else v.fin >= p.target end, false), p.impact, null,
       case when p.status = 'dropped' then 'dropped' when p.auto_closed then 'closed by the books' else 'marked done' end, coalesce(p.done_at, p.updated_at)
  from intelligence.ceo_plan_items p cross join lateral (select intelligence.plan_value(p.company_id, p.metric) fin) v
 where p.status in ('done', 'dropped')
on conflict (item_id) do nothing;

create or replace function analytics.plan_results(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); base text := accounting.base_currency(p_tenant); companies int;
begin
  select count(distinct company_id) into companies from intelligence.plan_results where closed_how <> 'dropped';
  return jsonb_build_object('base', base,
    'items', coalesce((select jsonb_agg(jsonb_build_object('title', title, 'source', source, 'metric', metric, 'baseline', baseline, 'target', target, 'final', final,
                         'met', met, 'realised', realised_est, 'how', closed_how, 'closed_at', closed_at) order by closed_at desc)
                       from (select * from intelligence.plan_results where company_id = p_tenant order by closed_at desc limit 50) z), '[]'::jsonb),
    'totals', (select jsonb_build_object('closed', count(*) filter (where closed_how <> 'dropped'), 'met', count(*) filter (where met),
                 'dropped', count(*) filter (where closed_how = 'dropped'), 'realised', round(coalesce(sum(realised_est) filter (where closed_how <> 'dropped'), 0), 2),
                 'last_90', count(*) filter (where closed_at > now() - interval '90 days' and closed_how <> 'dropped'))
               from intelligence.plan_results where company_id = p_tenant),
    'network', case when companies >= 5 then
                 (select jsonb_build_object('companies', companies, 'met_pct', round(avg(case when met then 100 else 0 end)), 'actions', count(*))
                    from intelligence.plan_results where closed_how <> 'dropped')
               else jsonb_build_object('companies', companies, 'needed', 5) end);
end $$;

-- ---------- People: weekly review pack and nudges ----------
create or replace function analytics.review_pack(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant); base text := accounting.base_currency(p_tenant);
  now_m jsonb; was_m jsonb; was_day date; moves jsonb := '[]'::jsonb; mk text; lbl text; up_good boolean; a numeric; b numeric;
  agenda text[] := '{}'; od int; due int; noown int; wins int; worse text[] := '{}'; top_owner text; top_n int;
begin
  select metrics into now_m from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1;
  select metrics, snapshot_date into was_m, was_day from intelligence.company_snapshots where company_id = p_tenant and snapshot_date <= current_date - 7 order by snapshot_date desc limit 1;
  foreach mk in array array['revenue_30d','net_margin_pct','cash_balance','cash_runway_months','ar_overdue','ar_overdue_pct','ap_overdue'] loop
    lbl := case mk when 'revenue_30d' then 'Sales, last 30 days' when 'net_margin_pct' then 'Net margin' when 'cash_balance' then 'Cash' when 'cash_runway_months' then 'Runway (months)'
             when 'ar_overdue' then 'Overdue from customers' when 'ar_overdue_pct' then 'Share overdue' else 'Overdue to suppliers' end;
    up_good := mk in ('revenue_30d','net_margin_pct','cash_balance','cash_runway_months');
    a := (now_m->>mk)::numeric; b := (was_m->>mk)::numeric;
    if a is not null then
      moves := moves || jsonb_build_object('key', mk, 'label', lbl, 'now', a, 'before', b,
        'better', case when b is null or a = b then null when up_good then a > b else a < b end);
      if b is not null and a <> b and ((up_good and a < b) or (not up_good and a > b)) then worse := array_append(worse, lower(lbl)); end if;
    end if;
  end loop;

  select count(*) filter (where due_on < current_date), count(*) filter (where due_on between current_date and current_date + 7), count(*) filter (where owner is null)
    into od, due, noown from intelligence.ceo_plan_items where company_id = p_tenant and status in ('open', 'in_progress');
  select count(*) into wins from intelligence.plan_results where company_id = p_tenant and closed_at > now() - interval '7 days' and closed_how <> 'dropped';
  select u.email, count(*) into top_owner, top_n from intelligence.ceo_plan_items p join auth.users u on u.id = p.owner
   where p.company_id = p_tenant and p.status in ('open', 'in_progress') and p.due_on < current_date group by u.email order by count(*) desc limit 1;

  if od > 0 then agenda := array_append(agenda, 'Overdue actions: '||od||case when top_owner is not null then ' ('||top_owner||' holds '||top_n||'). Agree new dates or unblock them.' else '. Agree new dates or unblock them.' end); end if;
  if noown > 0 then agenda := array_append(agenda, 'Give an owner to '||noown||' action'||case when noown = 1 then '' else 's' end||' with nobody on '||case when noown = 1 then 'it' else 'them' end||'.'); end if;
  if array_length(worse, 1) > 0 then agenda := array_append(agenda, 'Got worse since '||to_char(was_day, 'DD Mon')||': '||array_to_string(worse, ', ')||'. Open Why? on each.'); end if;
  if due > 0 then agenda := array_append(agenda, due||' action'||case when due = 1 then ' is' else 's are' end||' due this week: check each owner is on track.'); end if;
  if wins > 0 then agenda := array_append(agenda, wins||' action'||case when wins = 1 then '' else 's' end||' closed this week: say who did it.'); end if;
  if array_length(agenda, 1) is null then agenda := array['Nothing overdue, nothing unowned and nothing got worse: a short meeting.']; end if;

  return jsonb_build_object('base', base, 'since', was_day, 'moves', moves, 'agenda', to_jsonb(agenda),
    'plan', jsonb_build_object('overdue', od, 'due_week', due, 'no_owner', noown, 'wins_week', wins),
    'owners', coalesce((select jsonb_agg(jsonb_build_object('email', coalesce(u.email, 'No owner'), 'open', z.open, 'overdue', z.overdue, 'done_30', z.done30) order by z.overdue desc, z.open desc)
                        from (select p.owner, count(*) filter (where p.status in ('open','in_progress')) open,
                                     count(*) filter (where p.status in ('open','in_progress') and p.due_on < current_date) overdue,
                                     count(*) filter (where p.status = 'done' and p.done_at > now() - interval '30 days') done30
                                from intelligence.ceo_plan_items p where p.company_id = p_tenant group by p.owner) z
                        left join auth.users u on u.id = z.owner where z.open > 0 or z.done30 > 0), '[]'::jsonb),
    'can_act', v_role in ('owner', 'admin'));
end $$;

create or replace function intelligence.plan_nudge_tick()
returns int language plpgsql volatile security definer set search_path = '' as $$
declare r record; m record; n int := 0; c int; wk text := to_char(current_date, 'IYYY-IW');
begin
  for r in select p.id, p.company_id, p.owner, p.title, p.due_on, p.link from intelligence.ceo_plan_items p
            where p.status in ('open', 'in_progress') and p.owner is not null and p.due_on < current_date loop
    insert into crm.notifications(tenant_id, user_id, title, body, link, dedupe_key, category, created_at)
    select r.company_id, r.owner, 'Overdue plan action: '||left(r.title, 120),
           'Due '||to_char(r.due_on, 'DD Mon')||'. Update its status, move the date or say what is blocking it.', coalesce(r.link, '/saas/analytics/ceo'),
           'plan-overdue:'||r.id||':'||wk, 'strategy', now()
     where not exists (select 1 from crm.notifications x where x.dedupe_key = 'plan-overdue:'||r.id||':'||wk);
    get diagnostics c = row_count; n := n + c;
  end loop;
  for r in select company_id, count(*) c from intelligence.ceo_plan_items where status in ('open', 'in_progress') and owner is null group by company_id loop
    for m in select tm.user_id from public.tenant_members tm where tm.tenant_id = r.company_id and access.base_role(r.company_id, tm.user_id) in ('owner', 'admin') loop
      insert into crm.notifications(tenant_id, user_id, title, body, link, dedupe_key, category, created_at)
      select r.company_id, m.user_id, r.c||' plan action'||case when r.c = 1 then ' has' else 's have' end||' no owner',
             'Actions without an owner rarely get done. Pick someone for each in the weekly review.', '/saas/analytics/review',
             'plan-unowned:'||r.company_id||':'||m.user_id||':'||wk, 'strategy', now()
       where not exists (select 1 from crm.notifications x where x.dedupe_key = 'plan-unowned:'||r.company_id||':'||m.user_id||':'||wk);
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;

select cron.unschedule('plan-nudges-weekly') where exists (select 1 from cron.job where jobname = 'plan-nudges-weekly');
select cron.schedule('plan-nudges-weekly', '0 7 * * 1', 'select intelligence.plan_nudge_tick()');

-- ---------- Personalisation: industry words and country rules ----------
alter function analytics.ops_cause(uuid, text) rename to ops_cause_raw;
create or replace function analytics.ops_cause(p_tenant uuid, p_metric text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  r jsonb := analytics.ops_cause_raw(p_tenant, p_metric); ctx jsonb := intelligence.company_context(p_tenant); pk jsonb; cname text;
  steps jsonb; dc jsonb; req text;
begin
  steps := coalesce(r->'steps', '[]'::jsonb); dc := coalesce(r->'data_checks', '[]'::jsonb);
  if p_metric = 'ar_overdue' and ctx->>'country' is not null then
    select pack, name into pk, cname from accounting.country_packs where country = ctx->>'country';
    if pk->'einvoicing'->>'mandate' in ('live', 'phased', 'mandatory') and nullif(pk->'einvoicing'->>'system', '') is not null then
      steps := steps || to_jsonb('In '||cname||' invoices go through '||(pk->'einvoicing'->>'system')||': an invoice sent outside it can be rejected, which holds up payment.');
    end if;
    if jsonb_typeof(pk->'invoice_requirements') = 'array' and jsonb_array_length(pk->'invoice_requirements') > 0 then
      select string_agg(x, ', ') into req from (select jsonb_array_elements_text(pk->'invoice_requirements') x limit 4) z;
      dc := dc || to_jsonb(cname||' requires invoices to show '||req||' and more: a missing detail is a common reason a customer holds payment. Check the overdue ones.');
    end if;
  end if;
  return r || jsonb_build_object(
    'title', intelligence.personalise(r->>'title', ctx),
    'findings', coalesce((select jsonb_agg(intelligence.personalise(f, ctx) order by o) from jsonb_array_elements_text(coalesce(r->'findings', '[]'::jsonb)) with ordinality q(f, o)), '[]'::jsonb),
    'steps', coalesce((select jsonb_agg(intelligence.personalise(f, ctx) order by o) from jsonb_array_elements_text(steps) with ordinality q(f, o)), '[]'::jsonb),
    'data_checks', coalesce((select jsonb_agg(intelligence.personalise(f, ctx) order by o) from jsonb_array_elements_text(dc) with ordinality q(f, o)), '[]'::jsonb),
    'groups', coalesce((select jsonb_agg(g || jsonb_build_object('by', intelligence.personalise(g->>'by', ctx)) order by o) from jsonb_array_elements(coalesce(r->'groups', '[]'::jsonb)) with ordinality q(g, o)), '[]'::jsonb),
    'context', ctx - 'vocabulary');
end $$;

do $mig$
declare src text; f text;
begin
  foreach f in array array['analytics.cfo_overview(uuid)', 'analytics.coo_overview(uuid)'] loop
    src := pg_get_functiondef(f::regprocedure);
    src := replace(src, $a$  return jsonb_build_object('base', base, 'metrics', $a$,
      $a$  att := coalesce((select jsonb_agg(e || jsonb_build_object('text', intelligence.personalise(e->>'text', intelligence.company_context(p_tenant))) order by o)
                    from jsonb_array_elements(att) with ordinality q(e, o)), '[]'::jsonb);
  return jsonb_build_object('base', base, 'metrics', $a$);
    if position('intelligence.personalise' in src) = 0 then raise exception 'personalise patch did not apply to %', f; end if;
    execute src;
  end loop;
end $mig$;

revoke all on table intelligence.plan_results from public, anon, authenticated;
revoke all on function intelligence.profit_pools(uuid), intelligence.plan_value(uuid, text), intelligence.plan_result_capture(), intelligence.plan_nudge_tick(),
  analytics.ops_cause_raw(uuid, text) from public, anon, authenticated;
revoke all on function analytics.ceo_profit_pools(uuid), analytics.plan_results(uuid), analytics.review_pack(uuid), analytics.ops_cause(uuid, text),
  analytics.cfo_overview(uuid), analytics.coo_overview(uuid) from public, anon;
grant execute on function analytics.ceo_profit_pools(uuid), analytics.plan_results(uuid), analytics.review_pack(uuid), analytics.ops_cause(uuid, text),
  analytics.cfo_overview(uuid), analytics.coo_overview(uuid) to authenticated;

-- 941b (applied): materiality. Options under 0.5% of sales or 50 in the base currency are hidden (the dependency
-- option has no impact and stays); the below-cost finding needs 0.1% of sales or 50; profit_pools returns
-- costed_share_pct so the card says how much of sales has a known cost.
