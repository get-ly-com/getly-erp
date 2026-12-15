-- 7290 Depreciation gaps.
--
-- Fixed assets that were not depreciated for a month that is already closed. Once a month is closed (a closed row in
-- accounting.close_periods, or a month end on or before accounting.settings.lock_date) its depreciation can no longer be posted
-- without reopening, so a missing month means the closed accounts understate expense and overstate book value.
-- Rules only, no AI. Read only: no new tables, and nothing is posted or changed.
--
-- A month is a gap for an asset when all of these hold:
--   the month is closed and before the current month
--   the month is on or after the asset's start month and inside its life (start month + life_months - 1)
--   for a disposed asset, the month is before the disposal month (the disposal month itself is not counted)
--   the asset is not already fully depreciated (depreciation lines + impairments < cost - salvage)
--   there is no accounting.depreciation_lines row for the asset in that month
-- The amount shown per missing month is the straight-line charge, round((cost - salvage) / life_months, 2), the same rate the
-- depreciation run (planning.depreciation_preview, 1658) uses for an unimpaired asset.
--
-- Reuses: the depreciation tables and rate of 1658, the closed-month sources of the close checklist (1644) and self-closing books
-- (5470), and the ceo_role access rule. Overlap: 6690 (asset register vs ledger, build/asset-ledger) shows one total of
-- "depreciation due but not run" up to last month end; this build lists which assets and which CLOSED months, which is what
-- needs a reopen. 7190 (missed recurring journals) covers this month's journals, not closed months.
-- Owners, admins and accountants (analytics.ceo_role). All functions are prefixed dg7290_ except the card RPC.

-- One row per asset and missing closed month
create or replace function analytics.dg7290_gaps(p_tenant uuid, p_today date)
returns table (asset_id uuid, name text, status text, month date, amount numeric)
language sql stable security definer set search_path to '' as $$
  with closed as (
    select date_trunc('month', cp.period_month)::date m
      from accounting.close_periods cp
     where cp.tenant_id = p_tenant and cp.status = 'closed'
    union
    select g::date
      from accounting.settings s,
           generate_series(date_trunc('month', s.lock_date - interval '10 years'), date_trunc('month', s.lock_date), interval '1 month') g
     where s.tenant_id = p_tenant and s.lock_date is not null
       and (g + interval '1 month' - interval '1 day')::date <= s.lock_date
  ), assets as (
    select a.id, a.name, a.status, date_trunc('month', a.start_date)::date first_m,
           (date_trunc('month', a.start_date) + make_interval(months => a.life_months - 1))::date last_m,
           case when a.status = 'disposed' and a.disposed_on is not null then date_trunc('month', a.disposed_on)::date end disposed_m,
           round((a.cost - a.salvage) / a.life_months, 2) rate
      from accounting.fixed_assets a
     where a.tenant_id = p_tenant and a.life_months > 0 and a.cost - a.salvage > 0
       and (a.status = 'active' or (a.status = 'disposed' and a.disposed_on is not null))
       and coalesce((select sum(d.amount) from accounting.depreciation_lines d where d.asset_id = a.id), 0)
         + coalesce(accounting.impairment_net(a.id), 0) < a.cost - a.salvage
  )
  select a.id, a.name, a.status, c.m, a.rate
    from assets a
    join closed c on c.m between a.first_m and a.last_m
   where c.m < date_trunc('month', p_today)::date
     and (a.disposed_m is null or c.m < a.disposed_m)
     and not exists (select 1 from accounting.depreciation_lines d
                      where d.asset_id = a.id and d.tenant_id = p_tenant
                        and d.period >= c.m and d.period < (c.m + interval '1 month')::date)
$$;

-- The whole answer for one company. No role check: callers are depreciation_gaps (checks) and the daily job.
create or replace function analytics.dg7290_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_gaps jsonb; v_n int; v_assets int; v_amt numeric; v_first date; v_last date; v_sentence text;
begin
  select coalesce(jsonb_agg(to_jsonb(t) order by t.month, t.name), '[]'::jsonb) into v_gaps
    from analytics.dg7290_gaps(p_tenant, p_today) t;

  select count(*), count(distinct x->>'asset_id'), coalesce(sum((x->>'amount')::numeric), 0),
         min((x->>'month')::date), max((x->>'month')::date)
    into v_n, v_assets, v_amt, v_first, v_last
    from jsonb_array_elements(v_gaps) x;

  v_sentence := case when v_n = 0 then 'Every fixed asset is depreciated for every closed month.'
    else format('%s asset%s %s not depreciated for %s closed month%s between %s and %s: about %s %s of depreciation is missing from closed accounts.',
      v_assets, case when v_assets = 1 then '' else 's' end, case when v_assets = 1 then 'was' else 'were' end,
      v_n, case when v_n = 1 then '' else 's' end, to_char(v_first, 'FMMon YYYY'), to_char(v_last, 'FMMon YYYY'),
      v_cur, to_char(round(v_amt), 'FM999,999,999,990')) end;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', p_today, 'gap_count', v_n, 'asset_count', v_assets, 'amount', round(v_amt, 2),
    'first_month', v_first, 'last_month', v_last, 'sentence', v_sentence,
    'months', (select coalesce(jsonb_agg(jsonb_build_object('month', z.m, 'assets', z.n, 'amount', z.amt) order by z.m), '[]'::jsonb)
                 from (select (x->>'month')::date m, count(*) n, sum((x->>'amount')::numeric) amt
                         from jsonb_array_elements(v_gaps) x group by 1) z),
    'assets', (select coalesce(jsonb_agg(jsonb_build_object('asset_id', z.id, 'name', z.name, 'status', z.status, 'months', z.months,
                                  'missing', z.n, 'amount', z.amt) order by z.amt desc, z.name), '[]'::jsonb)
                 from (select x->>'asset_id' id, x->>'name' name, x->>'status' status, count(*) n,
                              sum((x->>'amount')::numeric) amt, jsonb_agg(x->>'month' order by x->>'month') months
                         from jsonb_array_elements(v_gaps) x group by 1, 2, 3 order by 5 desc, 2 limit 25) z));
end $$;

-- What the card calls
create or replace function analytics.depreciation_gaps(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.dg7290_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when a closed month is missing depreciation.
create or replace function analytics.dg7290_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from accounting.fixed_assets f where f.tenant_id = m.tenant_id)
  loop
    begin
      g := analytics.dg7290_build(t.tenant_id, current_date);
      if (g->>'gap_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Closed months are missing depreciation', g->>'sentence',
               '/dashboard/accounting/close#depreciation-gaps', 'depr-gaps:' || v_key, 'insights'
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

revoke all on function analytics.dg7290_gaps(uuid, date), analytics.dg7290_build(uuid, date), analytics.dg7290_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.depreciation_gaps(uuid) from public, anon;
grant execute on function analytics.depreciation_gaps(uuid) to authenticated;

select cron.schedule('depreciation-gaps-daily', '57 14 * * *', 'select analytics.dg7290_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'depreciation-gaps-daily');
