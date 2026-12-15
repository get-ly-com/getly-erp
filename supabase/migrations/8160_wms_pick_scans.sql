-- 8160 Phone picking with scan checks (WMS mobile picking + RF scan workflow).
--
-- The phone picking screen (/dashboard/inventory/pick-mobile) walks a picker through one pick list, line by line in
-- bin order. Every scan is checked here against the line the picker is on: is it the right item (SKU or barcode)?
-- Would it take the line over the quantity? Is the code known at all? Each check is written to a scan log so the
-- warehouse dashboard (8161) can show pick accuracy and scans per picker.
--
-- Reused, not rebuilt: procure.pick_lists / procure.pick_lines (069) hold the list; procure.save_picks (069) still
-- records what was picked. This migration only checks scans and keeps the log. Rules only, no AI.

create table if not exists procure.wms_scans (
  id            uuid primary key default gen_random_uuid(),
  tenant_id     uuid not null references public.tenants(id) on delete cascade,
  pick_list_id  uuid not null references procure.pick_lists(id) on delete cascade,
  line_id       uuid references procure.pick_lines(id) on delete set null,
  code          text not null check (length(code) between 1 and 120),
  outcome       text not null check (outcome in ('match', 'wrong_item', 'over_quantity', 'unknown_code')),
  scanned_by    uuid references auth.users(id) on delete set null,
  scanned_at    timestamptz not null default now()
);
create index if not exists ix_wms_scans_tenant_time on procure.wms_scans (tenant_id, scanned_at desc);
create index if not exists ix_wms_scans_list on procure.wms_scans (pick_list_id);

alter table procure.wms_scans enable row level security;
revoke all on procure.wms_scans from public, anon, authenticated;
grant select on procure.wms_scans to authenticated;
drop policy if exists wms_scans_member_read on procure.wms_scans;
create policy wms_scans_member_read on procure.wms_scans for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = wms_scans.tenant_id and m.user_id = auth.uid()));

-- Check one scan against the line the picker is on (p_line), log it, and say why.
-- p_count_so_far is how many the phone has already counted for that line (not yet saved).
create or replace function procure.wms8160_check_scan(p_tenant uuid, p_list uuid, p_line uuid, p_code text, p_count_so_far int default 0)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_code text := left(btrim(coalesce(p_code, '')), 120);
  v_list procure.pick_lists;
  v_line record;
  v_hit record;
  v_outcome text;
  v_why text;
begin
  perform accounting.require_member(p_tenant);
  if v_code = '' then raise exception 'Scan or type a code'; end if;
  select * into v_list from procure.pick_lists where id = p_list and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  if v_list.status not in ('open', 'picked') then raise exception 'This list is already %', v_list.status; end if;

  select ln.id, ln.quantity, ln.picked, ln.item_id, i.sku, i.barcode, i.name into v_line
    from procure.pick_lines ln join inventory.items i on i.id = ln.item_id
   where ln.id = p_line and ln.pick_list_id = v_list.id;
  if v_line.id is null then raise exception 'That line is not on this list'; end if;

  if lower(v_code) = lower(coalesce(v_line.sku, '')) or lower(v_code) = lower(coalesce(v_line.barcode, '')) then
    if greatest(coalesce(p_count_so_far, 0), 0) + 1 > v_line.quantity then
      v_outcome := 'over_quantity';
      v_why := 'Right item, but this line only needs ' || v_line.quantity || '. Put the extra one back.';
    else
      v_outcome := 'match';
      v_why := 'Right item: ' || v_line.name || '.';
    end if;
  else
    select i.name, exists (select 1 from procure.pick_lines o where o.pick_list_id = v_list.id and o.item_id = i.id) on_list
      into v_hit
      from inventory.items i
     where i.tenant_id = p_tenant and (lower(i.sku) = lower(v_code) or lower(coalesce(i.barcode, '')) = lower(v_code))
     limit 1;
    if v_hit.name is null then
      v_outcome := 'unknown_code';
      v_why := 'No item has the code ' || v_code || '. Check the label or type the SKU.';
    else
      v_outcome := 'wrong_item';
      v_why := 'That is ' || v_hit.name || ', not ' || v_line.name || '.'
               || case when v_hit.on_list then ' It is on this list further down.' else ' It is not on this list.' end;
    end if;
  end if;

  insert into procure.wms_scans (tenant_id, pick_list_id, line_id, code, outcome, scanned_by)
  values (p_tenant, v_list.id, v_line.id, v_code, v_outcome, auth.uid());

  return jsonb_build_object('outcome', v_outcome, 'ok', v_outcome = 'match', 'why', v_why, 'line_id', v_line.id);
end $$;

revoke all on function procure.wms8160_check_scan(uuid, uuid, uuid, text, int) from public, anon;
grant execute on function procure.wms8160_check_scan(uuid, uuid, uuid, text, int) to authenticated;
