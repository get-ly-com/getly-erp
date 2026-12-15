-- 8062 Target costing.
--
-- Competitor gap (register section 7): target costing. Work back from the price the market will pay:
--   allowed cost  = target price x (1 - wanted margin percent / 100)
--   current cost  = the parts listed on the target (materials, labour, packaging ...) when there are any, otherwise the
--                   linked stock item's average cost (inventory.items.avg_cost)
--   gap           = current cost - allowed cost
--   status        meets (gap <= 0), close (gap within 5 percent of the allowed cost), over (more than that), no cost yet.
-- When over, the Why? line names the biggest part and how much each part would have to drop (same percent across all
-- parts) to hit the target. Rules only, no AI.
--
-- New table accounting.target_costs (tenant-scoped, RLS on, no direct access; everything through the functions below).
-- Reading: owners, admins and accountants (analytics.ceo_role). Saving and deleting: accounting.require_manager.
-- Undo: supabase/rollback/8062_target_costing_down.sql

create table if not exists accounting.target_costs (
  id                 uuid primary key default gen_random_uuid(),
  tenant_id          uuid not null references public.tenants(id) on delete cascade,
  item_id            uuid references inventory.items(id) on delete set null,
  name               text not null check (length(trim(name)) between 1 and 200),
  target_price       numeric(18,2) not null check (target_price > 0),
  target_margin_pct  numeric(5,2) not null check (target_margin_pct >= 0 and target_margin_pct < 100),
  components         jsonb not null default '[]'::jsonb check (jsonb_typeof(components) = 'array' and jsonb_array_length(components) <= 50),
  note               text check (note is null or length(note) <= 1000),
  created_by         uuid references auth.users(id) on delete set null,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index if not exists ix_target_costs_tenant on accounting.target_costs (tenant_id);
create index if not exists ix_target_costs_item on accounting.target_costs (item_id);
alter table accounting.target_costs enable row level security;
revoke all on accounting.target_costs from public, anon, authenticated;

create or replace function accounting.target_costing(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_items jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku,
           'avg_cost', round(coalesce(i.avg_cost, 0), 2), 'price', round(coalesce(i.price, 0), 2)) order by i.name), '[]'::jsonb)
    into v_items
    from (select * from inventory.items where tenant_id = p_tenant order by name limit 1000) i;

  with t as (
    select tc.*, i.name item_name, i.sku, i.avg_cost, i.price item_price,
           round(tc.target_price * (1 - tc.target_margin_pct / 100), 2) allowed,
           (select coalesce(sum((c->>'amount')::numeric), 0) from jsonb_array_elements(tc.components) c) parts,
           (select c->>'name' from jsonb_array_elements(tc.components) c order by (c->>'amount')::numeric desc limit 1) big_name,
           (select (c->>'amount')::numeric from jsonb_array_elements(tc.components) c order by (c->>'amount')::numeric desc limit 1) big_amt
      from accounting.target_costs tc
      left join inventory.items i on i.id = tc.item_id and i.tenant_id = p_tenant
     where tc.tenant_id = p_tenant
  ), c as (
    select t.*,
           case when jsonb_array_length(t.components) > 0 then t.parts when coalesce(t.avg_cost, 0) > 0 then t.avg_cost end cur,
           case when jsonb_array_length(t.components) > 0 then 'parts' when coalesce(t.avg_cost, 0) > 0 then 'stock average cost' end src
      from t
  ), s as (
    select c.*, c.cur - c.allowed gap,
           case when c.cur is null then 'no cost yet'
                when c.cur <= c.allowed then 'meets'
                when c.cur - c.allowed <= 0.05 * c.allowed then 'close'
                else 'over' end status
      from c
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', s.id, 'name', s.name, 'item_id', s.item_id, 'item_name', s.item_name, 'sku', s.sku,
      'target_price', s.target_price, 'target_margin_pct', s.target_margin_pct, 'components', s.components, 'note', s.note,
      'allowed_cost', s.allowed, 'current_cost', round(s.cur, 2), 'cost_source', s.src, 'gap', round(s.gap, 2),
      'current_margin_pct', case when s.cur is not null then round(100 * (s.target_price - s.cur) / s.target_price, 1) end,
      'status', s.status, 'updated_at', s.updated_at,
      'why', format('At a price of %s and a margin of %s percent, the cost can be at most %s.',
               to_char(s.target_price, 'FM999,999,990.00'), s.target_margin_pct, to_char(s.allowed, 'FM999,999,990.00'))
        || case s.status
             when 'no cost yet' then ' Add the parts of the cost, or link a stock item that has an average cost.'
             when 'meets' then format(' Current cost (%s, from %s) is within it, with %s to spare.', to_char(s.cur, 'FM999,999,990.00'), s.src, to_char(-s.gap, 'FM999,999,990.00'))
             else format(' Current cost (%s, from %s) is %s too high.', to_char(s.cur, 'FM999,999,990.00'), s.src, to_char(s.gap, 'FM999,999,990.00'))
               || case when s.src = 'parts' and s.big_name is not null and s.cur > 0 then
                    format(' Biggest part: %s (%s). Every part would need to cost %s percent less to hit the target.',
                      s.big_name, to_char(s.big_amt, 'FM999,999,990.00'), round(100 * s.gap / s.cur, 1))
                  else '' end end)
      order by case s.status when 'over' then 0 when 'close' then 1 when 'no cost yet' then 2 else 3 end, s.gap desc nulls last, s.name), '[]'::jsonb)
    into v_out from s;
  return jsonb_build_object('currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'targets', v_out, 'items', v_items);
end $$;

-- Create (p_id null) or update one target. Components: [{"name": text, "amount": number >= 0}, ...]
create or replace function accounting.target_cost_save(p_tenant uuid, p_id uuid, p_name text, p_item uuid,
  p_target_price numeric, p_target_margin_pct numeric, p_components jsonb, p_note text)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_parts jsonb := coalesce(p_components, '[]'::jsonb); c jsonb;
begin
  perform accounting.require_manager(p_tenant);
  if coalesce(trim(p_name), '') = '' then raise exception 'Give the target a name' using errcode = '22023'; end if;
  if coalesce(p_target_price, 0) <= 0 then raise exception 'The target price must be above zero' using errcode = '22023'; end if;
  if p_target_margin_pct is null or p_target_margin_pct < 0 or p_target_margin_pct >= 100 then
    raise exception 'The margin must be from 0 to just under 100 percent' using errcode = '22023';
  end if;
  if jsonb_typeof(v_parts) <> 'array' or jsonb_array_length(v_parts) > 50 then
    raise exception 'Up to 50 cost parts can be listed' using errcode = '22023';
  end if;
  for c in select value from jsonb_array_elements(v_parts) loop
    if jsonb_typeof(c) <> 'object' or coalesce(trim(c->>'name'), '') = '' or length(c->>'name') > 120
       or jsonb_typeof(c->'amount') <> 'number' or (c->>'amount')::numeric < 0 then
      raise exception 'Each cost part needs a name and an amount of zero or more' using errcode = '22023';
    end if;
  end loop;
  v_parts := (select coalesce(jsonb_agg(jsonb_build_object('name', trim(x->>'name'), 'amount', round((x->>'amount')::numeric, 2))), '[]'::jsonb)
                from jsonb_array_elements(v_parts) x);
  if p_item is not null and not exists (select 1 from inventory.items where id = p_item and tenant_id = p_tenant) then
    raise exception 'Stock item not found' using errcode = 'P0002';
  end if;

  if p_id is null then
    insert into accounting.target_costs (tenant_id, item_id, name, target_price, target_margin_pct, components, note, created_by)
    values (p_tenant, p_item, trim(p_name), p_target_price, p_target_margin_pct, v_parts, nullif(trim(p_note), ''), auth.uid())
    returning id into v_id;
  else
    update accounting.target_costs
       set item_id = p_item, name = trim(p_name), target_price = p_target_price, target_margin_pct = p_target_margin_pct,
           components = v_parts, note = nullif(trim(p_note), ''), updated_at = now()
     where id = p_id and tenant_id = p_tenant
    returning id into v_id;
    if v_id is null then raise exception 'Target not found' using errcode = 'P0002'; end if;
  end if;
  return v_id;
end $$;

create or replace function accounting.target_cost_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  delete from accounting.target_costs where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Target not found' using errcode = 'P0002'; end if;
end $$;

revoke all on function accounting.target_costing(uuid),
  accounting.target_cost_save(uuid, uuid, text, uuid, numeric, numeric, jsonb, text),
  accounting.target_cost_delete(uuid, uuid) from public, anon;
grant execute on function accounting.target_costing(uuid),
  accounting.target_cost_save(uuid, uuid, text, uuid, numeric, numeric, jsonb, text),
  accounting.target_cost_delete(uuid, uuid) to authenticated;
