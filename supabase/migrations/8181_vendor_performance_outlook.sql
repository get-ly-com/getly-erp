-- 8181 Supplier performance outlook.
--
-- Where each supplier's score is heading. The score itself is not re-worked: it is procure.supplier_scorecard (1633:
-- on time 50, returns 30, price 20), and its history is analytics.supplier_score_snapshots, written daily by the
-- 5610 supplier watch. This draws a straight line through the last 120 days of daily scores (least squares) and
-- reads where it lands in 30 and 90 days if the pace holds.
--
--   pace          points per 30 days, from the line's slope. Needs 3+ scores spread over 14+ days, else
--                 "not enough history".
--   outlook       turning red: green or yellow now, under 70 in 30 days (70 is where the scorecard turns red);
--                 sliding: losing 5+ points a month; improving: gaining 5+ a month; steady otherwise.
--   why           a plain sentence with the numbers used, so anyone can check it.
--
-- A straight line is a simple guess, not a promise; the screen says so. Owners, admins and accountants
-- (access.base_role). Report only, no writes, no new tables, rules only, no AI. Prefixed vpo8181_.

create or replace function analytics.vpo8181_outlook(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid())); v_rows jsonb; v_has_hist boolean;
begin
  if coalesce(r, '') not in ('owner', 'admin', 'accountant') then
    raise exception 'Only owners, admins and accountants can see the supplier outlook' using errcode = '42501';
  end if;
  v_has_hist := to_regclass('analytics.supplier_score_snapshots') is not null;

  with sc as (
    select s.vendor_id, s.name, s.score, s.on_time_pct, s.return_pct, s.risk_level, s.spend, s.last_delivery
      from procure.supplier_scorecard(p_tenant) s
     where s.score is not null
  ), hist as (
    select p.vendor_id, count(*) n, min(p.snap_date) first_d, max(p.snap_date) last_d,
           regr_slope(p.score::float8, (p.snap_date - current_date)::float8) slope,
           (array_agg(p.score order by p.snap_date))[1] first_score
      from analytics.supplier_score_snapshots p
     where v_has_hist and p.tenant_id = p_tenant and p.snap_date > current_date - 120
     group by p.vendor_id
  ), calc as (
    select sc.*, h.n, h.first_d, h.first_score,
           case when h.n >= 3 and h.last_d - h.first_d >= 14 then round((h.slope * 30)::numeric, 1) end pace
      from sc left join hist h using (vendor_id)
  ), proj as (
    select c.*,
           case when c.pace is not null then greatest(0, least(100, round(c.score + c.pace, 1))) end p30,
           case when c.pace is not null then greatest(0, least(100, round(c.score + c.pace * 3, 1))) end p90
      from calc c
  ), fin as (
    select p.*,
           case when p.pace is null then 'unknown'
                when coalesce(p.risk_level, '') <> 'red' and p.p30 < 70 then 'turning_red'
                when p.pace <= -5 then 'sliding'
                when p.pace >= 5 then 'improving'
                else 'steady' end outlook
      from proj p
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'vendor_id', o.vendor_id, 'name', o.name, 'score', round(o.score, 1), 'risk', o.risk_level,
           'on_time_pct', o.on_time_pct, 'return_pct', o.return_pct, 'spend', round(coalesce(o.spend, 0), 2),
           'last_delivery', o.last_delivery, 'points', coalesce(o.n, 0), 'pace', o.pace,
           'in_30_days', o.p30, 'in_90_days', o.p90, 'outlook', o.outlook,
           'why', case
             when o.pace is null then
               'Only ' || coalesce(o.n, 0) || ' daily score(s) in the last 120 days. The outlook needs 3 or more spread over at least 14 days.'
             else
               'Score was ' || round(o.first_score, 1) || ' on ' || to_char(o.first_d, 'DD Mon YYYY') || ' and is ' || round(o.score, 1)
               || ' now. A straight line through ' || o.n || ' daily scores moves ' || case when o.pace >= 0 then '+' else '' end || o.pace
               || ' points a month, so about ' || o.p30 || ' in 30 days and ' || o.p90 || ' in 90 days.'
               || case when o.outlook = 'turning_red' then ' Under 70 the scorecard marks a supplier red.' else '' end
               || case when coalesce(o.on_time_pct, 100) < 85 then ' On time is already under 85% (' || o.on_time_pct || '%).' else '' end
           end)
         order by case o.outlook when 'turning_red' then 0 when 'sliding' then 1 when 'unknown' then 3 else 2 end,
                  o.pace nulls last, o.spend desc nulls last), '[]'::jsonb)
    into v_rows
    from (select * from fin order by spend desc nulls last limit 300) o;

  return jsonb_build_object(
    'history_ready', v_has_hist,
    'suppliers', v_rows,
    'counts', jsonb_build_object(
      'turning_red', (select count(*) from jsonb_array_elements(v_rows) e where e->>'outlook' = 'turning_red'),
      'sliding', (select count(*) from jsonb_array_elements(v_rows) e where e->>'outlook' = 'sliding'),
      'improving', (select count(*) from jsonb_array_elements(v_rows) e where e->>'outlook' = 'improving'),
      'unknown', (select count(*) from jsonb_array_elements(v_rows) e where e->>'outlook' = 'unknown')));
end $$;

revoke all on function analytics.vpo8181_outlook(uuid) from public, anon;
grant execute on function analytics.vpo8181_outlook(uuid) to authenticated;
