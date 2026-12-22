-- 8961 Your own number prefixes for stock documents, and automatic lot and serial numbers.
--
-- Prefixes (inventory.control_settings, 8960): delivery notes (DN), goods in (GR), transfers (TR), stock changes (ADJ).
--   Numbers themselves don't change, only what is written before them. Every function that printed "GR-0001" or "DN-0001"
--   now asks inventory.doc_ref for the company's own prefix, so screens, history lines and links agree.
--   Lines already written into the history or the books keep the prefix they were written with.
--   Numbers over 9999 are shown in full (the old helper cut them to four digits).
-- Automatic lots: a tracked item received with no lot number gets LOT-YYMMDD-0001. Typed numbers are kept.
-- Automatic serials: units of a serial-tracked item get SN-YYMMDD-0001 when goods come in, or on request for units on hand.
-- Needs 8960. Rollback: supabase/rollback/8961_inventory_numbers_down.sql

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

create or replace function inventory.doc_ref(p_tenant uuid, p_kind text, p_number int) returns text
language sql stable security definer set search_path to '' as $$
  select case p_kind when 'DN' then c.prefix_delivery when 'GR' then c.prefix_receipt when 'TR' then c.prefix_transfer when 'ADJ' then c.prefix_adjustment else p_kind end
    || '-' || lpad(p_number::text, greatest(4, length(p_number::text)), '0')
  from inventory.controls(p_tenant) c
$$;

-- Swap the fixed prefix for the company's own in every function that uses it. Safe to run again.
do $$
declare r record; d text; n int := 0;
begin
  for r in select p.oid, p.oid::regprocedure::text as f, pg_get_functiondef(p.oid) as def,
      'p_tenant' = any (coalesce(p.proargnames, '{}')) as has_tenant
    from pg_proc p join pg_language l on l.oid = p.prolang
    where l.lanname in ('plpgsql', 'sql') and p.prokind = 'f'
      and p.prosrc ~ '(revenue\.dn_ref\(|procure\.ref\(''GR'',)' and p.proname not in ('dn_ref', 'ref') loop
    d := r.def;
    if r.has_tenant then
      d := regexp_replace(d, 'procure\.ref\(''GR'',\s*([A-Za-z_.]+)\)', 'inventory.doc_ref(p_tenant, ''GR'', \1)', 'g');
      d := regexp_replace(d, 'revenue\.dn_ref\(([A-Za-z_.]+)\)', 'inventory.doc_ref(p_tenant, ''DN'', \1)', 'g');
    else
      d := regexp_replace(d, 'procure\.ref\(''GR'',\s*([A-Za-z_]+)\.number\)', 'inventory.doc_ref(\1.tenant_id, ''GR'', \1.number)', 'g');
      d := regexp_replace(d, 'revenue\.dn_ref\(([A-Za-z_]+)\.number\)', 'inventory.doc_ref(\1.tenant_id, ''DN'', \1.number)', 'g');
    end if;
    if d ~ '(revenue\.dn_ref\(|procure\.ref\(''GR'',)' then raise exception '%: a document number was left with its old prefix', r.f; end if;
    execute d;
    n := n + 1;
  end loop;
  raise notice '8961: % functions now use the company''s own prefixes', n;
end $$;

-- Automatic numbers -------------------------------------------------------------------------------------------------------

create table if not exists inventory.auto_counters (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('lot', 'serial')),
  day date not null,
  last_number int not null,
  primary key (tenant_id, kind, day)
);
create index if not exists idx_lots_tenant_number on inventory.lots (tenant_id, lot_number);
alter table inventory.auto_counters enable row level security;
revoke all on inventory.auto_counters from public, anon, authenticated;

-- The next p_count numbers for today, skipping any that were typed in by hand
create or replace function inventory.next_auto_numbers(p_tenant uuid, p_kind text, p_count int) returns text[]
language plpgsql security definer set search_path to '' as $$
declare c inventory.control_settings := inventory.controls(p_tenant); v_base text; v_end int; v_out text[] := '{}'; v_more text[];
begin
  v_base := case p_kind when 'lot' then c.lot_prefix else c.serial_prefix end || '-' || to_char(current_date, 'YYMMDD') || '-';
  for i in 1..20 loop
    insert into inventory.auto_counters as a (tenant_id, kind, day, last_number) values (p_tenant, p_kind, current_date, p_count - cardinality(v_out))
      on conflict (tenant_id, kind, day) do update set last_number = a.last_number + excluded.last_number returning last_number into v_end;
    select array_agg(x order by n) into v_more from (
      select n, v_base || lpad(n::text, greatest(4, length(n::text)), '0') as x from generate_series(v_end - (p_count - cardinality(v_out)) + 1, v_end) n) q
      where case p_kind when 'lot' then not exists (select 1 from inventory.lots l where l.tenant_id = p_tenant and l.lot_number = q.x)
        else not exists (select 1 from inventory.serials s where s.tenant_id = p_tenant and upper(s.serial) = q.x) end;
    v_out := v_out || coalesce(v_more, '{}');
    if cardinality(v_out) >= p_count then return v_out; end if;
  end loop;
  raise exception 'Too many numbers are already used today. Change the prefix in Stock rules and try again.';
end $$;

-- Fills blank lot numbers on a delivery before it is checked
create or replace function inventory.fill_auto_lots(p_tenant uuid, p_po accounting.purchase_orders, p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_lines jsonb := '[]'::jsonb; x jsonb; v_item text;
begin
  if not (inventory.controls(p_tenant)).auto_lots or jsonb_typeof(p_data->'lines') is distinct from 'array' then return p_data; end if;
  for x in select l from jsonb_array_elements(p_data->'lines') l loop
    v_item := case when coalesce(x->>'po_line', '') ~ '^\d{1,4}$' then p_po.line_items->((x->>'po_line')::int - 1)->>'item_id' end;
    if btrim(coalesce(x->>'lot_number', '')) = '' and procure.is_uuid(v_item)
      and coalesce(nullif(x->>'quantity', ''), '0') ~ '^\d{1,9}(\.\d{1,2})?$' and coalesce(nullif(x->>'rejected', ''), '0') ~ '^\d{1,9}(\.\d{1,2})?$' then
      if coalesce(nullif(x->>'quantity', ''), '0')::numeric > coalesce(nullif(x->>'rejected', ''), '0')::numeric
        and exists (select 1 from inventory.items i where i.id = v_item::uuid and i.tenant_id = p_tenant and i.tracks_lots) then
        x := x || jsonb_build_object('lot_number', (inventory.next_auto_numbers(p_tenant, 'lot', 1))[1]);
      end if;
    end if;
    v_lines := v_lines || jsonb_build_array(x);
  end loop;
  return jsonb_set(p_data, '{lines}', v_lines);
end $$;

select pg_temp.patch('inventory.receive_with_lots(uuid,uuid,jsonb)'::regprocedure,
$a$  FOR x IN SELECT l FROM jsonb_array_elements(coalesce(p_data->'lines', '[]'::jsonb)) l LOOP$a$,
$b$  p_data := inventory.fill_auto_lots(p_tenant, po, p_data);
  FOR x IN SELECT l FROM jsonb_array_elements(coalesce(p_data->'lines', '[]'::jsonb)) l LOOP$b$);

-- Numbers for units on hand that have none yet
create or replace function inventory.generate_serials(p_tenant uuid, p_item uuid, p_location uuid, p_count int, p_receipt uuid default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_codes text[];
begin
  perform accounting.require_member(p_tenant);
  if p_count is null or p_count < 1 or p_count > 1000 then raise exception 'Make between 1 and 1,000 serial numbers at a time'; end if;
  if p_receipt is not null and not exists (select 1 from procure.receipts where id = p_receipt and tenant_id = p_tenant) then raise exception 'Not found'; end if;
  v_codes := inventory.next_auto_numbers(p_tenant, 'serial', p_count);
  perform inventory.receive_serials(p_tenant, p_item, p_location, array_to_string(v_codes, E'\n'), p_receipt);
  return jsonb_build_object('added', cardinality(v_codes), 'first', v_codes[1], 'last', v_codes[cardinality(v_codes)]);
end $$;

create or replace function inventory.auto_serials_for_receipt(p_tenant uuid, p_receipt uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare r record; v_free int; v_left int;
begin
  if not (inventory.controls(p_tenant)).auto_serials then return; end if;
  for r in select rl.item_id, rc.location_id, sum(rl.quantity - rl.rejected)::int as good from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
      join inventory.serial_items si on si.item_id = rl.item_id
      where rc.id = p_receipt and rc.tenant_id = p_tenant group by 1, 2 having sum(rl.quantity - rl.rejected) > 0 order by 1 loop
    select coalesce((select quantity from inventory.stock_levels where item_id = r.item_id and location_id = r.location_id), 0)
      - (select count(*) from inventory.serials where item_id = r.item_id and location_id = r.location_id and status = 'in_stock') into v_free;
    v_left := least(r.good, v_free);
    while v_left > 0 loop
      perform inventory.generate_serials(p_tenant, r.item_id, r.location_id, least(v_left, 1000), p_receipt);
      v_left := v_left - 1000;
    end loop;
  end loop;
end $$;

select pg_temp.patch('procure.receive(uuid,uuid,jsonb)'::regprocedure,
$a$  RETURN json_build_object('id', saved, 'number',$a$,
$b$  PERFORM inventory.auto_serials_for_receipt(p_tenant, saved);
  RETURN json_build_object('id', saved, 'number',$b$);

revoke all on function inventory.doc_ref(uuid, text, int) from public, anon, authenticated;
revoke all on function inventory.next_auto_numbers(uuid, text, int), inventory.fill_auto_lots(uuid, accounting.purchase_orders, jsonb),
  inventory.auto_serials_for_receipt(uuid, uuid) from public, anon, authenticated;
revoke all on function inventory.generate_serials(uuid, uuid, uuid, int, uuid) from public, anon;
grant execute on function inventory.generate_serials(uuid, uuid, uuid, int, uuid) to authenticated;
