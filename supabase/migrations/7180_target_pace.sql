-- 7180 Sales Target Pace.
--
-- Each salesperson's sales so far this month against their monthly target, and the pace they now need.
-- Reused, not duplicated:
--   targets        crm.targets (the table behind Forecast > "Set targets"); only people with a target this month are shown
--   deals won      crm.deals.owner_id with a 'won' stage closed this month, the same rule as crm.forecast and Rep Scoreboard 5940
--   direct sales   till and shop orders (commerce.orders.created_by; paid, packed or shipped; line net after returns) and
--                  van sales (inventory.van_sales.rep_user_id; invoice sent, part-paid or paid), the same lines that
--                  HR > Commissions and Margin by Salesperson 6820 use. Office invoices carry no salesperson, so they are left out
-- Overlap: Rep Scoreboard 5940 shows "% of pace to date" from won deals only. This adds the forward view: the daily rate
-- so far, the month-end projection at that rate, and the amount needed per remaining day to still reach the target,
-- with direct sales counted too. Goal Ladder 5670 is the owner's company-wide goal, not per person.
-- Deals and direct sales are separate records with no link between them; both are shown, and both count towards the target.
--
-- Rules (no AI): day = today's day of the month, left = days left including today.
--   run rate   = sales so far / (day - 1) when day > 1 (today is not over yet), else 0
--   projected  = sales so far + run rate x left
--   needed/day = (target - sales so far) / left
--   status     hit (sales >= target), on_track (projected >= target), behind (needed/day up to 2x the run rate),
--              out_of_reach (needed/day more than 2x the run rate, or nothing sold by day 8)
-- Read only, no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
-- Daily job 14:24 UTC: owners get one note a week (from day 10) when anyone is out of reach.

-- Sales so far per person in [p_from, p_to]. No role check: callers are tp7180_build only.
create or replace function analytics.tp7180_sales(p_tenant uuid, p_from date, p_to date)
returns table (user_id uuid, deals_won numeric, deals_n int, direct_sales numeric, direct_n int)
language sql stable security definer set search_path to '' as $$
  with dl as (
    select d.owner_id uid, coalesce(d.value, 0) v
      from crm.deals d join crm.stages s on s.id = d.stage_id
     where d.tenant_id = p_tenant and s.kind = 'won' and d.owner_id is not null
       and d.closed_at::date between p_from and p_to),
  od as (
    select o.created_by uid, o.id,
           sum(ol.net * (ol.quantity - coalesce(ol.returned, 0)) / nullif(ol.quantity, 0)) v
      from commerce.orders o
      join commerce.order_lines ol on ol.order_id = o.id and ol.tenant_id = p_tenant
     where o.tenant_id = p_tenant and o.status in ('paid', 'packed', 'shipped') and o.created_by is not null
       and o.paid_at::date between p_from and p_to and ol.quantity > coalesce(ol.returned, 0)
     group by o.created_by, o.id),
  vs as (
    select v.rep_user_id uid, inv.id,
           coalesce(inv.subtotal, 0) * coalesce(nullif(inv.exchange_rate, 0), 1) v
      from inventory.van_sales v
      join accounting.invoices inv on inv.id = v.invoice_id and inv.tenant_id = p_tenant
     where v.tenant_id = p_tenant and v.rep_user_id is not null and inv.status in ('sent', 'partial', 'paid')
       and inv.invoice_date between p_from and p_to),
  dir as (select uid, v from od union all select uid, v from vs)
  select u.uid,
         coalesce((select sum(v) from dl where dl.uid = u.uid), 0),
         (select count(*) from dl where dl.uid = u.uid)::int,
         coalesce((select sum(v) from dir where dir.uid = u.uid), 0),
         (select count(*) from dir where dir.uid = u.uid)::int
    from (select uid from dl union select uid from dir) u
$$;

-- The whole answer for one company and day. No role check: callers are target_pace (checks) and the daily job.
create or replace function analytics.tp7180_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_reach constant numeric := 2;     -- needed per day more than 2x the run rate = out of reach
  c_quiet_day constant int := 8;     -- nothing sold by this day = out of reach
  v_m0 date := date_trunc('month', p_today)::date;
  v_dim int := extract(day from (date_trunc('month', p_today) + interval '1 month - 1 day'))::int;
  v_day int := extract(day from p_today)::int;
  v_left int := v_dim - v_day + 1;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_people jsonb; v_tot jsonb;
begin
  with t as (
    select g.user_id, sum(g.amount) target from crm.targets g
     where g.tenant_id = p_tenant and g.month = v_m0 and g.user_id is not null and g.amount > 0
     group by g.user_id),
  s as (select * from analytics.tp7180_sales(p_tenant, v_m0, p_today)),
  r as (
    select t.user_id, u.email, t.target,
           coalesce(s.deals_won, 0) deals_won, coalesce(s.deals_n, 0) deals_n,
           coalesce(s.direct_sales, 0) direct_sales, coalesce(s.direct_n, 0) direct_n,
           coalesce(s.deals_won, 0) + coalesce(s.direct_sales, 0) sold
      from t left join s on s.user_id = t.user_id left join auth.users u on u.id = t.user_id),
  k as (
    select r.*,
           case when v_day > 1 then sold / (v_day - 1) else 0 end rate,
           greatest(target - sold, 0) / v_left needed
      from r),
  f as (
    select k.*, sold + rate * v_left projected,
           case when sold >= target then 'hit'
                when sold + rate * v_left >= target then 'on_track'
                when rate > 0 and needed > c_reach * rate then 'out_of_reach'
                when rate = 0 and v_day >= c_quiet_day then 'out_of_reach'
                else 'behind' end status
      from k)
  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id', user_id, 'email', email, 'target', round(target, 2), 'sold', round(sold, 2),
           'deals_won', round(deals_won, 2), 'deals_n', deals_n, 'direct_sales', round(direct_sales, 2), 'direct_n', direct_n,
           'pct_of_target', round(sold * 100 / target, 1),
           'pace_to_date', round(target * v_day / v_dim, 2),
           'run_rate', round(rate, 2), 'projected', round(projected, 2),
           'gap', round(greatest(target - sold, 0), 2), 'needed_per_day', round(needed, 2),
           'needed_vs_rate', case when rate > 0 and sold < target then round(needed / rate, 2) end,
           'status', status)
           order by case status when 'out_of_reach' then 0 when 'behind' then 1 when 'on_track' then 2 else 3 end,
                    sold / target, email), '[]'::jsonb),
         jsonb_build_object('people', count(*), 'target', coalesce(round(sum(target), 2), 0), 'sold', coalesce(round(sum(sold), 2), 0),
           'projected', coalesce(round(sum(projected), 2), 0),
           'hit', count(*) filter (where status = 'hit'), 'on_track', count(*) filter (where status = 'on_track'),
           'behind', count(*) filter (where status = 'behind'), 'out_of_reach', count(*) filter (where status = 'out_of_reach'))
    into v_people, v_tot
    from f;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'month', v_m0, 'day_of_month', v_day,
    'days_in_month', v_dim, 'days_left', v_left, 'totals', v_tot, 'people', v_people);
end $$;

-- What the card calls.
create or replace function analytics.target_pace(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.tp7180_build(p_tenant, current_date);
end $$;

-- Daily: from day 10, one note per owner per ISO week when someone's target is out of reach this month.
create or replace function analytics.tp7180_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; g jsonb; n int := 0; k int; failed int := 0;
  v_week text := to_char(current_date, 'IYYY-"W"IW');
  v_list text; v_count int;
begin
  if extract(day from current_date) < 10 then return 0; end if;
  for t in select distinct x.tenant_id from crm.targets x
            where x.month = date_trunc('month', current_date)::date and x.user_id is not null and x.amount > 0 loop
    begin
      g := analytics.tp7180_build(t.tenant_id, current_date);
      select count(*), string_agg(coalesce(p->>'email', 'A former member') || ' (needs '
               || to_char((p->>'needed_per_day')::numeric, 'FM999,999,999,990') || ' a day)', ', ' order by o) filter (where o <= 3)
        into v_count, v_list
        from jsonb_array_elements(g->'people') with ordinality e(p, o)
       where p->>'status' = 'out_of_reach';
      if v_count > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               v_count || ' sales target' || case when v_count = 1 then ' is' else 's are' end || ' out of reach at the current pace',
               left(v_list || case when v_count > 3 then ' and ' || (v_count - 3) || ' more' else '' end
                    || '. ' || (g->>'days_left') || ' days left this month. Open Forecast to see the pace each person needs.', 2000),
               '/dashboard/crm/forecast#target-pace', 'targetpace:' || v_week, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'tp7180_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'tp7180_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.tp7180_sales(uuid, date, date), analytics.tp7180_build(uuid, date),
  analytics.tp7180_notify_all() from public, anon, authenticated;
revoke all on function analytics.target_pace(uuid) from public, anon;
grant execute on function analytics.target_pace(uuid) to authenticated;

select cron.schedule('target-pace-daily', '24 14 * * *', 'select analytics.tp7180_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'target-pace-daily');
