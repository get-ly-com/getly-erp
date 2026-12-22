-- Undo of 9350: puts back the functions of 8905 as they were.
-- Rules that pay in one of the new ways cannot be kept as they are: they are switched off at 0%, so nobody is paid a wrong rate.
-- Locked-in statements keep their amounts. Lock in what people earned under those rules before running this.

drop function if exists hr.commission_lines(uuid, date, date);
drop function if exists hr.commission_catch_up(uuid, date, date);
drop function if exists hr.commission_invoice_sales(uuid, date, date);

create or replace function hr.commission_rate(p_tenant uuid, p_user uuid, p_kind text, p_item uuid, p_service uuid, p_target_pct numeric)
returns table (rate_pct numeric) language sql stable as $$
  select cr.rate_pct from hr.commission_rules cr
   where cr.tenant_id = p_tenant and cr.active and (cr.user_id is null or cr.user_id = p_user)
     and (cr.applies_to = 'all' or cr.applies_to = p_kind
          or (cr.applies_to = 'item' and cr.item_id = p_item) or (cr.applies_to = 'service' and cr.service_id = p_service))
     and (cr.min_target_pct is null or p_target_pct >= cr.min_target_pct)
   order by (cr.user_id is not null) desc, case when cr.applies_to in ('item', 'service') then 0 when cr.applies_to = 'all' then 2 else 1 end,
            coalesce(cr.min_target_pct, 0) desc, cr.created_at
   limit 1
$$;

create or replace function hr.commission_invoice_sales(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, happened_on date, item text, value numeric, month date, kind text, item_id uuid)
language sql stable security definer set search_path to '' as $$
  with inv as materialized (
    select i.id, i.salesperson_id, i.invoice_number, i.invoice_date, i.customer_name, i.amount, i.line_items,
           i.subtotal * i.exchange_rate as net, i.exchange_rate, hr.commission_basis(p_tenant, i.invoice_date) as basis
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and i.invoice_date >= (select min(b.from_date) from hr.commission_invoice_basis b where b.tenant_id = p_tenant)
  ), earns as (
    -- share: what one unit of the invoice total is worth to this person
    select i.salesperson_id as uid, 'Invoice' as src, i.invoice_number as ref, i.customer_name as item, 'invoices' as kind, null::uuid as item_id,
           i.id, i.basis, i.invoice_date, i.amount, coalesce(i.net / nullif(i.amount, 0), 0) as share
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
           coalesce((l->>'quantity')::numeric * (l->>'unit_price')::numeric * i.exchange_rate / nullif(i.amount, 0), 0)
      from inv i join inventory.van_sales v on v.invoice_id = i.id and v.tenant_id = p_tenant
     cross join lateral jsonb_array_elements(i.line_items) l
     where i.basis = 'paid' and v.rep_user_id is not null and (l->>'unit_price')::numeric > 0
    union all
    select t.user_id, 'Field job', field.label(j.number), j.title, 'field', null, i.id, i.basis, i.invoice_date, i.amount,
           coalesce(i.net / nullif(i.amount, 0), 0)
      from inv i join field.jobs j on j.invoice_id = i.id and j.tenant_id = p_tenant join field.technicians t on t.id = j.technician_id
     where i.basis = 'paid' and j.status = 'completed' and t.user_id is not null
  )
  select e.uid, e.src || ' payment', e.ref, p.payment_date, e.item, round(p.amount * e.share, 2), date_trunc('month', e.invoice_date)::date, e.kind, e.item_id
    from earns e join accounting.payments p on p.invoice_id = e.id
   where e.basis = 'paid' and p.voided_at is null and not p.is_write_off and p.payment_date between p_from and p_to
  union all
  select e.uid, case e.src when 'Invoice' then 'Refund' else e.src || ' refund' end, e.ref, c.credit_date, e.item, -round(c.amount * e.share, 2),
         date_trunc('month', e.invoice_date)::date, e.kind, e.item_id
    from earns e join accounting.credit_notes c on c.invoice_id = e.id
   where e.basis = 'paid' and c.voided_at is null and c.refund_account_id is not null and c.credit_date between p_from and p_to
  union all
  select e.uid, e.src, e.ref, e.invoice_date, e.item,
         round(greatest(e.amount
           - coalesce((select sum(c.amount) from accounting.credit_notes c where c.invoice_id = e.id and c.voided_at is null), 0)
           - coalesce((select sum(p.amount) from accounting.payments p where p.invoice_id = e.id and p.voided_at is null and p.is_write_off), 0),
           0) * e.share, 2),
         date_trunc('month', e.invoice_date)::date, e.kind, e.item_id
    from earns e where e.basis = 'sent' and e.invoice_date between p_from and p_to
$$;

create or replace function hr.commission_lines(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric)
language sql stable security definer set search_path to '' as $$
  WITH sales AS (
    SELECT o.created_by uid, 'Shop order' src, '#' || o.number ref, o.paid_at::date d, ol.item_id, NULL::uuid service_id, ol.name label, 'products' kind,
      round(ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0), 2) value, date_trunc('month', o.paid_at)::date tm
    FROM commerce.orders o JOIN commerce.order_lines ol ON ol.order_id = o.id
    WHERE o.tenant_id = p_tenant AND o.status IN ('paid','packed','shipped') AND o.created_by IS NOT NULL
      AND o.paid_at::date BETWEEN p_from AND p_to
    UNION ALL
    SELECT vs.rep_user_id, 'Van sale', inv.invoice_number, inv.invoice_date, nullif(l->>'item_id', '')::uuid, NULL, l->>'description', 'products',
      round((l->>'quantity')::numeric * (l->>'unit_price')::numeric * inv.exchange_rate, 2), date_trunc('month', inv.invoice_date)::date
    FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id
    CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) l
    WHERE vs.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND vs.rep_user_id IS NOT NULL
      AND inv.invoice_date BETWEEN p_from AND p_to AND (l->>'unit_price')::numeric > 0
      AND hr.commission_basis(p_tenant, inv.invoice_date) <> 'paid'
    UNION ALL
    SELECT st.user_id, 'Booking', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, b.service_id, sv.name, 'services', coalesce(sv.price, 0),
      date_trunc('month', b.starts_at)::date
    FROM scheduler.bookings b JOIN scheduler.staff st ON st.user_id = b.staff_id AND st.tenant_id = b.tenant_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.cancelled_at IS NULL AND coalesce(b.attendance, '') NOT IN ('no_show','noshow')
      AND b.starts_at::date BETWEEN p_from AND p_to AND st.user_id IS NOT NULL
    UNION ALL
    SELECT t.staff_user, 'Tip', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, NULL, 'Tip: ' || sv.name, 'tips', t.amount, NULL
    FROM scheduler.booking_tips t JOIN scheduler.bookings b ON b.id = t.booking_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE t.tenant_id = p_tenant AND b.starts_at::date BETWEEN p_from AND p_to
    UNION ALL
    -- 919: completed field jobs, once invoiced, credited to the job's technician on the invoice subtotal before tax
    SELECT tc.user_id, 'Field job', field.label(j.number), inv.invoice_date, NULL, NULL, j.title, 'field',
      round(inv.subtotal * inv.exchange_rate, 2), date_trunc('month', inv.invoice_date)::date
    FROM field.jobs j JOIN field.technicians tc ON tc.id = j.technician_id JOIN accounting.invoices inv ON inv.id = j.invoice_id
    WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND tc.user_id IS NOT NULL
      AND inv.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND inv.invoice_date BETWEEN p_from AND p_to
      AND hr.commission_basis(p_tenant, inv.invoice_date) <> 'paid'
    UNION ALL
    SELECT i.user_id, i.source, i.ref, i.happened_on, i.item_id, NULL, i.item, i.kind, i.value, i.month
    FROM hr.commission_invoice_sales(p_tenant, p_from, p_to) i
  ), reached AS MATERIALIZED (
    -- Only worked out when some rule asks for it
    SELECT m.uid, m.tm, hr.commission_target_pct(p_tenant, m.uid, m.tm) pct
    FROM (SELECT DISTINCT uid, tm FROM sales WHERE tm IS NOT NULL) m
    WHERE EXISTS (SELECT 1 FROM hr.commission_rules WHERE tenant_id = p_tenant AND active AND min_target_pct IS NOT NULL)
  )
  SELECT s.uid, s.src, s.ref, s.d, s.label, s.kind, s.value,
    CASE WHEN s.kind = 'tips' THEN 100 WHEN k.rate IS NOT NULL THEN round(k.rate, 2) ELSE r.rate_pct END,
    CASE WHEN s.kind = 'tips' THEN s.value ELSE round(s.value * coalesce(k.rate, r.rate_pct, 0) / 100, 2) END
  FROM sales s
  LEFT JOIN reached g ON g.uid = s.uid AND g.tm = s.tm
  LEFT JOIN LATERAL hr.commission_rate(p_tenant, s.uid, s.kind, s.item_id, s.service_id, g.pct) r ON s.kind <> 'tips'
  -- A refund takes back what the invoice earned: the rate it was locked in with, as the refund itself lowers the target share
  LEFT JOIN LATERAL (
    SELECT sum((e->>'commission')::numeric) * 100 / sum((e->>'sale')::numeric) rate
    FROM hr.commission_statements cs CROSS JOIN LATERAL jsonb_array_elements(cs.lines) e
    WHERE cs.tenant_id = p_tenant AND cs.user_id = s.uid AND cs.period_to < s.d
      AND hr.commission_sale_key(e->>'source', e->>'ref', e->>'item') = hr.commission_sale_key(s.src, s.ref, s.label)
      AND (e->>'sale')::numeric > 0) k ON s.src IN ('Refund', 'Van sale refund', 'Field job refund')
  WHERE s.value <> 0;
$$;

create or replace function hr.commission_catch_up(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric)
language sql stable security definer set search_path to '' as $$
  with others as (
    select s.* from hr.commission_statements s
     where s.tenant_id = p_tenant and (s.period_from, s.period_to) <> (p_from, p_to)
       and not exists (select 1 from hr.commission_statements x
                        where x.tenant_id = p_tenant and x.user_id = s.user_id and x.period_to >= x.period_from
                          and case when (x.period_from, x.period_to) = (p_from, p_to) then x.status = 'paid' or x.pay_run_id is not null
                                   else x.period_from <= p_to and x.period_to >= p_from end)
  ), settled as (
    select o.user_id, x.key, max(e->>'ref') ref, max(e->>'item') item, sum((e->>'sale')::numeric) sale,
           sum((e->>'commission')::numeric) filter (where (e->>'sale')::numeric > 0) * 100
             / sum((e->>'sale')::numeric) filter (where (e->>'sale')::numeric > 0) locked_rate -- of what was earned, not of what is left
      from others o cross join lateral jsonb_array_elements(o.lines) e
     cross join lateral (select hr.commission_sale_key(e->>'source', e->>'ref', e->>'item') as key) x
     where x.key is not null group by 1, 2
  ), due as (
    select i.user_id, hr.commission_sale_key(i.source, i.ref, i.item) as key, max(i.ref) ref, max(i.item) item, sum(i.value) sale, max(i.month) as month,
           max(i.item_id::text)::uuid item_id
      from hr.commission_invoice_sales(p_tenant,
             (select min(o.period_from) from others o),
             (select max(o.period_to) from others o)) i
     where exists (select 1 from others o where o.user_id = i.user_id and i.happened_on between o.period_from and o.period_to)
     group by 1, 2
  ), diff as (
    select coalesce(d.user_id, s.user_id) user_id, coalesce(d.ref, s.ref) ref, coalesce(d.item, s.item) item, d.month, d.item_id,
           split_part(coalesce(d.key, s.key), '|', 1) family,
           coalesce(d.sale, 0) - coalesce(s.sale, 0) sale, s.locked_rate
      from due d full join settled s on s.user_id = d.user_id and s.key = d.key
  )
  -- At the rate it was locked in with; a sale that is new to the person takes today's rule
  select d.user_id, case d.family when 'Invoice' then 'Correction' else d.family || ' correction' end, d.ref, p_from, d.item, f.kind, d.sale, round(r.rate, 2), round(d.sale * coalesce(r.rate, 0) / 100, 2)
    from diff d cross join lateral (select case d.family when 'Van sale' then 'products' when 'Field job' then 'field' else 'invoices' end as kind) f
   cross join lateral (select coalesce(d.locked_rate,
           (select c.rate_pct from hr.commission_rate(p_tenant, d.user_id, f.kind, d.item_id, null, hr.commission_target_pct(p_tenant, d.user_id, d.month)) c)) rate) r
   where d.sale <> 0
  union all
  select o.user_id, 'Carried over', null, p_from, 'From an earlier statement', 'carried', 0, null, sum(o.carried)
    from others o group by 1 having sum(o.carried) <> 0
$$;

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
              json_agg(json_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission) ORDER BY l.happened_on, l.ref) lines
            FROM (SELECT * FROM hr.commission_lines(p_tenant, p_from, p_to) UNION ALL SELECT * FROM hr.commission_catch_up(p_tenant, p_from, p_to)) l
            WHERE boss OR l.user_id = auth.uid()
            GROUP BY 1) x), '[]'),
    'rules', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', r.id, 'user_id', r.user_id,
        'who', CASE WHEN r.user_id IS NULL THEN 'Everyone' ELSE inventory.rt_user_name(r.user_id) END,
        'applies_to', r.applies_to, 'item_id', r.item_id, 'service_id', r.service_id, 'min_target_pct', r.min_target_pct,
        'target', coalesce(i.name, sv.name), 'rate_pct', r.rate_pct, 'active', r.active) ORDER BY r.active DESC, r.user_id NULLS LAST, r.min_target_pct NULLS FIRST, r.created_at)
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
  v_pct numeric; v_rate numeric; v_next numeric; v_next_rate numeric; v_target numeric; v_earned numeric;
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
    select r.rate_pct into v_rate from hr.commission_rate(p_tenant, v_user, 'invoices', null, null, v_pct) r;
    if v_pct is not null then
      select t.amount into v_target from crm.targets t where t.tenant_id = p_tenant and t.user_id = v_user and t.month = v_from;
      select c.min_target_pct, n.rate_pct into v_next, v_next_rate
        from (select distinct r.min_target_pct from hr.commission_rules r
               where r.tenant_id = p_tenant and r.active and r.applies_to in ('all', 'invoices') and (r.user_id is null or r.user_id = v_user)
                 and r.min_target_pct > v_pct) c
       cross join lateral hr.commission_rate(p_tenant, v_user, 'invoices', null, null, c.min_target_pct) n
       where n.rate_pct > coalesce(v_rate, 0) order by c.min_target_pct limit 1;
    end if;
  end if;
  return jsonb_build_object('currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'earned', v_earned, 'rate', v_rate,
    'next_pct', v_next, 'next_rate', v_next_rate, 'next_needs', round(v_target * (v_next - v_pct) / 100, 2));
end $$;

create or replace function hr.save_commission_rule(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
DECLARE out_id uuid; who uuid := nullif(p_data->>'user_id', '')::uuid; kind text := p_data->>'applies_to';
  itm uuid := nullif(p_data->>'item_id', '')::uuid; svc uuid := nullif(p_data->>'service_id', '')::uuid; v_min text := nullif(p_data->>'min_target_pct', '');
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.save_commission_rule', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF kind IS NULL OR kind NOT IN ('all','products','services','item','service','field','invoices') THEN RAISE EXCEPTION 'Choose what the rule covers'; END IF;
  IF coalesce(p_data->>'rate_pct', '') !~ '^\d+(\.\d+)?$' OR (p_data->>'rate_pct')::numeric > 100 THEN RAISE EXCEPTION 'Enter a rate from 0 to 100%%'; END IF;
  IF v_min IS NOT NULL AND (v_min !~ '^\d{1,4}(\.\d+)?$' OR v_min::numeric <= 0 OR v_min::numeric > 1000) THEN
    RAISE EXCEPTION 'Enter a share of the target from 1 to 1000%%, or leave it empty';
  END IF;
  IF who IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = who) THEN RAISE EXCEPTION 'That person is not on the team'; END IF;
  IF kind = 'item' AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = itm AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a product'; END IF;
  IF kind = 'service' AND NOT EXISTS (SELECT 1 FROM scheduler.services WHERE id = svc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a service'; END IF;
  IF kind <> 'item' THEN itm := NULL; END IF;
  IF kind <> 'service' THEN svc := NULL; END IF;
  IF p_id IS NULL THEN
    INSERT INTO hr.commission_rules (tenant_id, user_id, applies_to, item_id, service_id, rate_pct, active, min_target_pct)
      VALUES (p_tenant, who, kind, itm, svc, (p_data->>'rate_pct')::numeric, coalesce((p_data->>'active')::boolean, true), v_min::numeric) RETURNING id INTO out_id;
  ELSE
    -- Screens that do not know about target shares leave the key out; keep what is there
    UPDATE hr.commission_rules SET user_id = who, applies_to = kind, item_id = itm, service_id = svc, rate_pct = (p_data->>'rate_pct')::numeric,
        active = coalesce((p_data->>'active')::boolean, true),
        min_target_pct = CASE WHEN p_data ? 'min_target_pct' THEN v_min::numeric ELSE min_target_pct END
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
  -- A target rate covers the whole month, so part of a month could be locked in at the wrong rate
  IF EXISTS (SELECT 1 FROM hr.commission_rules WHERE tenant_id = p_tenant AND active AND min_target_pct IS NOT NULL)
     AND ((p_from <> date_trunc('month', p_from)::date
           -- or the rest of a month that was started before the rule was made
           AND NOT EXISTS (SELECT 1 FROM hr.commission_statements WHERE tenant_id = p_tenant AND period_to = p_from - 1 AND period_from <= period_to)) OR p_to <> (date_trunc('month', p_to) + interval '1 month - 1 day')::date) THEN
    RAISE EXCEPTION 'You have rules that depend on the monthly sales target. Pick whole months, from the first day to the last.';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8905));
  FOR rec IN
    SELECT l.user_id, coalesce(sum(l.sale), 0) sales, coalesce(sum(l.commission), 0) amount,
      coalesce(sum(l.commission) FILTER (WHERE l.source = 'Carried over'), 0) brought,
      coalesce(jsonb_agg(jsonb_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission))
        FILTER (WHERE l.source IS NOT NULL), '[]') lines, bool_or(l.source IS NULL) again
    FROM (SELECT * FROM hr.commission_lines(p_tenant, p_from, p_to)
          UNION ALL SELECT * FROM hr.commission_catch_up(p_tenant, p_from, p_to)
          -- Locked in before but not paid: comes along even when nothing is left of it
          UNION ALL SELECT cs.user_id, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL FROM hr.commission_statements cs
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

create or replace function analytics.cc_rows(p_tenant uuid, p_from date, p_today date)
returns table (sid uuid, user_id uuid, status text, bucket text, paid_c numeric, now_c numeric, d date, source text, ref text, item text, sale_then numeric, sale_now numeric)
language sql stable security definer set search_path to '' as $$
  with cur as (
    select l.user_id, l.source, coalesce(l.ref, '') ref, coalesce(l.item, '') item, l.happened_on d, l.sale, l.commission,
           row_number() over (partition by l.user_id, l.source, coalesce(l.ref, ''), coalesce(l.item, ''), l.happened_on order by l.sale, l.commission) rn
      from hr.commission_lines(p_tenant, p_from, p_today) l
  ), st as (
    select s.* from hr.commission_statements s
     where s.tenant_id = p_tenant and s.period_from between p_from and p_today and jsonb_typeof(s.lines) = 'array'
  ), sl as (
    select s.id sid, s.user_id, s.status, e->>'source' source, coalesce(e->>'ref', '') ref, coalesce(e->>'item', '') item,
           (e->>'date')::date d, coalesce((e->>'sale')::numeric, 0) sale, coalesce((e->>'commission')::numeric, 0) commission,
           row_number() over (partition by s.id, e->>'source', coalesce(e->>'ref', ''), coalesce(e->>'item', ''), e->>'date'
                              order by coalesce((e->>'sale')::numeric, 0), coalesce((e->>'commission')::numeric, 0)) rn
      from st s cross join lateral jsonb_array_elements(s.lines) e
     where e->>'source' not in ('Correction', 'Van sale correction', 'Field job correction', 'Carried over', 'Carried to next statement')
  ), sc as (
    select s.id sid, s.user_id, s.status, c.source, c.ref, c.item, c.d, c.sale, c.commission, c.rn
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
           a.sale sale_then, b.sale sale_now
      from sl a full join sc b
        on a.sid = b.sid and a.source = b.source and a.ref = b.ref and a.item = b.item and a.d = b.d and a.rn = b.rn
  )
  select p.sid, p.user_id, p.status, p.bucket, p.paid_c, p.now_c, p.d, p.source, p.ref, p.item, p.sale_then, p.sale_now
    from paired p where p.bucket <> 'same'
     -- What changed on an invoice is put right on the next statement; only a changed rate is worth showing
     and (hr.commission_sale_key(p.source, p.ref, p.item) is null or (p.bucket = 'rate' and p.sale_then = p.sale_now))
  union all
  -- earned in a closed month and on no statement of that person
  select null::uuid, c.user_id, null, 'never', 0, c.commission, c.d, c.source, c.ref, c.item, null, c.sale
    from cur c
   where c.d < date_trunc('month', p_today)::date and c.commission > 0
     and not exists (select 1 from hr.commission_statements s2
                      where s2.tenant_id = p_tenant and s2.user_id = c.user_id and c.d between s2.period_from and s2.period_to)
$$;

drop function if exists hr.commission_bonuses(uuid, date, date);
drop function if exists hr.commission_worked(uuid, date, date, text[]);
drop function if exists hr.commission_locked(jsonb);
drop function if exists hr.commission_sales(uuid, date, date);
drop function if exists hr.commission_rule_for(uuid, uuid, text, uuid, uuid, numeric);
drop function if exists hr.commission_ladder_pct(jsonb, numeric);
drop function if exists hr.commission_invoice_profit(uuid, uuid, jsonb);
drop function if exists hr.commission_cost(uuid, uuid, jsonb);
drop function if exists hr.commission_item_cost(uuid, uuid, uuid);

update hr.commission_rules set active = false, rate_pct = 0, applies_to = case applies_to when 'first_order' then 'all' else applies_to end
 where pays <> 'percent' or applies_to = 'first_order';
alter table hr.commission_rules drop constraint if exists commission_rules_applies_to_check;
alter table hr.commission_rules add constraint commission_rules_applies_to_check
  check (applies_to in ('all', 'products', 'services', 'item', 'service', 'field', 'invoices'));
alter table hr.commission_rules drop constraint if exists commission_rules_pays_check;
alter table hr.commission_rules drop column if exists pays, drop column if exists fixed_amount, drop column if exists steps, drop column if exists bonus_from, drop column if exists bonus_off;

revoke all on function hr.commission_rate(uuid, uuid, text, uuid, uuid, numeric), hr.commission_invoice_sales(uuid, date, date),
  hr.commission_lines(uuid, date, date), hr.commission_catch_up(uuid, date, date) from public, anon, authenticated;
