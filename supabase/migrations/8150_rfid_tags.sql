-- 8150 RFID tag registry (competitor gap: Inventory Management, RFID integration).
--
-- Each RFID tag (its EPC code, the long number a reader sees) is linked to a stock item, and optionally a serial number and
-- the warehouse it lives in. A reader export (a list of EPC codes read at one place) can be pasted in: known tags get their
-- "last seen" updated, unknown codes are listed back so they can be registered. Tags not seen for 30 days are flagged.
-- No reader hardware is called from the database; this is the registry and the read log only. Rules, no AI.
--
-- Access: anyone in the company can look; owners, admins and managers can register, change or log reads.

create table if not exists inventory.rfid_tags (
  id             uuid primary key default gen_random_uuid(),
  tenant_id      uuid not null references public.tenants(id) on delete cascade,
  epc            text not null check (epc ~ '^[0-9A-F]{8,64}$'),
  item_id        uuid not null references inventory.items(id) on delete cascade,
  location_id    uuid references inventory.locations(id) on delete set null,
  serial         text check (serial is null or length(serial) <= 120),
  status         text not null default 'active' check (status in ('active', 'lost', 'retired')),
  last_seen_at   timestamptz,
  last_seen_where uuid references inventory.locations(id) on delete set null,
  created_by     uuid references auth.users(id) on delete set null,
  created_at     timestamptz not null default now(),
  unique (tenant_id, epc)
);
create index if not exists ix_rfid_tags_item on inventory.rfid_tags (tenant_id, item_id);
alter table inventory.rfid_tags enable row level security;
revoke all on inventory.rfid_tags from public, anon, authenticated;
drop policy if exists rfid_tags_read on inventory.rfid_tags;
create policy rfid_tags_read on inventory.rfid_tags for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = rfid_tags.tenant_id and m.user_id = (select auth.uid())));
grant select on inventory.rfid_tags to authenticated;

create or replace function inventory.rf8150_role(p_tenant uuid, p_write boolean)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())
                 and (not p_write or m.role in ('owner', 'admin', 'manager'))) then
    raise exception '%', case when p_write then 'Only owners, admins and managers can change RFID tags'
                              else 'You are not a member of this company' end using errcode = '42501';
  end if;
end $$;

create or replace function inventory.rfid_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform inventory.rf8150_role(p_tenant, false);
  return jsonb_build_object(
    'tags', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'epc', t.epc, 'item_id', t.item_id, 'item', i.name, 'sku', i.sku, 'serial', t.serial,
        'location_id', t.location_id, 'location', l.name, 'status', t.status, 'last_seen_at', t.last_seen_at,
        'last_seen_where', ls.name,
        'stale', t.status = 'active' and (t.last_seen_at is null or t.last_seen_at < now() - interval '30 days'),
        'why', case when t.status <> 'active' then format('Marked %s.', t.status)
                    when t.last_seen_at is null then 'Registered but no reader has seen it yet.'
                    when t.last_seen_at < now() - interval '30 days' then format('Not seen by a reader for %s days. Check it is still on the shelf.', (current_date - t.last_seen_at::date))
                    else 'Seen recently.' end
      ) order by t.status, i.name, t.epc)
      from inventory.rfid_tags t join inventory.items i on i.id = t.item_id
      left join inventory.locations l on l.id = t.location_id left join inventory.locations ls on ls.id = t.last_seen_where
      where t.tenant_id = p_tenant), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku) order by i.name)
      from inventory.items i where i.tenant_id = p_tenant), '[]'::jsonb),
    'locations', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name) order by l.name)
      from inventory.locations l where l.tenant_id = p_tenant), '[]'::jsonb));
end $$;

create or replace function inventory.rfid_save_tag(p_tenant uuid, p_id uuid, p_epc text, p_item uuid, p_location uuid default null,
                                                   p_serial text default null, p_status text default 'active')
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_epc text := upper(regexp_replace(coalesce(p_epc, ''), '[^0-9A-Fa-f]', '', 'g')); v_id uuid;
begin
  perform inventory.rf8150_role(p_tenant, true);
  if length(v_epc) < 8 then raise exception 'The tag code must be at least 8 letters or digits (0-9, A-F)' using errcode = '22023'; end if;
  if not exists (select 1 from inventory.items i where i.id = p_item and i.tenant_id = p_tenant) then
    raise exception 'Item not found' using errcode = '22023'; end if;
  if p_location is not null and not exists (select 1 from inventory.locations l where l.id = p_location and l.tenant_id = p_tenant) then
    raise exception 'Warehouse not found' using errcode = '22023'; end if;
  if p_id is null then
    insert into inventory.rfid_tags (tenant_id, epc, item_id, location_id, serial, status, created_by)
    values (p_tenant, v_epc, p_item, p_location, nullif(trim(p_serial), ''), coalesce(p_status, 'active'), (select auth.uid()))
    returning id into v_id;
  else
    update inventory.rfid_tags set epc = v_epc, item_id = p_item, location_id = p_location,
           serial = nullif(trim(p_serial), ''), status = coalesce(p_status, 'active')
    where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Tag not found' using errcode = '22023'; end if;
  end if;
  return v_id;
exception when unique_violation then
  raise exception 'That tag code is already registered' using errcode = '23505';
end $$;

-- Paste a reader export: codes separated by new lines, commas or spaces, read at one place
create or replace function inventory.rfid_record_reads(p_tenant uuid, p_codes text, p_location uuid default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_codes text[]; v_seen int; v_moved int;
begin
  perform inventory.rf8150_role(p_tenant, true);
  if p_location is not null and not exists (select 1 from inventory.locations l where l.id = p_location and l.tenant_id = p_tenant) then
    raise exception 'Warehouse not found' using errcode = '22023'; end if;
  select array_agg(distinct c) into v_codes
  from (select upper(regexp_replace(x, '[^0-9A-Fa-f]', '', 'g')) c from regexp_split_to_table(coalesce(p_codes, ''), '[\s,;]+') x) s
  where length(c) >= 8;
  if v_codes is null then raise exception 'No tag codes found in what was pasted' using errcode = '22023'; end if;
  if array_length(v_codes, 1) > 5000 then raise exception 'Paste at most 5,000 codes at a time' using errcode = '22023'; end if;
  select count(*) filter (where p_location is not null and t.location_id is distinct from p_location) into v_moved
  from inventory.rfid_tags t where t.tenant_id = p_tenant and t.epc = any(v_codes) and t.location_id is not null;
  update inventory.rfid_tags t set last_seen_at = now(), last_seen_where = coalesce(p_location, t.last_seen_where),
         status = case when t.status = 'lost' then 'active' else t.status end
  where t.tenant_id = p_tenant and t.epc = any(v_codes);
  get diagnostics v_seen = row_count;
  return jsonb_build_object('read', array_length(v_codes, 1), 'known', v_seen, 'elsewhere', coalesce(v_moved, 0),
    'unknown', coalesce((select jsonb_agg(c order by c) from unnest(v_codes) c
                         where not exists (select 1 from inventory.rfid_tags t where t.tenant_id = p_tenant and t.epc = c)), '[]'::jsonb));
end $$;

revoke all on function inventory.rf8150_role(uuid, boolean) from public, anon, authenticated;
revoke all on function inventory.rfid_overview(uuid), inventory.rfid_save_tag(uuid, uuid, text, uuid, uuid, text, text),
  inventory.rfid_record_reads(uuid, text, uuid) from public, anon;
grant execute on function inventory.rfid_overview(uuid), inventory.rfid_save_tag(uuid, uuid, text, uuid, uuid, text, text),
  inventory.rfid_record_reads(uuid, text, uuid) to authenticated;
