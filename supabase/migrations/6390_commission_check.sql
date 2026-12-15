-- 6390 Commission check.
--
-- HR > Commissions (hr.commission_rules, hr.commission_lines, hr.commission_statements) works out what each person earns from
-- shop and till sales, van sales, bookings, tips and invoiced field jobs, and lets a manager lock the result in as a statement and
-- mark it paid. A statement is a frozen copy (amount + the lines it was made from). This check puts the frozen copy next to what the
-- same period works out to today, with the rules as they are today, and says where they disagree:
--   gone     a line on a statement whose sale no longer counts: refunded, cancelled, or its invoice is no longer sent or paid
--   refund   the sale is still there but smaller (returned goods), so the commission paid is too high
--   rate     same sale, different rate: a rule was changed after the statement was made (over or under)
--   missing  a sale inside a statement's period that is not on the statement (it arrived or was fixed later): under-paid
--   never    commission earned in a closed month that is on no statement at all
-- It also flags a statement whose amount is not the sum of its own lines (edited by hand).
-- Over-payments on statements already marked paid are separated from those still payable, because only the second can be fixed
-- by re-locking the statement before paying.
-- Window: statements starting in the last 3 calendar months (this one included). Reuses hr.commission_lines as is, no new tables.
-- If a company has no commission rules and no statements, nothing is shown. Rules only, no AI. Read only.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Every difference, one row per commission line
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

-- The whole answer for one company. No role check: callers are commission_check (checks) and the monthly job.
create or replace function analytics.cmc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := (date_trunc('month', p_today) - interval '2 months')::date;
  v_rows jsonb; v_cur text; v_rules int; v_stmts int; v_people jsonb; v_worst jsonb; v_tot jsonb; v_status text; v_sentence text;
  v_over numeric; v_under numeric; v_never numeric; v_gone numeric; v_over_paid numeric; v_mism int;
  fmt text := 'FM999,999,999,990.00';
begin
  select count(*) into v_rules from hr.commission_rules where tenant_id = p_tenant and active;
  select count(*) into v_stmts from hr.commission_statements where tenant_id = p_tenant and period_from between v_from and p_today and jsonb_typeof(lines) = 'array';
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');

  if v_rules = 0 and v_stmts = 0 and not exists (select 1 from hr.commission_statements where tenant_id = p_tenant) then
    return jsonb_build_object('status', 'no_commission', 'currency', v_cur, 'from', v_from, 'today', p_today,
      'sentence', 'No commission rules or statements yet, so there is nothing to check.');
  end if;

  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_rows from analytics.cc_rows(p_tenant, v_from, p_today) r;

  select count(*) into v_mism from hr.commission_statements s
   where s.tenant_id = p_tenant and s.period_from between v_from and p_today and jsonb_typeof(s.lines) = 'array'
     and abs(s.amount - coalesce((select sum(coalesce((e->>'commission')::numeric, 0)) from jsonb_array_elements(s.lines) e), 0)) > 0.01;

  select
    coalesce(sum(greatest(paid_c - now_c, 0)) filter (where bucket in ('gone', 'refund', 'rate')), 0),
    coalesce(sum(greatest(now_c - paid_c, 0)) filter (where bucket in ('missing', 'rate')), 0),
    coalesce(sum(now_c) filter (where bucket = 'never'), 0),
    coalesce(sum(paid_c) filter (where bucket = 'gone'), 0),
    coalesce(sum(greatest(paid_c - now_c, 0)) filter (where bucket in ('gone', 'refund', 'rate') and status = 'paid'), 0)
    into v_over, v_under, v_never, v_gone, v_over_paid
    from jsonb_to_recordset(v_rows) as t(sid uuid, user_id uuid, status text, bucket text, paid_c numeric, now_c numeric, d date, source text, ref text, item text, sale_then numeric, sale_now numeric);

  select coalesce(jsonb_agg(x order by (x->>'over')::numeric + (x->>'under')::numeric + (x->>'never_on_statement')::numeric desc), '[]'::jsonb) into v_people from (
    select jsonb_build_object(
      'user_id', t.user_id, 'name', inventory.rt_user_name(t.user_id),
      'statements', (select count(*) from hr.commission_statements s where s.tenant_id = p_tenant and s.user_id = t.user_id and s.period_from between v_from and p_today and jsonb_typeof(s.lines) = 'array'),
      'statement_total', (select coalesce(sum(s.amount), 0) from hr.commission_statements s where s.tenant_id = p_tenant and s.user_id = t.user_id and s.period_from between v_from and p_today and jsonb_typeof(s.lines) = 'array'),
      'over', round(coalesce(sum(greatest(t.paid_c - t.now_c, 0)) filter (where t.bucket in ('gone', 'refund', 'rate')), 0), 2),
      'over_already_paid', round(coalesce(sum(greatest(t.paid_c - t.now_c, 0)) filter (where t.bucket in ('gone', 'refund', 'rate') and t.status = 'paid'), 0), 2),
      'under', round(coalesce(sum(greatest(t.now_c - t.paid_c, 0)) filter (where t.bucket in ('missing', 'rate')), 0), 2),
      'refunded_or_gone', round(coalesce(sum(t.paid_c) filter (where t.bucket = 'gone'), 0), 2),
      'never_on_statement', round(coalesce(sum(t.now_c) filter (where t.bucket = 'never'), 0), 2),
      'net_diff', round(coalesce(sum(t.paid_c - t.now_c) filter (where t.bucket <> 'never'), 0), 2)) x
    from jsonb_to_recordset(v_rows) as t(sid uuid, user_id uuid, status text, bucket text, paid_c numeric, now_c numeric, d date, source text, ref text, item text, sale_then numeric, sale_now numeric) group by t.user_id
    order by sum(abs(t.paid_c - t.now_c)) desc limit 10) q;

  select coalesce(jsonb_agg(w), '[]'::jsonb) into v_worst from (
    select jsonb_build_object('name', inventory.rt_user_name(t.user_id), 'bucket', t.bucket, 'status', t.status, 'date', t.d,
      'source', t.source, 'ref', t.ref, 'item', t.item, 'paid', round(t.paid_c, 2), 'now', round(t.now_c, 2),
      'sale_then', t.sale_then, 'sale_now', t.sale_now) w
    from jsonb_to_recordset(v_rows) as t(sid uuid, user_id uuid, status text, bucket text, paid_c numeric, now_c numeric, d date, source text, ref text, item text, sale_then numeric, sale_now numeric) order by abs(t.paid_c - t.now_c) desc, t.d desc limit 8) q;

  v_status := case when v_over + v_under + v_never < 0.01 and v_mism = 0 then (case when v_stmts = 0 then 'no_statements' else 'clean' end)
                   else 'issues' end;

  v_sentence := case v_status
    when 'clean' then format('%s commission statement%s since %s match what the rules give today.', v_stmts, case when v_stmts = 1 then '' else 's' end, to_char(v_from, 'FMDD Mon YYYY'))
    when 'no_statements' then 'No commission has been locked in as a statement in the last 3 months, and nothing earned is missing from one.'
    else concat_ws(' ',
      case when v_over >= 0.01 then format('Statements pay %s %s more than the rules give today%s.', v_cur, to_char(v_over, fmt),
        case when v_gone >= 0.01 then format(' (%s of it on sales that were refunded or no longer count)', to_char(v_gone, fmt)) else '' end) end,
      case when v_under >= 0.01 then format('Statements pay %s %s less than the rules give.', v_cur, to_char(v_under, fmt)) end,
      case when v_never >= 0.01 then format('%s %s earned in closed months is on no statement.', v_cur, to_char(v_never, fmt)) end,
      case when v_mism > 0 then format('%s statement%s %s not add up to %s own lines.', v_mism, case when v_mism = 1 then '' else 's' end, case when v_mism = 1 then 'does' else 'do' end, case when v_mism = 1 then 'its' else 'their' end) end,
      case when v_over_paid >= 0.01 then format('%s %s of the over-payment is already marked paid.', v_cur, to_char(v_over_paid, fmt)) end)
    end;

  v_tot := jsonb_build_object('over', round(v_over, 2), 'under', round(v_under, 2), 'never_on_statement', round(v_never, 2),
    'refunded_or_gone', round(v_gone, 2), 'over_already_paid', round(v_over_paid, 2), 'statements_not_adding_up', v_mism,
    'statements_checked', v_stmts);

  return jsonb_build_object('status', v_status, 'currency', v_cur, 'from', v_from, 'today', p_today,
    'totals', v_tot, 'people', v_people, 'worst_lines', v_worst, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.commission_check(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.cmc_build(p_tenant, current_date);
end $$;

-- Monthly: tell the owners once a month when statements and rules disagree.
create or replace function analytics.commission_check_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_sum numeric;
begin
  for t in
    select distinct s.tenant_id from hr.commission_statements s where s.period_to >= current_date - 120
  loop
    begin
      g := analytics.cmc_build(t.tenant_id, current_date);
      if g->>'status' = 'issues' then
        v_sum := coalesce((g->'totals'->>'over')::numeric, 0) + coalesce((g->'totals'->>'under')::numeric, 0)
               + coalesce((g->'totals'->>'never_on_statement')::numeric, 0);
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Commission paid does not match the rules', g->>'sentence',
               '/dashboard/hr/commissions#commission-check', 'commcheck:' || v_key, 'insights'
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

revoke all on function analytics.cc_rows(uuid, date, date), analytics.cmc_build(uuid, date),
  analytics.commission_check_notify_all() from public, anon, authenticated;
revoke all on function analytics.commission_check(uuid) from public, anon;
grant execute on function analytics.commission_check(uuid) to authenticated;

select cron.schedule('commission-check-monthly', '18 10 5 * *', 'select analytics.commission_check_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'commission-check-monthly');
