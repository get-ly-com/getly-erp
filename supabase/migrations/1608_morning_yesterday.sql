-- 1608: "Yesterday" and "Coming up" for the morning summary (migration 220).
-- The morning email already covers cash, who owes you, things waiting for approval and today's tasks.
-- This adds what happened yesterday (invoiced, money in, money out, deals won, compared with the same
-- weekday over the previous four weeks) and what is coming up in the next 7 days (bills to pay,
-- payroll), plus low stock and unanswered support tickets. Rules only, worked out from the books.
--   planning.morning_yesterday(p_tenant)                 signed-in preview, as auth.uid()
--   planning.morning_srv_yesterday(p_key, p_tenant, p_user)  server send, worked out as that person
-- Who may call: the same people who get the summary (planning.morning_allowed: owners and admins today).
-- Money figures are limited to owners and admins, as on the business pulse, in case that list grows.
-- If the run can't find this function (migration not applied yet) the email simply leaves these parts out.
-- Additive only: no tables, nothing existing is changed.

CREATE OR REPLACE FUNCTION planning.morning_yesterday(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := auth.uid();
  v_role TEXT;
  v_money BOOLEAN;
  v_tz TEXT := coalesce((SELECT tz FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = auth.uid()), 'UTC');
  v_today DATE;
  v_yday DATE;
  v_prior DATE[];
  v_out JSONB;
  r RECORD;
BEGIN
  IF v_user IS NULL OR NOT planning.morning_allowed(p_tenant, v_user) THEN
    RAISE EXCEPTION 'Only owners and managers can get the morning summary' USING ERRCODE = '42501';
  END IF;
  SELECT m.role INTO v_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = v_user;
  v_money := v_role IN ('owner', 'admin');
  v_today := (now() AT TIME ZONE v_tz)::date;
  v_yday := v_today - 1;
  v_prior := ARRAY[v_yday - 7, v_yday - 14, v_yday - 21, v_yday - 28];

  v_out := jsonb_build_object('date', v_yday, 'weekday', trim(to_char(v_yday, 'Day')), 'today', v_today,
    'money_visible', v_money, 'currency', accounting.base_currency(p_tenant));

  IF v_money THEN
    -- Invoiced yesterday, and the usual for that weekday (average of the four before it)
    SELECT count(*) FILTER (WHERE i.invoice_date = v_yday) AS n,
           coalesce(sum(coalesce(i.base_amount, i.amount)) FILTER (WHERE i.invoice_date = v_yday), 0) AS total,
           coalesce(sum(coalesce(i.base_amount, i.amount)) FILTER (WHERE i.invoice_date = ANY (v_prior)), 0) / 4.0 AS usual
      INTO r FROM accounting.invoices i
     WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void')
       AND i.invoice_date >= v_yday - 28 AND i.invoice_date <= v_yday;
    v_out := v_out || jsonb_build_object('invoiced', jsonb_build_object('count', r.n, 'total', round(r.total, 2), 'usual', round(r.usual, 2)));

    -- Money in (customer payments) and money out (bill payments) dated yesterday
    SELECT count(*) FILTER (WHERE p.invoice_id IS NOT NULL AND p.payment_date = v_yday) AS in_n,
           coalesce(sum(coalesce(p.base_amount, p.amount)) FILTER (WHERE p.invoice_id IS NOT NULL AND p.payment_date = v_yday), 0) AS in_total,
           coalesce(sum(coalesce(p.base_amount, p.amount)) FILTER (WHERE p.invoice_id IS NOT NULL AND p.payment_date = ANY (v_prior)), 0) / 4.0 AS in_usual,
           count(*) FILTER (WHERE p.bill_id IS NOT NULL AND p.payment_date = v_yday) AS out_n,
           coalesce(sum(coalesce(p.base_amount, p.amount)) FILTER (WHERE p.bill_id IS NOT NULL AND p.payment_date = v_yday), 0) AS out_total
      INTO r FROM accounting.payments p
     WHERE p.tenant_id = p_tenant AND p.voided_at IS NULL AND NOT coalesce(p.is_write_off, false)
       AND p.payment_date >= v_yday - 28 AND p.payment_date <= v_yday;
    v_out := v_out || jsonb_build_object(
      'received', jsonb_build_object('count', r.in_n, 'total', round(r.in_total, 2), 'usual', round(r.in_usual, 2)),
      'paid_out', jsonb_build_object('count', r.out_n, 'total', round(r.out_total, 2)));

    -- Bills to pay in the next 7 days (and any already late)
    SELECT count(*) AS n, coalesce(sum(x.left_to_pay), 0) AS total, count(*) FILTER (WHERE x.late) AS late_n,
           coalesce(jsonb_agg(jsonb_build_object('vendor', x.vendor, 'number', x.bill_number, 'due_date', x.due_date,
             'amount', round(x.left_to_pay, 2), 'late', x.late) ORDER BY x.due_date, x.left_to_pay DESC) FILTER (WHERE x.rk <= 8), '[]'::jsonb) AS items
      INTO r FROM (
        SELECT coalesce(v.name, 'Supplier') AS vendor, b.bill_number, b.due_date, b.due_date < v_today AS late,
               coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0) AS left_to_pay,
               row_number() OVER (ORDER BY b.due_date, coalesce(b.base_amount, b.amount) DESC) AS rk
          FROM accounting.bills b LEFT JOIN accounting.vendors v ON v.id = b.vendor_id AND v.tenant_id = p_tenant
         WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.due_date <= v_today + 7
           AND coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, b.amount_paid, 0) > 0) x;
    v_out := v_out || jsonb_build_object('bills_due', jsonb_build_object('count', r.n, 'total', round(r.total, 2), 'late_count', r.late_n, 'items', r.items));

    SELECT p.pay_date, p.net INTO r FROM hr.pay_runs p
     WHERE p.tenant_id = p_tenant AND p.pay_date >= v_today AND p.pay_date <= v_today + 7 AND p.paid_on IS NULL
     ORDER BY p.pay_date LIMIT 1;
    IF FOUND THEN v_out := v_out || jsonb_build_object('payroll', jsonb_build_object('pay_date', r.pay_date, 'net', round(r.net, 2))); END IF;
  END IF;

  -- Deals won yesterday
  SELECT count(*) AS n, coalesce(sum(d.value), 0) AS total,
         coalesce(jsonb_agg(d.title ORDER BY d.value DESC NULLS LAST) FILTER (WHERE d.title IS NOT NULL), '[]'::jsonb) AS titles
    INTO r FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
   WHERE d.tenant_id = p_tenant AND s.kind = 'won' AND d.closed_at >= v_yday AND d.closed_at < v_today;
  v_out := v_out || jsonb_build_object('won', jsonb_build_object('count', r.n,
    'total', CASE WHEN v_money THEN round(r.total, 2) END,
    'titles', (SELECT coalesce(jsonb_agg(t), '[]'::jsonb) FROM (SELECT t FROM jsonb_array_elements(r.titles) t LIMIT 3) q)));

  -- Stock at or below its reorder level
  SELECT count(*) AS n,
         coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'quantity', x.quantity, 'reorder_level', x.reorder_level) ORDER BY x.rk) FILTER (WHERE x.rk <= 5), '[]'::jsonb) AS items
    INTO r FROM (
      SELECT i.name, i.quantity, i.reorder_level, row_number() OVER (ORDER BY i.quantity / nullif(i.reorder_level, 0), i.name) AS rk
        FROM inventory.items i
       WHERE i.tenant_id = p_tenant AND coalesce(i.reorder_level, 0) > 0 AND i.quantity <= i.reorder_level) x;
  v_out := v_out || jsonb_build_object('low_stock', jsonb_build_object('count', r.n, 'items', r.items));

  -- Support tickets still waiting for a first reply
  SELECT count(*) FILTER (WHERE t.first_responded_at IS NULL) AS unanswered,
         count(*) FILTER (WHERE t.first_responded_at IS NULL AND t.first_response_due_at < now()) AS late
    INTO r FROM chat.tickets t
   WHERE t.tenant_id = p_tenant AND t.solved_at IS NULL AND t.closed_at IS NULL AND t.merged_into IS NULL;
  v_out := v_out || jsonb_build_object('tickets', jsonb_build_object('unanswered', r.unanswered, 'late', r.late));

  RETURN v_out;
END;
$$;

-- Server: the same, worked out as the person the email goes to (their access rules apply)
CREATE OR REPLACE FUNCTION planning.morning_srv_yesterday(p_key TEXT, p_tenant UUID, p_user UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  PERFORM planning.morning_act_as(p_user);
  RETURN planning.morning_yesterday(p_tenant);
END;
$$;

REVOKE ALL ON FUNCTION planning.morning_yesterday(UUID), planning.morning_srv_yesterday(TEXT, UUID, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION planning.morning_yesterday(UUID) TO authenticated;
-- The server calls this with the anon key, like the other morning_srv_* functions; it refuses without the server key
GRANT EXECUTE ON FUNCTION planning.morning_srv_yesterday(TEXT, UUID, UUID) TO anon, authenticated;
