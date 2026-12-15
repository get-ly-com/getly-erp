-- 7280 Late interest not charged.
--
-- The company's late fee terms already live in accounting.ar_settings (fixed fee, annual rate, grace days, cap, minimum
-- balance) and the receive-payment screen already works out what each overdue invoice owes through accounting.late_fee_calc
-- (it skips disputed invoices, respects the cap and starts interest after the last charge). Charges are recorded in
-- accounting.late_fee_charges and the monthly job (accounting.late_fee_monthly_run, 4690) only runs when fee_enabled is on.
--
-- This report shows the money that the terms allow but nobody charged:
--   never_charged  overdue invoices past grace that have never had a late fee charged (or the fee invoice was voided)
--   behind         invoices that were charged before, but interest has built up again and nothing is booked this month
--   waiting        late fee suggestions left undecided for more than 7 days
-- and whether the reason is that the late fee run is switched off. Companies with no late fee terms but whose payment terms
-- text promises interest or a late fee (accounting.payment_terms) get a hint to set the terms up.
-- Reuses accounting.late_fee_calc for every amount, so this report and the late fee screen always agree. Rules only, no AI.
-- Read only: no new tables, nothing is charged or changed. Owners, admins and accountants (analytics.ceo_role).

-- One row per overdue invoice the terms allow a charge on, with what is uncharged right now
create or replace function analytics.li7280_rows(p_tenant uuid, p_as_of date)
returns table(invoice_id uuid, number text, customer_id uuid, customer text, currency text, due date, days_overdue int,
              balance numeric, uncharged numeric, charged_before numeric, kind text)
language sql stable security definer set search_path to '' as $$
  with charged as (
    select f.invoice_id, count(*) n
      from accounting.late_fee_charges f
      left join accounting.invoices fi on fi.id = f.fee_invoice_id
     where f.tenant_id = p_tenant and f.status = 'charged' and coalesce(fi.status, '') <> 'void'
     group by f.invoice_id)
  select c.invoice_id, c.number, c.customer_id, c.customer, c.currency, c.due, c.days_overdue,
         c.balance, c.amount, c.charged_before,
         case when ch.n is null then 'never_charged' else 'behind' end
    from accounting.late_fee_calc(p_tenant, p_as_of) c
    left join charged ch on ch.invoice_id = c.invoice_id
   where not c.done_this_month
$$;

-- What the card calls
create or replace function analytics.li7280_report(p_tenant uuid, p_as_of date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  s record; v_cur text; v_rows jsonb; v_never numeric; v_behind numeric; v_n_never int; v_n_behind int;
  v_wait_n int; v_wait_amt numeric; v_terms_text int; v_has_terms boolean; v_sentence text; v_customers jsonb;
begin
  select * into s from accounting.ar_settings a where a.tenant_id = p_tenant;
  v_has_terms := found and (s.fee_annual_rate > 0 or s.fee_fixed > 0);
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');

  select count(*) into v_terms_text from accounting.payment_terms t
   where t.tenant_id = p_tenant and coalesce(t.is_active, true)
     and coalesce(t.description, '') || ' ' || coalesce(t.notes, '') ~* '(late (payment )?(fee|charge|interest)|interest (on|of|at|will)|% *(per|a|/) *(month|annum|year)|penalt)';

  if not v_has_terms then
    return jsonb_build_object('status', case when v_terms_text > 0 then 'terms_text_only' else 'no_terms' end,
      'currency', v_cur, 'terms_text_count', v_terms_text,
      'sentence', case when v_terms_text > 0 then format(
        '%s of your payment terms mention late interest or fees, but no late fee rule is set, so nothing can be charged. Set it up under Receive payment > Late fees.', v_terms_text)
        else null end);
  end if;

  select coalesce(sum(r.uncharged) filter (where r.kind = 'never_charged'), 0), count(*) filter (where r.kind = 'never_charged'),
         coalesce(sum(r.uncharged) filter (where r.kind = 'behind'), 0), count(*) filter (where r.kind = 'behind')
    into v_never, v_n_never, v_behind, v_n_behind
    from analytics.li7280_rows(p_tenant, p_as_of) r;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.uncharged desc), '[]'::jsonb) into v_rows
    from (select r.invoice_id, r.number, r.customer, r.due, r.days_overdue, r.balance, r.uncharged, r.kind
            from analytics.li7280_rows(p_tenant, p_as_of) r order by r.uncharged desc limit 10) x;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.uncharged desc), '[]'::jsonb) into v_customers
    from (select r.customer, count(*) invoices, sum(r.uncharged) uncharged
            from analytics.li7280_rows(p_tenant, p_as_of) r group by r.customer order by 3 desc limit 5) x;

  select count(*), coalesce(sum(f.amount), 0) into v_wait_n, v_wait_amt
    from accounting.late_fee_charges f
   where f.tenant_id = p_tenant and f.status = 'suggested' and f.created_at < (p_as_of - 7)::timestamptz;

  v_sentence := case
    when v_never + v_behind = 0 and v_wait_n = 0 then 'Every overdue invoice your terms allow a late fee on has been charged.'
    else format('%s of late interest and fees your terms allow is not charged on %s overdue invoice%s.',
           to_char(v_never + v_behind, 'FM999,999,999,990.00'), v_n_never + v_n_behind, case when v_n_never + v_n_behind = 1 then '' else 's' end)
      || case when not s.fee_enabled and v_never + v_behind > 0 then ' The monthly late fee run is switched off.' else '' end
      || case when v_wait_n > 0 then format(' %s suggested charge%s (%s) %s waited over a week for a decision.',
           v_wait_n, case when v_wait_n = 1 then '' else 's' end, to_char(v_wait_amt, 'FM999,999,999,990.00'),
           case when v_wait_n = 1 then 'has' else 'have' end) else '' end
  end;

  return jsonb_build_object(
    'status', case when v_never + v_behind + v_wait_n > 0 then 'gaps' else 'clean' end,
    'currency', v_cur, 'as_of', p_as_of, 'run_enabled', s.fee_enabled, 'mode', s.fee_mode,
    'annual_rate', s.fee_annual_rate, 'fixed_fee', s.fee_fixed, 'grace_days', s.fee_grace_days,
    'never_charged', jsonb_build_object('invoices', v_n_never, 'amount', v_never),
    'behind', jsonb_build_object('invoices', v_n_behind, 'amount', v_behind),
    'waiting', jsonb_build_object('charges', v_wait_n, 'amount', v_wait_amt),
    'total_uncharged', v_never + v_behind,
    'top_invoices', v_rows, 'top_customers', v_customers,
    'terms_text_count', v_terms_text,
    'sentence', v_sentence);
end $$;

create or replace function analytics.late_interest_gaps(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.li7280_report(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when late fees the terms allow are left uncharged.
create or replace function analytics.li7280_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := 'lateint:' || to_char(current_date, 'YYYY-MM');
begin
  for t in
    select a.tenant_id from accounting.ar_settings a
     where (a.fee_annual_rate > 0 or a.fee_fixed > 0)
       and exists (select 1 from public.tenant_members m where m.tenant_id = a.tenant_id and m.role = 'owner')
  loop
    begin
      g := analytics.li7280_report(t.tenant_id, current_date);
      if (g->>'total_uncharged')::numeric > 0 or (g->'waiting'->>'charges')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Late fees your terms allow are not charged', g->>'sentence',
               '/dashboard/accounting/receive-payment#late-interest', v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.li7280_rows(uuid, date), analytics.li7280_report(uuid, date),
  analytics.li7280_notify_all() from public, anon, authenticated;
revoke all on function analytics.late_interest_gaps(uuid) from public, anon;
grant execute on function analytics.late_interest_gaps(uuid) to authenticated;

select cron.schedule('late-interest-daily', '54 14 * * *', 'select analytics.li7280_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'late-interest-daily');
