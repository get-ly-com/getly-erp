-- 1613: Billing forecast for subscriptions.
-- Shows what the company's subscriptions will invoice in the coming months, month by month, and which
-- subscriptions stop billing in that window (set to cancel, or a fixed term that ends without renewal).
-- It walks each running subscription forward with the same rules billing.run_due uses (period dates,
-- unbilled setup fees, coupons with remaining periods, credit balance), but writes nothing.
-- Amounts are before tax, converted to the base currency, and leave out metered usage (not known yet).
-- Rules only, no AI. Rebuilt from the Nov 26 "predictive billing" idea, which guessed from event counts
-- in a separate schema that was never wired in.
-- Additive only: one new read-only function. Undo: supabase/rollback/1613_subscriptions_billing_forecast_down.sql

create or replace function billing.billing_forecast(p_tenant uuid, p_months integer default 3)
returns json
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  span int := least(greatest(coalesce(p_months, 3), 1), 12);
  first_month date := date_trunc('month', current_date)::date;
  horizon date := (date_trunc('month', current_date) + make_interval(months => least(greatest(coalesce(p_months, 3), 1), 12)))::date;
  base_cur text;
  counts int[];
  amounts numeric[];
  sub record;
  d date;
  amount numeric;
  setup numeric;
  credit numeric;
  discount numeric;
  net numeric;
  c_type text;
  c_percent numeric;
  c_amount numeric;
  c_currency text;
  c_left int;
  has_coupon boolean;
  slot int;
  guard int;
  stopped boolean;
  ending jsonb := '[]';
  ending_count int := 0;
  ending_mrr numeric := 0;
  months jsonb := '[]';
  usage_subs int;
  paused int;
begin
  perform billing.require_reader(p_tenant);
  base_cur := accounting.base_currency(p_tenant);
  counts := array_fill(0, array[span]);
  amounts := array_fill(0::numeric, array[span]);

  for sub in
    select s.id, s.number, s.customer_id, s.currency, s.interval_unit, s.interval_count, s.billing_day,
           s.next_billing_date, s.end_date, s.auto_renew, s.cancel_at_period_end, s.credit_balance, s.mrr,
           c.name as customer_name
    from billing.subscriptions s
    left join accounting.customers c on c.id = s.customer_id
    where s.tenant_id = p_tenant and s.status in ('trial', 'active', 'past_due')
    order by s.number
  loop
    select coalesce(sum(quantity * unit_price), 0), coalesce(sum(setup_fee) filter (where setup_fee > 0 and not setup_billed), 0)
      into amount, setup
      from billing.subscription_lines where subscription_id = sub.id;
    credit := greatest(coalesce(sub.credit_balance, 0), 0);

    has_coupon := false;
    select true, co.discount_type, co.percent_off, co.amount_off, co.currency, sc.remaining
      into has_coupon, c_type, c_percent, c_amount, c_currency, c_left
      from billing.subscription_coupons sc join billing.coupons co on co.id = sc.coupon_id
      where sc.subscription_id = sub.id and sc.removed_at is null and (sc.remaining is null or sc.remaining > 0)
      limit 1;
    has_coupon := coalesce(has_coupon, false);

    d := sub.next_billing_date;
    guard := 0;
    stopped := false;
    loop
      exit when d >= horizon or guard >= 60;
      guard := guard + 1;

      if sub.cancel_at_period_end then
        ending := ending || jsonb_build_object('id', sub.id, 'number', 'SUB-' || lpad(sub.number::text, 4, '0'),
          'customer_name', sub.customer_name, 'date', d, 'why', 'cancels', 'mrr', billing.to_base(p_tenant, sub.currency, coalesce(sub.mrr, 0)));
        stopped := true;
        exit;
      end if;
      if not sub.auto_renew and sub.end_date is not null and d >= sub.end_date then
        ending := ending || jsonb_build_object('id', sub.id, 'number', 'SUB-' || lpad(sub.number::text, 4, '0'),
          'customer_name', sub.customer_name, 'date', sub.end_date, 'why', 'term_ends', 'mrr', billing.to_base(p_tenant, sub.currency, coalesce(sub.mrr, 0)));
        stopped := true;
        exit;
      end if;

      net := amount + setup;
      setup := 0;

      discount := 0;
      if has_coupon and net > 0 and (c_left is null or c_left > 0) then
        discount := case when c_type = 'percent' then least(round(net * c_percent / 100, 2), net)
                         when c_currency = sub.currency then least(c_amount, net)
                         else 0 end;
        if c_left is not null then c_left := c_left - 1; end if;
      end if;
      net := net - coalesce(discount, 0);

      if credit > 0 and net > 0 then
        discount := least(credit, net);
        credit := credit - discount;
        net := net - discount;
      end if;

      if net > 0 then
        -- A period already due (not billed yet) lands in this month
        slot := ((extract(year from greatest(d, current_date)) - extract(year from first_month)) * 12
               + extract(month from greatest(d, current_date)) - extract(month from first_month))::int + 1;
        if slot between 1 and span then
          counts[slot] := counts[slot] + 1;
          amounts[slot] := amounts[slot] + billing.to_base(p_tenant, sub.currency, net);
        end if;
      end if;

      d := billing.add_interval(d, sub.interval_unit, sub.interval_count, sub.billing_day);
    end loop;

    -- A fixed term that ends inside the window, after its last invoice
    if not stopped and not sub.auto_renew and sub.end_date is not null and sub.end_date < horizon then
      ending := ending || jsonb_build_object('id', sub.id, 'number', 'SUB-' || lpad(sub.number::text, 4, '0'),
        'customer_name', sub.customer_name, 'date', sub.end_date, 'why', 'term_ends', 'mrr', billing.to_base(p_tenant, sub.currency, coalesce(sub.mrr, 0)));
    end if;
  end loop;

  for i in 1..span loop
    months := months || jsonb_build_object('month', to_char(first_month + make_interval(months => i - 1), 'YYYY-MM'),
      'invoices', counts[i], 'amount', round(amounts[i], 2));
  end loop;

  ending_count := jsonb_array_length(ending);
  select coalesce(round(sum((e->>'mrr')::numeric), 2), 0) into ending_mrr from jsonb_array_elements(ending) e;
  select coalesce(jsonb_agg(e order by e->>'date', e->>'number'), '[]') into ending
    from (select e from jsonb_array_elements(ending) e order by e->>'date', e->>'number' limit 50) x;

  -- Running subscriptions on a plan with metered add-ons: their usage is billed on top of this forecast
  select count(distinct s.id) into usage_subs
    from billing.subscriptions s
    join billing.subscription_lines l on l.subscription_id = s.id
    join billing.addons a on a.plan_id = l.plan_id and a.is_active
    where s.tenant_id = p_tenant and s.status in ('trial', 'active', 'past_due');
  select count(*) into paused from billing.subscriptions where tenant_id = p_tenant and status = 'paused';

  return json_build_object(
    'currency', base_cur,
    'months', months,
    'total', (select coalesce(round(sum(a), 2), 0) from unnest(amounts) a),
    'invoices', (select coalesce(sum(c), 0) from unnest(counts) c),
    'ending', ending,
    'ending_count', ending_count,
    'ending_mrr', ending_mrr,
    'usage_subscriptions', usage_subs,
    'paused', paused
  );
end;
$function$;

revoke all on function billing.billing_forecast(uuid, integer) from public, anon;
grant execute on function billing.billing_forecast(uuid, integer) to authenticated;

notify pgrst, 'reload schema';
