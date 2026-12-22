-- Undo 8905. Run it in one transaction that stops at the first error: the checks come first and nothing may run past them.
-- Rules that need a target share, or cover invoices, did not exist before; they are switched off, not turned into always-on rules.
-- Van sales and field jobs then earn on their invoice date again: ones invoiced in a period already locked in, but not paid yet, need adding by hand.
-- Undoing it while commission waits in a pay run, or a balance is open, would lose track of who has been paid.
do $$ begin
  if exists (select 1 from hr.commission_statements where pay_run_id is not null and status = 'payable') then
    raise exception 'Commission is waiting in an unpaid pay run. Pay or delete that run first.';
  end if;
  if exists (select 1 from hr.commission_statements group by tenant_id, user_id having sum(carried) <> 0) then
    raise exception 'Someone still has a commission balance carried over. Settle it first.';
  end if;
end $$;

-- The functions as they were
CREATE OR REPLACE FUNCTION hr.approve_commissions(p_tenant uuid, p_from date, p_to date, p_users uuid[])
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE made int := 0; rec record;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.approve_commissions', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Pick a period'; END IF;
  FOR rec IN
    SELECT l.user_id, sum(l.sale) sales, sum(l.commission) amount,
      jsonb_agg(jsonb_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission)) lines
    FROM hr.commission_lines(p_tenant, p_from, p_to) l
    WHERE p_users IS NULL OR l.user_id = ANY(p_users)
    GROUP BY 1 HAVING sum(l.commission) > 0
  LOOP
    IF EXISTS (SELECT 1 FROM hr.commission_statements WHERE tenant_id = p_tenant AND user_id = rec.user_id AND period_from = p_from AND period_to = p_to AND status = 'paid') THEN
      CONTINUE;
    END IF;
    INSERT INTO hr.commission_statements (tenant_id, user_id, period_from, period_to, sales, amount, lines)
      VALUES (p_tenant, rec.user_id, p_from, p_to, rec.sales, rec.amount, rec.lines)
      ON CONFLICT (tenant_id, user_id, period_from, period_to) DO UPDATE
        SET sales = EXCLUDED.sales, amount = EXCLUDED.amount, lines = EXCLUDED.lines, approved_by = auth.uid(), approved_at = now();
    made := made + 1;
  END LOOP;
  RETURN json_build_object('statements', made);
END $function$
;
CREATE OR REPLACE FUNCTION hr.commission_lines(p_tenant uuid, p_from date, p_to date)
 RETURNS TABLE(user_id uuid, source text, ref text, happened_on date, item text, kind text, sale numeric, rate_pct numeric, commission numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH sales AS (
    SELECT o.created_by uid, 'Shop order' src, '#' || o.number ref, o.paid_at::date d, ol.item_id, NULL::uuid service_id, ol.name label, 'products' kind,
      round(ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0), 2) value
    FROM commerce.orders o JOIN commerce.order_lines ol ON ol.order_id = o.id
    WHERE o.tenant_id = p_tenant AND o.status IN ('paid','packed','shipped') AND o.created_by IS NOT NULL
      AND o.paid_at::date BETWEEN p_from AND p_to
    UNION ALL
    SELECT vs.rep_user_id, 'Van sale', inv.invoice_number, inv.invoice_date, nullif(l->>'item_id', '')::uuid, NULL, l->>'description', 'products',
      round((l->>'quantity')::numeric * (l->>'unit_price')::numeric, 2)
    FROM inventory.van_sales vs JOIN accounting.invoices inv ON inv.id = vs.invoice_id
    CROSS JOIN LATERAL jsonb_array_elements(inv.line_items) l
    WHERE vs.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND vs.rep_user_id IS NOT NULL
      AND inv.invoice_date BETWEEN p_from AND p_to AND (l->>'unit_price')::numeric > 0
    UNION ALL
    SELECT st.user_id, 'Booking', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, b.service_id, sv.name, 'services', coalesce(sv.price, 0)
    FROM scheduler.bookings b JOIN scheduler.staff st ON st.user_id = b.staff_id AND st.tenant_id = b.tenant_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE b.tenant_id = p_tenant AND b.status = 'booked' AND b.cancelled_at IS NULL AND coalesce(b.attendance, '') NOT IN ('no_show','noshow')
      AND b.starts_at::date BETWEEN p_from AND p_to AND st.user_id IS NOT NULL
    UNION ALL
    SELECT t.staff_user, 'Tip', to_char(b.starts_at, 'DD Mon HH24:MI'), b.starts_at::date, NULL, NULL, 'Tip: ' || sv.name, 'tips', t.amount
    FROM scheduler.booking_tips t JOIN scheduler.bookings b ON b.id = t.booking_id JOIN scheduler.services sv ON sv.id = b.service_id
    WHERE t.tenant_id = p_tenant AND b.starts_at::date BETWEEN p_from AND p_to
    UNION ALL
    -- 919: completed field jobs, once invoiced, credited to the job's technician on the invoice subtotal before tax
    SELECT tc.user_id, 'Field job', field.label(j.number), inv.invoice_date, NULL, NULL, j.title, 'field',
      round(coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0), 0), 2)
    FROM field.jobs j JOIN field.technicians tc ON tc.id = j.technician_id JOIN accounting.invoices inv ON inv.id = j.invoice_id
    WHERE j.tenant_id = p_tenant AND j.status = 'completed' AND tc.user_id IS NOT NULL
      AND inv.tenant_id = p_tenant AND inv.status IN ('sent','partial','paid') AND inv.invoice_date BETWEEN p_from AND p_to
  )
  SELECT s.uid, s.src, s.ref, s.d, s.label, s.kind, s.value,
    CASE WHEN s.kind = 'tips' THEN 100 ELSE r.rate_pct END,
    CASE WHEN s.kind = 'tips' THEN s.value ELSE round(s.value * coalesce(r.rate_pct, 0) / 100, 2) END
  FROM sales s
  LEFT JOIN LATERAL (
    SELECT cr.rate_pct FROM hr.commission_rules cr
    WHERE s.kind <> 'tips' AND cr.tenant_id = p_tenant AND cr.active AND (cr.user_id IS NULL OR cr.user_id = s.uid)
      AND (cr.applies_to = 'all' OR cr.applies_to = s.kind
           OR (cr.applies_to = 'item' AND cr.item_id = s.item_id) OR (cr.applies_to = 'service' AND cr.service_id = s.service_id))
    ORDER BY (cr.user_id IS NOT NULL) DESC, CASE WHEN cr.applies_to IN ('item','service') THEN 0 WHEN cr.applies_to = 'all' THEN 2 ELSE 1 END, cr.created_at
    LIMIT 1
  ) r ON true
  WHERE s.value <> 0;
$function$
;
CREATE OR REPLACE FUNCTION hr.commission_report(p_tenant uuid, p_from date, p_to date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE boss boolean;
BEGIN
  PERFORM inventory.rt_read(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Pick a period'; END IF;
  IF p_to - p_from > 370 THEN RAISE EXCEPTION 'Pick a period of a year or less'; END IF;
  boss := inventory.rt_is_manager(p_tenant);
  RETURN json_build_object(
    'is_manager', boss,
    'staff', coalesce((SELECT json_agg(json_build_object('user_id', x.user_id, 'name', inventory.rt_user_name(x.user_id),
        'sales', x.sales, 'commission', x.commission, 'lines', x.lines,
        'statement', (SELECT json_build_object('id', cs.id, 'status', cs.status, 'amount', cs.amount, 'paid_on', cs.paid_on)
                      FROM hr.commission_statements cs WHERE cs.tenant_id = p_tenant AND cs.user_id = x.user_id AND cs.period_from = p_from AND cs.period_to = p_to))
        ORDER BY x.commission DESC)
      FROM (SELECT l.user_id, sum(l.sale) sales, sum(l.commission) commission,
              json_agg(json_build_object('source', l.source, 'ref', l.ref, 'date', l.happened_on, 'item', l.item, 'sale', l.sale, 'rate', l.rate_pct, 'commission', l.commission) ORDER BY l.happened_on, l.ref) lines
            FROM hr.commission_lines(p_tenant, p_from, p_to) l
            WHERE boss OR l.user_id = auth.uid()
            GROUP BY 1) x), '[]'),
    'rules', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', r.id, 'user_id', r.user_id,
        'who', CASE WHEN r.user_id IS NULL THEN 'Everyone' ELSE inventory.rt_user_name(r.user_id) END,
        'applies_to', r.applies_to, 'item_id', r.item_id, 'service_id', r.service_id,
        'target', coalesce(i.name, sv.name), 'rate_pct', r.rate_pct, 'active', r.active) ORDER BY r.active DESC, r.user_id NULLS LAST, r.created_at)
      FROM hr.commission_rules r LEFT JOIN inventory.items i ON i.id = r.item_id LEFT JOIN scheduler.services sv ON sv.id = r.service_id
      WHERE r.tenant_id = p_tenant), '[]') ELSE '[]' END,
    'team', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', m.user_id, 'name', inventory.rt_user_name(m.user_id)))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]') ELSE '[]' END,
    'items', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM inventory.items WHERE tenant_id = p_tenant), '[]') ELSE '[]' END,
    'services', CASE WHEN boss THEN coalesce((SELECT json_agg(json_build_object('id', id, 'name', name) ORDER BY name) FROM scheduler.services WHERE tenant_id = p_tenant), '[]') ELSE '[]' END,
    'statements', coalesce((SELECT json_agg(json_build_object('id', cs.id, 'user_id', cs.user_id, 'name', inventory.rt_user_name(cs.user_id),
        'period_from', cs.period_from, 'period_to', cs.period_to, 'amount', cs.amount, 'status', cs.status, 'paid_on', cs.paid_on) ORDER BY cs.period_to DESC, cs.amount DESC)
      FROM (SELECT * FROM hr.commission_statements WHERE tenant_id = p_tenant AND (boss OR user_id = auth.uid()) ORDER BY period_to DESC LIMIT 100) cs), '[]')
  );
END $function$
;
CREATE OR REPLACE FUNCTION hr.mark_commission_paid(p_tenant uuid, p_statement uuid, p_paid_on date)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.mark_commission_paid', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  UPDATE hr.commission_statements SET status = 'paid', paid_on = coalesce(p_paid_on, current_date), paid_by = auth.uid()
    WHERE id = p_statement AND tenant_id = p_tenant AND status = 'payable';
  IF NOT FOUND THEN RAISE EXCEPTION 'That statement is not waiting to be paid'; END IF;
  RETURN json_build_object('ok', true);
END $function$
;
CREATE OR REPLACE FUNCTION hr.save_commission_rule(p_tenant uuid, p_id uuid, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE out_id uuid; who uuid := nullif(p_data->>'user_id', '')::uuid; kind text := p_data->>'applies_to';
  itm uuid := nullif(p_data->>'item_id', '')::uuid; svc uuid := nullif(p_data->>'service_id', '')::uuid;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('hr.save_commission_rule', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF kind NOT IN ('all','products','services','item','service','field') THEN RAISE EXCEPTION 'Choose what the rule covers'; END IF;
  IF coalesce(p_data->>'rate_pct', '') !~ '^\d+(\.\d+)?$' OR (p_data->>'rate_pct')::numeric > 100 THEN RAISE EXCEPTION 'Enter a rate from 0 to 100%%'; END IF;
  IF who IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = who) THEN RAISE EXCEPTION 'That person is not on the team'; END IF;
  IF kind = 'item' AND NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = itm AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a product'; END IF;
  IF kind = 'service' AND NOT EXISTS (SELECT 1 FROM scheduler.services WHERE id = svc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a service'; END IF;
  IF kind <> 'item' THEN itm := NULL; END IF;
  IF kind <> 'service' THEN svc := NULL; END IF;
  IF p_id IS NULL THEN
    INSERT INTO hr.commission_rules (tenant_id, user_id, applies_to, item_id, service_id, rate_pct, active)
      VALUES (p_tenant, who, kind, itm, svc, (p_data->>'rate_pct')::numeric, coalesce((p_data->>'active')::boolean, true)) RETURNING id INTO out_id;
  ELSE
    UPDATE hr.commission_rules SET user_id = who, applies_to = kind, item_id = itm, service_id = svc, rate_pct = (p_data->>'rate_pct')::numeric,
        active = coalesce((p_data->>'active')::boolean, true)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO out_id;
    IF out_id IS NULL THEN RAISE EXCEPTION 'Rule not found'; END IF;
  END IF;
  RETURN out_id;
END $function$
;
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
  union all
  -- earned in a closed month and on no statement of that person
  select null::uuid, c.user_id, null, 'never', 0, c.commission, c.d, c.source, c.ref, c.item, null, c.sale
    from cur c
   where c.d < date_trunc('month', p_today)::date and c.commission > 0
     and not exists (select 1 from hr.commission_statements s2
                      where s2.tenant_id = p_tenant and s2.user_id = c.user_id and c.d between s2.period_from and s2.period_to)
$$;

drop trigger if exists commissions_follow_pay_run on hr.pay_runs;
drop function if exists hr.commissions_follow_pay_run(), hr.commission_pay_run(uuid, uuid[], date), hr.save_commission_invoices(uuid, text, date),
  hr.commission_outlook(uuid, uuid), hr.commission_open_from(uuid), hr.commission_invoice_sales(uuid, date, date), hr.commission_catch_up(uuid, date, date),
  hr.commission_rate(uuid, uuid, text, uuid, uuid, numeric), hr.commission_target_pct(uuid, uuid, date),
  hr.commission_sale_key(text, text, text), hr.commission_basis(uuid, date);
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    delete from sysadmin.module_calls where schema_name = 'hr' and name in ('save_commission_invoices', 'commission_pay_run');
  end if;
end $$;
update hr.commission_rules set active = false where min_target_pct is not null or applies_to = 'invoices';
update hr.commission_rules set applies_to = 'all' where applies_to = 'invoices';
alter table hr.commission_rules drop constraint if exists commission_rules_applies_to_check;
alter table hr.commission_rules add constraint commission_rules_applies_to_check
  check (applies_to in ('all', 'products', 'services', 'item', 'service', 'field'));
alter table hr.commission_rules drop column if exists min_target_pct;
alter table hr.commission_statements drop column if exists pay_run_id, drop column if exists pay_employee_id, drop column if exists carried;
drop table if exists hr.commission_invoice_basis;
-- The normal pay run conditions stay corrected on purpose: putting them back would bring the 4104 fault back.
