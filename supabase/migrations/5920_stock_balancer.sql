-- 5920 Stock Transfer Balancer.
--
-- A company with 2 or more places (warehouse, shops, vans) often has the same item piling up in one place and running out
-- in another, then buys more. This looks at each item place by place and suggests moving stock first, so a purchase order is
-- only needed for what moving cannot cover.
--
-- Per item and place (active places only, the in-transit place is left out):
--   sales rate   units that left the place in the last 60 days through sales or issues, per day. Transfers, stock counts and
--                supplier returns are not demand (inventory.movements rows with transfer_id, count_id or bill_id are left out).
--   days of cover  on hand / sales rate
--   short        sold at least 3 units in the window and has under 14 days of cover (counting stock already on its way in)
--   over-covered no sales in the window, or more than 60 days of cover
-- A short place is topped up to 30 days of cover. An over-covered place only gives what it can spare after keeping 30 days of
-- its own sales. Stock already promised in draft transfers is not offered twice, and stock already on its way in is not
-- counted as missing. A move is only suggested if it is at least 2 units. The numbers are in inventory.sb_cfg().
-- Purchases: procure.item_plan (the reorder planner) says how many to order for the whole company. Moving stock comes first,
-- so the order is cut by what is moved, and the saving is shown. Smart reorder (5341) and Reorder keep working as before.
-- The one tap button creates a DRAFT transfer with the existing inventory.transfer_save. Nothing moves until someone sends it.
-- Rules only, no AI, no new tables. Read only.

create or replace function inventory.sb_cfg()
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object('window_days', 60, 'short_days', 14, 'over_days', 60, 'target_days', 30,
                            'keep_days', 30, 'min_sold', 3, 'min_move', 2)
$$;

-- Item by place: what is held, how fast it sells, whether it is short or can give
create or replace function inventory.sb_positions(p_tenant uuid)
returns table (item_id uuid, location_id uuid, qty int, sold numeric, daily numeric, cover numeric, incoming int, promised int)
language sql stable security definer set search_path to '' as $$
  with c as (select inventory.sb_cfg() j),
  loc as (select l.id from inventory.locations l where l.tenant_id = p_tenant and l.kind <> 'transit' and l.active),
  s as (select x.item_id, x.location_id, x.quantity from inventory.stock_levels x
         where x.tenant_id = p_tenant and x.location_id in (select id from loc)),
  d as (select m.item_id, m.location_id, sum(-m.change)::numeric sold
          from inventory.movements m, c
         where m.tenant_id = p_tenant and m.change < 0 and m.transfer_id is null and m.count_id is null and m.bill_id is null
           and m.created_at >= now() - make_interval(days => (c.j->>'window_days')::int)
           and m.location_id in (select id from loc)
         group by m.item_id, m.location_id),
  inc as (select t.to_location location_id, l.item_id, sum(greatest(l.quantity - l.received - l.returned - l.lost, 0))::int q
            from inventory.transfers t join inventory.transfer_lines l on l.transfer_id = t.id
           where t.tenant_id = p_tenant and t.status in ('draft', 'in_transit') group by 1, 2),
  prom as (select t.from_location location_id, l.item_id, sum(l.quantity)::int q
             from inventory.transfers t join inventory.transfer_lines l on l.transfer_id = t.id
            where t.tenant_id = p_tenant and t.status = 'draft' group by 1, 2),
  k as (select item_id, location_id from s where quantity > 0 union select item_id, location_id from d)
  select k.item_id, k.location_id, coalesce(s.quantity, 0), coalesce(d.sold, 0),
         round(coalesce(d.sold, 0) / (select (j->>'window_days')::int from c), 4),
         case when coalesce(d.sold, 0) > 0 then round(coalesce(s.quantity, 0) / (d.sold / (select (j->>'window_days')::int from c)), 1) end,
         coalesce(inc.q, 0), coalesce(prom.q, 0)
    from k
    left join s on s.item_id = k.item_id and s.location_id = k.location_id
    left join d on d.item_id = k.item_id and d.location_id = k.location_id
    left join inc on inc.item_id = k.item_id and inc.location_id = k.location_id
    left join prom on prom.item_id = k.item_id and prom.location_id = k.location_id
$$;

-- The suggested moves: from over-covered places to short ones, neediest first, biggest spare first
create or replace function inventory.sb_moves(p_tenant uuid)
returns table (item_id uuid, from_location uuid, to_location uuid, qty int, to_cover numeric, from_cover numeric, from_idle boolean)
language plpgsql stable security definer set search_path to '' as $$
declare
  c jsonb := inventory.sb_cfg();
  v_short numeric := (c->>'short_days')::numeric; v_over numeric := (c->>'over_days')::numeric;
  v_target numeric := (c->>'target_days')::numeric; v_keep numeric := (c->>'keep_days')::numeric;
  v_min_sold numeric := (c->>'min_sold')::numeric; v_min_move int := (c->>'min_move')::int;
  r record; s record; d record; v_spare jsonb; v_need int; v_give int; v_left int;
begin
  for r in
    with p as (
      select * from inventory.sb_positions(p_tenant) q
    ), f as (
      select p.*,
        (p.sold >= v_min_sold and p.daily > 0 and (p.qty + p.incoming) / p.daily < v_short) as is_short,
        (p.qty - p.promised > 0 and (p.sold = 0 or p.cover > v_over)) as is_donor
      from p
    )
    select f.item_id,
      jsonb_agg(jsonb_build_object('loc', f.location_id, 'qty', f.qty, 'daily', f.daily, 'cover', f.cover, 'incoming', f.incoming,
        'promised', f.promised, 'short', f.is_short, 'donor', f.is_donor)) as locs
    from f group by f.item_id
    having bool_or(f.is_short) and bool_or(f.is_donor)
  loop
    select coalesce(jsonb_object_agg(x.loc, x.spare), '{}') into v_spare
      from (select o.loc, greatest(o.qty - o.promised - ceil(o.daily * v_keep)::int, 0) spare
              from jsonb_to_recordset(r.locs) o(loc uuid, qty int, daily numeric, promised int, donor boolean) where o.donor) x;

    for s in
      select o.loc, o.qty, o.daily, o.incoming, o.cover
        from jsonb_to_recordset(r.locs) o(loc uuid, qty int, daily numeric, incoming int, cover numeric, short boolean)
       where o.short order by (o.qty + o.incoming) / o.daily, o.loc
    loop
      v_need := ceil(s.daily * v_target)::int - s.qty - s.incoming;
      for d in
        select o.loc, o.cover, o.daily from jsonb_to_recordset(r.locs) o(loc uuid, qty int, daily numeric, cover numeric, donor boolean)
         where o.donor and o.loc <> s.loc order by coalesce(o.cover, 1e9) desc, o.loc
      loop
        exit when v_need < v_min_move;
        v_left := coalesce((v_spare->>(d.loc::text))::int, 0);
        v_give := least(v_need, v_left);
        continue when v_give < v_min_move;
        v_spare := jsonb_set(v_spare, array[d.loc::text], to_jsonb(v_left - v_give));
        v_need := v_need - v_give;
        item_id := r.item_id; from_location := d.loc; to_location := s.loc; qty := v_give;
        to_cover := round((s.qty + s.incoming) / s.daily, 1); from_cover := d.cover; from_idle := d.daily = 0;
        return next;
      end loop;
    end loop;
  end loop;
end $$;

-- The whole answer for one company. No role check: callers are stock_balance (checks) and the daily job.
create or replace function inventory.sb_build(p_tenant uuid, p_plan boolean default true)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_moves jsonb; v_transfers jsonb; v_buy jsonb := '[]'; v_places int; rec record; pl jsonb; v_moved int; v_cut int;
begin
  select count(*) into v_places from inventory.locations l where l.tenant_id = p_tenant and l.kind <> 'transit' and l.active;
  if v_places < 2 then
    return jsonb_build_object('places', v_places, 'transfers', '[]'::jsonb, 'transfer_count', 0, 'units', 0, 'value', 0,
      'purchase', '[]'::jsonb, 'order_saved', 0, 'sentence', 'Stock balancing needs two or more places.', 'config', inventory.sb_cfg());
  end if;

  select coalesce(jsonb_agg(to_jsonb(m)), '[]') into v_moves from inventory.sb_moves(p_tenant) m;

  select coalesce(jsonb_agg(jsonb_build_object(
      'from_location', g.from_location, 'from_name', fl.name, 'to_location', g.to_location, 'to_name', tl.name,
      'units', g.units, 'value', g.value, 'lines', g.lines) order by g.value desc), '[]') into v_transfers
    from (select m.from_location, m.to_location, sum(m.qty) units, round(sum(m.qty * coalesce(i.avg_cost, 0)), 2) value,
                 jsonb_agg(jsonb_build_object('item_id', m.item_id, 'sku', i.sku, 'name', i.name, 'unit', i.unit, 'quantity', m.qty,
                   'unit_cost', coalesce(i.avg_cost, 0), 'short_cover_days', m.to_cover, 'giver_cover_days', m.from_cover,
                   'giver_idle', m.from_idle) order by i.name) lines
            from jsonb_to_recordset(v_moves) m(item_id uuid, from_location uuid, to_location uuid, qty int, to_cover numeric, from_cover numeric, from_idle boolean)
            join inventory.items i on i.id = m.item_id
           group by m.from_location, m.to_location) g
    join inventory.locations fl on fl.id = g.from_location
    join inventory.locations tl on tl.id = g.to_location;

  -- Purchases come second: the reorder planner's company-wide order, less what moving covers
  if p_plan then
    for rec in
      select m.item_id, sum(m.qty)::int moved from jsonb_to_recordset(v_moves) m(item_id uuid, qty int)
       group by m.item_id order by sum(m.qty * coalesce((select i.avg_cost from inventory.items i where i.id = m.item_id), 0)) desc limit 100
    loop
      begin
        pl := procure.item_plan(p_tenant, rec.item_id);
      exception when others then pl := null;
      end;
      continue when pl is null or coalesce((pl->>'suggested')::int, 0) <= 0;
      v_cut := least((pl->>'suggested')::int, rec.moved);
      v_buy := v_buy || jsonb_build_object('item_id', rec.item_id, 'name', pl->>'name', 'sku', pl->>'sku', 'unit', pl->>'unit',
        'order_suggested', (pl->>'suggested')::int, 'moved', rec.moved, 'order_after_moving', (pl->>'suggested')::int - v_cut,
        'unit_cost', (pl->>'unit_cost')::numeric, 'saved', round(v_cut * (pl->>'unit_cost')::numeric, 2));
    end loop;
  end if;

  return jsonb_build_object(
    'places', v_places, 'transfers', v_transfers, 'transfer_count', jsonb_array_length(v_transfers),
    'units', coalesce((select sum((t->>'units')::int) from jsonb_array_elements(v_transfers) t), 0),
    'value', coalesce((select sum((t->>'value')::numeric) from jsonb_array_elements(v_transfers) t), 0),
    'purchase', v_buy,
    'order_saved', coalesce((select sum((b->>'saved')::numeric) from jsonb_array_elements(v_buy) b), 0),
    'sentence', case when jsonb_array_length(v_transfers) = 0 then 'Stock is balanced between your places.'
      else format('%s move%s would put %s units where they sell, before ordering more.', jsonb_array_length(v_transfers),
        case when jsonb_array_length(v_transfers) = 1 then '' else 's' end,
        (select sum((t->>'units')::int) from jsonb_array_elements(v_transfers) t)) end,
    'config', inventory.sb_cfg());
end $$;

-- What the card calls
create or replace function inventory.stock_balance(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return inventory.sb_build(p_tenant, true);
end $$;

-- Weekly tell for owners and admins when there is something to move (one tell per company per week)
create or replace function inventory.stock_balance_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role in ('owner', 'admin')
       and (select count(*) from inventory.locations l where l.tenant_id = m.tenant_id and l.kind <> 'transit' and l.active) >= 2
       and exists (select 1 from inventory.movements v where v.tenant_id = m.tenant_id and v.created_at >= now() - interval '60 days' and v.change < 0)
  loop
    begin
      g := inventory.sb_build(t.tenant_id, false);
      if (g->>'transfer_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Move stock before you buy more', g->>'sentence',
               '/dashboard/inventory#stock-balance', 'stock-balance:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function inventory.sb_cfg(), inventory.sb_positions(uuid), inventory.sb_moves(uuid),
  inventory.sb_build(uuid, boolean), inventory.stock_balance_notify_all() from public, anon, authenticated;
revoke all on function inventory.stock_balance(uuid) from public, anon;
grant execute on function inventory.stock_balance(uuid) to authenticated;

select cron.schedule('stock-balance-daily', '4 8 * * *', 'select inventory.stock_balance_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'stock-balance-daily');
