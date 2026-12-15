-- 5910 Early-pay discount taker: which supplier early-payment discounts are worth taking, and can the cash afford it?
-- Reads what exists, adds no tables:
--   terms        accounting.vendor_payment_terms -> accounting.payment_terms (discount_percent, discount_days), the same
--                lookup as the pay-run agent (1658): a vendor's own ap_vendor_terms discount wins when it is set
--   open bills   accounting.open_items_at(payable): the open balance in base currency
--   cash         accounting.cash_forecast_13w_detail (1646): opening cash, the company minimum, and every dated item
-- A bill is a candidate when its discount window is still open (bill date + discount days >= today) and the due date
-- falls after that window. For each candidate: discount amount, last day to take it, and the annualised return
--   percent / (100 - percent) * 365 / (days the payment moves forward) * 100.
-- Taking it means paying (balance - discount) on the last day of the window instead of the full balance on the due date.
-- That change is replayed on the 13-week daily cash path, best return first, and a bill is "take" only when the return
-- clears the hurdle AND cash stays at or above the company minimum (or zero if none is set) on every day of the 13 weeks.
-- Consistent with Cash unlock (5630), the opposite move: Cash unlock says "pay on the due date" only for suppliers with
-- NO discount; this card covers the suppliers WITH one, and says "wait" when cash is the tighter need.
-- Rules only, no AI.

create or replace function analytics.early_pay_calc(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_hurdle constant numeric := 10;   -- yearly return (%) below which a discount is not worth moving cash for
  c_days constant int := 91;         -- days in the 13-week forecast
  fc jsonb := accounting.cash_forecast_13w_detail(p_tenant);
  v_cur text := fc->>'currency';
  v_start date := coalesce((fc->>'start')::date, current_date);
  v_open numeric := coalesce((fc->>'opening_cash')::numeric, 0);
  v_min numeric := greatest(coalesce((fc->>'min_cash')::numeric, 0), 0);
  base_net numeric[] := array_fill(0::numeric, array[c_days]);
  acc numeric[] := array_fill(0::numeric, array[c_days]);
  trial numeric[];
  it jsonb; r record; i int; bal numeric; bal_b numeric; v_low numeric; v_base_low numeric; v_low_base numeric; v_low_after numeric;
  v_pay int; v_due int; v_addback numeric; v_net numeric; v_disc numeric; v_ret numeric; v_early int;
  v_status text; v_why text; v_short numeric;
  v_items jsonb := '[]'::jsonb;
  t_n int := 0; t_disc numeric := 0; t_pay numeric := 0; t_dayweighted numeric := 0;
  w_n int := 0; w_disc numeric := 0; low_n int := 0; low_disc numeric := 0; v_total_n int := 0;
  f text := 'FM999G999G990D00';
begin
  -- the forecast's dated items, summed per day (cash path starts from the opening balance)
  for it in select * from jsonb_array_elements(coalesce(fc->'items', '[]'::jsonb)) loop
    i := (it->>'on')::date - v_start;
    if i between 0 and c_days - 1 then base_net[i + 1] := base_net[i + 1] + (it->>'amount')::numeric; end if;
  end loop;

  bal := v_open; v_low_base := v_open;
  for i in 1..c_days loop bal := bal + base_net[i]; v_low_base := least(v_low_base, bal); end loop;

  for r in
    with terms as (
      select b.id bill_id, b.bill_number, b.vendor_id, v.name vendor, b.bill_date, b.due_date,
             coalesce(b.currency, v_cur) bill_currency,
             case when coalesce(t.discount_pct, 0) > 0 and coalesce(t.discount_days, 0) > 0 then t.discount_pct else pt.discount_percent end pct,
             case when coalesce(t.discount_pct, 0) > 0 and coalesce(t.discount_days, 0) > 0 then t.discount_days else pt.discount_days end dd,
             pt.net_days
        from accounting.bills b
        left join accounting.vendors v on v.id = b.vendor_id
        left join accounting.ap_vendor_terms t on t.vendor_id = b.vendor_id and t.tenant_id = p_tenant
        left join lateral (
          select p.discount_percent, p.discount_days, p.net_days from accounting.vendor_payment_terms vt
            join accounting.payment_terms p on p.id = vt.payment_term_id and p.tenant_id = p_tenant and p.is_active
           where vt.vendor_id = b.vendor_id and vt.tenant_id = p_tenant and vt.is_active
           order by vt.created_at desc limit 1) pt on true
       where b.tenant_id = p_tenant and b.status in ('open', 'partial')
    ), cand as (
      select tm.*, o.base_open, coalesce(tm.due_date, tm.bill_date + coalesce(tm.net_days, 0)) due,
             tm.bill_date + tm.dd last_day
        from terms tm
        join accounting.open_items_at(p_tenant, 'payable', v_start) o on o.doc_id = tm.bill_id
       where o.base_open > 0 and coalesce(tm.pct, 0) > 0 and coalesce(tm.pct, 0) < 100 and coalesce(tm.dd, 0) > 0
    )
    select c.*, (c.due - c.last_day) early,
           round(c.pct / (100 - c.pct) * 365.0 / nullif(c.due - c.last_day, 0) * 100, 1) ret
      from cand c
     where c.last_day >= v_start and c.due > c.last_day      -- window still open, and paying inside it really is earlier
     order by ret desc nulls last, c.last_day, c.bill_id
     limit 60
  loop
    v_total_n := v_total_n + 1;
    v_disc := round(r.base_open * r.pct / 100, 2);
    v_net := r.base_open - v_disc;
    v_ret := r.ret; v_early := r.early;
    v_pay := r.last_day - v_start;      -- day offset of the payment
    v_due := r.due - v_start;           -- day offset of the full payment the forecast already holds
    -- what the forecast holds for this bill (its own dated outflow), so the replay swaps one payment for the other
    select coalesce(-sum((x->>'amount')::numeric), 0) into v_addback
      from jsonb_array_elements(coalesce(fc->'items', '[]'::jsonb)) x
     where x->>'kind' = 'bill' and (x->>'ref')::uuid = r.bill_id;

    trial := acc;
    if v_pay between 0 and c_days - 1 then trial[v_pay + 1] := trial[v_pay + 1] - v_net; end if;
    -- the full payment leaves the forecast on the day it sat (never earlier than today)
    if v_addback > 0 then
      i := greatest(v_due, 0);
      if i between 0 and c_days - 1 then trial[i + 1] := trial[i + 1] + v_addback; end if;
    end if;
    -- days before the payment day cannot change, so only the path from the payment day on is judged
    bal := v_open; bal_b := v_open; v_low := null; v_base_low := null;
    for i in 1..c_days loop
      bal := bal + base_net[i] + trial[i]; bal_b := bal_b + base_net[i] + acc[i];
      if i - 1 >= v_pay then v_low := least(coalesce(v_low, bal), bal); v_base_low := least(coalesce(v_base_low, bal_b), bal_b); end if;
    end loop;
    v_low := coalesce(v_low, bal); v_base_low := coalesce(v_base_low, bal_b);

    if v_ret is null or v_ret < c_hurdle then
      v_status := 'low_return';
      v_why := 'The discount works out to ' || coalesce(v_ret::text, '0') || '% a year, under the ' || c_hurdle || '% bar for moving cash earlier.';
      low_n := low_n + 1; low_disc := low_disc + v_disc;
    elsif v_low >= v_min and v_low >= 0 then
      v_status := 'take';
      v_why := 'Cash stays at or above ' || to_char(v_low, f) || ' ' || v_cur || ' from ' || to_char(r.last_day, 'FMDD Mon') || ' to the end of the 13 weeks.';
      acc := trial;
      t_n := t_n + 1; t_disc := t_disc + v_disc; t_pay := t_pay + v_net; t_dayweighted := t_dayweighted + v_net * v_early / 365.0;
    else
      v_status := 'cash_short';
      v_short := greatest(v_min, 0) - v_low;
      v_why := case when v_base_low < v_min or v_base_low < 0
          then 'Your forecast already dips to ' || to_char(v_base_low, f) || ' ' || v_cur || ', under ' || case when v_min > 0 then 'your minimum' else 'zero' end
            || ', without this payment. Keep the cash and pay on the due date.'
          else 'Paying early would take cash down to ' || to_char(v_low, f) || ' ' || v_cur || ', ' || to_char(greatest(v_short, 0), f)
            || ' under ' || case when v_min > 0 then 'your minimum' else 'zero' end || '. Wait: the discount is not worth running short.' end;
      w_n := w_n + 1; w_disc := w_disc + v_disc;
    end if;

    v_items := v_items || jsonb_build_object(
      'bill_id', r.bill_id, 'bill_number', r.bill_number, 'vendor_id', r.vendor_id, 'vendor', r.vendor,
      'balance', round(r.base_open, 2), 'discount_percent', r.pct, 'discount', v_disc, 'pay_amount', round(v_net, 2),
      'last_day', r.last_day, 'days_left', r.last_day - v_start, 'due_date', r.due, 'days_early', v_early,
      'annual_return', v_ret, 'status', v_status, 'why', v_why, 'lowest_cash_after', round(v_low, 2));
  end loop;

  bal := v_open; v_low_after := v_open;
  for i in 1..c_days loop bal := bal + base_net[i] + acc[i]; v_low_after := least(v_low_after, bal); end loop;

  return jsonb_build_object(
    'currency', v_cur, 'opening_cash', round(v_open, 2), 'min_cash', round(v_min, 2),
    'hurdle_pct', c_hurdle,
    'lowest_before', round(v_low_base, 2), 'lowest_after', round(v_low_after, 2),
    'tight', v_low_base < v_min or v_low_base < 0,
    'take_count', t_n, 'take_discount', round(t_disc, 2), 'take_pay', round(t_pay, 2),
    'take_annual_return', case when t_dayweighted > 0 then round(t_disc / t_dayweighted * 100, 1) end,
    'wait_count', w_n, 'wait_discount', round(w_disc, 2), 'low_return_count', low_n, 'low_return_discount', round(low_disc, 2),
    'total', v_total_n, 'items', v_items, 'notes', coalesce(fc->'notes', '[]'::jsonb));
end $$;

-- What the card calls (owner, admin or accountant)
create or replace function analytics.early_pay_discounts(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.early_pay_calc(p_tenant);
end $$;

-- Daily: tell each owner once per bill when a discount worth taking, and affordable, closes within 3 days.
-- p_only limits a run to one company, for testing.
create or replace function analytics.early_pay_notify_all(p_only uuid default null)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r jsonb; x jsonb; n int := 0;
begin
  for t in
    select distinct on (m.tenant_id) m.tenant_id, m.user_id
      from public.tenant_members m
     where m.role = 'owner' and (p_only is null or m.tenant_id = p_only)
       and exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id and b.status in ('open', 'partial'))
       and (exists (select 1 from accounting.payment_terms pt where pt.tenant_id = m.tenant_id and pt.is_active and coalesce(pt.discount_percent, 0) > 0)
            or exists (select 1 from accounting.ap_vendor_terms a where a.tenant_id = m.tenant_id and a.discount_pct > 0))
     order by m.tenant_id, m.user_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform set_config('request.jwt.claim.sub', t.user_id::text, true);
      r := analytics.early_pay_calc(t.tenant_id);
      for x in select * from jsonb_array_elements(r->'items') loop
        if x->>'status' = 'take' and (x->>'days_left')::int <= 3 then
          insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          select t.tenant_id, m.user_id,
                 'Take the early-payment discount on bill ' || (x->>'bill_number') || ': save ' || to_char((x->>'discount')::numeric, 'FM999G999G990D00') || ' ' || (r->>'currency'),
                 coalesce(x->>'vendor', 'The supplier') || ' gives ' || (x->>'discount_percent') || '% off if you pay '
                   || to_char((x->>'pay_amount')::numeric, 'FM999G999G990D00') || ' by ' || to_char((x->>'last_day')::date, 'FMDD Mon')
                   || ' instead of the due date (' || to_char((x->>'due_date')::date, 'FMDD Mon') || '). That is '
                   || coalesce(x->>'annual_return', '0') || '% a year and your cash stays above your line.',
                 '/dashboard/accounting/bills#early-discount',
                 'earlypay:' || (x->>'bill_id') || ':' || (x->>'last_day'), 'insights'
            from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
          on conflict do nothing;
          n := n + 1;
        end if;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function analytics.early_pay_calc(uuid), analytics.early_pay_notify_all(uuid) from public, anon, authenticated;
revoke all on function analytics.early_pay_discounts(uuid) from public, anon;
grant execute on function analytics.early_pay_discounts(uuid) to authenticated;

select cron.schedule('early-pay-discount-daily', '2 8 * * *', 'select analytics.early_pay_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'early-pay-discount-daily');
