-- 6410 Petty Cash Control.
--
-- Petty cash boxes (accounting.petty_cash_*) and till floats (commerce.shifts, one row per cash-up) already record every
-- top-up, voucher, count and till difference. Nothing put them side by side over time. This reads them and says where to look:
--
--   Cash boxes (open ones)
--     count_short       counts in the period that came up short by 2% of the float or more
--     not_counted       3+ vouchers in the period and no count for 35+ days (or never)
--     missing_receipts  3+ vouchers with neither a receipt number nor a scan, and at least 20% of the vouchers
--     near_limit        3+ vouchers (and 25%+ of them) of 90% or more of the box's per-voucher limit: a sign of split payments
--     topups_frequent   3+ top-ups in the last 30 days and at least 1.5 x the usual monthly count + 1 (usual = the earlier part of the
--                       period; needs 30+ days of earlier history, so a new box is never flagged for this)
--   Tills (one row per register name on the shifts)
--     cash_short        3+ shifts short and the shortage is 0.5% or more of the cash expected
--     not_cashed_up     a shift still open 36+ hours after it began
--
-- Not repeated here: Leak detector (5332) already ranks STAFF against the team for cash short, refunds, discounts and
-- cancellations, so this does not rank people for those; a till row shows who was short most often on that register, as a pointer.
-- Bank guard (5980) already looks at the balance of the petty cash ledger accounts against forecast outflows; this looks at how the
-- cash is handled. Rules only, no AI. Flags are a reason to look, not proof.
-- Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

create or replace function analytics.pcc_tills(p_tenant uuid, p_today date, p_days int)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_to timestamptz := (p_today + 1)::timestamptz; v_from timestamptz := (p_today - p_days + 1)::timestamptz; r jsonb;
begin
  with s as (
    select register, coalesce(closed_by, opened_by) uid, over_short, expected_cash, closed_at, opened_at, number
      from commerce.shifts
     where tenant_id = p_tenant and opened_at < v_to and (closed_at >= v_from or (closed_at is null and opened_at >= v_from))
  ), agg as (
    select register,
           count(*) filter (where closed_at is not null and over_short is not null) n,
           count(*) filter (where over_short < 0) short_n,
           count(*) filter (where over_short > 0) over_n,
           coalesce(-sum(least(over_short, 0)), 0) short_amt,
           coalesce(sum(greatest(over_short, 0)), 0) over_amt,
           coalesce(sum(expected_cash) filter (where closed_at is not null), 0) expected,
           count(*) filter (where closed_at is null and opened_at < v_to - interval '36 hours') stale_n,
           min(opened_at) filter (where closed_at is null and opened_at < v_to - interval '36 hours') stale_since
      from s group by register
  ), who as (
    select distinct on (register) register, uid, cnt, amt from (
      select register, uid, count(*) filter (where over_short < 0) cnt, coalesce(-sum(least(over_short, 0)), 0) amt
        from s where uid is not null group by 1, 2) x
     where cnt > 0 order by register, amt desc, cnt desc
  ), f as (
    select a.*, w.uid who_uid, w.cnt who_n, w.amt who_amt,
      array_remove(array[
        case when a.short_n >= 3 and a.short_amt >= greatest(a.expected * 0.005, 0.01) then 'cash_short' end,
        case when a.stale_n > 0 then 'not_cashed_up' end], null) flags
    from agg a left join who w on w.register = a.register
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'register', f.register, 'flags', to_jsonb(f.flags),
      'shifts', f.n, 'short_shifts', f.short_n, 'over_shifts', f.over_n,
      'short_amount', round(f.short_amt, 2), 'over_amount', round(f.over_amt, 2), 'net', round(f.over_amt - f.short_amt, 2),
      'expected', round(f.expected, 2),
      'short_pct', case when f.expected > 0 then round(100 * f.short_amt / f.expected, 2) end,
      'open_stale', f.stale_n, 'open_since', f.stale_since,
      'most_short_person', case when f.who_uid is not null and f.who_n >= 2 then hr.member_name(f.who_uid) end,
      'most_short_person_shifts', case when f.who_uid is not null and f.who_n >= 2 then f.who_n end,
      'reasons', (select coalesce(jsonb_agg(x), '[]'::jsonb) from unnest(array[
          case when 'cash_short' = any (f.flags) then format('Short on %s of %s shifts, %s in total (%s of cash expected)', f.short_n, f.n,
            to_char(f.short_amt, 'FM999,999,999,990.00'), to_char(100 * f.short_amt / nullif(f.expected, 0), 'FM990.0') || '%') end,
          case when 'not_cashed_up' = any (f.flags) then format('%s shift%s still open since %s - not cashed up', f.stale_n,
            case when f.stale_n = 1 then '' else 's' end, to_char(f.stale_since, 'FMDD Mon')) end]) x where x is not null),
      'evidence', case when 'cash_short' = any (f.flags) then (
          select coalesce(jsonb_agg(jsonb_build_object('ref', 'Shift ' || e.number, 'when', e.closed_at, 'amount', -e.over_short,
                   'by', case when e.uid is not null then hr.member_name(e.uid) end) order by e.over_short), '[]'::jsonb)
            from (select * from s where s.register = f.register and s.over_short < 0 order by s.over_short limit 3) e)
        else '[]'::jsonb end
    ) order by cardinality(f.flags) desc, f.short_amt desc, f.register), '[]'::jsonb)
  into r
  from (select * from f order by cardinality(f.flags) desc, f.short_amt desc, f.register limit 30) f;
  return r;
end $$;

create or replace function analytics.pcc_boxes(p_tenant uuid, p_today date, p_days int)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  with b as (
    select * from accounting.petty_cash_boxes where tenant_id = p_tenant and status = 'open'
  ), t as (
    select t.* from accounting.petty_cash_txns t join b on b.id = t.box_id
     where t.tenant_id = p_tenant and t.txn_date <= p_today
  ), v as (
    select t.box_id, count(*) n, coalesce(-sum(t.amount), 0) amt,
           count(*) filter (where t.receipt_ref is null and t.receipt_path is null) nr_n,
           coalesce(-sum(t.amount) filter (where t.receipt_ref is null and t.receipt_path is null), 0) nr_amt,
           count(*) filter (where b.voucher_limit is not null and -t.amount >= 0.9 * b.voucher_limit) near_n
      from t join b on b.id = t.box_id
     where t.kind = 'voucher' and t.txn_date > p_today - p_days group by t.box_id
  ), tu as (
    select box_id,
           count(*) filter (where txn_date > p_today - 30) recent_n,
           coalesce(sum(amount) filter (where txn_date > p_today - 30), 0) recent_amt,
           count(*) filter (where txn_date <= p_today - 30 and txn_date > p_today - p_days) prior_n
      from t where kind = 'topup' group by box_id
  ), age as (
    select box_id, min(txn_date) first_on from t group by box_id
  ), c as (
    select c.box_id,
           count(*) filter (where c.counted_on > p_today - p_days) n,
           count(*) filter (where c.counted_on > p_today - p_days and c.difference < 0) short_n,
           coalesce(-sum(least(c.difference, 0)) filter (where c.counted_on > p_today - p_days), 0) short_amt,
           coalesce(sum(greatest(c.difference, 0)) filter (where c.counted_on > p_today - p_days), 0) over_amt,
           max(c.counted_on) last_on
      from accounting.petty_cash_counts c join b on b.id = c.box_id
     where c.tenant_id = p_tenant and c.counted_on <= p_today group by c.box_id
  ), x as (
    select b.id, b.name, b.location, b.float_amount, b.voucher_limit, b.custodian_id,
           coalesce(v.n, 0) v_n, coalesce(v.amt, 0) v_amt, coalesce(v.nr_n, 0) nr_n, coalesce(v.nr_amt, 0) nr_amt, coalesce(v.near_n, 0) near_n,
           coalesce(tu.recent_n, 0) tu_recent_n, coalesce(tu.recent_amt, 0) tu_recent_amt, coalesce(tu.prior_n, 0) tu_prior_n,
           least(p_days - 30, p_today - 30 - coalesce(age.first_on, p_today)) prior_days,
           coalesce(c.n, 0) c_n, coalesce(c.short_n, 0) c_short_n, coalesce(c.short_amt, 0) c_short_amt, coalesce(c.over_amt, 0) c_over_amt,
           c.last_on, case when c.last_on is not null then p_today - c.last_on end days_since_count,
           accounting.petty_cash_balance(b.id) balance
      from b left join v on v.box_id = b.id left join tu on tu.box_id = b.id left join age on age.box_id = b.id left join c on c.box_id = b.id
  ), y as (
    select x.*, case when x.prior_days >= 30 then round(x.tu_prior_n * 30.0 / x.prior_days, 2) end usual_30 from x
  ), f as (
    select y.*, array_remove(array[
      case when c_short_n >= 1 and c_short_amt >= greatest(float_amount * 0.02, 0.01) then 'count_short' end,
      case when v_n >= 3 and (days_since_count is null or days_since_count > 35) then 'not_counted' end,
      case when nr_n >= 3 and nr_n >= 0.2 * v_n then 'missing_receipts' end,
      case when near_n >= 3 and near_n >= 0.25 * v_n then 'near_limit' end,
      case when usual_30 is not null and tu_recent_n >= 3 and tu_recent_n >= 1.5 * usual_30 + 1 then 'topups_frequent' end
    ], null) flags from y
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'name', f.name, 'location', f.location, 'flags', to_jsonb(f.flags),
      'custodian', (select btrim(e.first_name || ' ' || coalesce(e.last_name, '')) from hr.employees e where e.id = f.custodian_id),
      'float', f.float_amount, 'balance', f.balance, 'voucher_limit', f.voucher_limit,
      'vouchers', f.v_n, 'voucher_total', round(f.v_amt, 2),
      'no_receipt', f.nr_n, 'no_receipt_amount', round(f.nr_amt, 2), 'near_limit', f.near_n,
      'topups_30d', f.tu_recent_n, 'topups_30d_amount', round(f.tu_recent_amt, 2), 'topups_usual_30d', f.usual_30,
      'counts', f.c_n, 'short_counts', f.c_short_n, 'short_amount', round(f.c_short_amt, 2), 'over_amount', round(f.c_over_amt, 2),
      'last_count_on', f.last_on, 'days_since_count', f.days_since_count,
      'reasons', (select coalesce(jsonb_agg(z), '[]'::jsonb) from unnest(array[
          case when 'count_short' = any (f.flags) then format('Counts came up short %s time%s, %s in total (float %s)', f.c_short_n,
            case when f.c_short_n = 1 then '' else 's' end, to_char(f.c_short_amt, 'FM999,999,999,990.00'), to_char(f.float_amount, 'FM999,999,999,990')) end,
          case when 'not_counted' = any (f.flags) then format('%s vouchers paid and %s', f.v_n,
            case when f.days_since_count is null then 'the box has never been counted' else 'no count for ' || f.days_since_count || ' days' end) end,
          case when 'missing_receipts' = any (f.flags) then format('%s of %s vouchers have no receipt (%s)', f.nr_n, f.v_n, to_char(f.nr_amt, 'FM999,999,999,990.00')) end,
          case when 'near_limit' = any (f.flags) then format('%s of %s vouchers sit just under the %s limit', f.near_n, f.v_n, to_char(f.voucher_limit, 'FM999,999,999,990')) end,
          case when 'topups_frequent' = any (f.flags) then format('Topped up %s times in the last 30 days, usually %s', f.tu_recent_n, to_char(f.usual_30, 'FM990.0')) end
        ]) z where z is not null),
      'evidence', jsonb_build_object(
        'vouchers', case when 'missing_receipts' = any (f.flags) then (
            select coalesce(jsonb_agg(jsonb_build_object('ref', e.number, 'on', e.txn_date, 'payee', e.payee, 'what', e.description,
                     'amount', -e.amount, 'reason', e.no_receipt_reason) order by -e.amount desc), '[]'::jsonb)
              from (select * from t where t.box_id = f.id and t.kind = 'voucher' and t.txn_date > p_today - p_days
                      and t.receipt_ref is null and t.receipt_path is null order by t.amount limit 3) e) else '[]'::jsonb end,
        'counts', case when 'count_short' = any (f.flags) then (
            select coalesce(jsonb_agg(jsonb_build_object('on', e.counted_on, 'difference', e.difference, 'note', e.note,
                     'by', case when e.counted_by is not null then hr.member_name(e.counted_by) end) order by e.difference), '[]'::jsonb)
              from (select * from accounting.petty_cash_counts k where k.box_id = f.id and k.tenant_id = p_tenant
                      and k.counted_on > p_today - p_days and k.counted_on <= p_today and k.difference < 0 order by k.difference limit 3) e) else '[]'::jsonb end,
        'topups', case when 'topups_frequent' = any (f.flags) then (
            select coalesce(jsonb_agg(jsonb_build_object('on', e.txn_date, 'amount', e.amount) order by e.txn_date desc), '[]'::jsonb)
              from (select * from t where t.box_id = f.id and t.kind = 'topup' and t.txn_date > p_today - 30 order by t.txn_date desc limit 5) e) else '[]'::jsonb end)
    ) order by cardinality(f.flags) desc, f.c_short_amt desc, f.nr_amt desc, f.name), '[]'::jsonb)
  into r
  from (select * from f order by cardinality(f.flags) desc, f.c_short_amt desc, f.nr_amt desc, f.name limit 30) f;
  return r;
end $$;

-- The whole answer for one company. No role check: callers are petty_cash_control (checks) and the daily job.
create or replace function analytics.pcc_build(p_tenant uuid, p_today date default current_date, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 90), 60), 365);
  v_tills jsonb := analytics.pcc_tills(p_tenant, p_today, v_days);
  v_boxes jsonb := analytics.pcc_boxes(p_tenant, p_today, v_days);
  v_tf int; v_bf int; v_lines text[];
begin
  select count(*) into v_tf from jsonb_array_elements(v_tills) x where jsonb_array_length(x->'flags') > 0;
  select count(*) into v_bf from jsonb_array_elements(v_boxes) x where jsonb_array_length(x->'flags') > 0;
  select array_agg(l) into v_lines from (
    select (x->>'name') || ': ' || (x->'reasons'->>0) l from jsonb_array_elements(v_boxes) x where jsonb_array_length(x->'flags') > 0
    union all
    select 'Register ' || (x->>'register') || ': ' || (x->'reasons'->>0) from jsonb_array_elements(v_tills) x where jsonb_array_length(x->'flags') > 0
    limit 3) q;

  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'today', p_today, 'days', v_days,
    'has_data', jsonb_array_length(v_tills) + jsonb_array_length(v_boxes) > 0,
    'flagged', v_tf + v_bf, 'tills_flagged', v_tf, 'boxes_flagged', v_bf,
    'till_short', (select coalesce(sum((x->>'short_amount')::numeric), 0) from jsonb_array_elements(v_tills) x),
    'box_short', (select coalesce(sum((x->>'short_amount')::numeric), 0) from jsonb_array_elements(v_boxes) x),
    'no_receipt_count', (select coalesce(sum((x->>'no_receipt')::int), 0) from jsonb_array_elements(v_boxes) x),
    'no_receipt_amount', (select coalesce(sum((x->>'no_receipt_amount')::numeric), 0) from jsonb_array_elements(v_boxes) x),
    'sentence', case when v_tf + v_bf = 0 then format('Nothing unusual in petty cash or till floats over the last %s days.', v_days)
      else format('%s place%s to look at over the last %s days. %s', v_tf + v_bf, case when v_tf + v_bf = 1 then '' else 's' end, v_days, array_to_string(v_lines, '. ')) || '.' end,
    'boxes', v_boxes, 'tills', v_tills);
end $$;

-- What the card calls
create or replace function analytics.petty_cash_control(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.pcc_build(p_tenant, current_date, p_days);
end $$;

-- Daily: tell owners once a week while something is flagged.
create or replace function analytics.pcc_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.petty_cash_boxes b where b.tenant_id = m.tenant_id and b.status = 'open')
         or exists (select 1 from commerce.shifts s where s.tenant_id = m.tenant_id and s.opened_at >= current_date - 90))
  loop
    begin
      g := analytics.pcc_build(t.tenant_id, current_date, 90);
      if (g->>'flagged')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Petty cash and till floats need a look', g->>'sentence',
               '/dashboard/accounting/petty-cash#petty-control', 'pettycash:' || v_key, 'insights'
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

revoke all on function analytics.pcc_tills(uuid, date, int), analytics.pcc_boxes(uuid, date, int),
  analytics.pcc_build(uuid, date, int), analytics.pcc_notify_all() from public, anon, authenticated;
revoke all on function analytics.petty_cash_control(uuid, int) from public, anon;
grant execute on function analytics.petty_cash_control(uuid, int) to authenticated;

select cron.schedule('petty-cash-control-daily', '32 10 * * *', 'select analytics.pcc_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'petty-cash-control-daily');
