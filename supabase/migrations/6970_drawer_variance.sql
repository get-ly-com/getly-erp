-- 6970 Cash Drawer Variance.
--
-- Every time a till is closed, commerce.close_shift stores the cash expected, the cash counted and the difference
-- (commerce.shifts.over_short, with the till name in register and the person in closed_by / opened_by). The shifts page
-- shows the last ten differences one by one. This answers the questions behind them, for the last 30 days (7 to 90 allowed):
--   by cashier  shifts closed, shifts outside tolerance, total short, total over, net, and the share of their shifts that were off
--   by till     the same per till (register)
--   repeat      a cashier is a repeat offender when at least 3 of their shifts were short beyond tolerance AND that is at least
--               30% of the shifts they closed. The same rule for "often over": cash over can mean sales that were not rung up.
-- Tolerance per shift: the larger of 2 (base currency) and 0.5% of the cash expected, so coin rounding is never flagged.
-- Only closed shifts with a count are read. The person is closed_by, else opened_by. The previous period of the same length
-- is shown for comparison.
--
-- Reused, not duplicated:
--   - commerce.shifts and commerce.close_shift (the counts and differences themselves).
--   - The leak detector (5332, commerce.leak_report) also flags cash short per person, but only as one of several signals and
--     only for shorts; it has no tills, no overs, no tolerance and no repeat count. This card is the drawer-only view.
--   - Petty Cash Control (6410, build/petty-cash, not in this base) groups till differences by register; when both ship the
--     card here is the per-cashier and repeat view, and it links to the shifts page, not to petty cash.
--   - hr.member_name for display names. analytics.ceo_role for access (owners, admins, accountants).
-- Rules only, no AI. Read only, no new tables.

-- Thresholds
create or replace function commerce.dv6970_tolerance(p_expected numeric)
returns numeric language sql immutable set search_path to '' as $$
  select greatest(2, 0.005 * abs(coalesce(p_expected, 0)))
$$;

-- One row per closed, counted shift in a window, with whether it was off
create or replace function commerce.dv6970_shifts(p_tenant uuid, p_from timestamptz, p_to timestamptz)
returns table (id uuid, number int, register text, uid uuid, closed_at timestamptz, expected numeric, over_short numeric,
               off_short boolean, off_over boolean)
language sql stable security definer set search_path to '' as $$
  select s.id, s.number, s.register, coalesce(s.closed_by, s.opened_by), s.closed_at, s.expected_cash, s.over_short,
         s.over_short < -commerce.dv6970_tolerance(s.expected_cash),
         s.over_short > commerce.dv6970_tolerance(s.expected_cash)
    from commerce.shifts s
   where s.tenant_id = p_tenant and s.closed_at >= p_from and s.closed_at < p_to
     and s.over_short is not null and s.counted_cash is not null
$$;

-- The whole answer for one company. No role check: callers are drawer_variance (checks) and the daily job.
create or replace function commerce.dv6970_build(p_tenant uuid, p_today date default current_date, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 7), 90);
  v_to timestamptz := (p_today + 1)::timestamptz;
  v_from timestamptz := (p_today + 1 - v_days)::timestamptz;
  v_prev_from timestamptz := (p_today + 1 - 2 * v_days)::timestamptz;
  v_cashiers jsonb; v_tills jsonb; v_tot jsonb; v_prev jsonb; v_cur text;
begin
  with s as (select * from commerce.dv6970_shifts(p_tenant, v_from, v_to)),
  c as (
    select uid, count(*) n,
           count(*) filter (where off_short) short_n, count(*) filter (where off_over) over_n,
           coalesce(-sum(least(over_short, 0)), 0) short_amt, coalesce(sum(greatest(over_short, 0)), 0) over_amt,
           coalesce(sum(over_short), 0) net, count(distinct register) tills
      from s group by uid
  ), f as (
    select c.*, array_remove(array[
             case when short_n >= 3 and short_n >= 0.3 * n then 'repeat_short' end,
             case when over_n >= 3 and over_n >= 0.3 * n then 'often_over' end], null) flags
      from c
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id', f.uid,
           'name', coalesce(case when f.uid is not null then hr.member_name(f.uid) end, 'Not recorded'),
           'shifts', f.n, 'short_shifts', f.short_n, 'over_shifts', f.over_n,
           'off_pct', round(100.0 * (f.short_n + f.over_n) / f.n, 0),
           'short', round(f.short_amt, 2), 'over', round(f.over_amt, 2), 'net', round(f.net, 2), 'tills', f.tills,
           'flags', to_jsonb(f.flags),
           'evidence', case when cardinality(f.flags) = 0 then '[]'::jsonb else (
             select coalesce(jsonb_agg(jsonb_build_object('shift', e.number, 'till', e.register, 'when', e.closed_at,
                      'amount', e.over_short) order by abs(e.over_short) desc), '[]'::jsonb)
               from (select * from s where s.uid is not distinct from f.uid and (s.off_short or s.off_over)
                     order by abs(s.over_short) desc limit 3) e) end)
         order by cardinality(f.flags) desc, f.short_amt desc, f.n desc), '[]'::jsonb)
    into v_cashiers from f;

  with s as (select * from commerce.dv6970_shifts(p_tenant, v_from, v_to))
  select coalesce(jsonb_agg(jsonb_build_object(
           'till', t.register, 'shifts', t.n, 'short_shifts', t.short_n, 'over_shifts', t.over_n,
           'short', round(t.short_amt, 2), 'over', round(t.over_amt, 2), 'net', round(t.net, 2), 'cashiers', t.people)
         order by t.short_amt desc, t.n desc), '[]'::jsonb)
    into v_tills
    from (select register, count(*) n, count(*) filter (where off_short) short_n, count(*) filter (where off_over) over_n,
                 coalesce(-sum(least(over_short, 0)), 0) short_amt, coalesce(sum(greatest(over_short, 0)), 0) over_amt,
                 coalesce(sum(over_short), 0) net, count(distinct uid) people
            from s group by register) t;

  select jsonb_build_object('shifts', count(*), 'off_shifts', count(*) filter (where off_short or off_over),
           'short', round(coalesce(-sum(least(over_short, 0)), 0), 2), 'over', round(coalesce(sum(greatest(over_short, 0)), 0), 2),
           'net', round(coalesce(sum(over_short), 0), 2))
    into v_tot from commerce.dv6970_shifts(p_tenant, v_from, v_to);
  select jsonb_build_object('shifts', count(*), 'off_shifts', count(*) filter (where off_short or off_over),
           'short', round(coalesce(-sum(least(over_short, 0)), 0), 2), 'net', round(coalesce(sum(over_short), 0), 2))
    into v_prev from commerce.dv6970_shifts(p_tenant, v_prev_from, v_from);

  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  return jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'from', v_from::date, 'to', p_today,
    'totals', v_tot, 'previous', v_prev,
    'repeat_offenders', (select count(*) from jsonb_array_elements(v_cashiers) x where jsonb_array_length(x->'flags') > 0),
    'cashiers', v_cashiers, 'tills', v_tills,
    'rule', 'A shift is off when the count misses by more than 2 or 0.5% of the cash expected, whichever is larger. '
         || 'Repeat: 3 or more such shifts and at least 30% of the shifts that person closed.');
end $$;

-- What the card calls
create or replace function commerce.drawer_variance(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return commerce.dv6970_build(p_tenant, current_date, p_days);
end $$;

-- Daily: tell the owners once a week about each repeat offender (short or often over).
create or replace function commerce.dv6970_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; p jsonb; n int := 0; v_week text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct s.tenant_id from commerce.shifts s
     where s.closed_at >= current_date - 30 and s.over_short is not null
       and exists (select 1 from public.tenant_members m where m.tenant_id = s.tenant_id and m.role = 'owner')
  loop
    begin
      g := commerce.dv6970_build(t.tenant_id, current_date, 30);
      for p in select x from jsonb_array_elements(g->'cashiers') x where jsonb_array_length(x->'flags') > 0 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when p->'flags' ? 'repeat_short'
                    then format('%s: till short on %s of %s shifts', p->>'name', p->>'short_shifts', p->>'shifts')
                    else format('%s: till over on %s of %s shifts', p->>'name', p->>'over_shifts', p->>'shifts') end,
               format('Last 30 days: %s %s short, %s %s over. A reason to look, not proof.',
                      g->>'currency', p->>'short', g->>'currency', p->>'over'),
               '/dashboard/shop/shifts#drawer-variance',
               'drawer:repeat:' || coalesce(p->>'user_id', 'none') || ':' || v_week, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function commerce.dv6970_tolerance(numeric), commerce.dv6970_shifts(uuid, timestamptz, timestamptz),
  commerce.dv6970_build(uuid, date, int), commerce.dv6970_notify_all() from public, anon, authenticated;
revoke all on function commerce.drawer_variance(uuid, int) from public, anon;
grant execute on function commerce.drawer_variance(uuid, int) to authenticated;

select cron.schedule('drawer-variance-daily', '21 13 * * *', 'select commerce.dv6970_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'drawer-variance-daily');
