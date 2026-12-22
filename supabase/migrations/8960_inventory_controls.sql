-- 8960 Inventory controls: approval for stock changes, signatures on approvals, and staff limited to their warehouses.
--
-- One settings row per company (inventory.control_settings), used by 8960 to 8963. Everything is off until switched on.
--
-- Stock changes ("Adjust stock"):
--   off    as before: anyone who can change stock does it at once
--   all    every change waits for an owner or admin
--   over   a change worth the limit or more waits. One person's changes to one item on one day are added together, so
--          a large change can't be split into small ones. An item with no cost always waits: its value isn't known.
--   The rule sits in inventory.adjust_stock and inventory.consume_lot themselves, so calling them directly is stopped too.
--   Calls from inside other functions (returns, farm records, item import) are not manual changes and carry on as before.
--   Every manual change is now kept with who made it, whether or not it needed approval.
-- Stock counts: "approve_counts" lets only owners and admins apply a count.
-- Signatures: "sign_approvals" makes the approver of a stock change or a transfer sign.
-- Staff: a person with rows in inventory.location_staff can only move stock at those places. No rows means everywhere.
--   Owners and admins are never limited. Sales invoices and supplier bills are not held up by it. It limits changes, not viewing.
--
-- Existing functions are changed by small checked edits (pg_temp.patch) so later versions of them are not overwritten.
-- Rollback: supabase/rollback/8960_inventory_controls_down.sql

-- Give up rather than hold up everyone's stock changes behind a long wait; run it again if it does
set local lock_timeout = '5s';

create or replace function pg_temp.patch(p_fn regprocedure, p_find text, p_new text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  if position(p_new in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times: %', p_fn, n, left(p_find, 80); end if;
  execute replace(d, p_find, p_new);
end $$;

create table if not exists inventory.control_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  adjust_approval text not null default 'off' check (adjust_approval in ('off', 'all', 'over')),
  adjust_limit numeric not null default 0 check (adjust_limit >= 0 and adjust_limit < 1e12),
  managers_too boolean not null default false,
  approve_counts boolean not null default false,
  sign_approvals boolean not null default false,
  prefix_delivery text not null default 'DN' check (prefix_delivery ~ '^[A-Z0-9][A-Z0-9/-]{0,11}$'),
  prefix_receipt text not null default 'GR' check (prefix_receipt ~ '^[A-Z0-9][A-Z0-9/-]{0,11}$'),
  prefix_transfer text not null default 'TR' check (prefix_transfer ~ '^[A-Z0-9][A-Z0-9/-]{0,11}$'),
  prefix_adjustment text not null default 'ADJ' check (prefix_adjustment ~ '^[A-Z0-9][A-Z0-9/-]{0,11}$'),
  auto_lots boolean not null default false,
  lot_prefix text not null default 'LOT' check (lot_prefix ~ '^[A-Z0-9][A-Z0-9/-]{0,11}$'),
  auto_serials boolean not null default false,
  serial_prefix text not null default 'SN' check (serial_prefix ~ '^[A-Z0-9][A-Z0-9/-]{0,11}$'),
  delivery_email boolean not null default false,
  delivery_note text check (length(delivery_note) <= 500),
  price_basis text not null default 'markup' check (price_basis in ('markup', 'margin')),
  price_rate numeric not null default 30 check (price_rate >= 0 and price_rate <= 10000),
  price_round text not null default 'none' check (price_round in ('none', '0.05', '1', '0.99')),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  check (price_basis = 'markup' or price_rate < 100)
);

create table if not exists inventory.stock_changes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  number int not null,
  item_id uuid not null references inventory.items(id) on delete cascade,
  location_id uuid references inventory.locations(id) on delete set null,
  lot_id uuid references inventory.lots(id) on delete set null,
  change int not null check (change <> 0),
  unit_cost numeric,
  value numeric not null default 0,
  reason text check (length(reason) <= 200),
  status text not null check (status in ('pending', 'applied', 'approved', 'rejected', 'withdrawn')),
  requested_by uuid,
  created_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text check (length(decision_note) <= 500),
  unique (tenant_id, number)
);
create index if not exists idx_stock_changes_status on inventory.stock_changes (tenant_id, status, created_at desc);
create index if not exists idx_stock_changes_item on inventory.stock_changes (item_id, requested_by, created_at);

create table if not exists inventory.approval_signatures (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('stock_change', 'transfer', 'delivery')),
  record_id uuid not null,
  signed_name text not null check (length(signed_name) between 2 and 120),
  signature text check (length(signature) <= 300000),
  signed_by uuid,
  signed_at timestamptz not null default now(),
  primary key (tenant_id, kind, record_id)
);

create table if not exists inventory.location_staff (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references inventory.locations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (location_id, user_id)
);
create index if not exists idx_location_staff_user on inventory.location_staff (tenant_id, user_id);

-- Read and written only through the functions below
alter table inventory.control_settings enable row level security;
alter table inventory.stock_changes enable row level security;
alter table inventory.approval_signatures enable row level security;
alter table inventory.location_staff enable row level security;
revoke all on inventory.control_settings, inventory.stock_changes, inventory.approval_signatures, inventory.location_staff from public, anon, authenticated;

-- Settings --------------------------------------------------------------------------------------------------------------

create or replace function inventory.controls(p_tenant uuid) returns inventory.control_settings
language plpgsql stable security definer set search_path to '' as $$
declare c inventory.control_settings;
begin
  select * into c from inventory.control_settings where tenant_id = p_tenant;
  if found then return c; end if;
  return row(p_tenant, 'off', 0, false, false, false, 'DN', 'GR', 'TR', 'ADJ', false, 'LOT', false, 'SN', false, null,
    'markup', 30, 'none', null, now())::inventory.control_settings;
end $$;

create or replace function inventory.is_stock_manager(p_tenant uuid) returns boolean
language sql stable security definer set search_path to '' as $$
  select exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid() and role in ('owner', 'admin'))
$$;

create or replace function inventory.control_settings_get(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return to_jsonb(inventory.controls(p_tenant)) - 'tenant_id' - 'updated_by' || jsonb_build_object('can_edit', inventory.is_stock_manager(p_tenant));
end $$;

create or replace function inventory.save_control_settings(p_tenant uuid, p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare c inventory.control_settings; k text;
begin
  perform accounting.require_manager(p_tenant);
  perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8959)); -- two saves at once take turns
  if jsonb_typeof(p_data) is distinct from 'object' then raise exception 'Nothing to save'; end if;
  foreach k in array array['adjust_limit', 'price_rate'] loop
    if p_data ? k and coalesce(p_data->>k, '') !~ '^\d{1,11}(\.\d{1,4})?$' then raise exception 'Enter the amount as a number of 0 or more'; end if;
  end loop;
  foreach k in array array['prefix_delivery', 'prefix_receipt', 'prefix_transfer', 'prefix_adjustment', 'lot_prefix', 'serial_prefix'] loop
    if p_data ? k then
      p_data := jsonb_set(p_data, array[k], to_jsonb(upper(btrim(coalesce(p_data->>k, '')))));
      if p_data->>k !~ '^[A-Z0-9][A-Z0-9/-]{0,11}$' then
        raise exception 'Use up to 12 letters, numbers, dashes or slashes for each prefix, starting with a letter or number';
      end if;
    end if;
  end loop;
  if length(p_data->>'delivery_note') > 500 then raise exception 'Keep the note under 500 characters'; end if;

  -- Only known fields are taken; the company and the audit fields never come from the caller
  c := jsonb_populate_record(inventory.controls(p_tenant), jsonb_strip_nulls(p_data) - 'tenant_id' - 'updated_by' - 'updated_at');
  if p_data ? 'delivery_note' then c.delivery_note := nullif(btrim(coalesce(p_data->>'delivery_note', '')), ''); end if;
  if c.adjust_approval not in ('off', 'all', 'over') or c.price_basis not in ('markup', 'margin') or c.price_round not in ('none', '0.05', '1', '0.99') then
    raise exception 'Choose from the list';
  end if;
  if c.adjust_approval = 'over' and c.adjust_limit <= 0 then raise exception 'Enter the value from which a change needs approval'; end if;
  if c.price_basis = 'margin' and c.price_rate >= 100 then raise exception 'A margin has to be under 100%%'; end if;
  if c.price_rate > 10000 then raise exception 'Enter a rate of up to 10,000%%'; end if;
  if (select count(distinct x) from unnest(array[c.prefix_delivery, c.prefix_receipt, c.prefix_transfer, c.prefix_adjustment]) x) < 4 then
    raise exception 'Each kind of document needs its own prefix';
  end if;
  c.updated_by := auth.uid();
  c.updated_at := now();
  delete from inventory.control_settings where tenant_id = p_tenant;
  insert into inventory.control_settings select c.*;
  return inventory.control_settings_get(p_tenant);
end $$;

-- Signatures ------------------------------------------------------------------------------------------------------------

create or replace function inventory.save_signature(p_tenant uuid, p_kind text, p_record uuid, p_name text, p_signature text) returns void
language plpgsql security definer set search_path to '' as $$
declare v_name text := btrim(coalesce(p_name, ''));
begin
  if length(v_name) < 2 or length(v_name) > 120 then raise exception 'Enter the full name of the person signing'; end if;
  if p_signature is null then raise exception 'Draw the signature'; end if;
  if length(p_signature) > 300000 or p_signature !~ '^data:image/png;base64,[A-Za-z0-9+/]+=*$' then raise exception 'That signature can''t be used. Clear it and sign again'; end if;
  insert into inventory.approval_signatures (tenant_id, kind, record_id, signed_name, signature, signed_by)
    values (p_tenant, p_kind, p_record, v_name, p_signature, auth.uid())
    on conflict (tenant_id, kind, record_id) do update
      set signed_name = excluded.signed_name, signature = excluded.signature, signed_by = excluded.signed_by, signed_at = now();
end $$;

-- Stock changes ---------------------------------------------------------------------------------------------------------

create or replace function inventory.record_stock_change(p_tenant uuid, p_item uuid, p_location uuid, p_lot uuid, p_change int,
  p_unit_cost numeric, p_value numeric, p_reason text, p_status text) returns inventory.stock_changes
language plpgsql security definer set search_path to '' as $$
declare saved inventory.stock_changes;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 8960));
  insert into inventory.stock_changes (tenant_id, number, item_id, location_id, lot_id, change, unit_cost, value, reason, status, requested_by)
    values (p_tenant, (select coalesce(max(number), 0) + 1 from inventory.stock_changes where tenant_id = p_tenant),
      p_item, p_location, p_lot, p_change, p_unit_cost, p_value, left(nullif(btrim(p_reason), ''), 200), p_status, auth.uid())
    returning * into saved;
  return saved;
end $$;

-- What a change is worth at cost, and whether this person needs approval for it
create or replace function inventory.stock_change_check(p_tenant uuid, p_item uuid, p_change int, p_unit_cost numeric, out value numeric, out waits boolean)
language plpgsql security definer set search_path to '' as $$
declare c inventory.control_settings := inventory.controls(p_tenant); v_avg numeric; v_cost numeric; v_today numeric;
begin
  -- The item is locked so two changes at the same moment can't both slip under the limit
  select coalesce(i.avg_cost, 0) into v_avg from inventory.items i where i.id = p_item and i.tenant_id = p_tenant for update;
  if not found then raise exception 'Item not found'; end if;
  -- A typed cost can raise what the change is worth, never lower it: a tiny cost must not get it under the limit
  v_cost := case when p_change > 0 then greatest(coalesce(p_unit_cost, 0), v_avg) else v_avg end;
  value := round(p_change * v_cost, 2);
  waits := false;
  if c.adjust_approval = 'off' or (inventory.is_stock_manager(p_tenant) and not c.managers_too) then return; end if;
  if c.adjust_approval = 'all' then waits := true; return; end if;
  select coalesce(sum(abs(s.value)), 0) into v_today from inventory.stock_changes s
    where s.item_id = p_item and s.requested_by = auth.uid() and s.status = 'applied' and s.created_at >= date_trunc('day', now());
  waits := v_avg = 0 or abs(value) + v_today >= c.adjust_limit;
end $$;

-- First line of adjust_stock and consume_lot. Only a direct call from a person counts as a manual change.
create or replace function inventory.stock_change_guard(p_tenant uuid, p_item uuid, p_change int, p_unit_cost numeric, p_reason text,
  p_opening boolean, p_location uuid, p_lot uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare v_ctx text; v_depth int; v_value numeric; v_waits boolean; v_opening boolean;
begin
  if auth.uid() is null then return; end if;
  get diagnostics v_ctx = pg_context;
  select count(*) into v_depth from regexp_matches(v_ctx, '(?:^|\n)(?:PL/pgSQL|SQL) function (?!inline_code_block|pg_temp)', 'g');
  if v_depth > 2 then return; end if;
  if p_change is null or p_change = 0 then return; end if;
  if inventory.staff_place(p_tenant, p_location) is distinct from p_location and p_change < 0 then raise exception 'Choose the warehouse'; end if;
  -- Opening stock on a new item is never held, but it is written down
  v_opening := p_opening and not exists (select 1 from inventory.movements where item_id = p_item);
  select k.value, k.waits into v_value, v_waits from inventory.stock_change_check(p_tenant, p_item, p_change, p_unit_cost) k;
  if v_waits and not v_opening then raise exception 'This stock change needs approval. Send it for approval from Adjust stock.'; end if;
  perform inventory.record_stock_change(p_tenant, p_item, p_location, p_lot, p_change, p_unit_cost, v_value,
    case when v_opening then coalesce(nullif(btrim(p_reason), ''), 'Opening stock') else p_reason end, 'applied');
end $$;

create or replace function inventory.do_stock_change(p_tenant uuid, s inventory.stock_changes) returns void
language plpgsql security definer set search_path to '' as $$
begin
  if s.lot_id is not null then
    perform inventory.consume_lot(p_tenant, s.lot_id, -s.change, s.reason);
  else
    perform inventory.adjust_stock(p_tenant, s.item_id, s.change, s.reason, s.unit_cost, false, s.location_id);
  end if;
end $$;

-- What the screens call: does it now, or sends it for approval
create or replace function inventory.request_stock_change(p_tenant uuid, p_item uuid, p_change int, p_reason text default null,
  p_unit_cost numeric default null, p_location uuid default null, p_lot uuid default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_value numeric; v_waits boolean; s inventory.stock_changes;
begin
  perform accounting.require_member(p_tenant);
  if p_change is null or p_change = 0 or abs(p_change) > 999999999 then raise exception 'Change must be a whole number, positive or negative'; end if;
  if p_unit_cost is not null and (p_unit_cost < 0 or p_unit_cost >= 1e10) then raise exception 'Enter a valid unit cost'; end if;
  if length(p_reason) > 200 then raise exception 'Keep the reason under 200 characters'; end if;
  if p_location is not null and not exists (select 1 from inventory.locations where id = p_location and tenant_id = p_tenant and kind <> 'transit') then
    raise exception 'Location not found';
  end if;
  if p_lot is not null and (p_change > 0 or not exists (select 1 from inventory.lots where id = p_lot and item_id = p_item and tenant_id = p_tenant)) then
    raise exception 'Lot not found';
  end if;
  -- A lot comes off its own shelf, whatever place was sent
  if p_lot is not null then select location_id into p_location from inventory.lots where id = p_lot; end if;
  p_location := inventory.staff_place(p_tenant, p_location);
  select k.value, k.waits into v_value, v_waits from inventory.stock_change_check(p_tenant, p_item, p_change, p_unit_cost) k;
  if v_waits and coalesce(btrim(p_reason), '') = '' then raise exception 'Say why, so the person approving can decide'; end if;
  s := inventory.record_stock_change(p_tenant, p_item, p_location, p_lot, p_change, case when p_change > 0 then p_unit_cost end, v_value, p_reason,
    case when v_waits then 'pending' else 'applied' end);
  if not v_waits then perform inventory.do_stock_change(p_tenant, s); end if;
  return jsonb_build_object('id', s.id, 'number', s.number, 'status', s.status);
end $$;

create or replace function inventory.stock_change_approve(p_tenant uuid, p_id uuid, p_note text default null, p_name text default null, p_signature text default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare s inventory.stock_changes;
begin
  perform accounting.require_manager(p_tenant);
  if length(p_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  select * into s from inventory.stock_changes where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found'; end if;
  if s.status <> 'pending' then raise exception 'This change was already %', s.status; end if;
  perform access.no_self_approval(p_tenant, 'inventory.stock_change', s.id, array[s.requested_by], 'stock change ' || s.number);
  if p_signature is not null or (inventory.controls(p_tenant)).sign_approvals then
    perform inventory.save_signature(p_tenant, 'stock_change', s.id, p_name, p_signature);
  end if;
  perform inventory.do_stock_change(p_tenant, s);
  update inventory.stock_changes set status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(p_note), '') where id = s.id;
  return jsonb_build_object('id', s.id, 'number', s.number, 'status', 'approved');
end $$;

create or replace function inventory.stock_change_reject(p_tenant uuid, p_id uuid, p_note text default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare s inventory.stock_changes;
begin
  perform accounting.require_manager(p_tenant);
  if length(p_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  update inventory.stock_changes set status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(p_note), '')
    where id = p_id and tenant_id = p_tenant and status = 'pending' returning * into s;
  if not found then raise exception 'Only a change waiting for approval can be turned down'; end if;
  return jsonb_build_object('id', s.id, 'number', s.number, 'status', s.status);
end $$;

create or replace function inventory.stock_change_withdraw(p_tenant uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare s inventory.stock_changes;
begin
  perform accounting.require_member(p_tenant);
  update inventory.stock_changes set status = 'withdrawn', decided_by = auth.uid(), decided_at = now()
    where id = p_id and tenant_id = p_tenant and status = 'pending' and requested_by = auth.uid() returning * into s;
  if not found then raise exception 'You can only withdraw your own change while it waits'; end if;
  return jsonb_build_object('id', s.id, 'number', s.number, 'status', s.status);
end $$;

create or replace function inventory.stock_changes_overview(p_tenant uuid, p_status text default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare c inventory.control_settings := inventory.controls(p_tenant);
begin
  perform procure.require_read(p_tenant);
  return jsonb_build_object(
    'can_approve', inventory.is_stock_manager(p_tenant), 'sign', c.sign_approvals, 'mode', c.adjust_approval, 'limit', c.adjust_limit,
    'counts', (select jsonb_build_object('pending', count(*) filter (where status = 'pending'), 'all', count(*)) from inventory.stock_changes where tenant_id = p_tenant),
    'rows', coalesce((select jsonb_agg(to_jsonb(x) order by x.number desc) from (
      select s.id, s.number, c.prefix_adjustment || '-' || lpad(s.number::text, greatest(4, length(s.number::text)), '0') as ref,
        s.change, s.unit_cost, s.value, s.reason, s.status, s.created_at, s.decided_at, s.decision_note, s.item_id,
        i.name as item, i.sku, i.unit, i.quantity as on_hand, l.name as place, lo.lot_number as lot,
        inventory.rt_user_name(s.requested_by) as requested_by, inventory.rt_user_name(s.decided_by) as decided_by,
        s.requested_by = auth.uid() as mine,
        exists (select 1 from inventory.approval_signatures g where g.tenant_id = p_tenant and g.kind = 'stock_change' and g.record_id = s.id) as signed
      from inventory.stock_changes s join inventory.items i on i.id = s.item_id
        left join inventory.locations l on l.id = s.location_id left join inventory.lots lo on lo.id = s.lot_id
      where s.tenant_id = p_tenant and (p_status is null or s.status = p_status)
      order by (s.status = 'pending') desc, s.number desc limit 300) x), '[]'::jsonb));
end $$;

-- Lets a form say beforehand whether a change will wait
create or replace function inventory.my_stock_rules(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare c inventory.control_settings := inventory.controls(p_tenant); v_free boolean;
begin
  perform procure.require_read(p_tenant);
  v_free := inventory.is_stock_manager(p_tenant) and not c.managers_too;
  return jsonb_build_object('mode', case when v_free then 'off' else c.adjust_approval end, 'limit', c.adjust_limit,
    'places', (select jsonb_agg(s.location_id) from inventory.location_staff s
      where s.tenant_id = p_tenant and s.user_id = auth.uid() and not inventory.is_stock_manager(p_tenant)));
end $$;

-- Transfers: a signed approval --------------------------------------------------------------------------------------------

create or replace function inventory.transfer_approve_signed(p_tenant uuid, p_id uuid, p_note text, p_name text, p_signature text) returns json
language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from inventory.transfers where id = p_id and tenant_id = p_tenant) then raise exception 'Not found'; end if;
  perform inventory.save_signature(p_tenant, 'transfer', p_id, p_name, p_signature);
  return inventory.transfer_approve(p_tenant, p_id, p_note);
end $$;

create or replace function inventory.transfer_signature_check() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    if auth.uid() is not null and (inventory.controls(new.tenant_id)).sign_approvals and not exists (
      select 1 from inventory.approval_signatures where tenant_id = new.tenant_id and kind = 'transfer' and record_id = new.id) then
      raise exception 'Sign to approve this transfer';
    end if;
  elsif new.status = 'draft' and old.status is distinct from 'draft' then
    delete from inventory.approval_signatures where tenant_id = new.tenant_id and kind = 'transfer' and record_id = new.id;
  end if;
  return new;
end $$;
drop trigger if exists a_signature_check on inventory.transfers;
create trigger a_signature_check before update of status on inventory.transfers for each row execute function inventory.transfer_signature_check();

-- Staff and their warehouses ----------------------------------------------------------------------------------------------

create or replace function inventory.require_place(p_tenant uuid, p_location uuid) returns void
language plpgsql stable security definer set search_path to '' as $$
declare v_name text;
begin
  if auth.uid() is null or p_location is null then return; end if;
  if not exists (select 1 from inventory.location_staff where tenant_id = p_tenant and user_id = auth.uid()) then return; end if;
  if inventory.is_stock_manager(p_tenant) then return; end if;
  if exists (select 1 from inventory.location_staff where location_id = p_location and user_id = auth.uid()) then return; end if;
  select name into v_name from inventory.locations where id = p_location and tenant_id = p_tenant and kind <> 'transit';
  if v_name is null then return; end if;
  raise exception 'You''re not assigned to %. Ask an owner or admin to add you.', v_name;
end $$;

-- The place a change lands in for someone limited to certain warehouses: a blank one means the main warehouse
create or replace function inventory.staff_place(p_tenant uuid, p_location uuid) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_place uuid;
begin
  if auth.uid() is null or inventory.is_stock_manager(p_tenant)
    or not exists (select 1 from inventory.location_staff where tenant_id = p_tenant and user_id = auth.uid()) then return p_location; end if;
  v_place := coalesce(p_location, inventory.main_location(p_tenant));
  perform inventory.require_place(p_tenant, v_place);
  return v_place;
end $$;

-- Only where a person picks the place: moves between places, counts, goods in, deliveries, returns. Stock the system moves by
-- itself (a supplier bill, a shop refund, kitchen or pharmacy use) is left alone, or the bill or refund would fail.
create or replace function inventory.staff_place_check() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  perform inventory.require_place(new.tenant_id, new.location_id);
  return new;
end $$;
drop trigger if exists a_staff_place on inventory.movements;
create trigger a_staff_place before insert on inventory.movements for each row
  when (new.location_id is not null and new.change <> 0 and (new.transfer_id is not null or (new.cost = 0 and new.reason like 'Transfer %')))
  execute function inventory.staff_place_check();
drop trigger if exists a_staff_place on inventory.counts;
create trigger a_staff_place before insert on inventory.counts for each row execute function inventory.staff_place_check();
drop trigger if exists a_staff_place on procure.receipts;
create trigger a_staff_place before insert on procure.receipts for each row execute function inventory.staff_place_check();
drop trigger if exists a_staff_place on revenue.deliveries;
create trigger a_staff_place before insert on revenue.deliveries for each row execute function inventory.staff_place_check();
drop trigger if exists a_staff_place_done on inventory.counts;
create trigger a_staff_place_done before update of status on inventory.counts for each row
  when (new.status = 'applied' and old.status is distinct from 'applied') execute function inventory.staff_place_check();
drop trigger if exists a_staff_place_done on revenue.deliveries;
create trigger a_staff_place_done before update of status on revenue.deliveries for each row
  when (new.status = 'delivered' and old.status is distinct from 'delivered') execute function inventory.staff_place_check();
drop trigger if exists a_staff_place_done on revenue.returns;
create trigger a_staff_place_done before update of status on revenue.returns for each row
  when (new.status = 'received' and old.status is distinct from 'received') execute function inventory.staff_place_check();
drop trigger if exists a_staff_place on inventory.supplier_returns;
create trigger a_staff_place before insert on inventory.supplier_returns for each row execute function inventory.staff_place_check();
drop trigger if exists a_staff_place_done on inventory.supplier_returns;
create trigger a_staff_place_done before update of status on inventory.supplier_returns for each row
  when (new.status = 'shipped' and old.status is distinct from 'shipped') execute function inventory.staff_place_check();

create or replace function inventory.location_staff_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', inventory.rt_user_name(m.user_id), 'role', m.role,
      'limited', m.role not in ('owner', 'admin') and exists (select 1 from inventory.location_staff s where s.tenant_id = p_tenant and s.user_id = m.user_id),
      'places', coalesce((select jsonb_agg(s.location_id) from inventory.location_staff s where s.tenant_id = p_tenant and s.user_id = m.user_id), '[]'::jsonb))
    order by inventory.rt_user_name(m.user_id)) from public.tenant_members m where m.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function inventory.set_location_staff(p_tenant uuid, p_user uuid, p_locations uuid[]) returns void
language plpgsql security definer set search_path to '' as $$
declare v_ids uuid[] := coalesce(p_locations, '{}'::uuid[]);
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = p_user) then raise exception 'Choose someone in this company'; end if;
  if exists (select 1 from unnest(v_ids) x where not exists (
      select 1 from inventory.locations l where l.id = x and l.tenant_id = p_tenant and l.kind <> 'transit')) then
    raise exception 'Location not found';
  end if;
  delete from inventory.location_staff where tenant_id = p_tenant and user_id = p_user;
  insert into inventory.location_staff (tenant_id, location_id, user_id) select distinct p_tenant, x, p_user from unnest(v_ids) x;
end $$;

-- Checks inside the existing functions ------------------------------------------------------------------------------------

select pg_temp.patch('inventory.adjust_stock(uuid,uuid,int,text,numeric,boolean,uuid)'::regprocedure,
$a$  cost := CASE WHEN p_change > 0 AND p_unit_cost IS NOT NULL THEN p_change * p_unit_cost END;$a$,
$b$  PERFORM inventory.stock_change_guard(p_tenant, p_item, p_change, p_unit_cost, p_reason, p_opening, p_location, NULL);
  cost := CASE WHEN p_change > 0 AND p_unit_cost IS NOT NULL THEN p_change * p_unit_cost END;$b$);

select pg_temp.patch('inventory.consume_lot(uuid,uuid,int,text)'::regprocedure,
$a$  v_reason := 'Lot ' || lot.lot_number$a$,
$b$  PERFORM inventory.stock_change_guard(p_tenant, lot.item_id, -p_quantity, NULL, p_reason, false, lot.location_id, lot.id);
  v_reason := 'Lot ' || lot.lot_number$b$);

select pg_temp.patch('inventory.apply_count(uuid,uuid)'::regprocedure,
$a$  SELECT * INTO place FROM inventory.locations WHERE id = sheet.location_id;$a$,
$b$  -- A count can set any quantity, so once changes need approval, counts do too
  IF auth.uid() IS NOT NULL AND ((inventory.controls(p_tenant)).approve_counts OR (inventory.controls(p_tenant)).adjust_approval <> 'off') AND NOT inventory.is_stock_manager(p_tenant) THEN
    RAISE EXCEPTION 'An owner or admin applies stock counts in this company. Save it and ask them to check it.';
  END IF;
  SELECT * INTO place FROM inventory.locations WHERE id = sheet.location_id;$b$);

-- Waiting changes show in the approvals list on Today
select pg_temp.patch('core.approvals_inbox(uuid)'::regprocedure,
$a$  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(i ORDER BY$a$,
$b$  BEGIN
    IF my_role IN ('owner', 'admin') THEN
      SELECT coalesce(jsonb_agg(jsonb_build_object('key', 'stock_change:' || s.id, 'kind', 'stock_change',
        'title', inventory.rt_user_name(s.requested_by) || CASE WHEN s.change > 0 THEN ' wants to add ' ELSE ' wants to take out ' END || abs(s.change) || ' × ' || i.name,
        'detail', left(coalesce(s.reason, ''), 120), 'link', '/saas/inventory/adjustments', 'since', s.created_at, 'amount', abs(s.value))), '[]'::jsonb) INTO part
      FROM inventory.stock_changes s JOIN inventory.items i ON i.id = s.item_id
      WHERE s.tenant_id = p_tenant AND s.status = 'pending' AND s.requested_by IS DISTINCT FROM me;
      items := items || part;
    END IF;
  EXCEPTION WHEN OTHERS THEN skipped := skipped || 'stock changes'::text;
  END;

  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(i ORDER BY$b$);

revoke all on function inventory.controls(uuid), inventory.is_stock_manager(uuid), inventory.save_signature(uuid, text, uuid, text, text),
  inventory.record_stock_change(uuid, uuid, uuid, uuid, int, numeric, numeric, text, text), inventory.stock_change_check(uuid, uuid, int, numeric),
  inventory.stock_change_guard(uuid, uuid, int, numeric, text, boolean, uuid, uuid), inventory.do_stock_change(uuid, inventory.stock_changes),
  inventory.transfer_signature_check(), inventory.staff_place_check(), inventory.require_place(uuid, uuid), inventory.staff_place(uuid, uuid) from public, anon, authenticated;
revoke all on function inventory.control_settings_get(uuid), inventory.save_control_settings(uuid, jsonb),
  inventory.request_stock_change(uuid, uuid, int, text, numeric, uuid, uuid), inventory.stock_change_approve(uuid, uuid, text, text, text),
  inventory.stock_change_reject(uuid, uuid, text), inventory.stock_change_withdraw(uuid, uuid), inventory.stock_changes_overview(uuid, text),
  inventory.my_stock_rules(uuid), inventory.transfer_approve_signed(uuid, uuid, text, text, text),
  inventory.location_staff_overview(uuid), inventory.set_location_staff(uuid, uuid, uuid[]) from public, anon;
grant execute on function inventory.control_settings_get(uuid), inventory.save_control_settings(uuid, jsonb),
  inventory.request_stock_change(uuid, uuid, int, text, numeric, uuid, uuid), inventory.stock_change_approve(uuid, uuid, text, text, text),
  inventory.stock_change_reject(uuid, uuid, text), inventory.stock_change_withdraw(uuid, uuid), inventory.stock_changes_overview(uuid, text),
  inventory.my_stock_rules(uuid), inventory.transfer_approve_signed(uuid, uuid, text, text, text),
  inventory.location_staff_overview(uuid), inventory.set_location_staff(uuid, uuid, uuid[]) to authenticated;
