-- 1633: fixes for known bugs on the live system (founder-approved bug fix; replaces two existing functions).
--  1. procure.supplier_scorecard showed made-up numbers (quality always 95, price variance 0, no quotes or returns,
--     lead time 30, score = on_time*0.5 + 95*0.3 + 100*0.2, and "on time" meant "the bill is not overdue yet").
--     It now works every figure out from the company's own records over the last 12 months, shows NULL
--     ("not enough data") where there is nothing to go on, and the score combines only the measures that have data
--     (score_basis says which, not_enough_data says which are missing). Same columns in the same order as before
--     (so current pages keep working), plus new columns at the end. The return type grows, so it is dropped and
--     re-created inside this migration's transaction.
--  2. procure.on_order crashed on a purchase order (or linked bill) line whose quantity is not a number, which
--     broke the whole replenishment plan. Bad quantities are now left out (same results for valid data), and
--     procure.on_order_skipped says how many lines were left out and on which orders.
--  3. Server jobs with no signed-in person (bills arriving by email/WhatsApp, the scheduled morning email) could only
--     use the platform AI key. accounting.ai_srv_begin / ai_srv_record give them the same per-company opt-in check
--     and metering as core.ai_begin / core.ai_record. Service role only.
-- Undo: supabase/rollback/1633_known_bug_fixes_down.sql (restores the exact previous definitions).

-- ---------------------------------------------------------------------------------------------------------------
-- 2. Safe quantities
-- A text value as a number, or NULL when it is missing, not a number, NaN or infinite. Internal helper.
create or replace function procure.safe_qty(p text)
  returns numeric
  language plpgsql immutable
  set search_path to ''
as $$
declare v numeric;
begin
  if p is null or not pg_input_is_valid(p, 'numeric') then return null; end if;
  v := p::numeric;
  if v = 'NaN'::numeric or v = 'Infinity'::numeric or v = '-Infinity'::numeric then return null; end if;
  return v;
end $$;
revoke all on function procure.safe_qty(text) from public, anon, authenticated;

-- Same query as before; quantities go through procure.safe_qty and a line_items value that is not a list is skipped.
create or replace function procure.on_order(p_tenant uuid)
  returns table(item_id uuid, quantity numeric)
  language sql
  stable security definer
  set search_path to ''
as $function$
  WITH pol AS (
    SELECT p.id AS po, (l->>'item_id')::uuid AS item_id, sum(procure.safe_qty(l->>'quantity')) AS q
    FROM accounting.purchase_orders p,
      jsonb_array_elements(CASE WHEN jsonb_typeof(p.line_items) = 'array' THEN p.line_items ELSE '[]'::jsonb END) l
    WHERE p.tenant_id = p_tenant AND p.status IN ('draft', 'pending', 'approved', 'billed') AND procure.is_uuid(l->>'item_id')
    GROUP BY 1, 2
  ), rec AS (
    SELECT rc.po_id AS po, rl.item_id, sum(rl.quantity - rl.rejected) AS q
    FROM procure.receipt_lines rl JOIN procure.receipts rc ON rc.id = rl.receipt_id WHERE rc.tenant_id = p_tenant GROUP BY 1, 2
  ), bil AS (
    SELECT b.po_id AS po, (l->>'item_id')::uuid AS item_id, sum(procure.safe_qty(l->>'quantity')) AS q
    FROM accounting.bills b,
      jsonb_array_elements(CASE WHEN jsonb_typeof(b.line_items) = 'array' THEN b.line_items ELSE '[]'::jsonb END) l
    WHERE b.tenant_id = p_tenant AND b.po_id IS NOT NULL AND b.status IN ('open', 'partial', 'paid') AND procure.is_uuid(l->>'item_id')
    GROUP BY 1, 2
  )
  SELECT pol.item_id, sum(greatest(pol.q - greatest(coalesce(rec.q, 0), coalesce(bil.q, 0)), 0))
  FROM pol LEFT JOIN rec ON rec.po = pol.po AND rec.item_id = pol.item_id LEFT JOIN bil ON bil.po = pol.po AND bil.item_id = pol.item_id
  GROUP BY 1
$function$;

-- How many order/bill lines on_order had to leave out because the quantity is not a number, and where they are.
create or replace function procure.on_order_skipped(p_tenant uuid)
  returns jsonb
  language plpgsql
  stable security definer
  set search_path to ''
as $$
declare r jsonb;
begin
  perform procure.require_read(p_tenant);
  with bad as (
    select 'order'::text as kind, coalesce(p.po_number, left(p.id::text, 8)) as ref
    from accounting.purchase_orders p,
      jsonb_array_elements(case when jsonb_typeof(p.line_items) = 'array' then p.line_items else '[]'::jsonb end) l
    where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved', 'billed') and procure.is_uuid(l->>'item_id')
      and l->>'quantity' is not null and procure.safe_qty(l->>'quantity') is null
    union all
    select 'bill', coalesce(b.bill_number, left(b.id::text, 8))
    from accounting.bills b,
      jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) l
    where b.tenant_id = p_tenant and b.po_id is not null and b.status in ('open', 'partial', 'paid') and procure.is_uuid(l->>'item_id')
      and l->>'quantity' is not null and procure.safe_qty(l->>'quantity') is null
  )
  select jsonb_build_object(
    'lines', count(*),
    'orders', coalesce(jsonb_agg(distinct ref) filter (where kind = 'order'), '[]'::jsonb),
    'bills', coalesce(jsonb_agg(distinct ref) filter (where kind = 'bill'), '[]'::jsonb))
  into r from bad;
  return r;
end $$;
revoke all on function procure.on_order_skipped(uuid) from public, anon;
grant execute on function procure.on_order_skipped(uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- 1. Honest supplier scorecard (last 12 months)
--  on time       deliveries (goods receipts) on or before the date the supplier promised, else the order's expected
--                date, else order date + the supplier's lead time. Deliveries with none of these are not judged.
--  returns       units rejected at goods-in plus units sent back on shipped supplier returns, as a share of units
--                received (goods receipts; bill quantities when no receipts are recorded). quality_score = 100 - that.
--  price         each priced order line against the average price this supplier charged for the same item (or the
--                same description when the line has no item) on earlier orders, weighted by quantity.
--  quotes        quotes received and won; response rate = invitations answered, counting only RFQs that are closed
--                or past their due date, or that the supplier already answered.
--  score         0-100 from on time (50%), returns (30%, minus 5 points per 1% returned) and price (20%, minus 5
--                points per 1% above earlier prices); weights re-spread over the measures that have data.
drop function procure.supplier_scorecard(uuid);
create function procure.supplier_scorecard(p_tenant uuid)
  returns table(vendor_id uuid, name text, score numeric, on_time_pct numeric, quality_score numeric, price_variance_pct numeric,
    lead_days integer, observed_lead_days numeric, deliveries bigint, orders bigint, spend numeric, rejected bigint, received bigint,
    quotes bigint, quotes_won bigint, risk_level text, last_delivery date, notes text,
    return_pct numeric, timed_deliveries bigint, on_time_deliveries bigint, units_returned bigint, quality_from text,
    price_lines bigint, quotes_invited bigint, quote_response_pct numeric, score_basis text, not_enough_data text)
  language plpgsql
  stable security definer
  set search_path to ''
as $function$
#variable_conflict use_column
declare since date := current_date - 365;
begin
  perform procure.require_read(p_tenant);
  return query
  with sup as (
    select v.id as vid, v.name as vname, t.lead_days as terms_lead, t.notes as terms_notes
    from accounting.vendors v
    left join procure.vendor_terms t on t.vendor_id = v.id and t.tenant_id = p_tenant
    where v.tenant_id = p_tenant and v.is_active
  ), po as (
    select p.id as po_id, p.vendor_id as vid, p.order_date, p.created_at as made_at, p.line_items as lines,
      coalesce(p.supplier_promised_date, p.expected_date, p.order_date + t.lead_days) as due_on
    from accounting.purchase_orders p
    left join procure.vendor_terms t on t.vendor_id = p.vendor_id and t.tenant_id = p_tenant
    where p.tenant_id = p_tenant and p.status not in ('draft', 'rejected', 'cancelled')
  ), dlv as (
    select po.vid, count(*) as n, count(*) filter (where po.due_on is not null) as timed,
      count(*) filter (where r.received_on <= po.due_on) as on_time_n
    from procure.receipts r join po on po.po_id = r.po_id
    where r.tenant_id = p_tenant and r.received_on > since
    group by 1
  ), lastdlv as (
    select p.vendor_id as vid, max(r.received_on) as last_on
    from procure.receipts r join accounting.purchase_orders p on p.id = r.po_id
    where r.tenant_id = p_tenant
    group by 1
  ), ld as (
    select po.vid, round(avg(f.first_on - po.order_date), 1) as days
    from po join lateral (select min(r.received_on) as first_on from procure.receipts r where r.po_id = po.po_id) f on f.first_on is not null
    where po.order_date > since
    group by 1
  ), un as (
    select po.vid, sum(rl.quantity) as got, sum(rl.rejected) as rej
    from procure.receipt_lines rl join procure.receipts r on r.id = rl.receipt_id join po on po.po_id = r.po_id
    where r.tenant_id = p_tenant and r.received_on > since
    group by 1
  ), bu as (
    select b.vendor_id as vid, sum(procure.safe_qty(l->>'quantity')) filter (where procure.safe_qty(l->>'quantity') > 0) as got
    from accounting.bills b,
      jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) l
    where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date > since
    group by 1
  ), rt as (
    select sr.vendor_id as vid, sum(srl.quantity) as n
    from inventory.supplier_returns sr join inventory.supplier_return_lines srl on srl.return_id = sr.id
    where sr.tenant_id = p_tenant and sr.status = 'shipped' and coalesce(sr.shipped_on, sr.created_at::date) > since
    group by 1
  ), pl as (
    select po.vid, po.po_id, po.order_date, po.made_at,
      coalesce(case when procure.is_uuid(x.l->>'item_id') then lower(x.l->>'item_id') end,
        'd:' || nullif(lower(btrim(x.l->>'description')), '')) as k,
      procure.safe_qty(x.l->>'quantity') as q, procure.safe_qty(x.l->>'unit_price') as unit_price
    from po, jsonb_array_elements(case when jsonb_typeof(po.lines) = 'array' then po.lines else '[]'::jsonb end) x(l)
  ), plv as (
    select * from pl where pl.k is not null and pl.q > 0 and pl.unit_price > 0
  ), cmp as (
    select a.vid, a.q, a.unit_price,
      (select avg(b.unit_price) from plv b
        where b.vid = a.vid and b.k = a.k and (b.order_date, b.made_at, b.po_id) < (a.order_date, a.made_at, a.po_id)) as prev_avg
    from plv a where a.order_date > since
  ), pv as (
    select cmp.vid, count(*) as n, round(100 * sum((cmp.unit_price - cmp.prev_avg) * cmp.q) / nullif(sum(cmp.prev_avg * cmp.q), 0), 2) as var
    from cmp where cmp.prev_avg is not null
    group by 1
  ), qt as (
    select q.vendor_id as vid, count(*) as n,
      count(*) filter (where exists (select 1 from procure.rfqs f where f.awarded_quote_id = q.id)) as won
    from procure.quotes q
    where q.tenant_id = p_tenant and coalesce(q.received_on, q.created_at::date) > since
    group by 1
  ), inv as (
    select rv.vendor_id as vid, count(*) as n,
      count(*) filter (where exists (select 1 from procure.quotes q where q.rfq_id = rv.rfq_id and q.vendor_id = rv.vendor_id)) as answered
    from procure.rfq_vendors rv join procure.rfqs f on f.id = rv.rfq_id
    where rv.tenant_id = p_tenant and f.status <> 'cancelled' and coalesce(rv.invited_at::date, f.created_at::date) > since
      and (f.status <> 'open' or f.due_date < current_date
        or exists (select 1 from procure.quotes q where q.rfq_id = rv.rfq_id and q.vendor_id = rv.vendor_id))
    group by 1
  ), sp as (
    select b.vendor_id as vid, sum(coalesce(b.base_amount, b.amount)) as amt
    from accounting.bills b
    where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date > since
    group by 1
  ), od as (
    select po.vid, count(*) as n from po where po.order_date > since group by 1
  ), m as (
    select sup.vid, sup.vname, sup.terms_lead, sup.terms_notes,
      case when dlv.timed > 0 then round(100.0 * dlv.on_time_n / dlv.timed, 1) end as ontime,
      coalesce(dlv.n, 0) as dlv_n, coalesce(dlv.timed, 0) as dlv_timed, coalesce(dlv.on_time_n, 0) as dlv_ok,
      ld.days as seen_lead, lastdlv.last_on,
      case when un.got > 0 then un.got when bu.got > 0 then bu.got end as got_units,
      case when un.got > 0 then 'receipts' when bu.got > 0 then 'bills' end as got_from,
      case when un.got > 0 then coalesce(un.rej, 0) else 0 end as rej_units,
      coalesce(rt.n, 0) as ret_units,
      pv.var, coalesce(pv.n, 0) as pv_n,
      coalesce(qt.n, 0) as qt_n, coalesce(qt.won, 0) as qt_won,
      coalesce(inv.n, 0) as inv_n, case when inv.n > 0 then round(100.0 * inv.answered / inv.n, 1) end as resp,
      coalesce(sp.amt, 0)::numeric as spent, coalesce(od.n, 0) as od_n
    from sup
    left join dlv on dlv.vid = sup.vid left join lastdlv on lastdlv.vid = sup.vid left join ld on ld.vid = sup.vid
    left join un on un.vid = sup.vid left join bu on bu.vid = sup.vid left join rt on rt.vid = sup.vid
    left join pv on pv.vid = sup.vid left join qt on qt.vid = sup.vid left join inv on inv.vid = sup.vid
    left join sp on sp.vid = sup.vid left join od on od.vid = sup.vid
  ), m2 as (
    select m.*, case when m.got_units > 0 then least(100, round(100.0 * (m.rej_units + m.ret_units) / m.got_units, 1)) end as retpct
    from m
  ), m3 as (
    select m2.*,
      case when m2.retpct is not null then greatest(0, 100 - 5 * m2.retpct) end as q_part,
      case when m2.var is not null then greatest(0, least(100, 100 - 5 * greatest(m2.var, 0))) end as p_part
    from m2
  ), m4 as (
    select m3.*,
      round((coalesce(m3.ontime * 50, 0) + coalesce(m3.q_part * 30, 0) + coalesce(m3.p_part * 20, 0))
        / nullif((case when m3.ontime is not null then 50 else 0 end) + (case when m3.q_part is not null then 30 else 0 end)
          + (case when m3.p_part is not null then 20 else 0 end), 0), 1) as sc
    from m3
  )
  select m4.vid, m4.vname, m4.sc, m4.ontime,
    case when m4.retpct is not null then 100 - m4.retpct end,
    m4.var, m4.terms_lead, m4.seen_lead, m4.dlv_n, m4.od_n, m4.spent,
    round(m4.rej_units + m4.ret_units)::bigint, round(coalesce(m4.got_units, 0))::bigint,
    m4.qt_n, m4.qt_won,
    case when m4.sc is null then null
      when m4.sc < 70 or m4.ontime < 85 then 'red'
      when m4.sc < 85 or m4.ontime < 90 then 'yellow'
      else 'green' end,
    m4.last_on, m4.terms_notes,
    m4.retpct, m4.dlv_timed, m4.dlv_ok, round(m4.ret_units)::bigint, m4.got_from,
    m4.pv_n, m4.inv_n, m4.resp,
    nullif(concat_ws(', ', case when m4.ontime is not null then 'on time' end, case when m4.q_part is not null then 'returns' end,
      case when m4.p_part is not null then 'price' end), ''),
    nullif(concat_ws(', ', case when m4.ontime is null then 'on time' end, case when m4.q_part is null then 'returns' end,
      case when m4.p_part is null then 'price' end, case when m4.resp is null then 'quote response' end), '')
  from m4
  order by m4.sc desc nulls last, m4.vname;
end $function$;
revoke all on function procure.supplier_scorecard(uuid) from public, anon;
grant execute on function procure.supplier_scorecard(uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- 3. AI opt-in for server jobs with no signed-in person (service role only)
-- Same answer as core.ai_begin, without the membership check (there is no person; the server picked the company).
create or replace function accounting.ai_srv_begin(p_tenant uuid, p_feature text)
  returns jsonb
  language plpgsql
  stable security definer
  set search_path to ''
as $$
declare s core.ai_settings; spent numeric;
begin
  if p_tenant is null then raise exception 'Company is required'; end if;
  if p_feature is null or p_feature !~ '^[a-z_]{2,40}$' then raise exception 'Bad feature name'; end if;
  select * into s from core.ai_settings where tenant_id = p_tenant;
  if s.mode is null or s.mode = 'off' then
    return jsonb_build_object('allowed', false, 'reason', 'off', 'can_manage', false);
  end if;
  if s.mode = 'getly' and core.ai_billing_block(p_tenant) is not null then
    return jsonb_build_object('allowed', false, 'reason', 'billing_' || core.ai_billing_block(p_tenant), 'can_manage', false);
  end if;
  spent := (core.ai_month_spend(p_tenant)->>'counted')::numeric;
  if spent >= s.monthly_cap_usd then
    return jsonb_build_object('allowed', false, 'reason', 'cap', 'cap', s.monthly_cap_usd, 'spent', spent, 'can_manage', false);
  end if;
  return jsonb_build_object('allowed', true, 'mode', s.mode, 'model', 'claude-haiku-5-5',
    'key_cipher', case when s.mode = 'own_key' then s.key_cipher end, 'left', round(s.monthly_cap_usd - spent, 4));
end $$;
revoke all on function accounting.ai_srv_begin(uuid, text) from public, anon, authenticated;
grant execute on function accounting.ai_srv_begin(uuid, text) to service_role;

-- Same metering as core.ai_record; no person, so user_id is left empty.
create or replace function accounting.ai_srv_record(p_tenant uuid, p_feature text, p_model text, p_input integer, p_output integer)
  returns jsonb
  language plpgsql
  security definer
  set search_path to ''
as $$
declare s core.ai_settings; p core.ai_prices; cost numeric; long boolean;
begin
  if p_input is null or p_output is null or p_input < 0 or p_output < 0 or p_input > 2000000 or p_output > 200000 then
    raise exception 'Bad token counts';
  end if;
  if p_feature is null or p_feature !~ '^[a-z_]{2,40}$' then raise exception 'Bad feature name'; end if;
  select * into s from core.ai_settings where tenant_id = p_tenant;
  if s.mode is null or s.mode = 'off' then raise exception 'AI is off for this company'; end if;
  select * into p from core.ai_prices where model = p_model;
  if p.model is null then raise exception 'Unknown model'; end if;
  long := p.long_from is not null and p_input > p.long_from;
  cost := (p_input * case when long then coalesce(p.long_input_per_mtok, p.input_per_mtok) else p.input_per_mtok end
         + p_output * case when long then coalesce(p.long_output_per_mtok, p.output_per_mtok) else p.output_per_mtok end) / 1000000.0;
  insert into core.ai_usage(tenant_id, user_id, feature, mode, model, input_tokens, output_tokens, provider_cost_usd, charge_usd)
  values (p_tenant, null, p_feature, s.mode, p_model, p_input, p_output, cost,
          case when s.mode = 'getly' then cost * p.markup else 0 end);
  return jsonb_build_object('success', true, 'charge', case when s.mode = 'getly' then round(cost * p.markup, 6) else 0 end);
end $$;
revoke all on function accounting.ai_srv_record(uuid, text, text, integer, integer) from public, anon, authenticated;
grant execute on function accounting.ai_srv_record(uuid, text, text, integer, integer) to service_role;

notify pgrst, 'reload schema';
