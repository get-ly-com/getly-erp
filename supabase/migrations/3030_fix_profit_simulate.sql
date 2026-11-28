-- 3030: Fix profit. "Why are we losing money, and fix it" on the company's own books.
--   Diagnose: causes ranked by money, each with the records behind it (invoices, bills, items, pay runs, accounts).
--   Simulate: what-if on the last 90 days of books (price, cost of sales, overheads, payroll, headcount,
--             collection days, a lost or added customer) projected 3, 6 and 12 months, with every assumption listed.
--             Named scenarios are saved and compared side by side, recomputed on today's books.
--   Plan:     chosen causes become brain.proposals (owner, due date, target, success check). Preparation only:
--             nothing runs until an owner or admin approves it on the Brain page, as for any other idea.
--   Track:    after the review window the result is measured again and recorded in brain.outcomes.
-- Rules only, no AI. Access: owner, admin, accountant (analytics.ceo_role), like the CEO view.
-- Additive only: two new tables and new functions in analytics, one daily cron job.

-- ---------------------------------------------------------------------------------------------------------
-- Tables
create table analytics.fix_scenarios (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  inputs jsonb not null default '{}'::jsonb check (jsonb_typeof(inputs) = 'object'),
  saved_result jsonb,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, name)
);
alter table analytics.fix_scenarios enable row level security;
revoke all on analytics.fix_scenarios from public, anon, authenticated;

create table analytics.fix_plan_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  proposal_id uuid not null unique references brain.proposals(id) on delete cascade,
  cause_key text not null check (length(cause_key) <= 120),
  cause_title text not null check (length(cause_title) <= 200),
  metric text not null check (metric in ('overdue_total', 'idle_stock_value', 'account_spend_30d', 'overtime_30d',
    'discount_30d', 'below_cost_30d', 'credit_notes_30d', 'supplier_extra_30d', 'gross_margin_pct')),
  param uuid,
  direction text not null check (direction in ('down', 'up')),
  baseline numeric,
  target numeric,
  expected_amount numeric,
  currency text,
  owner_id uuid,
  due_on date not null,
  review_days int not null check (review_days between 7 and 180),
  created_by uuid,
  created_at timestamptz not null default now(),
  checked_at timestamptz,
  actual numeric,
  verdict text check (verdict in ('worked', 'partly', 'didnt')),
  check_note text check (length(check_note) <= 500)
);
create index fix_plan_items_tenant on analytics.fix_plan_items (tenant_id, created_at desc);
alter table analytics.fix_plan_items enable row level security;
revoke all on analytics.fix_plan_items from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- Small helpers (internal)

-- A number from a json object, clamped; the default when missing or not a number
create function analytics.fix_num(p_j jsonb, p_key text, p_lo numeric, p_hi numeric, p_default numeric)
returns numeric language sql immutable set search_path to '' as $$
  select case
    when jsonb_typeof(p_j->p_key) = 'number' then least(greatest((p_j->>p_key)::numeric, p_lo), p_hi)
    when jsonb_typeof(p_j->p_key) = 'string' and (p_j->>p_key) ~ '^\s*-?[0-9]+(\.[0-9]+)?\s*$' then least(greatest(btrim(p_j->>p_key)::numeric, p_lo), p_hi)
    else p_default end
$$;

-- Plain names for what is measured
create function analytics.fix_metric_label(p_metric text)
returns text language sql immutable set search_path to '' as $$
  select case p_metric
    when 'overdue_total' then 'money overdue from customers'
    when 'idle_stock_value' then 'value of stock with no sale in 180 days'
    when 'account_spend_30d' then 'spend on this cost line per 30 days'
    when 'overtime_30d' then 'overtime paid per 30 days'
    when 'discount_30d' then 'discount below list price per 30 days'
    when 'below_cost_30d' then 'money lost selling below cost per 30 days'
    when 'credit_notes_30d' then 'credit notes and write-offs per 30 days'
    when 'supplier_extra_30d' then 'paid above the lowest supplier price per 30 days'
    when 'gross_margin_pct' then 'gross margin %'
    else p_metric end
$$;

-- The company's numbers the simulation starts from: last 90 days of the books, today's cash and receivables
create function analytics.fix_base(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  d0 date := current_date; f date := current_date - 90;
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  rev numeric; cogs numeric; pay numeric; dep numeric; oth numeric; first_rev date;
  cash numeric; ar numeric; ar_over numeric; ap numeric; heads int; custs int; dso numeric; top jsonb;
begin
  with l as (
    select a.type, a.name, e.source_type, e.entry_date,
           case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end amt
      from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id join accounting.accounts a on a.id = l.account_id
     where l.tenant_id = p_tenant and e.source_type <> 'closing' and e.entry_date <= d0 and a.type in ('revenue', 'expense')),
  k as (
    select *, (type = 'expense' and (name ilike '%cost of goods%' or name ilike '%cost of sales%' or name ilike '%cogs%')) is_cogs,
              (type = 'expense' and (source_type in ('payroll', 'payroll_tax') or name ~* '(salar|wage|payroll|employer|end of service)')) is_pay,
              (type = 'expense' and (source_type = 'depreciation' or name ~* '(depreciation|amortis|amortiz)')) is_dep
      from l)
  select coalesce(sum(amt) filter (where type = 'revenue' and entry_date > f), 0),
         coalesce(sum(amt) filter (where is_cogs and entry_date > f), 0),
         coalesce(sum(amt) filter (where is_pay and not is_cogs and entry_date > f), 0),
         coalesce(sum(amt) filter (where is_dep and not is_cogs and not is_pay and entry_date > f), 0),
         coalesce(sum(amt) filter (where type = 'expense' and not is_cogs and not is_pay and not is_dep and entry_date > f), 0),
         min(entry_date) filter (where type = 'revenue' and amt > 0)
    into rev, cogs, pay, dep, oth, first_rev from k;

  select coalesce(sum(l.debit - l.credit), 0) into cash
    from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id join accounting.accounts a on a.id = l.account_id
   where l.tenant_id = p_tenant and a.is_cash and e.entry_date <= d0;

  with o as (
    select i.due_date, case when i.amount > 0 then coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))
             * greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0) / i.amount else 0 end open_b
      from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial'))
  select coalesce(sum(open_b), 0), coalesce(sum(open_b) filter (where due_date < d0), 0) into ar, ar_over from o;

  select coalesce(sum(case when b.amount > 0 then coalesce(nullif(b.base_amount, 0), b.amount * coalesce(nullif(b.exchange_rate, 0), 1))
           * greatest(b.amount - coalesce(b.amount_paid, 0), 0) / b.amount else 0 end), 0) into ap
    from accounting.bills b where b.tenant_id = p_tenant and b.status in ('open', 'partial');

  select count(*) into heads from hr.employees e
   where e.tenant_id = p_tenant and (e.end_date is null or e.end_date > d0) and (e.start_date is null or e.start_date <= d0);

  with c as (
    select coalesce(i.customer_id::text, 'n:' || lower(btrim(coalesce(i.customer_name, '')))) ck,
           max(coalesce(i.customer_name, 'Unnamed customer')) cname,
           sum(round(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(nullif(i.exchange_rate, 0), 1), 2)) s
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > f
       and coalesce(i.invoice_date, i.created_at::date) <= d0
     group by 1)
  select count(*), coalesce((select jsonb_agg(jsonb_build_object('key', ck, 'name', cname, 'monthly', round(s / 3, 2)) order by s desc)
                               from (select * from c where s > 0 order by s desc limit 25) t), '[]'::jsonb)
    into custs, top from c where s > 0;

  dso := case when rev > 0 then round(ar / (rev / 90)) end;

  return jsonb_build_object(
    'base', base, 'as_of', d0, 'window_days', 90,
    'enough_data', rev > 0 and first_rev is not null and first_rev <= d0 - 60,
    'first_sale', first_rev,
    'monthly', jsonb_build_object('revenue', round(rev / 3, 2), 'cost_of_sales', round(cogs / 3, 2), 'payroll', round(pay / 3, 2),
                                  'depreciation', round(dep / 3, 2), 'other_costs', round(oth / 3, 2),
                                  'profit', round((rev - cogs - pay - dep - oth) / 3, 2)),
    'gross_margin_pct', case when rev > 0 then round((rev - cogs) / rev * 100, 1) end,
    'cost_of_sales_booked', cogs <> 0,
    'cash', round(cash, 2), 'receivables', round(ar, 2), 'overdue', round(ar_over, 2), 'payables', round(ap, 2),
    'dso', dso, 'headcount', heads,
    'payroll_per_head', case when heads > 0 and pay > 0 then round(pay / 3 / heads, 2) end,
    'customers', custs,
    'revenue_per_customer', case when custs > 0 then round(rev / 3 / custs, 2) end,
    'top_customers', top);
end $$;

-- The projection itself, from base numbers and inputs. Pure arithmetic, no reads.
create function analytics.fix_project(p_base jsonb, p_inputs jsonb)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare
  i jsonb := coalesce(p_inputs, '{}'::jsonb);
  m jsonb := p_base->'monthly';
  cur text := p_base->>'base';
  rev0 numeric := (m->>'revenue')::numeric; cogs0 numeric := (m->>'cost_of_sales')::numeric; pay0 numeric := (m->>'payroll')::numeric;
  dep0 numeric := (m->>'depreciation')::numeric; oth0 numeric := (m->>'other_costs')::numeric;
  cash0 numeric := (p_base->>'cash')::numeric; ar0 numeric := (p_base->>'receivables')::numeric;
  dso numeric := coalesce((p_base->>'dso')::numeric, 0);
  heads int := coalesce((p_base->>'headcount')::int, 0);
  per_head numeric := (p_base->>'payroll_per_head')::numeric;
  per_cust numeric := (p_base->>'revenue_per_customer')::numeric;
  price numeric := analytics.fix_num(i, 'price_pct', -50, 100, 0) / 100;
  vol numeric := analytics.fix_num(i, 'volume_pct', -90, 200, 0) / 100;
  costp numeric := analytics.fix_num(i, 'cost_pct', -50, 100, 0) / 100;
  ovh numeric := analytics.fix_num(i, 'overhead_pct', -50, 100, 0) / 100;
  payp numeric := analytics.fix_num(i, 'payroll_pct', -50, 100, 0) / 100;
  hc int := analytics.fix_num(i, 'headcount_change', -1000, 1000, 0)::int;
  dd int := analytics.fix_num(i, 'collection_days_change', -120, 120, 0)::int;
  addn int := analytics.fix_num(i, 'added_customers', 0, 1000, 0)::int;
  add_each numeric := analytics.fix_num(i, 'added_customer_monthly', 0, 1e12, null);
  lost_key text := nullif(btrim(coalesce(i->>'lost_customer', '')), '');
  lost jsonb; lost_rev numeric := 0; add_rev numeric := 0;
  cogs_ratio numeric; vol_rev numeric;
  s_rev numeric; s_cogs numeric; s_pay numeric; s_oth numeric; s_dep numeric; s_profit numeric;
  b_profit numeric; ar_new numeric; d_ar numeric;
  b_cash numeric; s_cash numeric; months jsonb := '[]'::jsonb; hz jsonb := '{}'::jsonb; h int;
  b_run numeric; s_run numeric; b_out int; s_out int;
  notes text[] := '{}'; warn text[] := '{}';
begin
  if coalesce((p_base->>'enough_data')::boolean, false) is not true then
    return jsonb_build_object('enough_data', false);
  end if;
  cogs_ratio := case when rev0 > 0 then cogs0 / rev0 else 0 end;

  if lost_key is not null then
    select e into lost from jsonb_array_elements(coalesce(p_base->'top_customers', '[]'::jsonb)) e where e->>'key' = lost_key limit 1;
    if lost is null then
      warn := array_append(warn, 'The customer chosen as lost has no sales in the last 90 days, so it changes nothing.');
    else
      lost_rev := least((lost->>'monthly')::numeric, rev0);
    end if;
  end if;
  if addn > 0 then
    add_rev := addn * coalesce(add_each, per_cust, 0);
    if add_each is null and per_cust is null then warn := array_append(warn, 'No customer sales in the last 90 days, so new customers add nothing.'); end if;
  end if;
  if hc <> 0 and per_head is null then
    warn := array_append(warn, 'No payroll or no employees in the books, so the headcount change could not be costed and is left out.');
    hc := 0;
  end if;
  if hc < 0 and -hc > heads then hc := -heads; end if;

  vol_rev := (rev0 - lost_rev + add_rev) * (1 + vol);
  s_rev := vol_rev * (1 + price);
  s_cogs := vol_rev * cogs_ratio * (1 + costp);
  s_pay := greatest(pay0 + hc * coalesce(per_head, 0), 0) * (1 + payp);
  s_oth := oth0 * (1 + ovh);
  s_dep := dep0;
  s_profit := s_rev - s_cogs - s_pay - s_oth - s_dep;
  b_profit := rev0 - cogs0 - pay0 - oth0 - dep0;

  -- Receivables follow sales and collection days; the change is collected (or tied up) in month 1
  ar_new := s_rev / 30 * greatest(dso + dd, 0);
  d_ar := case when rev0 > 0 then ar_new - (rev0 / 30 * dso) else 0 end;

  b_cash := cash0; s_cash := cash0;
  for h in 1..12 loop
    b_cash := b_cash + b_profit + dep0;
    s_cash := s_cash + s_profit + s_dep - case when h = 1 then d_ar else 0 end;
    if b_out is null and b_cash < 0 then b_out := h; end if;
    if s_out is null and s_cash < 0 then s_out := h; end if;
    months := months || jsonb_build_object('month', h, 'base_cash', round(b_cash, 2), 'cash', round(s_cash, 2));
    if h in (3, 6, 12) then
      hz := hz || jsonb_build_object(h::text, jsonb_build_object(
        'base', jsonb_build_object('revenue', round(rev0 * h, 2), 'gross_profit', round((rev0 - cogs0) * h, 2),
                                   'gross_margin_pct', case when rev0 > 0 then round((rev0 - cogs0) / rev0 * 100, 1) end,
                                   'profit', round(b_profit * h, 2), 'cash_end', round(b_cash, 2)),
        'scenario', jsonb_build_object('revenue', round(s_rev * h, 2), 'gross_profit', round((s_rev - s_cogs) * h, 2),
                                   'gross_margin_pct', case when s_rev > 0 then round((s_rev - s_cogs) / s_rev * 100, 1) end,
                                   'profit', round(s_profit * h, 2), 'cash_end', round(s_cash, 2))));
    end if;
  end loop;

  -- Runway: months until cash runs out at the monthly cash flow; null when cash is not falling
  b_run := case when b_profit + dep0 < 0 then round(greatest(cash0, 0) / -(b_profit + dep0), 1) end;
  s_run := case when s_profit + s_dep < 0 then round(greatest(cash0 - d_ar, 0) / -(s_profit + s_dep), 1) end;

  notes := array_append(notes, format('Monthly figures are your books for the last 90 days divided by 3: sales %s, cost of sales %s, payroll %s, other costs %s, depreciation %s (%s).',
    round(rev0, 2), round(cogs0, 2), round(pay0, 2), round(oth0, 2), round(dep0, 2), cur));
  notes := array_append(notes, format('Starting cash is %s, the balance of your bank and cash accounts today.', round(cash0, 2)));
  if price <> 0 then notes := array_append(notes, format('Prices change by %s%% on every sale from month 1.', round(price * 100, 1))); end if;
  if vol <> 0 then notes := array_append(notes, format('Customers buy %s%% %s than now.', round(abs(vol) * 100, 1), case when vol > 0 then 'more' else 'less' end));
  elsif price <> 0 then notes := array_append(notes, 'Customers keep buying the same amount after the price change. Set a volume change if you expect some to buy less or more.'); end if;
  notes := array_append(notes, format('Cost of sales moves with the amount sold (now %s%% of sales), not with price.', round(cogs_ratio * 100, 1)));
  if costp <> 0 then notes := array_append(notes, format('Supplier and cost-of-sales prices change by %s%%.', round(costp * 100, 1))); end if;
  if ovh <> 0 then notes := array_append(notes, format('Other running costs change by %s%%.', round(ovh * 100, 1))); end if;
  if hc <> 0 then notes := array_append(notes, format('%s %s at %s a month each (last 90 days payroll divided by %s employees).',
    case when hc > 0 then 'Hire' else 'Reduce by' end, abs(hc), per_head, heads)); end if;
  if payp <> 0 then notes := array_append(notes, format('Pay changes by %s%% for everyone.', round(payp * 100, 1))); end if;
  if dd <> 0 then notes := array_append(notes, format('Customers pay in %s days instead of %s. The cash this %s arrives in month 1.',
    greatest(dso + dd, 0), dso, case when dd < 0 then 'frees up' else 'ties up' end)); end if;
  if lost_rev > 0 then notes := array_append(notes, format('%s stops buying: %s a month of sales, and its cost of sales at your average rate.', lost->>'name', round(lost_rev, 2))); end if;
  if add_rev > 0 then notes := array_append(notes, format('%s new %s at %s a month each (%s), with cost of sales at your average rate.',
    addn, case when addn = 1 then 'customer' else 'customers' end, round(add_rev / addn, 2),
    case when add_each is null then 'your average sales per customer in the last 90 days' else 'the amount you entered' end)); end if;
  notes := array_append(notes, 'Depreciation is not cash. All other costs are paid in the month they are booked.');
  notes := array_append(notes, 'Not included: tax payments, loan repayments, buying equipment, VAT timing, seasonality and when you pay suppliers.');
  if cogs0 = 0 then warn := array_append(warn, 'No cost of sales is booked, so gross margin shows as 100% and supplier price changes have no effect.'); end if;

  return jsonb_build_object(
    'enough_data', true, 'currency', cur,
    'inputs', jsonb_build_object('price_pct', round(price * 100, 1), 'volume_pct', round(vol * 100, 1), 'cost_pct', round(costp * 100, 1),
      'overhead_pct', round(ovh * 100, 1), 'payroll_pct', round(payp * 100, 1), 'headcount_change', hc, 'collection_days_change', dd,
      'lost_customer', case when lost_rev > 0 then lost_key end, 'added_customers', addn, 'added_customer_monthly', add_each),
    'monthly', jsonb_build_object(
      'base', jsonb_build_object('revenue', round(rev0, 2), 'cost_of_sales', round(cogs0, 2), 'payroll', round(pay0, 2), 'other_costs', round(oth0, 2),
                                 'depreciation', round(dep0, 2), 'profit', round(b_profit, 2)),
      'scenario', jsonb_build_object('revenue', round(s_rev, 2), 'cost_of_sales', round(s_cogs, 2), 'payroll', round(s_pay, 2), 'other_costs', round(s_oth, 2),
                                 'depreciation', round(s_dep, 2), 'profit', round(s_profit, 2))),
    'cash_effect_month1', round(-d_ar, 2),
    'horizons', hz, 'months', months,
    'runway', jsonb_build_object('base_months', b_run, 'scenario_months', s_run, 'base_runs_out_in_month', b_out, 'scenario_runs_out_in_month', s_out),
    'assumptions', to_jsonb(notes), 'warnings', to_jsonb(warn));
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- Simulate (callable)

create function analytics.fix_simulate(p_tenant uuid, p_inputs jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); b jsonb;
begin
  if p_inputs is not null and jsonb_typeof(p_inputs) <> 'object' then raise exception 'Inputs must be an object' using errcode = '22023'; end if;
  b := analytics.fix_base(p_tenant);
  return jsonb_build_object('base', b - 'top_customers',
    'customers', b->'top_customers',
    'result', analytics.fix_project(b, p_inputs),
    'reason', case when not (b->>'enough_data')::boolean then
      case when b->>'first_sale' is null then 'No sales are in the books yet, so there is nothing to project from.'
           else 'Your books hold less than 60 days of sales. Come back when there is more history, or the projection would be a guess.' end end);
end $$;

create function analytics.fix_scenario_save(p_tenant uuid, p_name text, p_inputs jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_name text := btrim(coalesce(p_name, '')); b jsonb; r jsonb; v_id uuid;
begin
  if v_name = '' or length(v_name) > 80 then raise exception 'Give the scenario a name (up to 80 characters)' using errcode = '22023'; end if;
  if p_inputs is null or jsonb_typeof(p_inputs) <> 'object' then raise exception 'Inputs must be an object' using errcode = '22023'; end if;
  b := analytics.fix_base(p_tenant);
  r := analytics.fix_project(b, p_inputs);
  if not coalesce((r->>'enough_data')::boolean, false) then raise exception 'Not enough data in the books to save a scenario yet' using errcode = '22023'; end if;
  if not exists (select 1 from analytics.fix_scenarios s where s.tenant_id = p_tenant and s.name = v_name)
     and (select count(*) from analytics.fix_scenarios s where s.tenant_id = p_tenant) >= 50 then
    raise exception 'Keep to 50 saved scenarios. Delete one first.' using errcode = '22023';
  end if;
  insert into analytics.fix_scenarios as s (tenant_id, name, inputs, saved_result, created_by)
  values (p_tenant, v_name, r->'inputs', jsonb_build_object('as_of', b->'as_of', 'horizons', r->'horizons', 'runway', r->'runway'), auth.uid())
  on conflict (tenant_id, name) do update set inputs = excluded.inputs, saved_result = excluded.saved_result, updated_at = now()
  returning s.id into v_id;
  return jsonb_build_object('id', v_id, 'name', v_name);
end $$;

create function analytics.fix_scenarios(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'inputs', s.inputs, 'saved', s.saved_result,
                                                       'updated_at', s.updated_at) order by s.updated_at desc)
                     from analytics.fix_scenarios s where s.tenant_id = p_tenant), '[]'::jsonb);
end $$;

-- Side by side, every scenario recomputed on today's books (the saved figures are kept for reference)
create function analytics.fix_scenario_compare(p_tenant uuid, p_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); b jsonb; v_out jsonb := '[]'::jsonb; s record;
begin
  if p_ids is null or cardinality(p_ids) = 0 or cardinality(p_ids) > 4 then raise exception 'Pick one to four scenarios' using errcode = '22023'; end if;
  b := analytics.fix_base(p_tenant);
  if not (b->>'enough_data')::boolean then return jsonb_build_object('enough_data', false, 'scenarios', '[]'::jsonb); end if;
  for s in select x.* from analytics.fix_scenarios x where x.tenant_id = p_tenant and x.id = any (p_ids) order by array_position(p_ids, x.id) loop
    v_out := v_out || jsonb_build_object('id', s.id, 'name', s.name, 'saved', s.saved_result, 'result', analytics.fix_project(b, s.inputs));
  end loop;
  return jsonb_build_object('enough_data', true, 'currency', b->'base', 'as_of', b->'as_of', 'base', analytics.fix_project(b, '{}'::jsonb), 'scenarios', v_out);
end $$;

create function analytics.fix_scenario_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); n int;
begin
  delete from analytics.fix_scenarios s where s.tenant_id = p_tenant and s.id = p_id;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Scenario not found' using errcode = 'P0002'; end if;
  return jsonb_build_object('deleted', true);
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- Diagnose: why are we losing money (internal core + callable wrapper)

create function analytics.fix_diagnose_core(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
#variable_conflict use_column
declare
  d0 date := current_date; y0 date := current_date - 365;
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  causes jsonb := '[]'::jsonb; skipped jsonb := '[]'::jsonb;
  amt numeric; ev jsonb; n int; r record;
  rn numeric; rp numeric; cn numeric; cp numeric; tn numeric; tp numeric; has_books boolean; has_inv boolean; has_cost boolean;
begin
  -- Headline: last 90 days against the 90 before
  with l as (
    select case when e.entry_date > d0 - 90 then 'n' else 'p' end per, a.type,
           (a.type = 'expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%' or a.name ilike '%cogs%')) cogs,
           case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end amt
      from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id join accounting.accounts a on a.id = l.account_id
     where l.tenant_id = p_tenant and e.source_type <> 'closing' and e.entry_date > d0 - 180 and e.entry_date <= d0 and a.type in ('revenue', 'expense'))
  select coalesce(sum(amt) filter (where per = 'n' and type = 'revenue'), 0), coalesce(sum(amt) filter (where per = 'p' and type = 'revenue'), 0),
         coalesce(sum(amt) filter (where per = 'n' and cogs), 0), coalesce(sum(amt) filter (where per = 'p' and cogs), 0),
         coalesce(sum(amt) filter (where per = 'n' and type = 'expense'), 0), coalesce(sum(amt) filter (where per = 'p' and type = 'expense'), 0)
    into rn, rp, cn, cp, tn, tp from l;
  select exists (select 1 from accounting.journal_entries e where e.tenant_id = p_tenant and e.entry_date between y0 and d0) into has_books;
  select exists (select 1 from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
                   and coalesce(i.invoice_date, i.created_at::date) between y0 and d0) into has_inv;
  if not has_books and not has_inv then
    return jsonb_build_object('enough_data', false, 'base', base, 'as_of', d0,
      'reason', 'There are no invoices or bookkeeping entries in the last 12 months, so there is nothing to diagnose yet.');
  end if;

  -- 1. Customers who cost more than they pay (cost of sales booked per invoice)
  select exists (select 1 from accounting.journal_entries e where e.tenant_id = p_tenant and e.source_type = 'invoice_cost' and e.entry_date between y0 and d0) into has_cost;
  if has_cost then
    with inv as (
      select i.id, i.invoice_number, coalesce(i.customer_id::text, 'n:' || lower(btrim(coalesce(i.customer_name, '')))) ck,
             coalesce(i.customer_name, 'Unnamed customer') cname,
             round(coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)) * coalesce(nullif(i.exchange_rate, 0), 1), 2) rev
        from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
         and coalesce(i.invoice_date, i.created_at::date) between y0 and d0),
    cost as (
      select e.source_id, sum(l.debit - l.credit) c from accounting.journal_entries e join accounting.journal_lines l on l.entry_id = e.id
        join accounting.accounts a on a.id = l.account_id
       where e.tenant_id = p_tenant and e.source_type = 'invoice_cost' and a.type = 'expense' group by 1),
    m as (select inv.*, inv.rev - coalesce(cost.c, 0) margin from inv left join cost on cost.source_id = inv.id),
    cu as (select ck, max(cname) cname, sum(margin) margin from m group by ck having sum(margin) < 0)
    select coalesce(-sum(cu.margin), 0), count(*),
           coalesce((select jsonb_agg(x order by (x->>'amount')::numeric) from (
             select jsonb_build_object('type', 'invoice', 'id', m.id, 'label', coalesce(m.invoice_number, 'Invoice') || ' · ' || m.cname,
                      'amount', round(m.margin, 2), 'note', 'margin on this invoice', 'link', '/dashboard/accounting/invoice/' || m.id) x
               from m join cu on cu.ck = m.ck where m.margin < 0 order by m.margin limit 10) z), '[]'::jsonb)
      into amt, n, ev from cu;
    if amt > 0 then
      causes := causes || jsonb_build_object('key', 'loss_customers', 'kind', 'profit', 'money', round(amt, 2),
        'title', format('%s %s cost more to serve than they pay', n, case when n = 1 then 'customer' else 'customers' end),
        'how', 'For each customer in the last 12 months: invoiced sales before tax minus the cost of sales booked against their invoices. Customers below zero are counted.',
        'evidence', ev, 'measure', jsonb_build_object('metric', 'gross_margin_pct', 'direction', 'up'), 'category', 'sales',
        'steps', jsonb_build_array('Reprice or add a minimum charge for these customers', 'Check the cost booked on the invoices listed', 'Stop discounts for them until the margin is positive'));
    end if;
  else
    skipped := skipped || jsonb_build_object('key', 'loss_customers', 'reason', 'No cost of sales is booked per invoice, so margin by customer cannot be worked out.');
  end if;

  -- 2. Items sold below what they cost, and 3. discounts below list price (invoice lines with a stock item)
  with li as (
    select i.id inv_id, i.invoice_number, coalesce(i.customer_name, 'Unnamed customer') cname, it.id item_id, it.name item, it.price list, it.avg_cost,
           coalesce((x->>'quantity')::numeric, 1) qty,
           (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1) unit
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
      join inventory.items it on it.tenant_id = p_tenant and it.id::text = x->>'item_id'
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) between y0 and d0
       and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(x->>'unit_price', '') ~ '^-?[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^-?[0-9]+(\.[0-9]+)?$'),
  bc as (select item_id, max(item) item, sum((avg_cost - unit) * qty) loss, count(distinct inv_id) invs from li
          where avg_cost > 0 and unit < avg_cost and qty > 0 group by item_id)
  select coalesce(sum(loss), 0), count(*),
         coalesce((select jsonb_agg(jsonb_build_object('type', 'item', 'id', item_id, 'label', item, 'amount', round(loss, 2),
                    'note', format('sold below cost on %s %s', invs, case when invs = 1 then 'invoice' else 'invoices' end),
                    'link', '/dashboard/inventory?open=' || item_id) order by loss desc) from (select * from bc order by loss desc limit 10) t), '[]'::jsonb)
    into amt, n, ev from bc;
  if amt > 0 then
    causes := causes || jsonb_build_object('key', 'below_cost', 'kind', 'profit', 'money', round(amt, 2),
      'title', format('%s %s sold for less than %s cost', n, case when n = 1 then 'item' else 'items' end, case when n = 1 then 'its' else 'their' end),
      'how', 'Invoice lines in the last 12 months where the price charged was below the item''s average cost today: the gap times the quantity sold.',
      'evidence', ev, 'measure', jsonb_build_object('metric', 'below_cost_30d', 'direction', 'down'), 'category', 'sales',
      'steps', jsonb_build_array('Raise the price of these items above cost', 'Check the cost price on each item is right', 'Stop discounts on these items'));
  end if;

  with li as (
    select i.id inv_id, i.invoice_number, coalesce(i.customer_name, 'Unnamed customer') cname, it.price list,
           coalesce((x->>'quantity')::numeric, 1) qty,
           (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1) unit
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
      join inventory.items it on it.tenant_id = p_tenant and it.id::text = x->>'item_id'
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) between y0 and d0
       and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(x->>'unit_price', '') ~ '^-?[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^-?[0-9]+(\.[0-9]+)?$'),
  dc as (select inv_id, max(invoice_number) num, max(cname) cname, sum((list - unit) * qty) gap from li
          where list > 0 and unit < list * 0.97 and qty > 0 group by inv_id)
  select coalesce(sum(gap), 0), count(*),
         coalesce((select jsonb_agg(jsonb_build_object('type', 'invoice', 'id', inv_id, 'label', coalesce(num, 'Invoice') || ' · ' || cname,
                    'amount', round(gap, 2), 'note', 'below list price', 'link', '/dashboard/accounting/invoice/' || inv_id) order by gap desc)
                     from (select * from dc order by gap desc limit 10) t), '[]'::jsonb)
    into amt, n, ev from dc;
  if amt > 0 then
    causes := causes || jsonb_build_object('key', 'discounting', 'kind', 'profit', 'money', round(amt, 2),
      'title', format('Discounts below list price on %s %s', n, case when n = 1 then 'invoice' else 'invoices' end),
      'how', 'Invoice lines in the last 12 months priced more than 3% under the item''s list price today: the gap times the quantity. If list prices changed during the year this is approximate.',
      'evidence', ev, 'measure', jsonb_build_object('metric', 'discount_30d', 'direction', 'down'), 'category', 'sales',
      'steps', jsonb_build_array('Set a most-discount rule and who may approve more', 'Give each discount a reason on the invoice', 'Review the largest discounts below with the person who gave them'));
  elsif not exists (select 1 from inventory.items it where it.tenant_id = p_tenant and it.price > 0) then
    skipped := skipped || jsonb_build_object('key', 'discounting', 'reason', 'No items have a list price, so discounts cannot be measured.');
  end if;

  -- 4. Cost lines rising: last 90 days against the 90 before, outside cost of sales (each line its own cause, top 5)
  for r in
    with l as (
      select a.id acc, a.name, e.entry_date, e.source_type, e.source_id, e.id entry_id, l.debit - l.credit amt
        from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id join accounting.accounts a on a.id = l.account_id
       where l.tenant_id = p_tenant and a.type = 'expense' and e.source_type <> 'closing' and e.entry_date > d0 - 180 and e.entry_date <= d0
         and not (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%' or a.name ilike '%cogs%')),
    g as (select acc, max(name) name, coalesce(sum(amt) filter (where entry_date > d0 - 90), 0) now_amt,
                 coalesce(sum(amt) filter (where entry_date <= d0 - 90), 0) before_amt from l group by acc)
    select g.*, g.now_amt - g.before_amt change,
           (select coalesce(jsonb_agg(x order by (x->>'amount')::numeric desc), '[]'::jsonb) from (
              select jsonb_build_object('type', case when l2.source_type = 'bill' then 'bill' else 'entry' end, 'id', coalesce(l2.source_id, l2.entry_id),
                       'label', initcap(replace(l2.source_type, '_', ' ')) || ' on ' || to_char(l2.entry_date, 'DD Mon YYYY'),
                       'amount', round(sum(l2.amt), 2), 'note', 'last 90 days',
                       'link', case when l2.source_type = 'bill' and l2.source_id is not null then '/dashboard/accounting/bills?open=' || l2.source_id
                                    else '/dashboard/accounting/ledger?account=' || g.acc end) x
                from l l2 where l2.acc = g.acc and l2.entry_date > d0 - 90
               group by l2.source_type, l2.source_id, l2.entry_id, l2.entry_date
              having sum(l2.amt) > 0 order by sum(l2.amt) desc limit 5) z) ev
      from g
     where g.now_amt - g.before_amt > 0 and (g.before_amt <= 0 or (g.now_amt - g.before_amt) / g.before_amt >= 0.10)
     order by g.now_amt - g.before_amt desc limit 5
  loop
    causes := causes || jsonb_build_object('key', 'rising_cost:' || r.acc, 'kind', 'profit', 'money', round(r.change * 4, 2),
      'title', case when r.before_amt <= 0 then format('New cost: %s', r.name) else format('%s up %s%%', r.name, round(r.change / r.before_amt * 100)) end,
      'how', format('%s: %s in the last 90 days against %s in the 90 days before. The rise is shown for a full year (times 4).', r.name, round(r.now_amt, 2), round(r.before_amt, 2)),
      'evidence', jsonb_build_array(jsonb_build_object('type', 'account', 'id', r.acc, 'label', r.name, 'amount', round(r.now_amt, 2), 'note', 'last 90 days',
                    'link', '/dashboard/accounting/ledger?account=' || r.acc)) || r.ev,
      'measure', jsonb_build_object('metric', 'account_spend_30d', 'direction', 'down', 'param', r.acc), 'category', 'operations',
      'steps', jsonb_build_array('Find what drove the rise in the entries listed', 'Cancel or renegotiate what is not needed', 'Set a monthly budget for this cost line'));
  end loop;

  -- 5. Paying a supplier more than before for the same item
  with bl as (
    select b.id bill_id, b.bill_number, b.vendor_id, x->>'item_id' item_id, (x->>'quantity')::numeric qty,
           (x->>'amount')::numeric * coalesce(nullif(b.exchange_rate, 0), 1) / nullif((x->>'quantity')::numeric, 0) unit
      from accounting.bills b
      cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date between y0 and d0
       and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(x->>'quantity', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'amount', '') ~ '^[0-9]+(\.[0-9]+)?$' and (x->>'quantity')::numeric > 0),
  mn as (select vendor_id, item_id, min(unit) lo from bl group by 1, 2 having count(*) >= 2),
  ex as (select bl.bill_id, max(bl.bill_number) num, max(bl.vendor_id::text) vendor_id, sum((bl.unit - mn.lo) * bl.qty) extra
           from bl join mn on mn.vendor_id is not distinct from bl.vendor_id and mn.item_id = bl.item_id
          where bl.unit > mn.lo * 1.03 group by bl.bill_id)
  select coalesce(sum(extra), 0), count(*),
         coalesce((select jsonb_agg(jsonb_build_object('type', 'bill', 'id', ex.bill_id,
                    'label', coalesce(ex.num, 'Bill') || coalesce(' · ' || v.name, ''), 'amount', round(ex.extra, 2), 'note', 'paid above this supplier''s lowest price',
                    'link', '/dashboard/accounting/bills?open=' || ex.bill_id) order by ex.extra desc)
                     from (select * from ex order by extra desc limit 10) ex left join accounting.vendors v on v.id::text = ex.vendor_id), '[]'::jsonb)
    into amt, n, ev from ex;
  if amt > 0 then
    causes := causes || jsonb_build_object('key', 'supplier_prices', 'kind', 'profit', 'money', round(amt, 2),
      'title', format('Suppliers charged more than before on %s %s', n, case when n = 1 then 'bill' else 'bills' end),
      'how', 'Items bought twice or more from the same supplier in the last 12 months: what was paid above the lowest price that supplier charged you (rises under 3% ignored).',
      'evidence', ev, 'measure', jsonb_build_object('metric', 'supplier_extra_30d', 'direction', 'down'), 'category', 'operations',
      'steps', jsonb_build_array('Ask each supplier to go back to the lowest price you paid', 'Get one other quote before accepting a rise', 'Agree fixed prices for 12 months on your top items'));
  elsif not exists (select 1 from accounting.bills b where b.tenant_id = p_tenant and b.bill_date between y0 and d0) then
    skipped := skipped || jsonb_build_object('key', 'supplier_prices', 'reason', 'No supplier bills in the last 12 months.');
  end if;

  -- 6. Money customers owe that is past due (cash)
  with o as (
    select i.id, i.invoice_number, coalesce(i.customer_name, 'Unnamed customer') cname, d0 - i.due_date late,
           case when i.amount > 0 then coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))
             * greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0) / i.amount else 0 end open_b
      from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial') and i.due_date < d0)
  select coalesce(sum(open_b), 0), count(*) filter (where open_b > 0),
         coalesce((select jsonb_agg(jsonb_build_object('type', 'invoice', 'id', id, 'label', coalesce(invoice_number, 'Invoice') || ' · ' || cname,
                    'amount', round(open_b, 2), 'note', format('%s days late', late), 'link', '/dashboard/accounting/invoice/' || id) order by open_b desc)
                     from (select * from o where open_b > 0 order by open_b desc limit 10) t), '[]'::jsonb)
    into amt, n, ev from o;
  if amt > 0 then
    causes := causes || jsonb_build_object('key', 'overdue', 'kind', 'cash', 'money', round(amt, 2),
      'title', format('%s overdue %s not paid', n, case when n = 1 then 'invoice' else 'invoices' end),
      'how', 'Unpaid amounts on invoices past their due date, today. This is cash you have earned but not received.',
      'evidence', ev, 'measure', jsonb_build_object('metric', 'overdue_total', 'direction', 'down'), 'category', 'cash',
      'steps', jsonb_build_array('Call the biggest late payers this week', 'Turn on payment reminders', 'Ask repeat late payers for a deposit or shorter terms'));
  end if;

  -- 7. Stock with no sale in 180 days (cash tied up)
  with sold as (
    select distinct x->>'item_id' item_id
      from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > d0 - 180),
  s as (select it.id, it.name, greatest(coalesce(it.stock_value, it.quantity * coalesce(it.avg_cost, 0)), 0) v
          from inventory.items it where it.tenant_id = p_tenant and it.quantity > 0 and it.created_at < now() - interval '180 days'
           and it.id::text not in (select item_id from sold where item_id is not null))
  select coalesce(sum(v), 0), count(*) filter (where v > 0),
         coalesce((select jsonb_agg(jsonb_build_object('type', 'item', 'id', id, 'label', name, 'amount', round(v, 2), 'note', 'no sale in 180 days',
                    'link', '/dashboard/inventory?open=' || id) order by v desc) from (select * from s where v > 0 order by v desc limit 10) t), '[]'::jsonb)
    into amt, n, ev from s;
  if amt > 0 then
    causes := causes || jsonb_build_object('key', 'idle_stock', 'kind', 'cash', 'money', round(amt, 2),
      'title', format('%s %s in stock with no sale in 6 months', n, case when n = 1 then 'item' else 'items' end),
      'how', 'Items in stock for over 180 days with no invoice line in the last 180 days, at their stock value today.',
      'evidence', ev, 'measure', jsonb_build_object('metric', 'idle_stock_value', 'direction', 'down'), 'category', 'stock',
      'steps', jsonb_build_array('Mark down or bundle these items', 'Stop reordering them', 'Return what suppliers will take back'));
  end if;

  -- 8. Overtime
  select coalesce(sum(pl.overtime_amount), 0), count(distinct pr.id),
         coalesce((select jsonb_agg(x order by (x->>'amount')::numeric desc) from (
           select jsonb_build_object('type', 'pay_run', 'id', pr2.id, 'label', 'Pay run ' || pr2.run_number || ' · ' || to_char(pr2.pay_date, 'Mon YYYY'),
                    'amount', round(sum(pl2.overtime_amount), 2), 'note', round(sum(coalesce(pl2.overtime_hours, 0)), 1) || ' overtime hours',
                    'link', '/dashboard/hr/payroll/' || pr2.id) x
             from hr.pay_lines pl2 join hr.pay_runs pr2 on pr2.id = pl2.run_id
            where pr2.tenant_id = p_tenant and pr2.status in ('approved', 'paid') and pr2.pay_date between y0 and d0 and pl2.overtime_amount > 0
            group by pr2.id, pr2.run_number, pr2.pay_date order by sum(pl2.overtime_amount) desc limit 10) z), '[]'::jsonb)
    into amt, n, ev
    from hr.pay_lines pl join hr.pay_runs pr on pr.id = pl.run_id
   where pr.tenant_id = p_tenant and pr.status in ('approved', 'paid') and pr.pay_date between y0 and d0 and pl.overtime_amount > 0;
  if amt > 0 then
    causes := causes || jsonb_build_object('key', 'overtime', 'kind', 'profit', 'money', round(amt, 2),
      'title', 'Overtime paid in the last 12 months',
      'how', 'Overtime amounts on approved and paid pay runs in the last 12 months. Some overtime is cheaper than hiring: check before cutting.',
      'evidence', ev, 'measure', jsonb_build_object('metric', 'overtime_30d', 'direction', 'down'), 'category', 'people',
      'steps', jsonb_build_array('Check which shifts or jobs drive the overtime', 'Rearrange rotas before approving more', 'Compare the cost with a part-time hire'));
  elsif not exists (select 1 from hr.pay_runs pr where pr.tenant_id = p_tenant and pr.pay_date between y0 and d0) then
    skipped := skipped || jsonb_build_object('key', 'overtime', 'reason', 'No pay runs in the last 12 months, so overtime cannot be checked.');
  end if;

  -- 9. Credit notes given back
  select coalesce(sum(coalesce(nullif(c.base_amount, 0), c.amount)), 0), count(*),
         coalesce((select jsonb_agg(jsonb_build_object('type', 'invoice', 'id', c2.invoice_id,
                    'label', coalesce(c2.credit_number, 'Credit note') || coalesce(' on ' || i.invoice_number, ''),
                    'amount', round(coalesce(nullif(c2.base_amount, 0), c2.amount), 2), 'note', coalesce(nullif(c2.reason, ''), 'no reason given'),
                    'link', case when c2.invoice_id is not null then '/dashboard/accounting/invoice/' || c2.invoice_id end)
                    order by coalesce(nullif(c2.base_amount, 0), c2.amount) desc)
                     from (select * from accounting.credit_notes c3 where c3.tenant_id = p_tenant and c3.voided_at is null and c3.credit_date between y0 and d0
                            order by coalesce(nullif(c3.base_amount, 0), c3.amount) desc limit 10) c2
                     left join accounting.invoices i on i.id = c2.invoice_id), '[]'::jsonb)
    into amt, n, ev
    from accounting.credit_notes c where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date between y0 and d0;
  if amt > 0 then
    causes := causes || jsonb_build_object('key', 'credit_notes', 'kind', 'profit', 'money', round(amt, 2),
      'title', format('%s credit %s given back to customers', n, case when n = 1 then 'note' else 'notes' end),
      'how', 'Credit notes in the last 12 months (not voided). Each one is a sale earned and then lost.',
      'evidence', ev, 'measure', jsonb_build_object('metric', 'credit_notes_30d', 'direction', 'down'), 'category', 'sales',
      'steps', jsonb_build_array('Give every credit note a reason', 'Fix the most common reason at its source', 'Require approval above a set amount'));
  end if;

  causes := coalesce((select jsonb_agg(c order by (c->>'money')::numeric desc) from jsonb_array_elements(causes) c), '[]'::jsonb);

  return jsonb_build_object('enough_data', true, 'base', base, 'as_of', d0,
    'summary', jsonb_build_object('sales_90d', round(rn, 2), 'sales_prev_90d', round(rp, 2),
      'profit_90d', round(rn - tn, 2), 'profit_prev_90d', round(rp - tp, 2),
      'gross_margin_pct', case when rn > 0 and cn <> 0 then round((rn - cn) / rn * 100, 1) end,
      'gross_margin_prev_pct', case when rp > 0 and cp <> 0 then round((rp - cp) / rp * 100, 1) end,
      'losing', rn - tn < 0),
    'causes', causes, 'skipped', skipped,
    'reason', case when jsonb_array_length(causes) = 0 then 'None of the checks found a cause in your books. That can also mean there is not enough data yet: see the checks that could not run.' end);
end $$;

create function analytics.fix_diagnose(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return analytics.fix_diagnose_core(p_tenant);
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- Measure one metric for the success check (internal)
create function analytics.fix_measure(p_tenant uuid, p_metric text, p_param uuid, p_from date, p_to date)
returns numeric language plpgsql stable security definer set search_path to '' as $$
declare days numeric := greatest(p_to - p_from, 1); v numeric; rv numeric; cg numeric;
begin
  if p_metric = 'overdue_total' then
    select coalesce(sum(case when i.amount > 0 then coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1))
             * greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0) / i.amount else 0 end), 0) into v
      from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial') and i.due_date < current_date;
  elsif p_metric = 'idle_stock_value' then
    select coalesce(sum(greatest(coalesce(it.stock_value, it.quantity * coalesce(it.avg_cost, 0)), 0)), 0) into v
      from inventory.items it where it.tenant_id = p_tenant and it.quantity > 0 and it.created_at < now() - interval '180 days'
       and it.id::text not in (
         select x->>'item_id' from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
          where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > current_date - 180
            and x->>'item_id' is not null);
  elsif p_metric = 'account_spend_30d' then
    select coalesce(sum(l.debit - l.credit), 0) / days * 30 into v
      from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
     where l.tenant_id = p_tenant and l.account_id = p_param and e.source_type <> 'closing' and e.entry_date > p_from and e.entry_date <= p_to;
  elsif p_metric = 'overtime_30d' then
    select coalesce(sum(pl.overtime_amount), 0) / days * 30 into v
      from hr.pay_lines pl join hr.pay_runs pr on pr.id = pl.run_id
     where pr.tenant_id = p_tenant and pr.status in ('approved', 'paid') and pr.pay_date > p_from and pr.pay_date <= p_to;
  elsif p_metric in ('discount_30d', 'below_cost_30d') then
    select coalesce(sum(case when p_metric = 'discount_30d' then case when it.price > 0 and q.unit < it.price * 0.97 then (it.price - q.unit) * q.qty else 0 end
                             else case when it.avg_cost > 0 and q.unit < it.avg_cost then (it.avg_cost - q.unit) * q.qty else 0 end end), 0) / days * 30 into v
      from (select x->>'item_id' item_id, coalesce((x->>'quantity')::numeric, 1) qty, (x->>'unit_price')::numeric * coalesce(nullif(i.exchange_rate, 0), 1) unit
              from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
             where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.invoice_date, i.created_at::date) > p_from
               and coalesce(i.invoice_date, i.created_at::date) <= p_to
               and coalesce(x->>'unit_price', '') ~ '^-?[0-9]+(\.[0-9]+)?$' and coalesce(x->>'quantity', '1') ~ '^-?[0-9]+(\.[0-9]+)?$') q
      join inventory.items it on it.tenant_id = p_tenant and it.id::text = q.item_id
     where q.qty > 0;
  elsif p_metric = 'credit_notes_30d' then
    select coalesce(sum(coalesce(nullif(c.base_amount, 0), c.amount)), 0) / days * 30 into v
      from accounting.credit_notes c where c.tenant_id = p_tenant and c.voided_at is null and c.credit_date > p_from and c.credit_date <= p_to;
  elsif p_metric = 'supplier_extra_30d' then
    with bl as (
      select b.vendor_id, x->>'item_id' item_id, b.bill_date, (x->>'quantity')::numeric qty,
             (x->>'amount')::numeric * coalesce(nullif(b.exchange_rate, 0), 1) / nullif((x->>'quantity')::numeric, 0) unit
        from accounting.bills b, jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
       where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date > p_to - 365 and b.bill_date <= p_to
         and x->>'item_id' is not null and coalesce(x->>'quantity', '') ~ '^[0-9]+(\.[0-9]+)?$' and coalesce(x->>'amount', '') ~ '^[0-9]+(\.[0-9]+)?$'
         and (x->>'quantity')::numeric > 0),
    mn as (select vendor_id, item_id, min(unit) lo from bl group by 1, 2)
    select coalesce(sum(greatest(bl.unit - mn.lo * 1.03, 0) * bl.qty) filter (where bl.unit > mn.lo * 1.03), 0) / days * 30 into v
      from bl join mn on mn.vendor_id is not distinct from bl.vendor_id and mn.item_id = bl.item_id
     where bl.bill_date > p_from;
  elsif p_metric = 'gross_margin_pct' then
    select coalesce(sum(l.credit - l.debit) filter (where a.type = 'revenue'), 0),
           coalesce(sum(l.debit - l.credit) filter (where a.type = 'expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%' or a.name ilike '%cogs%')), 0)
      into rv, cg
      from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id join accounting.accounts a on a.id = l.account_id
     where l.tenant_id = p_tenant and e.source_type <> 'closing' and e.entry_date > p_from and e.entry_date <= p_to and a.type in ('revenue', 'expense');
    v := case when rv > 0 and cg <> 0 then (rv - cg) / rv * 100 end;
  else
    return null;
  end if;
  return round(v, 2);
end $$;

-- Verdict like the Brain's: worked at 80% of the way to target, partly at 25%
create function analytics.fix_verdict(p_direction text, p_baseline numeric, p_target numeric, p_actual numeric)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_actual is null or p_baseline is null or p_target is null then null
    when p_target = p_baseline then case when (p_direction = 'down' and p_actual <= p_baseline) or (p_direction = 'up' and p_actual >= p_baseline) then 'worked' else 'didnt' end
    else case
      when (case when p_direction = 'down' then (p_baseline - p_actual) else (p_actual - p_baseline) end) / abs(p_target - p_baseline) >= 0.8 then 'worked'
      when (case when p_direction = 'down' then (p_baseline - p_actual) else (p_actual - p_baseline) end) / abs(p_target - p_baseline) >= 0.25 then 'partly'
      else 'didnt' end
  end
$$;

-- ---------------------------------------------------------------------------------------------------------
-- Plan: chosen causes become Brain ideas, waiting for approval

create function analytics.fix_owners(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', m.user_id, 'role', m.role,
             'name', coalesce(nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''),
                              nullif(u.raw_user_meta_data->>'full_name', ''), u.email, 'Team member')) order by m.role, u.email)
           from public.tenant_members m left join auth.users u on u.id = m.user_id
           left join lateral (select x.first_name, x.last_name from hr.employees x where x.tenant_id = p_tenant and x.user_id = m.user_id limit 1) e on true
          where m.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create function analytics.fix_plan_create(p_tenant uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  diag jsonb; it jsonb; cause jsonb; meas jsonb; made jsonb;
  v_key text; v_owner uuid; v_owner_name text; v_due date; v_days int; v_metric text; v_dir text; v_param uuid;
  v_base numeric; v_target numeric; v_expected numeric; v_rev30 numeric; v_cur text;
  v_summary text; v_cat text; results jsonb := '[]'::jsonb;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Choose at least one cause' using errcode = '22023'; end if;
  if jsonb_array_length(p_items) > 10 then raise exception 'Plan up to 10 causes at a time' using errcode = '22023'; end if;
  diag := analytics.fix_diagnose_core(p_tenant);
  if not coalesce((diag->>'enough_data')::boolean, false) then raise exception 'Not enough data to plan from yet' using errcode = '22023'; end if;
  v_cur := diag->>'base';

  for it in select * from jsonb_array_elements(p_items) loop
    v_key := it->>'key'; cause := null;
    select c into cause from jsonb_array_elements(diag->'causes') c where c->>'key' = v_key limit 1;
    if cause is null then
      results := results || jsonb_build_object('key', v_key, 'created', false, 'reason', 'This cause is no longer in your books. Run the diagnosis again.');
      continue;
    end if;
    -- Owner: someone in this company
    v_owner := case when coalesce(it->>'owner', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (it->>'owner')::uuid end;
    if v_owner is null or not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = v_owner) then
      raise exception 'Pick an owner from your team for "%"', cause->>'title' using errcode = '22023';
    end if;
    select coalesce(nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), ''), nullif(u.raw_user_meta_data->>'full_name', ''), u.email, 'Team member')
      into v_owner_name from auth.users u left join hr.employees e on e.tenant_id = p_tenant and e.user_id = u.id where u.id = v_owner limit 1;
    begin
      v_due := (it->>'due_on')::date;
    exception when others then v_due := null;
    end;
    if v_due is null or v_due < current_date or v_due > current_date + 365 then
      raise exception 'Set a due date from today to a year ahead for "%"', cause->>'title' using errcode = '22023';
    end if;
    v_days := analytics.fix_num(it, 'review_days', 7, 180, 30)::int;

    meas := cause->'measure';
    v_metric := meas->>'metric'; v_dir := meas->>'direction';
    v_param := case when coalesce(meas->>'param', '') ~* '^[0-9a-f-]{36}$' then (meas->>'param')::uuid end;
    -- Rates (per 30 days, margin) need at least a month to measure, or a monthly bill or pay run can fall outside the window
    if v_metric not in ('overdue_total', 'idle_stock_value') then v_days := greatest(v_days, 30); end if;
    v_base := analytics.fix_measure(p_tenant, v_metric, v_param, current_date - 90, current_date);
    v_target := analytics.fix_num(it, 'target', -1e12, 1e12, null);
    if v_target is null then
      v_target := case when v_base is null then null when v_dir = 'down' then round(v_base * 0.5, 2) else round(v_base + 2, 2) end;
    end if;
    if v_dir = 'down' and v_base is not null and v_target > v_base then raise exception 'The target for "%" should be lower than now (%)', cause->>'title', v_base using errcode = '22023'; end if;
    if v_dir = 'up' and v_base is not null and v_target < v_base then raise exception 'The target for "%" should be higher than now (%)', cause->>'title', v_base using errcode = '22023'; end if;

    -- Money the target is worth over the review window, worked out from the target (not guessed)
    if v_base is null then
      v_expected := null;
    elsif v_metric in ('overdue_total', 'idle_stock_value') then
      v_expected := round(v_base - v_target, 2);
    elsif v_metric = 'gross_margin_pct' then
      select coalesce(sum(l.credit - l.debit), 0) / 90 * 30 into v_rev30
        from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id join accounting.accounts a on a.id = l.account_id
       where l.tenant_id = p_tenant and a.type = 'revenue' and e.source_type <> 'closing' and e.entry_date > current_date - 90 and e.entry_date <= current_date;
      v_expected := round((v_target - v_base) / 100 * v_rev30 * v_days / 30, 2);
    else
      v_expected := round((v_base - v_target) * v_days / 30, 2);
    end if;

    v_cat := coalesce(cause->>'category', 'operations');
    v_summary := left(format('%s Owner: %s. Due: %s. Target: %s from %s to %s%s. Success check: %s days after approval Getly measures %s again and records whether it worked.',
      cause->>'how', v_owner_name, to_char(v_due, 'DD Mon YYYY'), analytics.fix_metric_label(v_metric),
      coalesce(v_base::text, 'not measurable yet'), coalesce(v_target::text, '?'),
      case when v_expected is not null and v_expected > 0 then format(' (about %s %s over %s days)', v_expected, v_cur, v_days) else '' end,
      v_days, analytics.fix_metric_label(v_metric)), 2000);

    made := brain.add_proposal(p_tenant, jsonb_build_object(
      'title', left('Fix: ' || (cause->>'title'), 200),
      'category', v_cat,
      'summary', v_summary,
      'evidence', coalesce((select jsonb_agg(jsonb_build_object('fact', e->>'label' || coalesce(' (' || (e->>'note') || ')', ''),
                              'number', (e->>'amount')::numeric, 'source', coalesce(e->>'link', 'Fix profit')))
                            from (select e from jsonb_array_elements(cause->'evidence') e limit 6) z), '[]'::jsonb),
      'pros', jsonb_build_array(format('Found in your own books: %s %s in the last 12 months', cause->>'money', v_cur)),
      'cons', jsonb_build_array('Needs the owner to act; nothing changes in the app by itself'),
      'risks', case when v_metric = 'overtime_30d' then jsonb_build_array('Cutting overtime can slow work if there is no one else to cover')
                    when cause->>'key' in ('discounting', 'loss_customers', 'below_cost') then jsonb_build_array('Some customers may buy less after a price change')
                    else '[]'::jsonb end,
      'expected_impact', jsonb_build_object('metric', 'other', 'amount', greatest(coalesce(v_expected, 0), 0), 'currency', v_cur, 'timeframe_days', v_days),
      'effort', 'M',
      'actions', '[]'::jsonb,
      'source', 'fix_profit',
      'dedupe_key', left('fix:' || v_key, 200),
      'check_spec', jsonb_build_object('kind', 'fix_profit', 'metric', v_metric, 'param', v_param, 'baseline', v_base, 'target', v_target, 'review_days', v_days)));

    if coalesce((made->>'created')::boolean, false) then
      insert into analytics.fix_plan_items (tenant_id, proposal_id, cause_key, cause_title, metric, param, direction, baseline, target,
                                            expected_amount, currency, owner_id, due_on, review_days, created_by)
      values (p_tenant, (made->>'id')::uuid, v_key, left(cause->>'title', 200), v_metric, v_param, v_dir, v_base, v_target,
              v_expected, v_cur, v_owner, v_due, v_days, auth.uid());
      results := results || jsonb_build_object('key', v_key, 'created', true, 'proposal_id', made->>'id');
    else
      results := results || jsonb_build_object('key', v_key, 'created', false,
        'reason', case made->>'reason' when 'duplicate' then 'There is already an open idea for this cause on the Brain page.'
                                       when 'too_many_open' then 'The Brain already has 10 ideas waiting. Decide on some first.'
                                       else 'Could not add it.' end);
    end if;
  end loop;
  return jsonb_build_object('results', results);
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- Track: measure after the review window and record into brain.outcomes

create function analytics.fix_check_core(p_tenant uuid)
returns int language plpgsql security definer set search_path to '' as $$
declare r record; v numeric; v_verdict text; n int := 0; from_d date; to_d date;
begin
  for r in
    select f.*, p.executed_at, p.status from analytics.fix_plan_items f join brain.proposals p on p.id = f.proposal_id
     where f.tenant_id = p_tenant and f.checked_at is null and p.status = 'done' and p.executed_at is not null
       and p.executed_at + make_interval(days => f.review_days) <= now()
       and not exists (select 1 from brain.outcomes o where o.proposal_id = f.proposal_id)
     for update of f skip locked
  loop
    from_d := r.executed_at::date; to_d := (r.executed_at + make_interval(days => r.review_days))::date;
    v := analytics.fix_measure(p_tenant, r.metric, r.param, from_d, to_d);
    v_verdict := analytics.fix_verdict(r.direction, r.baseline, r.target, v);
    if v_verdict is null then
      update analytics.fix_plan_items set checked_at = now(), actual = v,
        check_note = 'Could not be measured: the books had no figures for this in the review window.' where id = r.id;
    else
      perform brain.record_outcome(r.proposal_id, left(r.metric, 60), r.baseline, v, v_verdict,
        left(format('%s went from %s to %s (target %s) in the %s days after approval.',
          initcap(analytics.fix_metric_label(r.metric)), r.baseline, v, r.target, r.review_days), 1000));
      update analytics.fix_plan_items set checked_at = now(), actual = v, verdict = v_verdict where id = r.id;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

create function analytics.fix_check(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object('checked', analytics.fix_check_core(p_tenant));
end $$;

-- Daily, for every company with plans waiting for their check
create function analytics.fix_check_all()
returns int language plpgsql security definer set search_path to '' as $$
declare t uuid; n int := 0;
begin
  for t in select distinct f.tenant_id from analytics.fix_plan_items f where f.checked_at is null loop
    begin
      n := n + analytics.fix_check_core(t);
    exception when others then
      raise warning 'fix_check_all % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

create function analytics.fix_track(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', f.id, 'proposal_id', f.proposal_id, 'title', p.title, 'cause_key', f.cause_key, 'cause_title', f.cause_title,
      'status', p.status, 'decided_at', p.decided_at, 'executed_at', p.executed_at, 'expires_at', p.expires_at,
      'owner', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email), 'due_on', f.due_on, 'review_days', f.review_days,
      'review_on', case when p.executed_at is not null then (p.executed_at + make_interval(days => f.review_days))::date end,
      'metric', f.metric, 'metric_label', analytics.fix_metric_label(f.metric), 'direction', f.direction,
      'baseline', f.baseline, 'target', f.target, 'expected_amount', f.expected_amount, 'currency', f.currency,
      'so_far', case when p.status = 'done' and p.executed_at is not null and f.checked_at is null
                     then analytics.fix_measure(p_tenant, f.metric, f.param, p.executed_at::date, least(current_date, (p.executed_at + make_interval(days => f.review_days))::date)) end,
      'checked_at', f.checked_at, 'actual', f.actual, 'verdict', f.verdict, 'check_note', f.check_note,
      'outcome', (select jsonb_build_object('verdict', o.verdict, 'value', o.value, 'baseline', o.baseline, 'note', o.note, 'measured_at', o.measured_at)
                    from brain.outcomes o where o.proposal_id = f.proposal_id))
      order by f.created_at desc)
    from analytics.fix_plan_items f join brain.proposals p on p.id = f.proposal_id left join auth.users u on u.id = f.owner_id
   where f.tenant_id = p_tenant), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- Grants: callable ones to signed-in users (each checks the role); helpers stay private
revoke all on function analytics.fix_num(jsonb, text, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function analytics.fix_metric_label(text) from public, anon, authenticated;
revoke all on function analytics.fix_base(uuid) from public, anon, authenticated;
revoke all on function analytics.fix_project(jsonb, jsonb) from public, anon, authenticated;
revoke all on function analytics.fix_diagnose_core(uuid) from public, anon, authenticated;
revoke all on function analytics.fix_measure(uuid, text, uuid, date, date) from public, anon, authenticated;
revoke all on function analytics.fix_verdict(text, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function analytics.fix_check_core(uuid) from public, anon, authenticated;
revoke all on function analytics.fix_check_all() from public, anon, authenticated;

revoke all on function analytics.fix_simulate(uuid, jsonb) from public, anon;
revoke all on function analytics.fix_scenario_save(uuid, text, jsonb) from public, anon;
revoke all on function analytics.fix_scenarios(uuid) from public, anon;
revoke all on function analytics.fix_scenario_compare(uuid, uuid[]) from public, anon;
revoke all on function analytics.fix_scenario_delete(uuid, uuid) from public, anon;
revoke all on function analytics.fix_diagnose(uuid) from public, anon;
revoke all on function analytics.fix_owners(uuid) from public, anon;
revoke all on function analytics.fix_plan_create(uuid, jsonb) from public, anon;
revoke all on function analytics.fix_check(uuid) from public, anon;
revoke all on function analytics.fix_track(uuid) from public, anon;
grant execute on function analytics.fix_simulate(uuid, jsonb) to authenticated;
grant execute on function analytics.fix_scenario_save(uuid, text, jsonb) to authenticated;
grant execute on function analytics.fix_scenarios(uuid) to authenticated;
grant execute on function analytics.fix_scenario_compare(uuid, uuid[]) to authenticated;
grant execute on function analytics.fix_scenario_delete(uuid, uuid) to authenticated;
grant execute on function analytics.fix_diagnose(uuid) to authenticated;
grant execute on function analytics.fix_owners(uuid) to authenticated;
grant execute on function analytics.fix_plan_create(uuid, jsonb) to authenticated;
grant execute on function analytics.fix_check(uuid) to authenticated;
grant execute on function analytics.fix_track(uuid) to authenticated;
grant execute on function analytics.fix_check_all() to service_role;

-- Daily success checks at 03:40 UTC
select cron.schedule('fix-profit-checks', '40 3 * * *', 'select analytics.fix_check_all()');
