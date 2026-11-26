-- 1109: Cost cut plan. Everything the company spent in the last 12 months (supplier bill lines and direct expenses,
-- plus payroll as one line for context), grouped by category and supplier, and the savings the books themselves prove:
--   price_rise     the same item (stock item, or same description from the same supplier) bought at a higher price
--                  than the lowest paid in the year: the extra paid above that lowest price
--   cheaper_source the same stock item bought from two or more suppliers: the extra paid above the cheapest one's price
--   duplicates     two bills from one supplier for the same amount within 7 days: the later one may be paid twice
--   penalties      late fees, penalties, interest and surcharges on bill lines and expenses
-- And two "review" lists with no saving claimed (no made-up percentages): recurring costs billed in 3+ months, and
-- categories split across 3+ suppliers. No AI, no outside data.
--
-- API: analytics.cost_cut_plan(p_tenant) -> jsonb (owner, admin, accountant; CEO view gate)

-- One row per thing bought in the window, in the base currency: supplier bill lines and direct expenses. Lines on
-- accounts that are not purchases (exchange differences, bad debts, depreciation, stock adjustments, payroll, rounding)
-- are left out; payroll is shown on its own.
create or replace function intelligence.cc_spend(p_tenant uuid, p_from date)
returns table(src text, bill_id uuid, vendor text, category text, descr text, item_id uuid, qty numeric, amt numeric, d date)
language sql stable security definer set search_path = '' as $$
  select 'bill', b.id, coalesce(v.name, 'Unknown supplier'), coalesce(a.name, 'Uncategorised'),
         left(nullif(btrim(x->>'description'), ''), 160),
         case when x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (x->>'item_id')::uuid end,
         nullif(case when x->>'quantity' ~ '^-?[0-9.]+$' then (x->>'quantity')::numeric end, 0),
         coalesce(case when x->>'amount' ~ '^-?[0-9.]+$' then (x->>'amount')::numeric end,
                  coalesce(case when x->>'quantity' ~ '^-?[0-9.]+$' then (x->>'quantity')::numeric end, 1) * coalesce(case when x->>'unit_price' ~ '^-?[0-9.]+$' then (x->>'unit_price')::numeric end, 0))
           * coalesce(nullif(b.base_amount, 0) / nullif(b.amount, 0), coalesce(nullif(b.exchange_rate, 0), 1)),
         b.bill_date
  from accounting.bills b
  left join accounting.vendors v on v.id = b.vendor_id
  cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
  left join accounting.accounts a on a.tenant_id = p_tenant and x->>'account_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and a.id = (x->>'account_id')::uuid
  where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date > p_from
    and coalesce(a.name, '') !~* '(exchange|foreign currency|fx gain|fx loss|bad debt|doubtful|depreciation|amorti[sz]|stock adjust|inventory adjust|payroll|salar|wage|rounding|write.?off|suspense)'
  union all
  select 'expense', null, 'Paid directly', coalesce(a.name, nullif(btrim(e.category), ''), 'Uncategorised'), left(nullif(btrim(e.description), ''), 160),
         null, null, e.amount, coalesce(e.expense_date, e.created_at::date)
  from accounting.expenses e left join accounting.accounts a on a.id = e.account_id and a.tenant_id = p_tenant
  where e.tenant_id = p_tenant and coalesce(e.expense_date, e.created_at::date) > p_from and e.amount > 0
    and coalesce(a.name, e.category, '') !~* '(exchange|foreign currency|fx gain|fx loss|bad debt|doubtful|depreciation|amorti[sz]|stock adjust|inventory adjust|payroll|salar|wage|rounding|write.?off|suspense)' $$;
revoke all on function intelligence.cc_spend(uuid, date) from public, anon, authenticated;

create or replace function intelligence.cost_cut_core(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  y0 date := p_today - 365;
  total numeric; payroll numeric; categories jsonb; vendors jsonb; tail jsonb;
  f_price jsonb; f_source jsonb; f_dup jsonb; f_pen jsonb; r_recur jsonb; r_frag jsonb;
  s_price numeric; s_source numeric; s_dup numeric; s_pen numeric;
begin
  select coalesce(sum(amt), 0) into total from intelligence.cc_spend(p_tenant, y0);
  select coalesce(sum(gross + coalesce(employer_costs, 0)), 0) into payroll from hr.pay_runs
   where tenant_id = p_tenant and status in ('approved', 'paid') and period_end > y0;

  -- Where the money goes
  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'spend', round(s, 2), 'share', round(s / nullif(total, 0) * 100, 1), 'suppliers', n) order by s desc), '[]'::jsonb)
    into categories from (select category, sum(amt) s, count(distinct vendor) n from intelligence.cc_spend(p_tenant, y0) group by category order by sum(amt) desc limit 12) z;
  select coalesce(jsonb_agg(jsonb_build_object('supplier', vendor, 'spend', round(s, 2), 'share', round(s / nullif(total, 0) * 100, 1), 'bills', n) order by s desc), '[]'::jsonb)
    into vendors from (select vendor, sum(amt) s, count(distinct bill_id) n from intelligence.cc_spend(p_tenant, y0) where src = 'bill' group by vendor order by sum(amt) desc limit 10) z;
  select jsonb_build_object('suppliers', count(*), 'spend', round(coalesce(sum(s), 0), 2), 'bills', coalesce(sum(n), 0)) into tail
    from (select vendor, sum(amt) s, count(distinct bill_id) n from intelligence.cc_spend(p_tenant, y0) where src = 'bill' group by vendor) z where s < total * 0.01;

  -- 1. Price rises: same thing, same supplier (or same stock item), paid more than the year's lowest unit price
  with units as (
    select vendor || '|' || coalesce(item_id::text, lower(descr)) k, coalesce(descr, 'Item') descr, vendor, qty, amt / qty unit, amt, d
    from intelligence.cc_spend(p_tenant, y0) where src = 'bill' and qty > 0 and amt > 0 and (item_id is not null or descr is not null)),
  low as (select k, min(unit) lo, count(*) buys from units group by k having count(*) >= 2),
  extra as (select u.k, min(u.descr) descr, min(u.vendor) vendor, l.lo, max(u.unit) hi, sum((u.unit - l.lo) * u.qty) over_paid
            from units u join low l on l.k = u.k where u.unit > l.lo * 1.03 group by u.k, l.lo)
  select coalesce(sum(over_paid), 0), coalesce(jsonb_agg(jsonb_build_object('item', descr, 'supplier', vendor, 'lowest', round(lo, 2), 'highest', round(hi, 2),
           'rise_pct', round((hi / lo - 1) * 100, 1), 'extra', round(over_paid, 2)) order by over_paid desc) filter (where over_paid > 0), '[]'::jsonb)
    into s_price, f_price from extra;

  -- 2. Cheaper source: one stock item bought from 2+ suppliers
  with units as (select item_id, coalesce(descr, 'Item') descr, vendor, qty, amt / qty unit, min(amt / qty) over (partition by item_id, vendor) vendor_low
                from intelligence.cc_spend(p_tenant, y0) where src = 'bill' and item_id is not null and qty > 0 and amt > 0),
  byv as (select item_id, vendor, sum(qty * unit) / sum(qty) avg_unit from units group by item_id, vendor),
  best as (select distinct on (item_id) item_id, vendor best_vendor, avg_unit best_unit from byv order by item_id, avg_unit),
  multi as (select item_id from byv group by item_id having count(*) >= 2),
  extra as (select u.item_id, min(u.descr) descr, b.best_vendor, b.best_unit, sum((least(u.unit, u.vendor_low) - b.best_unit) * u.qty) over_paid
            from units u join best b on b.item_id = u.item_id join multi m on m.item_id = u.item_id
            where u.vendor <> b.best_vendor and least(u.unit, u.vendor_low) > b.best_unit group by u.item_id, b.best_vendor, b.best_unit)
  select coalesce(sum(over_paid), 0), coalesce(jsonb_agg(jsonb_build_object('item', descr, 'cheapest_supplier', best_vendor, 'cheapest_price', round(best_unit, 2),
           'extra', round(over_paid, 2)) order by over_paid desc), '[]'::jsonb)
    into s_source, f_source from extra;

  -- 3. Possible duplicate bills
  with bl as (select b.id, b.bill_number, b.vendor_id, coalesce(v.name, 'Unknown supplier') vendor, b.amount,
                     coalesce(nullif(b.base_amount, 0), b.amount * coalesce(nullif(b.exchange_rate, 0), 1)) bb, b.bill_date
              from accounting.bills b left join accounting.vendors v on v.id = b.vendor_id
              where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date > y0 and b.amount > 0),
  pairs as (select l.id, l.vendor, l.bill_number later_no, e.bill_number earlier_no, l.bb, l.bill_date, e.bill_date earlier_date
            from bl l join bl e on e.vendor_id is not distinct from l.vendor_id and e.amount = l.amount and e.id <> l.id
              and (e.bill_date < l.bill_date or (e.bill_date = l.bill_date and e.id < l.id)) and l.bill_date - e.bill_date <= 7)
  select coalesce(sum(bb), 0), coalesce(jsonb_agg(jsonb_build_object('supplier', vendor, 'bill', coalesce(later_no, 'no number'), 'looks_like', coalesce(earlier_no, 'no number'),
           'amount', round(bb, 2), 'days_apart', bill_date - earlier_date) order by bb desc), '[]'::jsonb)
    into s_dup, f_dup from (select distinct on (id) * from pairs order by id, earlier_date desc) p;

  -- 4. Late fees, penalties, interest and surcharges
  select coalesce(sum(amt), 0), coalesce(jsonb_agg(jsonb_build_object('supplier', vendor, 'what', descr, 'amount', round(amt, 2), 'date', d) order by amt desc), '[]'::jsonb)
    into s_pen, f_pen from (select * from intelligence.cc_spend(p_tenant, y0) where descr ~* '(late (payment )?(fee|charge)|penalt|interest|surcharge|overdue|fine\M|reconnection)' order by amt desc limit 50) p;

  -- Review: recurring costs (same supplier billed in 3+ different months)
  select coalesce(jsonb_agg(jsonb_build_object('supplier', vendor, 'months', months, 'yearly', round(s, 2), 'monthly', round(s / months, 2)) order by s desc), '[]'::jsonb)
    into r_recur from (select vendor, count(distinct date_trunc('month', d)) months, sum(amt) s from intelligence.cc_spend(p_tenant, y0) where src = 'bill' group by vendor
                       having count(distinct date_trunc('month', d)) >= 3 order by sum(amt) desc limit 15) z;
  -- Review: categories bought from 3+ suppliers
  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'suppliers', n, 'spend', round(s, 2), 'names', names) order by s desc), '[]'::jsonb)
    into r_frag from (select category, count(distinct vendor) n, sum(amt) s, (array_agg(distinct vendor))[1:6] names from intelligence.cc_spend(p_tenant, y0) where src = 'bill' group by category
                      having count(distinct vendor) >= 3 order by sum(amt) desc limit 10) z;

  return jsonb_build_object(
    'base', base, 'as_of', p_today, 'enough_data', total > 0,
    'totals', jsonb_build_object('spend', round(total, 2), 'payroll', round(payroll, 2), 'savings', round(s_price + s_source + s_dup + s_pen, 2),
      'savings_pct', round((s_price + s_source + s_dup + s_pen) / nullif(total, 0) * 100, 1),
      'suppliers', (select count(distinct vendor) from intelligence.cc_spend(p_tenant, y0) where src = 'bill'), 'review_recurring', (select coalesce(sum((r->>'yearly')::numeric), 0) from jsonb_array_elements(r_recur) r)),
    'categories', categories, 'suppliers', vendors, 'tail', tail,
    'findings', jsonb_build_array(
      jsonb_build_object('key', 'price_rise', 'title', 'Paying more than you used to for the same thing', 'money', round(s_price, 2), 'list', f_price,
        'how', 'Each item bought twice or more from the same supplier: the extra paid above the lowest price that supplier charged you in the year (rises under 3% are ignored).',
        'actions', jsonb_build_array('Ask each supplier below to go back to the lowest price you paid', 'Agree a fixed price for 12 months on your top items', 'Get one other quote before accepting a rise')),
      jsonb_build_object('key', 'cheaper_source', 'title', 'Buying the same item from a dearer supplier', 'money', round(s_source, 2), 'list', f_source,
        'how', 'Stock items bought from two or more suppliers: the gap between each dearer supplier''s own lowest price and the cheapest supplier''s average price (price rises are counted above, not twice).',
        'actions', jsonb_build_array('Buy these items from the cheapest supplier', 'Or ask the dearer supplier to match the price')),
      jsonb_build_object('key', 'duplicates', 'title', 'Bills that may have been entered twice', 'money', round(s_dup, 2), 'list', f_dup,
        'how', 'Two bills from the same supplier for exactly the same amount within 7 days. Some will be genuine repeat orders: check each one.',
        'actions', jsonb_build_array('Check each pair against the supplier statement', 'Ask for a credit note for any real duplicate', 'Turn on bill approval so a second person checks new bills')),
      jsonb_build_object('key', 'penalties', 'title', 'Late fees, penalties and interest', 'money', round(s_pen, 2), 'list', f_pen,
        'how', 'Bill lines and expenses described as late fees, penalties, interest, surcharges or fines.',
        'actions', jsonb_build_array('Schedule bills to be paid on their due date', 'Ask suppliers to waive first-time late fees', 'Set reminders for tax and utility due dates'))),
    'review', jsonb_build_object('recurring', r_recur, 'fragmented', r_frag));
end $$;
revoke all on function intelligence.cost_cut_core(uuid, date) from public, anon, authenticated;

create or replace function analytics.cost_cut_plan(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return intelligence.cost_cut_core(p_tenant, current_date);
end $$;
revoke all on function analytics.cost_cut_plan(uuid) from public, anon;
grant execute on function analytics.cost_cut_plan(uuid) to authenticated;

notify pgrst, 'reload schema';
