-- 7040 Stock transfer gaps.
--
-- What already exists, and what this adds:
--   * The Transfers screen (inventory.transfer_overview) flags a transfer as late only when it has an expected date that has
--     passed. A transfer sent with no expected date is never late, a part-received transfer that then stalls is not called
--     out, and there is no money on the gaps.
--   * The waste and shrink tracker (5770, build/shrink-tracker) counts stock already written off as lost in transit, after
--     someone closed the transfer. Count variance (6320) only reads stock counts. Negative stock watch (6740) reads
--     movements that took stock below zero. None of them looks at transfers that are still open with stock missing.
-- This looks at transfers still in transit (inventory.transfers, inventory.transfer_lines, inventory.transfer_events) and
-- answers: what was sent from one place and has not arrived at the other, or arrived short, what is it worth at cost, and
-- which routes keep closing short. It does not change the transfer functions or any of the builds above.
--
-- Rules, no AI. Read only, no new tables.
--   outstanding units   quantity - received - returned - lost on a line of a transfer still 'in_transit'
--   sent on             shipped_at, else created_at
--   not received        nothing on the transfer has been received, and the expected date has passed, or there is no
--                       expected date and it was sent more than 7 days ago
--   received short      part of it was received, units are still outstanding, and the last receipt was 2 or more days ago
--                       (or the expected date has passed)
--   value               outstanding units x the item's average cost (avg_cost, else stock_value / quantity)
--   route record        transfers closed in the last 180 days per from -> to: how many, and units sent back or written off
-- Anyone who can read stock (procure.require_read, same as the Transfers screen, which already shows transit value).

-- Open gap lines: one row per transfer line with stock still on the road and a gap by the rules above
create or replace function analytics.tg7040_lines(p_tenant uuid, p_today date)
returns table (transfer_id uuid, number int, from_name text, to_name text, sent_on date, expected_on date, last_received date,
               kind text, days_out int, item_name text, sku text, sent int, received int, outstanding int, value numeric)
language sql stable security definer set search_path to '' as $$
  with t as (
    select t.id, t.number, t.expected_on, coalesce(t.shipped_at, t.created_at::timestamptz)::date sent_on,
           f.name from_name, d.name to_name,
           (select max(e.created_at)::date from inventory.transfer_events e where e.transfer_id = t.id and e.kind = 'received') last_rec,
           exists (select 1 from inventory.transfer_lines x where x.transfer_id = t.id and x.received > 0) any_rec
      from inventory.transfers t
      join inventory.locations f on f.id = t.from_location
      join inventory.locations d on d.id = t.to_location
     where t.tenant_id = p_tenant and t.status = 'in_transit'
  ), k as (
    select t.*, case
        when not t.any_rec and ((t.expected_on is not null and t.expected_on < p_today)
                                or (t.expected_on is null and p_today - t.sent_on > 7)) then 'not_received'
        when t.any_rec and (coalesce(t.last_rec, t.sent_on) <= p_today - 2
                            or (t.expected_on is not null and t.expected_on < p_today)) then 'short'
      end kind
      from t
  )
  select k.id, k.number, k.from_name, k.to_name, k.sent_on, k.expected_on, k.last_rec, k.kind, p_today - k.sent_on,
         i.name, i.sku, x.quantity, x.received, x.quantity - x.received - x.returned - x.lost,
         round((x.quantity - x.received - x.returned - x.lost) * coalesce(nullif(i.avg_cost, 0),
               case when i.quantity > 0 then i.stock_value / i.quantity end, 0), 2)
    from k
    join inventory.transfer_lines x on x.transfer_id = k.id and x.tenant_id = p_tenant
    join inventory.items i on i.id = x.item_id
   where k.kind is not null and x.quantity - x.received - x.returned - x.lost > 0
$$;

-- The whole answer for one company. No role check: callers are transfer_gaps (checks) and the daily job.
create or replace function analytics.tg7040_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_transfers jsonb; v_routes jsonb; v_tot jsonb; v_cur text;
begin
  select coalesce(jsonb_agg(r order by r.value desc, r.days_out desc), '[]'::jsonb) into v_transfers from (
    select l.transfer_id id, l.number, l.from_name, l.to_name, l.sent_on, l.expected_on, l.last_received, l.kind,
           max(l.days_out) days_out, sum(l.outstanding)::int units, round(sum(l.value), 2) value,
           jsonb_agg(jsonb_build_object('name', l.item_name, 'sku', l.sku, 'sent', l.sent, 'received', l.received,
                                        'outstanding', l.outstanding, 'value', l.value) order by l.value desc) items
      from analytics.tg7040_lines(p_tenant, p_today) l
     group by 1, 2, 3, 4, 5, 6, 7, 8
     order by value desc limit 50) r;

  select jsonb_build_object(
      'transfers', count(distinct l.transfer_id),
      'not_received', count(distinct l.transfer_id) filter (where l.kind = 'not_received'),
      'short', count(distinct l.transfer_id) filter (where l.kind = 'short'),
      'units', coalesce(sum(l.outstanding), 0), 'value', coalesce(round(sum(l.value), 2), 0))
    into v_tot from analytics.tg7040_lines(p_tenant, p_today) l;

  -- Route record: transfers closed in the last 180 days, and how many of them came up short
  select coalesce(jsonb_agg(r order by r.short_units desc, r.closed desc), '[]'::jsonb) into v_routes from (
    select f.name from_name, d.name to_name, count(*)::int closed,
           count(*) filter (where s.ret + s.lost > 0)::int closed_short,
           sum(s.ret)::int returned_units, sum(s.lost)::int lost_units, sum(s.ret + s.lost)::int short_units, sum(s.qty)::int sent_units
      from inventory.transfers t
      join inventory.locations f on f.id = t.from_location
      join inventory.locations d on d.id = t.to_location
      join lateral (select sum(x.quantity) qty, sum(x.returned) ret, sum(x.lost) lost
                      from inventory.transfer_lines x where x.transfer_id = t.id) s on s.qty is not null
     where t.tenant_id = p_tenant and t.status in ('done', 'cancelled') and t.shipped_at is not null
       and coalesce(t.updated_at, t.received_at, t.shipped_at)::date > p_today - 180
     group by f.name, d.name
    having sum(s.ret + s.lost) > 0
     order by short_units desc limit 10) r;

  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  return jsonb_build_object('currency', v_cur, 'today', p_today, 'totals', v_tot, 'transfers', v_transfers, 'routes', v_routes,
    'sentence', case when (v_tot->>'transfers')::int = 0 then 'Every transfer on the road is within its time.'
      else format('%s %s sent and not fully received: %s units worth %s at cost.',
        v_tot->>'transfers', case when (v_tot->>'transfers')::int = 1 then 'transfer was' else 'transfers were' end,
        v_tot->>'units', to_char((v_tot->>'value')::numeric, 'FM999,999,999,990.00')) end);
end $$;

-- What the card calls
create or replace function analytics.transfer_gaps(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return analytics.tg7040_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once per transfer when it becomes a gap (not received, or received short)
create or replace function analytics.tg7040_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g record; n int := 0;
begin
  for t in
    select distinct x.tenant_id from inventory.transfers x where x.status = 'in_transit'
  loop
    begin
      for g in
        select l.transfer_id, l.number, l.from_name, l.to_name, l.kind, sum(l.outstanding)::int units, round(sum(l.value), 2) value
          from analytics.tg7040_lines(t.tenant_id, current_date) l
         group by 1, 2, 3, 4, 5
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case g.kind when 'short' then format('Transfer %s arrived short', g.number)
                           else format('Transfer %s has not arrived', g.number) end,
               format('%s units (%s at cost) sent from %s to %s are still not received.', g.units,
                      to_char(g.value, 'FM999,999,999,990.00'), g.from_name, g.to_name),
               '/dashboard/inventory/transfers?id=' || g.transfer_id, 'transfergap:' || g.transfer_id || ':' || g.kind, 'insights'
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

revoke all on function analytics.tg7040_lines(uuid, date), analytics.tg7040_build(uuid, date),
  analytics.tg7040_notify_all() from public, anon, authenticated;
revoke all on function analytics.transfer_gaps(uuid) from public, anon;
grant execute on function analytics.transfer_gaps(uuid) to authenticated;

select cron.schedule('transfer-gaps-daily', '42 13 * * *', 'select analytics.tg7040_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'transfer-gaps-daily');
