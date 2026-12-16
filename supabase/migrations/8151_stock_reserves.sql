-- 8151 Stock reserves (competitor gap: Inventory Management, inventory reserve management).
--
-- Put stock aside by hand: for a customer, a project, a safety buffer or quality hold, with a quantity and an optional
-- end date. The item's free stock is on hand minus every active reserve. Sales orders are not touched; the existing Stale
-- reservations report (7140) covers stock held by unshipped orders. Rules, no AI:
--   free          on hand - sum of active reserves (never shown below zero, the shortfall is shown instead)
--   over reserved active reserves are more than on hand: some reserves cannot all be honoured
--   expired       an active reserve whose end date has passed: release it or extend it
-- Access: anyone in the company can look; owners, admins and managers can add, change or release reserves.

create table if not exists inventory.stock_reserves (
  id            uuid primary key default gen_random_uuid(),
  tenant_id     uuid not null references public.tenants(id) on delete cascade,
  item_id       uuid not null references inventory.items(id) on delete cascade,
  qty           numeric not null check (qty > 0),
  reason        text not null check (reason in ('customer', 'project', 'safety', 'quality_hold', 'other')),
  reserved_for  text check (reserved_for is null or length(reserved_for) <= 200),
  until_date    date,
  status        text not null default 'active' check (status in ('active', 'released')),
  created_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  released_at   timestamptz
);
create index if not exists ix_stock_reserves_item on inventory.stock_reserves (tenant_id, item_id) where status = 'active';
alter table inventory.stock_reserves enable row level security;
revoke all on inventory.stock_reserves from public, anon, authenticated;
drop policy if exists stock_reserves_read on inventory.stock_reserves;
create policy stock_reserves_read on inventory.stock_reserves for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = stock_reserves.tenant_id and m.user_id = (select auth.uid())));
grant select on inventory.stock_reserves to authenticated;

create or replace function inventory.sr8151_role(p_tenant uuid, p_write boolean)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())
                 and (not p_write or m.role in ('owner', 'admin', 'manager'))) then
    raise exception '%', case when p_write then 'Only owners, admins and managers can change stock reserves'
                              else 'You are not a member of this company' end using errcode = '42501';
  end if;
end $$;

create or replace function inventory.reserves_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform inventory.sr8151_role(p_tenant, false);
  return jsonb_build_object(
    'reserves', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.id, 'item_id', r.item_id, 'item', i.name, 'sku', i.sku, 'qty', r.qty, 'reason', r.reason,
        'reserved_for', r.reserved_for, 'until_date', r.until_date, 'created_at', r.created_at,
        'value', round(r.qty * coalesce(i.avg_cost, 0), 2),
        'expired', r.until_date is not null and r.until_date < current_date
      ) order by (r.until_date is not null and r.until_date < current_date) desc, r.until_date nulls last, i.name)
      from inventory.stock_reserves r join inventory.items i on i.id = r.item_id
      where r.tenant_id = p_tenant and r.status = 'active'), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'id', x.id, 'name', x.name, 'sku', x.sku, 'on_hand', x.on_hand, 'reserved', x.reserved,
        'free', greatest(x.on_hand - x.reserved, 0), 'short', greatest(x.reserved - x.on_hand, 0),
        'why', case when x.reserved = 0 then 'Nothing reserved: all stock is free to sell.'
                    when x.reserved > x.on_hand then format('Reserves add up to %s but only %s are on hand, so %s reserved units cannot be honoured.', x.reserved, x.on_hand, x.reserved - x.on_hand)
                    else format('%s on hand minus %s reserved leaves %s free to sell.', x.on_hand, x.reserved, x.on_hand - x.reserved) end
      ) order by (x.reserved > x.on_hand) desc, x.reserved desc, x.name)
      from (select i.id, i.name, i.sku, coalesce(i.quantity, 0) on_hand,
                   coalesce((select sum(r.qty) from inventory.stock_reserves r
                             where r.item_id = i.id and r.tenant_id = p_tenant and r.status = 'active'), 0) reserved
            from inventory.items i where i.tenant_id = p_tenant) x), '[]'::jsonb));
end $$;

create or replace function inventory.reserve_save(p_tenant uuid, p_id uuid, p_item uuid, p_qty numeric, p_reason text,
                                                  p_reserved_for text default null, p_until date default null)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform inventory.sr8151_role(p_tenant, true);
  if coalesce(p_qty, 0) <= 0 then raise exception 'Enter a quantity above zero' using errcode = '22023'; end if;
  if p_reason not in ('customer', 'project', 'safety', 'quality_hold', 'other') then
    raise exception 'Pick a reason' using errcode = '22023'; end if;
  if not exists (select 1 from inventory.items i where i.id = p_item and i.tenant_id = p_tenant) then
    raise exception 'Item not found' using errcode = '22023'; end if;
  if p_id is null then
    insert into inventory.stock_reserves (tenant_id, item_id, qty, reason, reserved_for, until_date, created_by)
    values (p_tenant, p_item, p_qty, p_reason, nullif(trim(p_reserved_for), ''), p_until, (select auth.uid()))
    returning id into v_id;
  else
    update inventory.stock_reserves set item_id = p_item, qty = p_qty, reason = p_reason,
           reserved_for = nullif(trim(p_reserved_for), ''), until_date = p_until
    where id = p_id and tenant_id = p_tenant and status = 'active' returning id into v_id;
    if v_id is null then raise exception 'Reserve not found or already released' using errcode = '22023'; end if;
  end if;
  return v_id;
end $$;

create or replace function inventory.reserve_release(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform inventory.sr8151_role(p_tenant, true);
  update inventory.stock_reserves set status = 'released', released_at = now()
  where id = p_id and tenant_id = p_tenant and status = 'active';
  if not found then raise exception 'Reserve not found or already released' using errcode = '22023'; end if;
end $$;

revoke all on function inventory.sr8151_role(uuid, boolean) from public, anon, authenticated;
revoke all on function inventory.reserves_overview(uuid), inventory.reserve_save(uuid, uuid, uuid, numeric, text, text, date),
  inventory.reserve_release(uuid, uuid) from public, anon;
grant execute on function inventory.reserves_overview(uuid), inventory.reserve_save(uuid, uuid, uuid, numeric, text, text, date),
  inventory.reserve_release(uuid, uuid) to authenticated;
