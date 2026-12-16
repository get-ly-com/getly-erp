-- 8161 Warehouse dashboard (WMS analytics).
--
-- One read for /dashboard/inventory/warehouse-dashboard over the last N days (7 to 90):
--   flow        pick lists made, picked, packed, shipped in the window
--   speed       median hours from list made to picked, and from picked to shipped
--   backlog     open lists (to pick / to pack / to ship) split by age: under 1 day, 1-3 days, over 3 days
--   accuracy    share of scans on the phone picker (8160) that were the right item; wrong item and unknown codes
--   short       lines shipped with fewer picked than ordered
--   pickers     scans and right-item share per person
--   by_day      lists picked and shipped per day
--   health      a 0-100 score with a Why? list: each rule that took points off says how many and why.
-- Reused, not rebuilt: procure.pick_lists / pick_lines (069), procure.wms_scans (8160), procure.user_name (069).
-- Read only. Rules only, no AI.

create or replace function procure.wms8161_dashboard(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 7), 90);
  v_from timestamptz := now() - make_interval(days => v_days);
  v_flow jsonb; v_speed jsonb; v_backlog jsonb; v_acc jsonb; v_short jsonb; v_pickers jsonb; v_by_day jsonb;
  v_score int := 100; v_why jsonb := '[]'::jsonb;
  v_old int; v_acc_pct numeric; v_scans int; v_short_n int; v_pick_h numeric;
begin
  perform procure.require_read(p_tenant);

  select jsonb_build_object(
           'made', count(*) filter (where pl.created_at >= v_from),
           'picked', count(*) filter (where pl.picked_at >= v_from),
           'packed', count(*) filter (where pl.packed_at >= v_from),
           'shipped', count(*) filter (where pl.shipped_at >= v_from),
           'cancelled', count(*) filter (where pl.status = 'cancelled' and pl.created_at >= v_from))
    into v_flow from procure.pick_lists pl where pl.tenant_id = p_tenant;

  select jsonb_build_object(
           'to_picked_hours', round((percentile_cont(0.5) within group (order by extract(epoch from pl.picked_at - pl.created_at) / 3600)
                                     filter (where pl.picked_at >= v_from))::numeric, 1),
           'picked_to_shipped_hours', round((percentile_cont(0.5) within group (order by extract(epoch from pl.shipped_at - pl.picked_at) / 3600)
                                     filter (where pl.shipped_at >= v_from and pl.picked_at is not null))::numeric, 1))
    into v_speed from procure.pick_lists pl where pl.tenant_id = p_tenant;
  v_pick_h := (v_speed->>'to_picked_hours')::numeric;

  select coalesce(jsonb_agg(jsonb_build_object('stage', s.stage, 'under_1_day', s.a, 'one_to_3_days', s.b, 'over_3_days', s.c)
                            order by s.ord), '[]'::jsonb), coalesce(sum(s.c), 0)
    into v_backlog, v_old
    from (select st.stage, st.ord,
                 count(pl.id) filter (where now() - st.since < interval '1 day') a,
                 count(pl.id) filter (where now() - st.since between interval '1 day' and interval '3 days') b,
                 count(pl.id) filter (where now() - st.since > interval '3 days') c
            from procure.pick_lists pl
            cross join lateral (select case pl.status when 'open' then 'To pick' when 'picked' then 'To pack' else 'To ship' end stage,
                                       case pl.status when 'open' then 1 when 'picked' then 2 else 3 end ord,
                                       case pl.status when 'open' then pl.created_at when 'picked' then coalesce(pl.picked_at, pl.created_at)
                                            else coalesce(pl.packed_at, pl.created_at) end since) st
           where pl.tenant_id = p_tenant and pl.status in ('open', 'picked', 'packed')
           group by st.stage, st.ord) s;

  select count(*), round(100.0 * count(*) filter (where w.outcome = 'match') / nullif(count(*), 0), 1),
         jsonb_build_object('scans', count(*), 'right_item', count(*) filter (where w.outcome = 'match'),
                            'wrong_item', count(*) filter (where w.outcome = 'wrong_item'),
                            'over_quantity', count(*) filter (where w.outcome = 'over_quantity'),
                            'unknown_code', count(*) filter (where w.outcome = 'unknown_code'),
                            'right_pct', round(100.0 * count(*) filter (where w.outcome = 'match') / nullif(count(*), 0), 1))
    into v_scans, v_acc_pct, v_acc
    from procure.wms_scans w where w.tenant_id = p_tenant and w.scanned_at >= v_from;

  select count(*), coalesce(jsonb_agg(jsonb_build_object('list', procure.ref('PK', x.number), 'list_id', x.id, 'item', x.description,
                                                         'ordered', x.quantity, 'picked', x.picked) order by x.shipped_at desc)
                              filter (where x.rn <= 20), '[]'::jsonb)
    into v_short_n, v_short
    from (select pl.id, pl.number, pl.shipped_at, ln.description, ln.quantity, ln.picked,
                 row_number() over (order by pl.shipped_at desc) rn
            from procure.pick_lists pl join procure.pick_lines ln on ln.pick_list_id = pl.id
           where pl.tenant_id = p_tenant and pl.shipped_at >= v_from and ln.picked < ln.quantity) x;

  select coalesce(jsonb_agg(jsonb_build_object('name', coalesce(procure.user_name(p.scanned_by), 'Unknown'), 'scans', p.n,
                                               'lists', p.lists, 'right_pct', p.pct) order by p.n desc), '[]'::jsonb)
    into v_pickers
    from (select w.scanned_by, count(*) n, count(distinct w.pick_list_id) lists,
                 round(100.0 * count(*) filter (where w.outcome = 'match') / count(*), 1) pct
            from procure.wms_scans w where w.tenant_id = p_tenant and w.scanned_at >= v_from
           group by w.scanned_by order by count(*) desc limit 20) p;

  select coalesce(jsonb_agg(jsonb_build_object('day', d.day, 'picked', d.picked, 'shipped', d.shipped) order by d.day), '[]'::jsonb)
    into v_by_day
    from (select g::date day,
                 (select count(*) from procure.pick_lists pl where pl.tenant_id = p_tenant and pl.picked_at::date = g::date) picked,
                 (select count(*) from procure.pick_lists pl where pl.tenant_id = p_tenant and pl.shipped_at::date = g::date) shipped
            from generate_series(current_date - (v_days - 1), current_date, interval '1 day') g) d;

  -- Health score: start at 100, each rule takes points off and says why
  if v_old > 0 then
    v_score := v_score - least(30, v_old * 5);
    v_why := v_why || jsonb_build_object('points', -least(30, v_old * 5), 'why', v_old || ' open lists have waited over 3 days at their stage (5 points each, at most 30).');
  end if;
  if v_scans >= 20 and v_acc_pct < 98 then
    v_score := v_score - least(30, ceil((98 - v_acc_pct) * 3)::int);
    v_why := v_why || jsonb_build_object('points', -least(30, ceil((98 - v_acc_pct) * 3)::int),
                                         'why', 'Only ' || v_acc_pct || '% of scans were the right item. The aim is 98% or more (3 points per 1% below).');
  end if;
  if v_short_n > 0 then
    v_score := v_score - least(20, v_short_n * 2);
    v_why := v_why || jsonb_build_object('points', -least(20, v_short_n * 2), 'why', v_short_n || ' lines were shipped short (2 points each, at most 20).');
  end if;
  if v_pick_h is not null and v_pick_h > 24 then
    v_score := v_score - 20;
    v_why := v_why || jsonb_build_object('points', -20, 'why', 'Half of all lists took more than ' || v_pick_h || ' hours to pick. The aim is under 24 hours.');
  end if;
  if v_scans < 20 then
    v_why := v_why || jsonb_build_object('points', 0, 'why', 'Fewer than 20 scans in this window, so pick accuracy is not scored yet. Pick with the phone picker to start measuring it.');
  end if;

  return jsonb_build_object('days', v_days, 'as_of', now(), 'flow', v_flow, 'speed', v_speed, 'backlog', v_backlog,
                            'accuracy', v_acc, 'short_lines', jsonb_build_object('count', v_short_n, 'lines', v_short),
                            'pickers', v_pickers, 'by_day', v_by_day,
                            'health', jsonb_build_object('score', greatest(v_score, 0), 'why', v_why));
end $$;

revoke all on function procure.wms8161_dashboard(uuid, int) from public, anon;
grant execute on function procure.wms8161_dashboard(uuid, int) to authenticated;
