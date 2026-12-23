-- 9350 More ways to pay commission: ladders, fixed amounts, a share of the profit, and a bonus for a first order.
--
-- Extends the rules of 8905 (HR > Commissions). A rule now says how it pays; every existing rule stays a percentage of the sale, so
-- nobody's pay changes by applying this file.
--   percent  a percentage of the sale before tax, as before
--   ladder   each part of a person's sales in a calendar month at its own rate: 2% of the first 10,000, 5% of the rest. The steps
--            count the sales the rule covers, on the day they earn. Every line shows the average rate this comes to, so the order of
--            the sales does not matter. Only whole months can be locked in, as with sales targets. A refund goes back at the average
--            rate its sale earned; a sale that turns up in a locked-in month earns what it adds to that month.
--   fixed    an amount per unit of a product, per booking, per field job or per invoice. When commission waits for the customer to
--            pay, each payment earns its share of it. A free booking earns it too; an invoice of 0 does not.
--   profit   a percentage of the sale less its cost. The cost is what the books took out of stock for that invoice, or else the
--            product's average cost, as in the margin reports. A sale without a known cost earns nothing and is marked; a sale below
--            cost earns nothing. Lines of an invoice without a cost (labour) are left out, except discounts, which lower the profit.
--            Goods given away on a van sale lower the profit of the goods sold with them.
--   first_order (what a rule covers) a fixed amount on top, once per customer, for the first invoice they pay in full, to whoever
--            earns on that sale. From the month the rule is made, switched back on or given to more people. If the money goes back, so does the bonus. The shared
--            walk-in customer never counts.
-- Each of them can also ask for a share of the sales target first (8905), except the bonus.
-- A refund or correction after locking in uses the rate the sale was locked in with; a fixed amount goes by how many were sold, and
-- more money for a sale on a ladder earns what it adds to its month.
-- Needs 8905. Rollback: supabase/rollback/9350_commission_ways_to_pay_down.sql

alter table hr.commission_rules add column if not exists pays text not null default 'percent';
alter table hr.commission_rules add column if not exists fixed_amount numeric;
alter table hr.commission_rules add column if not exists steps jsonb;
alter table hr.commission_rules add column if not exists bonus_from date;
alter table hr.commission_rules add column if not exists bonus_off date;
alter table hr.commission_rules drop constraint if exists commission_rules_pays_check;
alter table hr.commission_rules add constraint commission_rules_pays_check check (
  (case pays when 'percent' then true when 'profit' then true
            when 'fixed' then coalesce(fixed_amount > 0, false)
            when 'ladder' then coalesce(jsonb_typeof(steps) = 'array', false) else false end)
  and (applies_to <> 'first_order' or (pays = 'fixed' and bonus_from is not null)));
alter table hr.commission_rules drop constraint if exists commission_rules_applies_to_check;
alter table hr.commission_rules add constraint commission_rules_applies_to_check
  check (applies_to in ('all', 'products', 'services', 'item', 'service', 'field', 'invoices', 'first_order'));

-- These return more than before
drop function if exists hr.commission_lines(uuid, date, date);
drop function if exists hr.commission_catch_up(uuid, date, date);
drop function if exists hr.commission_invoice_sales(uuid, date, date);

-- What one unit cost: what the books took out of stock for the invoice, or else the average cost of the product
create or replace function hr.commission_item_cost(p_tenant uuid, p_invoice uuid, p_item uuid)
returns numeric language plpgsql stable security definer set search_path to '' as $$
declare v_cost numeric;
begin
  if p_item is null then return null; end if;
  if p_invoice is not null then
    select nullif(sum(m.cost) / nullif(sum(m.change), 0), 0) into v_cost from inventory.movements m
     where m.invoice_id = p_invoice and m.item_id = p_item and m.tenant_id = p_tenant;
  end if;
  if v_cost is null then
    select nullif(i.avg_cost, 0) into v_cost from inventory.items i where i.id = p_item and i.tenant_id = p_tenant;
  end if;
  return v_cost;
end $$;

-- Working it out --------------------------------------------------------------------------------------------------------

-- What a line cost, in the company's own currency: a bundle is the sum of its parts. Null when any of it has no known cost.
-- plpgsql, here and below, because it keeps its plans: this runs once per line.
create or replace function hr.commission_cost(p_tenant uuid, p_invoice uuid, p_line jsonb)
returns numeric language plpgsql stable security definer set search_path to '' as $$
declare e jsonb; v_item uuid := commerce.sf_uuid(p_line->>'item_id'); v_cost numeric; v_total numeric;
begin
  -- Only a bundle has parts to look up
  if p_line ? 'bundle_components' or exists (select 1 from commerce.bundles b where b.item_id = v_item and b.tenant_id = p_tenant) then
    for e in select x from jsonb_array_elements(commerce.bundle_expand_lines(p_tenant, jsonb_build_array(p_line))) x loop
      v_cost := hr.commission_item_cost(p_tenant, p_invoice, commerce.sf_uuid(e->>'item_id'));
      if v_cost is null then return null; end if;
      v_total := coalesce(v_total, 0) + (e->>'quantity')::numeric * v_cost;
    end loop;
    return v_total;
  end if;
  return (p_line->>'quantity')::numeric * hr.commission_item_cost(p_tenant, p_invoice, v_item);
end $$;

-- What an invoice made on the lines that have a cost, or one line of a van sale with its share of the goods given away on it.
-- Null when no cost is known.
create or replace function hr.commission_invoice_profit(p_tenant uuid, p_invoice uuid, p_line jsonb)
returns numeric language plpgsql stable security definer set search_path to '' as $$
declare v_lines jsonb; v_rate numeric; l jsonb; v_net numeric; v_cost numeric; v_known boolean := false; v_total numeric := 0; v_paid numeric := 0; v_free numeric := 0;
begin
  select i.line_items, i.exchange_rate into v_lines, v_rate from accounting.invoices i where i.id = p_invoice and i.tenant_id = p_tenant;
  if p_line is not null then
    v_total := hr.commission_cost(p_tenant, p_invoice, p_line);
    if v_total is null then return null; end if;
    for l in select x from jsonb_array_elements(v_lines) x loop
      v_net := (l->>'quantity')::numeric * (l->>'unit_price')::numeric;
      if v_net > 0 then v_paid := v_paid + v_net;
      elsif v_net = 0 then v_free := v_free + coalesce(hr.commission_cost(p_tenant, p_invoice, l), 0); end if;
    end loop;
    v_net := (p_line->>'quantity')::numeric * (p_line->>'unit_price')::numeric;
    return v_net * v_rate - v_total - coalesce(v_free * v_net / nullif(v_paid, 0), 0);
  end if;
  for l in select x from jsonb_array_elements(v_lines) x loop
    v_net := round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2) * v_rate;
    v_cost := case when coalesce(l->>'item_id', '') <> '' then hr.commission_cost(p_tenant, p_invoice, l) end;
    if v_cost is not null then
      v_known := true;
      v_total := v_total + v_net - v_cost;
    elsif v_net < 0 then
      v_total := v_total + v_net; -- a discount
    end if;
  end loop;
  return case when v_known then v_total end;
end $$;

-- The average rate a ladder comes to for this much in the month
create or replace function hr.commission_ladder_pct(p_steps jsonb, p_total numeric)
returns numeric language sql immutable set search_path to '' as $$
  select case when p_total > 0 then sum(greatest(least(p_total, coalesce(s.upto, p_total)) - s.start, 0) * s.rate) / p_total
              else min(s.rate) filter (where s.start = 0) end
    from (select (x->>'from')::numeric as start, (x->>'rate')::numeric as rate,
                 lead((x->>'from')::numeric) over (order by (x->>'from')::numeric) as upto from jsonb_array_elements(p_steps) x) s
$$;

-- The one rule that applies: a named person first, then the narrowest cover, then the highest target share already reached.
-- No "set search_path" on purpose, so it is folded into the query that calls it; every name is written in full.
create or replace function hr.commission_rule_for(p_tenant uuid, p_user uuid, p_kind text, p_item uuid, p_service uuid, p_target_pct numeric)
returns table (rule_id uuid, pays text, rate_pct numeric, fixed_amount numeric, steps jsonb) language sql stable as $$
  select cr.id, cr.pays, cr.rate_pct, cr.fixed_amount, cr.steps from hr.commission_rules cr
   where cr.tenant_id = p_tenant and cr.active and (cr.user_id is null or cr.user_id = p_user)
     and ((cr.applies_to = 'all' and p_kind <> 'first_order') or cr.applies_to = p_kind
          or (cr.applies_to = 'item' and cr.item_id = p_item) or (cr.applies_to = 'service' and cr.service_id = p_service))
     and (cr.min_target_pct is null or p_target_pct >= cr.min_target_pct)
   order by (cr.user_id is not null) desc, case when cr.applies_to in ('item', 'service') then 0 when cr.applies_to = 'all' then 2 else 1 end,
            coalesce(cr.min_target_pct, 0) desc, cr.created_at
   limit 1
$$;

-- As in 8905, plus how many units each line stands for (a part payment is a part of one) and its profit
create function hr.commission_invoice_sales(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, happened_on date, item text, value numeric, month date, kind text, item_id uuid, units numeric, invoice_id uuid, line jsonb, part numeric)
language sql stable security definer set search_path to '' as $$
  with inv as materialized (
    select i.id, i.salesperson_id, i.invoice_number, i.invoice_date, i.customer_name, i.amount, i.line_items,
           i.subtotal * i.exchange_rate as net, i.exchange_rate, hr.commission_basis(p_tenant, i.invoice_date) as basis
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and i.invoice_date >= (select min(b.from_date) from hr.commission_invoice_basis b where b.tenant_id = p_tenant)
       -- Only invoices with something in the period: the rest would be worked out and thrown away
       and (i.invoice_date between p_from and p_to
            or i.id in (select x.invoice_id from accounting.payments x where x.tenant_id = p_tenant and x.payment_date between p_from and p_to)
            or i.id in (select x.invoice_id from accounting.credit_notes x where x.tenant_id = p_tenant and x.credit_date between p_from and p_to))
  ), earns as (
    -- share: what one unit of the invoice total is worth to this person
    select i.salesperson_id as uid, 'Invoice' as src, i.invoice_number as ref, i.customer_name as item, 'invoices' as kind, null::uuid as item_id,
           i.id, i.basis, i.invoice_date, i.amount, coalesce(i.net / nullif(i.amount, 0), 0) as share,
           1::numeric as units, null::jsonb as line
      from inv i
     where i.salesperson_id is not null and i.basis <> 'off'
       and not exists (select 1 from commerce.orders o where o.tenant_id = p_tenant and o.invoice_id = i.id and o.created_by is not null)
       and not exists (select 1 from inventory.van_sales v where v.tenant_id = p_tenant and v.invoice_id = i.id and v.rep_user_id is not null)
       and not exists (select 1 from field.jobs j join field.technicians t on t.id = j.technician_id
                        where j.tenant_id = p_tenant and j.invoice_id = i.id and j.status = 'completed' and t.user_id is not null)
       and not exists (select 1 from scheduler.bookings k join scheduler.staff s on s.tenant_id = k.tenant_id and s.user_id = k.staff_id
                        where k.tenant_id = p_tenant and i.id in (k.invoice_id, k.deposit_invoice_id))
    union all
    select v.rep_user_id, 'Van sale', i.invoice_number, l->>'description', 'products', nullif(l->>'item_id', '')::uuid,
           i.id, i.basis, i.invoice_date, i.amount,
           coalesce((l->>'quantity')::numeric * (l->>'unit_price')::numeric * i.exchange_rate / nullif(i.amount, 0), 0),
           (l->>'quantity')::numeric, l
      from inv i join inventory.van_sales v on v.invoice_id = i.id and v.tenant_id = p_tenant
     cross join lateral jsonb_array_elements(i.line_items) l
     where i.basis = 'paid' and v.rep_user_id is not null and (l->>'unit_price')::numeric > 0
    union all
    select t.user_id, 'Field job', field.label(j.number), j.title, 'field', null, i.id, i.basis, i.invoice_date, i.amount,
           coalesce(i.net / nullif(i.amount, 0), 0), 1, null
      from inv i join field.jobs j on j.invoice_id = i.id and j.tenant_id = p_tenant join field.technicians t on t.id = j.technician_id
     where i.basis = 'paid' and j.status = 'completed' and t.user_id is not null
  )
  select e.uid, e.src || ' payment', e.ref, p.payment_date, e.item, round(p.amount * e.share, 2), date_trunc('month', e.invoice_date)::date, e.kind, e.item_id,
         e.units * p.amount / nullif(e.amount, 0), e.id, e.line, p.amount / nullif(e.amount, 0)
    from earns e join accounting.payments p on p.invoice_id = e.id
   where e.basis = 'paid' and p.voided_at is null and not p.is_write_off and p.payment_date between p_from and p_to
  union all
  select e.uid, case e.src when 'Invoice' then 'Refund' else e.src || ' refund' end, e.ref, c.credit_date, e.item, -round(c.amount * e.share, 2),
         date_trunc('month', e.invoice_date)::date, e.kind, e.item_id, -e.units * c.amount / nullif(e.amount, 0), e.id, e.line, -c.amount / nullif(e.amount, 0)
    from earns e join accounting.credit_notes c on c.invoice_id = e.id
   where e.basis = 'paid' and c.voided_at is null and c.refund_account_id is not null and c.credit_date between p_from and p_to
  union all
  select e.uid, e.src, e.ref, e.invoice_date, e.item,
         round(k.kept * e.share, 2), date_trunc('month', e.invoice_date)::date, e.kind, e.item_id,
         e.units * k.kept / nullif(e.amount, 0), e.id, e.line, k.kept / nullif(e.amount, 0)
    from earns e cross join lateral (select greatest(e.amount
           - coalesce((select sum(c.amount) from accounting.credit_notes c where c.invoice_id = e.id and c.voided_at is null), 0)
           - coalesce((select sum(p.amount) from accounting.payments p where p.invoice_id = e.id and p.voided_at is null and p.is_write_off), 0),
           0) as kept) k
   where e.basis = 'sent' and e.invoice_date between p_from and p_to
$$;

-- Every sale that can earn, before any rule: as in 919 and 8905, plus units and what its cost can be looked up from
create or replace function hr.commission_sales(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, happened_on date, item_id uuid, service_id uuid, item text, kind text, value numeric, month date,
  units numeric, invoice_id uuid, line jsonb, part numeric, fx numeric)
language sql stable security definer set search_path to '' as $$
    SELECT o.created_by uid, 'Shop order' src, '#' || o.number ref, o.paid_at::date d, ol.item_id, NULL::uuid service_id, ol.name label, 'products' kind,
      round(ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0), 2) value, date_trunc('month', o.paid_at)::date tm,
      (ol.quantity - coalesce(ol.returned, 0))::numeric units, o.invoice_id, jsonb_build_object('item_id', ol.item_id, 'quantity', ol.quantity - coalesce(ol.returned, 0)) line, 1::numeric part,
      -- To compare it with a cost: null when the order is in another currency and has no invoice with a rate
      CASE WHEN o.currency IS NOT DISTINCT FROM accounting.base_currency(p_tenant) THEN 1
           ELSE (SELECT iv.exchange_rate FROM accounting.invoices iv WHERE iv.id = o.invoice_id AND iv.currency = o.currency) END fx
    FROM commerce.orders o JOIN commerce.order_lines ol ON ol.order_id = o.id
    WHERE o.tenant_id = p_tenant AND o.status IN ('paid','packed','shipped') AND o.created_by IS NOT NULL
      AND o.paid_at::date BETWEEN p_from AND p_to
    UNION ALL
    SELECT vs.rep_user_id, 'Van sale', inv.invoice_number, inv.invoice_date, nullif(l->>'item_id', '')::uuid, NULL, l->>'description', 'products',
      round((l->>'quantity')::numeric * (l->>'unit_price')::numeric * inv.exchange_rate, 2), date_trunc('month', inv.invoice_date)::date,
      (l->>'quantity')::numeric, inv.id, l, 1, 1
    FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id
    CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) l
    WHERE vs.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND vs.rep_user_id IS NOT NULL
      AND inv.invoice_date BETWEEN p_from AND p_to AND (l->>'unit_price')::numeric > 0
      AND hr.commission_basis(p_tenant, inv.invoice_date) <> 'paid'
    UNION ALL
    SELECT st.user_id, 'Booking', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, b.service_id, sv.name, 'services', coalesce(sv.price, 0),
      date_trunc('month', b.starts_at)::date, 1, NULL, NULL, 1, 1
    FROM scheduler.bookings b JOIN scheduler.staff st ON st.user_id = b.staff_id AND st.tenant_id = b.tenant_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.cancelled_at IS NULL AND coalesce(b.attendance, '') NOT IN ('no_show','noshow')
      AND b.starts_at::date BETWEEN p_from AND p_to AND st.user_id IS NOT NULL
    UNION ALL
    SELECT t.staff_user, 'Tip', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, NULL, 'Tip: ' || sv.name, 'tips', t.amount, NULL, NULL, NULL, NULL, 1, 1
    FROM scheduler.booking_tips t JOIN scheduler.bookings b ON b.id = t.booking_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE t.tenant_id = p_tenant AND b.starts_at::date BETWEEN p_from AND p_to
    UNION ALL
    -- 919: completed field jobs, once invoiced, credited to the job's technician on the invoice subtotal before tax
    SELECT tc.user_id, 'Field job', field.label(j.number), inv.invoice_date, NULL, NULL, j.title, 'field',
      round(inv.subtotal * inv.exchange_rate, 2), date_trunc('month', inv.invoice_date)::date, 1, inv.id, NULL, 1, 1
    FROM field.jobs j JOIN field.technicians tc ON tc.id = j.technician_id JOIN accounting.invoices inv ON inv.id = j.invoice_id
    WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND tc.user_id IS NOT NULL
      AND inv.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND inv.invoice_date BETWEEN p_from AND p_to
      AND hr.commission_basis(p_tenant, inv.invoice_date) <> 'paid'
    UNION ALL
    SELECT i.user_id, i.source, i.ref, i.happened_on, i.item_id, NULL, i.item, i.kind, i.value, i.month, i.units, i.invoice_id, i.line, i.part, 1
    FROM hr.commission_invoice_sales(p_tenant, p_from, p_to) i
$$;

-- The first invoice each customer paid in full, for whoever earns on it, with the bonus a rule gives. The amount is null without a
-- rule, so that a locked-in bonus can be checked against the invoice itself and not against today's rules.
-- An invoice that was credited without being paid, or written off, is not a first order. One that was paid and refunded still is, so
-- the bonus goes back and the next invoice does not earn it again.
create or replace function hr.commission_bonuses(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, ref text, happened_on date, customer text, amount numeric)
language sql stable security definer set search_path to '' as $$
  with wanted as materialized (
    -- Nothing to look for without such a rule or a bonus that was locked in
    select exists (select 1 from hr.commission_rules r where r.tenant_id = p_tenant and r.applies_to = 'first_order')
        or exists (select 1 from hr.commission_statements s where s.tenant_id = p_tenant and (s.lines @> '[{"source": "New customer bonus"}]' or s.lines @> '[{"source": "New customer bonus correction"}]')) as yes
  ), locked as materialized (
    select e->>'ref' as ref from hr.commission_statements s cross join lateral jsonb_array_elements(s.lines) e
     where (select yes from wanted) and s.tenant_id = p_tenant and e->>'source' in ('New customer bonus', 'New customer bonus correction')
     group by 1 having sum((e->>'commission')::numeric) > 0
  ), people as materialized (
    select distinct i.customer_id from accounting.invoices i
     where (select yes from wanted) and i.tenant_id = p_tenant and i.status = 'paid' and i.customer_id is not null
       and i.id in (select x.invoice_id from accounting.payments x where x.tenant_id = p_tenant and x.payment_date between p_from and p_to)
  ), settled as materialized (
    select i.id, i.customer_id, i.invoice_number, i.customer_name, i.salesperson_id, i.amount_paid, i.created_at, p.last_day
      from accounting.invoices i
     cross join lateral (select max(x.payment_date) filter (where not x.is_write_off) as last_day, bool_or(x.is_write_off) as written_off
                           from accounting.payments x where x.invoice_id = i.id and x.voided_at is null) p
     -- A customer belongs to one company
     where i.customer_id in (select c.customer_id from people c) and i.status = 'paid' and p.last_day is not null and not p.written_off
  ), firsts as materialized (
    -- The one a bonus was locked in for stays the first, whatever turns up later
    select distinct on (s.customer_id) s.* from settled s left join locked k on k.ref = s.invoice_number
     order by s.customer_id, (k.ref is not null) desc, s.last_day, s.created_at, s.id
  ), kept as (
    -- The same person who earns on the sale (8905)
    select f.*, coalesce(
             (select o.created_by from commerce.orders o where o.tenant_id = p_tenant and o.invoice_id = f.id and o.created_by is not null order by o.id limit 1),
             (select v.rep_user_id from inventory.van_sales v where v.tenant_id = p_tenant and v.invoice_id = f.id and v.rep_user_id is not null order by v.id limit 1),
             (select t.user_id from field.jobs j join field.technicians t on t.id = j.technician_id
               where j.tenant_id = p_tenant and j.invoice_id = f.id and j.status = 'completed' and t.user_id is not null order by j.id limit 1),
             (select k.staff_id from scheduler.bookings k join scheduler.staff t on t.tenant_id = k.tenant_id and t.user_id = k.staff_id
               where k.tenant_id = p_tenant and f.id in (k.invoice_id, k.deposit_invoice_id) order by k.id limit 1),
             f.salesperson_id) as uid
      from firsts f where f.last_day between p_from and p_to and f.amount_paid > 0 and not commerce.is_walk_in(f.customer_id)
  )
  select f.uid, f.invoice_number, f.last_day, f.customer_name,
         (select r.fixed_amount from hr.commission_rules r
           where r.tenant_id = p_tenant and r.active and r.applies_to = 'first_order' and (r.user_id is null or r.user_id = f.uid) and f.last_day >= r.bonus_from
           order by (r.user_id is not null) desc, r.created_at limit 1)
    from kept f where f.uid is not null
$$;

-- What the locked-in lines of one sale paid: the rate, and the amount per unit when all of it was a fixed amount.
-- The rate is that of what was earned, not of what is left. On a ladder a refund can go back at another rate, so there it is what is left.
create or replace function hr.commission_locked(p_lines jsonb, out rate numeric, out amount numeric, out ladder boolean)
language sql immutable set search_path to '' as $$
  select case when bool_or(x.how = 'ladder') and sum(x.sale) > 0 then sum(x.paid) * 100 / sum(x.sale)
              else sum(x.paid) filter (where x.sale > 0) * 100 / nullif(sum(x.sale) filter (where x.sale > 0), 0) end,
         -- A line from before 9350 has no units, and part of a sale can have been a percentage: then only the rate says what was paid
         case when bool_and(x.how = 'fixed' and x.units is not null) filter (where x.sale > 0)
              then coalesce(sum(x.paid) / nullif(round(sum(x.units), 4), 0), sum(x.paid) filter (where x.sale > 0) / nullif(sum(x.units) filter (where x.sale > 0), 0)) end,
         coalesce(bool_or(x.how = 'ladder'), false)
    from (select (e->>'sale')::numeric as sale, (e->>'commission')::numeric as paid, (e->>'units')::numeric as units, coalesce(e->>'how', '') as how
            from jsonb_array_elements(p_lines) e) x
$$;

-- Every sale with what it pays. 'how' says which way, when it is not a plain percentage. With p_only, just the sales named there
-- (person|sale key), each worked out from the whole month all the same.
create or replace function hr.commission_worked(p_tenant uuid, p_from date, p_to date, p_only text[] default null)
returns table (user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric, how text, units numeric,
  key text, rule_id uuid, pays text, steps jsonb, month_sales numeric)
language sql stable security definer set search_path to '' as $$
  with span as materialized (
    -- A ladder adds up whole months, so part of a month is worked out from all of it, and a refund needs the months it was paid in
    select case when l.yes then date_trunc('month', least(p_from, (
             select min(p.payment_date) from accounting.credit_notes c join accounting.payments p on p.invoice_id = c.invoice_id
              where c.tenant_id = p_tenant and c.voided_at is null and c.refund_account_id is not null and c.credit_date between p_from and p_to
                and p.voided_at is null and not p.is_write_off)))::date else p_from end as f,
           case when l.yes then (date_trunc('month', p_to) + interval '1 month - 1 day')::date else p_to end as t
      from (select exists (select 1 from hr.commission_rules r where r.tenant_id = p_tenant and r.active and r.pays = 'ladder') yes) l
  ), sales as materialized (
    select s.*, hr.commission_sale_key(s.source, s.ref, s.item) as key, date_trunc('month', s.happened_on)::date as earned_in,
           s.source in ('Refund', 'Van sale refund', 'Field job refund') as is_refund
      from hr.commission_sales(p_tenant, (select f from span), (select t from span)) s
  ), reached as materialized (
    -- Only worked out when some rule asks for it
    select m.user_id, m.month, hr.commission_target_pct(p_tenant, m.user_id, m.month) pct
      from (select distinct user_id, month from sales where month is not null and value <> 0) m
     where exists (select 1 from hr.commission_rules where tenant_id = p_tenant and active and min_target_pct is not null)
  ), ruled as (
    select s.*, k.rate as locked, k.amount as locked_amount, r.rule_id, r.pays, r.rate_pct, r.fixed_amount, r.steps,
           -- How much of a refund is of money that came in during the same month. The rest is of an earlier month.
           case when s.is_refund and r.pays = 'ladder' then least(1, coalesce(
             sum(s.value) filter (where s.value > 0) over (partition by s.user_id, s.key, s.earned_in)
             / nullif(-sum(s.value) filter (where s.is_refund) over (partition by s.user_id, s.key, s.earned_in), 0), 0)) else 1 end as here
      from sales s
      left join reached g on g.user_id = s.user_id and g.month = s.month
      left join lateral hr.commission_rule_for(p_tenant, s.user_id, s.kind, s.item_id, s.service_id, g.pct) r on s.kind <> 'tips'
      -- A refund takes back what the sale earned: the rate it was locked in with, as the refund itself lowers the target share
      left join lateral (
        select w.* from (select jsonb_agg(e) as lines from hr.commission_statements cs cross join lateral jsonb_array_elements(cs.lines) e
         -- Asked in here, so that the statements are not opened for every sale
         where s.is_refund and cs.tenant_id = p_tenant and cs.user_id = s.user_id and cs.period_to < s.happened_on
           and hr.commission_sale_key(e->>'source', e->>'ref', e->>'item') = s.key
         having count(*) > 0) f cross join lateral hr.commission_locked(f.lines) w) k on true
     -- A free booking can still earn a fixed amount
     where s.value <> 0 or (r.pays = 'fixed' and s.units <> 0)
  ), summed as (
    select r.*, sum(r.value * r.here) over (partition by r.user_id, r.rule_id, r.earned_in) as month_sales from ruled r
  ), stepped as (
    select r.*, case when r.pays = 'ladder' then hr.commission_ladder_pct(r.steps, r.month_sales) end as pct from summed r
  ), backed as (
    -- What the refunded sale earned in the months before
    select r.*, case when r.pays = 'ladder' then
             -- of what is left of it: a refund of the same month's money already came off
             sum(r.value * r.here * r.pct) over before / nullif(sum(r.value * r.here) filter (where r.pct is not null) over before, 0) end as earlier
      from stepped r window before as (partition by r.user_id, r.key order by r.earned_in range between unbounded preceding and interval '1 day' preceding)
  )
  select r.user_id, r.source, r.ref, r.happened_on, r.item, r.kind, r.value,
         case when r.kind = 'tips' then 100 when l.by_amount then null when r.pays = 'ladder' then round(l.pct, 2)
              when r.locked is not null then round(r.locked, 2) when r.pays = 'fixed' then null else r.rate_pct end,
         case when r.kind = 'tips' then r.value
              when l.by_amount then round(r.units * r.locked_amount, 2)
              when r.pays = 'ladder' then round(r.value * l.pct / 100, 2)
              when r.locked is not null then round(r.value * r.locked / 100, 2)
              when r.pays = 'fixed' then round(r.units * r.fixed_amount, 2)
              -- A sale below cost earns nothing, and its refund takes nothing back
              when r.pays = 'profit' then round(coalesce(case when r.value > 0 then greatest(c.profit, 0) else least(c.profit, 0) end, 0) * r.rate_pct / 100, 2)
              else round(r.value * coalesce(r.rate_pct, 0) / 100, 2) end,
         case when r.kind = 'tips' then null when l.by_amount then 'fixed' when r.pays = 'ladder' then 'ladder'
              when r.locked is not null or r.pays = 'percent' then null
              when r.pays = 'profit' and c.profit is null then 'no_cost' else r.pays end,
         r.units, r.key, r.rule_id, r.pays, r.steps, r.month_sales
    from backed r
   -- A ladder refund goes back at this month's rate for this month's money, and at what the rest earned before
   cross join lateral (select case when r.here = 1 then r.pct when r.here = 0 then coalesce(r.locked, r.earlier, r.pct)
                                   else r.pct * r.here + coalesce(r.locked, r.earlier, r.pct) * (1 - r.here) end as pct,
                              r.locked_amount is not null and r.pays is distinct from 'ladder' as by_amount) l
   -- Costs are only looked up for sales that are paid on profit
   cross join lateral (select case when r.pays = 'profit' and r.locked is null then
           case when r.source = 'Shop order' then r.value * r.fx - hr.commission_cost(p_tenant, r.invoice_id, r.line)
                when r.invoice_id is not null then hr.commission_invoice_profit(p_tenant, r.invoice_id, r.line) * r.part end end as profit) c
   where r.happened_on between p_from and p_to and (p_only is null or r.user_id || '|' || r.key = any(p_only))
$$;

create function hr.commission_lines(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric, how text, units numeric)
language sql stable security definer set search_path to '' as $$
  select w.user_id, w.source, w.ref, w.happened_on, w.item, w.kind, w.sale, w.rate_pct, w.commission, w.how, w.units from hr.commission_worked(p_tenant, p_from, p_to) w
  union all
  select b.user_id, 'New customer bonus', b.ref, b.happened_on, b.customer, 'first_order', 0, null, b.amount, 'fixed', null
    from hr.commission_bonuses(p_tenant, p_from, p_to) b where b.amount is not null
$$;

-- As in 8905, plus bonuses. A sale that is new to the person takes what the rules pay for it now, whichever way that is.
create function hr.commission_catch_up(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric, how text, units numeric)
language sql stable security definer set search_path to '' as $$
  with others as (
    select s.* from hr.commission_statements s
     where s.tenant_id = p_tenant and (s.period_from, s.period_to) <> (p_from, p_to)
       and not exists (select 1 from hr.commission_statements x
                        where x.tenant_id = p_tenant and x.user_id = s.user_id and x.period_to >= x.period_from
                          and case when (x.period_from, x.period_to) = (p_from, p_to) then x.status = 'paid' or x.pay_run_id is not null
                                   else x.period_from <= p_to and x.period_to >= p_from end)
  ), settled as (
    select o.user_id, x.key, max(e->>'ref') ref, max(e->>'item') item, sum((e->>'sale')::numeric) sale, coalesce(sum((e->>'units')::numeric), 0) units,
           hr.commission_locked(jsonb_agg(e)) as was
      from others o cross join lateral jsonb_array_elements(o.lines) e
     cross join lateral (select hr.commission_sale_key(e->>'source', e->>'ref', e->>'item') as key) x
     where x.key is not null group by 1, 2
  ), due as (
    select i.user_id, hr.commission_sale_key(i.source, i.ref, i.item) as key, max(i.ref) ref, max(i.item) item, sum(i.value) sale, coalesce(sum(i.units), 0) units
      from hr.commission_invoice_sales(p_tenant,
             (select min(o.period_from) from others o),
             (select max(o.period_to) from others o)) i
     where exists (select 1 from others o where o.user_id = i.user_id and i.happened_on between o.period_from and o.period_to)
     group by 1, 2
  ), diff as materialized (
    select coalesce(d.user_id, s.user_id) user_id, coalesce(d.key, s.key) key, coalesce(d.ref, s.ref) ref, coalesce(d.item, s.item) item,
           split_part(coalesce(d.key, s.key), '|', 1) family,
           coalesce(d.sale, 0) - coalesce(s.sale, 0) sale, coalesce(d.units, 0) - coalesce(s.units, 0) units, (s.was).rate as locked_rate, (s.was).amount as locked_amount,
           coalesce((s.was).ladder, false) and coalesce(d.sale, 0) > coalesce(s.sale, 0) as adds
      from due d full join settled s on s.user_id = d.user_id and s.key = d.key
     where coalesce(d.sale, 0) <> coalesce(s.sale, 0) or ((s.was).amount is not null and abs(coalesce(d.units, 0) - s.units) > 0.000001)
  ), now_rows as materialized (
    -- Sales that are new to the person, and those on a ladder that grew, with what the rules pay for them now
    select w.user_id, w.key, w.rule_id, w.pays, w.steps, w.rate_pct, w.month_sales, date_trunc('month', w.happened_on)::date as month,
           bool_and(w.how is not distinct from 'fixed') fixed, sum(w.sale) sale, sum(w.commission) commission
      from (select array_agg(x.user_id || '|' || x.key) keys from diff x where x.adds or (x.locked_rate is null and x.locked_amount is null)) n
     cross join lateral hr.commission_worked(p_tenant, (select min(o.period_from) from others o), (select max(o.period_to) from others o), n.keys) w
     where n.keys is not null
       and exists (select 1 from others o where o.user_id = w.user_id and w.happened_on between o.period_from and o.period_to)
     group by 1, 2, 3, 4, 5, 6, 7, 8
  ), before_rows as (
    -- What of a sale that grew was locked in for each month
    select d.user_id, d.key, date_trunc('month', (e->>'date')::date)::date as month, sum((e->>'sale')::numeric) sale
      from diff d join others o on o.user_id = d.user_id cross join lateral jsonb_array_elements(o.lines) e
     where d.adds and e->>'source' not like '%orrection' and hr.commission_sale_key(e->>'source', e->>'ref', e->>'item') = d.key
     group by 1, 2, 3
  ), grown as (
    select n.*, d.adds, d.sale as more, case when d.adds then greatest(n.sale - coalesce(b.sale, 0), 0) else n.sale end as fresh
      from now_rows n join diff d on d.user_id = n.user_id and d.key = n.key
      left join before_rows b on b.user_id = n.user_id and b.key = n.key and b.month = n.month
     where not d.adds or n.pays = 'ladder'
  ), scaled as (
    -- An earlier correction can have paid some of the growth already
    select g.*, case when g.adds then g.fresh * g.more / nullif(sum(g.fresh) over (partition by g.user_id, g.key), 0) else g.fresh end as adding from grown g
  ), added as (
    select c.*, sum(c.adding) over (partition by c.user_id, c.rule_id, c.month) as added from scaled c
  ), today as materialized (
    select n.user_id, n.key, bool_and(n.fixed) fixed, bool_and(n.pays = 'ladder') ladder,
           case when bool_and(n.pays = 'percent') then max(n.rate_pct) else
             sum(case when n.pays = 'ladder' then n.adding * m.pct / 100 else n.commission end) * 100 / nullif(sum(n.adding), 0) end rate
      from added n
      -- On a ladder, a late sale earns what it adds to its month, on top of what was locked in
     cross join lateral (select case when n.pays = 'ladder' then case when n.month_sales > n.added and n.added > 0
             then (n.month_sales * hr.commission_ladder_pct(n.steps, n.month_sales)
                   - (n.month_sales - n.added) * hr.commission_ladder_pct(n.steps, n.month_sales - n.added)) / n.added
             else hr.commission_ladder_pct(n.steps, n.month_sales) end end as pct) m
     group by 1, 2
  ), bonus_paid as (
    select o.user_id, e->>'ref' ref, max(e->>'item') item, sum((e->>'commission')::numeric) amount
      from others o cross join lateral jsonb_array_elements(o.lines) e
     where e->>'source' in ('New customer bonus', 'New customer bonus correction') group by 1, 2
  ), bonus_due as materialized (
    select b.* from hr.commission_bonuses(p_tenant, (select min(o.period_from) from others o), (select max(o.period_to) from others o)) b
     where exists (select 1 from others o where o.user_id = b.user_id and b.happened_on between o.period_from and o.period_to)
  )
  -- At the rate it was locked in with, or for a fixed amount by how many were sold; a sale that is new to the person takes today's rule
  select d.user_id, case d.family when 'Invoice' then 'Correction' else d.family || ' correction' end, d.ref, p_from, d.item,
         case d.family when 'Van sale' then 'products' when 'Field job' then 'field' else 'invoices' end, d.sale,
         case when f.fixed then null else round(f.rate, 2) end,
         case when d.locked_amount is not null then round(d.units * d.locked_amount, 2) else round(d.sale * coalesce(f.rate, 0) / 100, 2) end,
         case when f.fixed then 'fixed' when d.adds or (d.locked_rate is null and t.ladder) then 'ladder' end, d.units
    from diff d left join today t on t.user_id = d.user_id and t.key = d.key
   cross join lateral (select case when d.adds then coalesce(t.rate, d.locked_rate) else coalesce(d.locked_rate, t.rate) end as rate, d.locked_amount is not null or (d.locked_rate is null and coalesce(t.fixed, false)) as fixed) f
  union all
  -- A bonus goes back when the first invoice is no longer paid. Changing or switching off the rule takes nothing back.
  select p.user_id, 'New customer bonus correction', p.ref, p_from, p.item, 'first_order', 0, null, -p.amount, null, null
    from bonus_paid p where p.amount <> 0 and not exists (select 1 from bonus_due d where d.user_id = p.user_id and d.ref = p.ref)
  union all
  select d.user_id, 'New customer bonus correction', d.ref, p_from, d.customer, 'first_order', 0, null, d.amount, null, null
    from bonus_due d where d.amount is not null
     and coalesce((select p.amount from bonus_paid p where p.user_id = d.user_id and p.ref = d.ref), 0) = 0
  union all
  select o.user_id, 'Carried over', null, p_from, 'From an earlier statement', 'carried', 0, null, sum(o.carried), null, null
    from others o group by 1 having sum(o.carried) <> 0
$$;

-- Reading ---------------------------------------------------------------------------------------------------------------

create or replace function hr.commission_report(p_tenant uuid, p_from date, p_to date)
returns json language plpgsql stable security definer set search_path to '' as $$
DECLARE boss boolean; one_month boolean;
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Pick a period'; END IF;
  IF p_to - p_from > 370 THEN RAISE EXCEPTION 'Pick a period of a year or less'; END IF;
  boss := inventory.rt_is_manager(p_tenant);
  one_month := date_trunc('month', p_from) = date_trunc('month', p_to);
  RETURN json_build_object(
    'is_manager', boss,
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'can_pay', hr.can_run_payroll(p_tenant),
    'ways_to_pay', true, -- the screen offers them only when the database knows them
    'invoices', (SELECT json_build_object(
        'now', coalesce((SELECT b.basis FROM hr.commission_invoice_basis b WHERE b.tenant_id = p_tenant AND b.from_date <= current_date ORDER BY b.from_date DESC LIMIT 1), 'off'),
        'since', (SELECT max(b.from_date) FROM hr.commission_invoice_basis b WHERE b.tenant_id = p_tenant AND b.from_date <= current_date),
        'next', (SELECT json_build_object('basis', b.basis, 'from', b.from_date) FROM hr.commission_invoice_basis b
                  WHERE b.tenant_id = p_tenant AND b.from_date > current_date ORDER BY b.from_date DESC LIMIT 1),
        'earliest', CASE WHEN boss THEN hr.commission_open_from(p_tenant) END)),
    'staff', coalesce((SELECT json_agg(json_build_object('user_id', x.user_id, 'name', inventory.rt_user_name(x.user_id),
        'sales', x.sales, 'commission', x.commission, 'lines', x.lines,
        'target_pct', CASE WHEN one_month THEN floor(hr.commission_target_pct(p_tenant, x.user_id, p_from)) END,
        'statement', (SELECT json_build_object('id', cs.id, 'status', cs.status, 'amount', cs.amount, 'paid_on', cs.paid_on)
                      FROM hr.commission_statements cs WHERE cs.tenant_id = p_tenant AND cs.user_id = x.user_id AND cs.period_from = p_from AND cs.period_to = p_to))
        ORDER BY x.commission DESC)
      FROM (SELECT l.user_id, sum(l.sale) sales, sum(l.commission) commission,
              json_agg(json_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission, 'how', l.how) ORDER BY l.happened_on, l.ref) lines
            FROM (SELECT * FROM hr.commission_lines(p_tenant, p_from, p_to) UNION ALL SELECT * FROM hr.commission_catch_up(p_tenant, p_from, p_to)) l
            WHERE boss OR l.user_id = auth.uid()
            GROUP BY 1) x), '[]'),
    'rules', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', r.id, 'user_id', r.user_id,
        'who', CASE WHEN r.user_id IS NULL THEN 'Everyone' ELSE inventory.rt_user_name(r.user_id) END,
        'applies_to', r.applies_to, 'item_id', r.item_id, 'service_id', r.service_id, 'min_target_pct', r.min_target_pct,
        'target', coalesce(i.name, sv.name), 'rate_pct', r.rate_pct, 'pays', r.pays, 'fixed_amount', r.fixed_amount, 'steps', r.steps, 'active', r.active) ORDER BY r.active DESC, r.user_id NULLS LAST, r.min_target_pct NULLS FIRST, r.created_at)
      FROM hr.commission_rules r LEFT JOIN inventory.items i ON i.id = r.item_id LEFT JOIN scheduler.services sv ON sv.id = r.service_id
      WHERE r.tenant_id = p_tenant), '[]') ELSE '[]' END,
    'team', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', m.user_id, 'name', inventory.rt_user_name(m.user_id)))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]') ELSE '[]' END,
    'items', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM inventory.items WHERE tenant_id = p_tenant), '[]') ELSE '[]' END,
    'services', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM scheduler.services WHERE tenant_id = p_tenant), '[]') ELSE '[]' END,
    'statements', coalesce((SELECT json_agg(json_build_object('id', cs.id, 'user_id', cs.user_id, 'name', inventory.rt_user_name(cs.user_id),
        'period_from', cs.period_from, 'period_to', cs.period_to, 'amount', cs.amount, 'status', cs.status, 'paid_on', cs.paid_on,
        'carried', (SELECT sum((e->>'commission')::numeric) FROM jsonb_array_elements(cs.lines) e WHERE e->>'source' = 'Carried to next statement'),
        'pay_run_id', cs.pay_run_id, 'pay_run_number', pr.run_number,
        'has_employee', EXISTS (SELECT 1 FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = cs.user_id AND e.employment_type <> 'contractor')) ORDER BY cs.period_to DESC, cs.amount DESC)
      FROM (SELECT * FROM hr.commission_statements WHERE tenant_id = p_tenant AND (boss OR user_id = auth.uid()) ORDER BY period_to DESC LIMIT 100) cs
      LEFT JOIN hr.pay_runs pr ON pr.id = cs.pay_run_id), '[]')
  );
END $$;

create or replace function hr.commission_outlook(p_tenant uuid, p_user uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_user uuid := coalesce(p_user, auth.uid());
  v_from date := date_trunc('month', current_date)::date;
  v_to date := (date_trunc('month', current_date) + interval '1 month - 1 day')::date;
  v_pct numeric; v_rate numeric; v_next numeric; v_next_rate numeric; v_target numeric; v_earned numeric; v_pays text;
begin
  perform crm.st8900_scope(p_tenant); -- in the company, and not kept out by an access rule
  if v_user is distinct from auth.uid() and not inventory.rt_is_manager(p_tenant) then return null; end if;
  if not exists (select 1 from hr.commission_rules r where r.tenant_id = p_tenant and r.active and (r.user_id is null or r.user_id = v_user)) then
    return null;
  end if;
  select coalesce(sum(l.commission), 0) into v_earned from hr.commission_lines(p_tenant, v_from, v_to) l where l.user_id = v_user;
  -- Without invoice commission the target says nothing about what they earn on it
  if coalesce((select b.basis from hr.commission_invoice_basis b where b.tenant_id = p_tenant and b.from_date <= current_date
                order by b.from_date desc limit 1), 'off') <> 'off' then
    v_pct := hr.commission_target_pct(p_tenant, v_user, v_from);
    select r.rate_pct, r.pays into v_rate, v_pays from hr.commission_rule_for(p_tenant, v_user, 'invoices', null, null, v_pct) r;
    -- Only plain percentages can be compared in one sentence
    if v_pays <> 'percent' then v_rate := null; end if;
    if v_pct is not null and coalesce(v_pays, 'percent') = 'percent' then
      select t.amount into v_target from crm.targets t where t.tenant_id = p_tenant and t.user_id = v_user and t.month = v_from;
      select c.min_target_pct, n.rate_pct into v_next, v_next_rate
        from (select distinct r.min_target_pct from hr.commission_rules r
               where r.tenant_id = p_tenant and r.active and r.applies_to in ('all', 'invoices') and (r.user_id is null or r.user_id = v_user)
                 and r.min_target_pct > v_pct) c
       cross join lateral hr.commission_rule_for(p_tenant, v_user, 'invoices', null, null, c.min_target_pct) n
       where n.pays = 'percent' and n.rate_pct > coalesce(v_rate, 0) order by c.min_target_pct limit 1;
    end if;
  end if;
  return jsonb_build_object('currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'earned', v_earned, 'rate', v_rate,
    'next_pct', v_next, 'next_rate', v_next_rate, 'next_needs', round(v_target * (v_next - v_pct) / 100, 2));
end $$;

-- Writing ---------------------------------------------------------------------------------------------------------------

create or replace function hr.save_commission_rule(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
DECLARE out_id uuid; who uuid := nullif(p_data->>'user_id', '')::uuid; kind text := p_data->>'applies_to';
  itm uuid := nullif(p_data->>'item_id', '')::uuid; svc uuid := nullif(p_data->>'service_id', '')::uuid; v_min text := nullif(p_data->>'min_target_pct', '');
  v_old hr.commission_rules; v_pays text; v_rate text := coalesce(p_data->>'rate_pct', ''); v_fixed text; v_steps jsonb; v_step jsonb; v_from numeric; v_start date; v_off date;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.save_commission_rule', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF kind IS NULL OR kind NOT IN ('all','products','services','item','service','field','invoices','first_order') THEN RAISE EXCEPTION 'Choose what the rule covers'; END IF;
  IF p_id IS NOT NULL THEN SELECT * INTO v_old FROM hr.commission_rules WHERE id = p_id AND tenant_id = p_tenant; END IF;
  -- Screens that do not know the ways to pay leave the key out; keep what is there
  v_pays := coalesce(nullif(p_data->>'pays', ''), v_old.pays, 'percent');
  IF v_pays NOT IN ('percent', 'profit', 'fixed', 'ladder') THEN RAISE EXCEPTION 'Choose how the rule pays'; END IF;
  IF kind = 'first_order' AND v_pays <> 'fixed' THEN RAISE EXCEPTION 'A first-order bonus is a fixed amount'; END IF;
  IF v_pays IN ('percent', 'profit') THEN
    IF v_rate !~ '^\d{1,3}(\.\d+)?$' OR v_rate::numeric > 100 THEN RAISE EXCEPTION 'Enter a rate from 0 to 100%%'; END IF;
  ELSE
    v_rate := '0';
  END IF;
  IF v_pays = 'fixed' THEN
    v_fixed := CASE WHEN p_data ? 'pays' THEN coalesce(p_data->>'fixed_amount', '') ELSE v_old.fixed_amount::text END;
    IF v_fixed !~ '^\d{1,9}(\.\d+)?$' OR round(v_fixed::numeric, 2) <= 0 THEN RAISE EXCEPTION 'Enter an amount above 0'; END IF;
  ELSIF v_pays = 'ladder' THEN
    v_steps := CASE WHEN p_data ? 'pays' THEN p_data->'steps' ELSE v_old.steps END;
    IF jsonb_typeof(v_steps) IS DISTINCT FROM 'array' OR jsonb_array_length(v_steps) NOT BETWEEN 2 AND 10 THEN RAISE EXCEPTION 'A ladder needs 2 to 10 steps'; END IF;
    FOR v_step IN SELECT x FROM jsonb_array_elements(v_steps) WITH ORDINALITY s(x, n) ORDER BY n LOOP
      IF coalesce(v_step->>'from', '') !~ '^\d{1,12}(\.\d+)?$' THEN RAISE EXCEPTION 'Each step needs the sales amount it starts from'; END IF;
      IF coalesce(v_step->>'rate', '') !~ '^\d{1,3}(\.\d+)?$' OR (v_step->>'rate')::numeric > 100 THEN RAISE EXCEPTION 'Each step needs a rate from 0 to 100%%'; END IF;
      IF v_from IS NULL AND (v_step->>'from')::numeric <> 0 THEN RAISE EXCEPTION 'The first step starts from 0'; END IF;
      IF (v_step->>'from')::numeric <= v_from THEN RAISE EXCEPTION 'Each step must start above the one before it'; END IF;
      v_from := (v_step->>'from')::numeric;
    END LOOP;
    SELECT jsonb_agg(jsonb_build_object('from', (x->>'from')::numeric, 'rate', (x->>'rate')::numeric) ORDER BY n) INTO v_steps FROM jsonb_array_elements(v_steps) WITH ORDINALITY s(x, n);
  END IF;
  IF kind = 'first_order' THEN
    v_min := NULL;
    -- From this month on. Turning another rule into a bonus, giving it to someone it did not cover, or switching one back on in a later
    -- month pays nothing for the time before. Off and on again within a month changes nothing.
    v_start := CASE WHEN v_old.applies_to = 'first_order' AND (v_old.user_id IS NULL OR v_old.user_id = who)
                         AND (v_old.active OR v_old.bonus_off >= date_trunc('month', current_date)::date)
                    THEN v_old.bonus_from ELSE date_trunc('month', current_date)::date END;
    v_off := CASE WHEN coalesce((p_data->>'active')::boolean, true) THEN NULL WHEN v_old.active IS FALSE THEN v_old.bonus_off ELSE current_date END;
  END IF;
  IF v_min IS NOT NULL AND (v_min !~ '^\d{1,4}(\.\d+)?$' OR v_min::numeric <= 0 OR v_min::numeric > 1000) THEN
    RAISE EXCEPTION 'Enter a share of the target from 1 to 1000%%, or leave it empty';
  END IF;
  IF who IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = who) THEN RAISE EXCEPTION 'That person is not on the team'; END IF;
  IF kind = 'item' AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = itm AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a product'; END IF;
  IF kind = 'service' AND NOT EXISTS (SELECT 1 FROM scheduler.services WHERE id = svc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a service'; END IF;
  IF kind <> 'item' THEN itm := NULL; END IF;
  IF kind <> 'service' THEN svc := NULL; END IF;
  IF p_id IS NULL THEN
    INSERT INTO hr.commission_rules (tenant_id, user_id, applies_to, item_id, service_id, rate_pct, active, min_target_pct, pays, fixed_amount, steps, bonus_from, bonus_off)
      VALUES (p_tenant, who, kind, itm, svc, v_rate::numeric, coalesce((p_data->>'active')::boolean, true), v_min::numeric, v_pays, round(v_fixed::numeric, 2), v_steps, v_start, v_off) RETURNING id INTO out_id;
  ELSE
    -- Screens that do not know about target shares leave the key out; keep what is there
    UPDATE hr.commission_rules SET user_id = who, applies_to = kind, item_id = itm, service_id = svc, rate_pct = v_rate::numeric,
        pays = v_pays, fixed_amount = round(v_fixed::numeric, 2), steps = v_steps, bonus_from = v_start, bonus_off = v_off,
        active = coalesce((p_data->>'active')::boolean, true),
        min_target_pct = CASE WHEN p_data ? 'min_target_pct' OR kind = 'first_order' THEN v_min::numeric ELSE min_target_pct END
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN out_id;
END $$;

create or replace function hr.approve_commissions(p_tenant uuid, p_from date, p_to date, p_users uuid[])
returns json language plpgsql security definer set search_path to '' as $$
DECLARE made int := 0; n int; rec record; clash record; skipped text[] := '{}';
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.approve_commissions', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Pick a period'; END IF;
  -- Sales made later in the period could not be locked in any more
  IF p_to >= current_date THEN RAISE EXCEPTION 'This period is not over yet. Pick an end date before today, or lock it in after %.', to_char(p_to, 'FMDD Mon YYYY'); END IF;
  -- A target rate or a ladder covers the whole month, so part of a month could be locked in at the wrong rate
  IF EXISTS (SELECT 1 FROM hr.commission_rules WHERE tenant_id = p_tenant AND active AND (min_target_pct IS NOT NULL OR pays = 'ladder'))
     AND ((p_from <> date_trunc('month', p_from)::date
           -- or the rest of a month that was started before the rule was made
           AND NOT EXISTS (SELECT 1 FROM hr.commission_statements WHERE tenant_id = p_tenant AND period_to = p_from - 1 AND period_from <= period_to)) OR p_to <> (date_trunc('month', p_to) + interval '1 month - 1 day')::date) THEN
    RAISE EXCEPTION 'You have rules that depend on the whole month''s sales. Pick whole months, from the first day to the last.';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8905));
  FOR rec IN
    SELECT l.user_id, coalesce(sum(l.sale), 0) sales, coalesce(sum(l.commission), 0) amount,
      coalesce(sum(l.commission) FILTER (WHERE l.source = 'Carried over'), 0) brought,
      coalesce(jsonb_agg(jsonb_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission, 'how', l.how, 'units', l.units))
        FILTER (WHERE l.source IS NOT NULL), '[]') lines, bool_or(l.source IS NULL) again
    FROM (SELECT * FROM hr.commission_lines(p_tenant, p_from, p_to)
          UNION ALL SELECT * FROM hr.commission_catch_up(p_tenant, p_from, p_to)
          -- Locked in before but not paid: comes along even when nothing is left of it
          UNION ALL SELECT cs.user_id, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM hr.commission_statements cs
            WHERE cs.tenant_id = p_tenant AND cs.period_from = p_from AND cs.period_to = p_to) l
    WHERE p_users IS NULL OR l.user_id = ANY(p_users)
    -- Also when it adds up to nothing: what was earned and taken back is then settled
    GROUP BY 1 HAVING bool_or(l.commission <> 0) OR bool_or(l.source IS NULL)
  LOOP
    SELECT cs.period_from, cs.period_to INTO clash FROM hr.commission_statements cs
      WHERE cs.tenant_id = p_tenant AND cs.user_id = rec.user_id AND cs.period_to >= cs.period_from
        AND cs.period_from <= p_to AND cs.period_to >= p_from AND (cs.period_from, cs.period_to) <> (p_from, p_to)
      ORDER BY cs.period_from LIMIT 1;
    IF FOUND THEN
      skipped := skipped || format('%s (%s to %s)', inventory.rt_user_name(rec.user_id), to_char(clash.period_from, 'FMDD Mon YYYY'), to_char(clash.period_to, 'FMDD Mon YYYY'));
      CONTINUE;
    END IF;
    IF rec.amount < 0 THEN
      rec.lines := rec.lines || jsonb_build_object('source', 'Carried to next statement', 'ref', NULL, 'date', p_to, 'item', NULL, 'sale', 0, 'rate', NULL, 'commission', -rec.amount);
    END IF;
    INSERT INTO hr.commission_statements AS cs (tenant_id, user_id, period_from, period_to, sales, amount, lines, carried)
      VALUES (p_tenant, rec.user_id, p_from, p_to, rec.sales, greatest(rec.amount, 0), rec.lines, least(rec.amount, 0) - rec.brought)
      ON CONFLICT (tenant_id, user_id, period_from, period_to) DO UPDATE
        SET sales = EXCLUDED.sales, amount = EXCLUDED.amount, lines = EXCLUDED.lines, carried = EXCLUDED.carried, approved_by = auth.uid(), approved_at = now()
        -- Not one that is already paid, or on its way in a pay run
        WHERE cs.status = 'payable' AND cs.pay_run_id IS NULL;
    GET DIAGNOSTICS n = ROW_COUNT;
    made := made + n;
  END LOOP;
  IF made = 0 AND skipped <> '{}' THEN
    RAISE EXCEPTION 'These people already have a statement for some of these days: %. Pick dates that do not overlap it, or the same sales are paid twice.', array_to_string(skipped, ', ');
  END IF;
  RETURN json_build_object('statements', made, 'skipped', skipped);
END $$;

-- The commission check (6390) -------------------------------------------------------------------------------------------

create or replace function analytics.cc_rows(p_tenant uuid, p_from date, p_today date)
returns table (sid uuid, user_id uuid, status text, bucket text, paid_c numeric, now_c numeric, d date, source text, ref text, item text, sale_then numeric, sale_now numeric)
language sql stable security definer set search_path to '' as $$
  with cur as (
    select l.user_id, l.source, coalesce(l.ref, '') ref, coalesce(l.item, '') item, l.happened_on d, l.sale, l.commission, l.how,
           row_number() over (partition by l.user_id, l.source, coalesce(l.ref, ''), coalesce(l.item, ''), l.happened_on order by l.sale, l.commission) rn
      from hr.commission_lines(p_tenant, p_from, p_today) l
  ), st as (
    select s.* from hr.commission_statements s
     where s.tenant_id = p_tenant and s.period_from between p_from and p_today and jsonb_typeof(s.lines) = 'array'
  ), sl as (
    select s.id sid, s.user_id, s.status, e->>'source' source, coalesce(e->>'ref', '') ref, coalesce(e->>'item', '') item,
           (e->>'date')::date d, coalesce((e->>'sale')::numeric, 0) sale, coalesce((e->>'commission')::numeric, 0) commission, e->>'how' how,
           row_number() over (partition by s.id, e->>'source', coalesce(e->>'ref', ''), coalesce(e->>'item', ''), e->>'date'
                              order by coalesce((e->>'sale')::numeric, 0), coalesce((e->>'commission')::numeric, 0)) rn
      from st s cross join lateral jsonb_array_elements(s.lines) e
     where e->>'source' not in ('Correction', 'Van sale correction', 'Field job correction', 'New customer bonus correction', 'Carried over', 'Carried to next statement')
  ), sc as (
    select s.id sid, s.user_id, s.status, c.source, c.ref, c.item, c.d, c.sale, c.commission, c.rn, c.how
      from st s join cur c on c.user_id = s.user_id and c.d between s.period_from and s.period_to
  ), paired as (
    select coalesce(a.sid, b.sid) sid, coalesce(a.user_id, b.user_id) user_id, coalesce(a.status, b.status) status,
           case when a.sid is null then 'missing'
                when b.sid is null then 'gone'
                when abs(a.commission - b.commission) < 0.005 then 'same'
                when b.sale < a.sale - 0.005 then 'refund'
                else 'rate' end bucket,
           coalesce(a.commission, 0) paid_c, coalesce(b.commission, 0) now_c,
           coalesce(a.d, b.d) d, coalesce(a.source, b.source) source, coalesce(a.ref, b.ref) ref, coalesce(a.item, b.item) item,
           a.sale sale_then, b.sale sale_now, a.how how_then, b.how how_now
      from sl a full join sc b
        on a.sid = b.sid and a.source = b.source and a.ref = b.ref and a.item = b.item and a.d = b.d and a.rn = b.rn
  )
  select p.sid, p.user_id, p.status, p.bucket, p.paid_c, p.now_c, p.d, p.source, p.ref, p.item, p.sale_then, p.sale_now
    from paired p where p.bucket <> 'same'
     -- What changed on an invoice is put right on the next statement; only a changed rate is worth showing
     and (hr.commission_sale_key(p.source, p.ref, p.item) is null or (p.bucket = 'rate' and p.sale_then = p.sale_now))
     -- A bonus is put right on the next statement too. A ladder's rate moves with every sale of the month and a cost can change
     -- after the sale, so a new rate on the same sale is not a mistake.
     and p.source <> 'New customer bonus'
     and not (p.bucket = 'rate' and 'ladder' in (coalesce(p.how_then, ''), coalesce(p.how_now, '')))
     and not (p.bucket = 'rate' and coalesce(p.how_then, '') in ('profit', 'no_cost') and coalesce(p.how_now, '') in ('profit', 'no_cost'))
  union all
  -- earned in a closed month and on no statement of that person
  select null::uuid, c.user_id, null, 'never', 0, c.commission, c.d, c.source, c.ref, c.item, null, c.sale
    from cur c
   where c.d < date_trunc('month', p_today)::date and c.commission > 0
     and not exists (select 1 from hr.commission_statements s2
                      where s2.tenant_id = p_tenant and s2.user_id = c.user_id and c.d between s2.period_from and s2.period_to)
$$;

-- Grants ----------------------------------------------------------------------------------------------------------------

drop function if exists hr.commission_rate(uuid, uuid, text, uuid, uuid, numeric); -- now commission_rule_for
revoke all on function hr.commission_item_cost(uuid, uuid, uuid), hr.commission_cost(uuid, uuid, jsonb), hr.commission_invoice_profit(uuid, uuid, jsonb), hr.commission_ladder_pct(jsonb, numeric),
  hr.commission_rule_for(uuid, uuid, text, uuid, uuid, numeric), hr.commission_invoice_sales(uuid, date, date), hr.commission_sales(uuid, date, date),
  hr.commission_locked(jsonb), hr.commission_worked(uuid, date, date, text[]), hr.commission_bonuses(uuid, date, date), hr.commission_lines(uuid, date, date), hr.commission_catch_up(uuid, date, date)
  from public, anon, authenticated;
