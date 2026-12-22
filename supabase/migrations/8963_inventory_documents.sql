-- 8963 Stock movement summary, printable stock documents, and an email to the customer when a delivery note goes out.
--
-- Movement summary: opening, in, out and closing per item between two dates, from inventory.movements.
--   Moves between the company's own places are not "in" or "out" for the whole company; for one place they are.
--   "Value changes" are cost corrections with no units (set cost, write-downs). Opening + in - out + changes = closing.
--   Values are for the whole company only: stock is valued per item, not per place.
-- Documents: one function returns a delivery note, goods-in note, transfer or stock change ready to print.
-- Delivery email: off until switched on in Stock rules. One email per delivery note, never for demo companies.
--   A failure is written down and never stops the delivery.
-- Needs 8960 to 8962. Rollback: supabase/rollback/8963_inventory_documents_down.sql

-- Give up rather than hold up everyone's stock changes behind a long wait; run it again if it does
set local lock_timeout = '5s';

create or replace function inventory.movement_summary(p_tenant uuid, p_from date, p_to date, p_location uuid default null, p_category uuid default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  if p_from is null or p_to is null then raise exception 'Choose both dates'; end if;
  if p_from > p_to then raise exception 'The first date has to be before the last'; end if;
  if p_location is not null and not exists (select 1 from inventory.locations where id = p_location and tenant_id = p_tenant) then raise exception 'Location not found'; end if;
  return (
    with moves as (
      select m.item_id, m.change, m.cost, m.created_at >= p_from as inside,
        p_location is null and (m.transfer_id is not null or (m.cost = 0 and m.reason like 'Transfer %' and m.reason not like '%: lost in transit')) as internal
      from inventory.movements m
      where m.tenant_id = p_tenant and m.created_at < p_to + 1 and (p_location is null or m.location_id = p_location)
    ), sums as (
      select item_id,
        coalesce(sum(change) filter (where not inside), 0) as opening, coalesce(sum(cost) filter (where not inside), 0) as opening_value,
        coalesce(sum(change) filter (where inside and not internal and change > 0), 0) as came, coalesce(-sum(change) filter (where inside and not internal and change < 0), 0) as went,
        coalesce(sum(change) filter (where inside and internal), 0) as leftover,
        coalesce(sum(cost) filter (where inside and change > 0), 0) as in_value, coalesce(-sum(cost) filter (where inside and change < 0), 0) as out_value,
        coalesce(sum(cost) filter (where inside and change = 0), 0) as value_change,
        sum(change) as closing, sum(cost) as closing_value
      from moves group by item_id
    ), shown as (
      select i.id as item_id, i.sku, i.name, i.unit, c.name as category, s.opening,
        s.came + greatest(s.leftover, 0) as came, s.went + greatest(-s.leftover, 0) as went, s.closing,
        case when p_location is null then s.opening_value end as opening_value, case when p_location is null then s.in_value end as in_value,
        case when p_location is null then s.out_value end as out_value, case when p_location is null then s.value_change end as value_change,
        case when p_location is null then s.closing_value end as closing_value
      from sums s join inventory.items i on i.id = s.item_id and i.tenant_id = p_tenant left join inventory.categories c on c.id = i.category_id
      where (s.opening <> 0 or s.came <> 0 or s.went <> 0 or s.closing <> 0 or s.closing_value <> 0 or s.opening_value <> 0)
        and (p_category is null or i.category_id = p_category or i.category_id in (select k.id from inventory.categories k where k.parent_id = p_category))
    )
    select jsonb_build_object('from', p_from, 'to', p_to, 'location_id', p_location,
      'items', coalesce(jsonb_agg(to_jsonb(shown) order by shown.name), '[]'::jsonb),
      'totals', jsonb_build_object('opening', coalesce(sum(opening), 0), 'came', coalesce(sum(came), 0), 'went', coalesce(sum(went), 0), 'closing', coalesce(sum(closing), 0),
        'opening_value', sum(opening_value), 'in_value', sum(in_value), 'out_value', sum(out_value), 'value_change', sum(value_change), 'closing_value', sum(closing_value)))
    from shown);
end $$;

-- Signed proof of delivery, once per delivery note
create or replace function inventory.delivery_sign(p_tenant uuid, p_delivery uuid, p_name text, p_signature text) returns void
language plpgsql security definer set search_path to '' as $$
declare d revenue.deliveries;
begin
  perform accounting.require_member(p_tenant);
  select * into d from revenue.deliveries where id = p_delivery and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found'; end if;
  if d.status <> 'delivered' then raise exception 'Mark it delivered first'; end if;
  perform inventory.require_place(p_tenant, d.location_id);
  if exists (select 1 from inventory.approval_signatures where tenant_id = p_tenant and kind = 'delivery' and record_id = d.id) then
    raise exception 'This delivery note is already signed';
  end if;
  perform inventory.save_signature(p_tenant, 'delivery', d.id, p_name, p_signature);
end $$;

-- Printable documents -----------------------------------------------------------------------------------------------------

create or replace function inventory.place_lines(p_location uuid) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('name', l.name, 'address', concat_ws(E'\n', l.address, nullif(concat_ws(' ', l.city, l.postcode), ''), l.country), 'contact', l.contact_name, 'phone', l.phone)
  from inventory.locations l where l.id = p_location
$$;

create or replace function inventory.stock_document(p_tenant uuid, p_kind text, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; v_sign text := p_kind;
begin
  perform procure.require_read(p_tenant);
  if p_kind = 'delivery' then
    select jsonb_build_object('number', inventory.doc_ref(p_tenant, 'DN', d.number), 'status', d.status, 'date', coalesce(d.delivered_on, d.created_at::date),
      'order', 'SO-' || lpad(o.number::text, greatest(4, length(o.number::text)), '0'), 'carrier', d.carrier, 'tracking', d.tracking_number, 'received_by', d.received_by, 'notes', d.notes,
      'from', inventory.place_lines(d.location_id), 'party', jsonb_build_object('name', c.name, 'address', c.address, 'phone', c.phone, 'email', c.email),
      'prepared_by', inventory.rt_user_name(d.created_by),
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', dl.description, 'sku', i.sku, 'unit', i.unit, 'quantity', dl.quantity, 'bin', b.code) order by dl.line_no), '[]'::jsonb)
        from revenue.delivery_lines dl left join inventory.items i on i.id = dl.item_id
          left join procure.item_bins ib on ib.item_id = dl.item_id and ib.location_id = d.location_id left join procure.bins b on b.id = ib.bin_id where dl.delivery_id = d.id))
      into v from revenue.deliveries d join revenue.orders o on o.id = d.order_id left join accounting.customers c on c.id = o.customer_id
      where d.id = p_id and d.tenant_id = p_tenant;
  elsif p_kind = 'receipt' then
    select jsonb_build_object('number', inventory.doc_ref(p_tenant, 'GR', r.number), 'status', 'received', 'date', r.received_on, 'order', p.po_number,
      'delivery_ref', r.delivery_ref, 'received_by', inventory.rt_user_name(r.received_by), 'notes', r.notes,
      'from', inventory.place_lines(r.location_id), 'party', jsonb_build_object('name', s.name, 'address', s.address, 'phone', s.phone, 'email', s.email),
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', rl.description, 'sku', i.sku, 'unit', i.unit, 'quantity', rl.quantity, 'rejected', rl.rejected,
          'reason', rl.reject_reason, 'bin', b.code, 'lot', l.lot_number, 'expiry', l.expiry_date) order by rl.po_line), '[]'::jsonb)
        from procure.receipt_lines rl left join inventory.items i on i.id = rl.item_id left join procure.bins b on b.id = rl.bin_id left join inventory.lots l on l.id = rl.lot_id
        where rl.receipt_id = r.id),
      'custom', (select coalesce(jsonb_agg(jsonb_build_object('label', f.label, 'value', case when f.kind = 'yes_no' then case x.value when 'true' then 'Yes' else 'No' end else x.value end) order by f.position), '[]'::jsonb)
        from core.record_fields f join core.record_field_values x on x.field_id = f.id
        where f.tenant_id = p_tenant and f.entity = 'receipt' and not f.archived and x.record_id = r.id::text))
      into v from procure.receipts r join accounting.purchase_orders p on p.id = r.po_id left join accounting.vendors s on s.id = p.vendor_id
      where r.id = p_id and r.tenant_id = p_tenant;
  elsif p_kind = 'transfer' then
    select jsonb_build_object('number', inventory.doc_ref(p_tenant, 'TR', t.number), 'status', t.status, 'date', coalesce(t.shipped_at, t.created_at)::date, 'expected', t.expected_on,
      'carrier', t.carrier, 'tracking', t.tracking_ref, 'notes', t.note, 'from', inventory.place_lines(t.from_location), 'to', inventory.place_lines(t.to_location),
      'prepared_by', inventory.rt_user_name(t.created_by), 'approved_by', inventory.rt_user_name(t.approved_by),
      'lines', coalesce(
        (select jsonb_agg(jsonb_build_object('description', i.name, 'sku', i.sku, 'unit', i.unit, 'quantity', x.quantity, 'received', x.received) order by i.name)
          from inventory.transfer_lines x join inventory.items i on i.id = x.item_id where x.transfer_id = t.id),
        (select jsonb_agg(jsonb_build_object('description', i.name, 'sku', i.sku, 'unit', i.unit, 'quantity', m.change, 'received', m.change) order by i.name)
          from inventory.movements m join inventory.items i on i.id = m.item_id where m.transfer_id = t.id and m.change > 0), '[]'::jsonb))
      into v from inventory.transfers t where t.id = p_id and t.tenant_id = p_tenant;
  elsif p_kind = 'stock_change' then
    select jsonb_build_object('number', inventory.doc_ref(p_tenant, 'ADJ', s.number), 'status', s.status, 'date', s.created_at::date, 'notes', s.reason,
      'from', inventory.place_lines(s.location_id), 'prepared_by', inventory.rt_user_name(s.requested_by),
      'approved_by', case when s.status = 'approved' then inventory.rt_user_name(s.decided_by) end, 'decision_note', s.decision_note,
      'lines', jsonb_build_array(jsonb_build_object('description', i.name, 'sku', i.sku, 'unit', i.unit, 'quantity', s.change, 'value', s.value, 'lot', l.lot_number)))
      into v from inventory.stock_changes s join inventory.items i on i.id = s.item_id left join inventory.lots l on l.id = s.lot_id
      where s.id = p_id and s.tenant_id = p_tenant;
  else
    raise exception 'Choose a document';
  end if;
  if v is null then raise exception 'Not found'; end if;
  return v || jsonb_build_object('kind', p_kind, 'signature', (select jsonb_build_object('name', g.signed_name, 'image', g.signature, 'at', g.signed_at)
    from inventory.approval_signatures g where g.tenant_id = p_tenant and g.kind = v_sign and g.record_id = p_id));
end $$;

-- Delivery email ----------------------------------------------------------------------------------------------------------

create table if not exists inventory.delivery_emails (
  delivery_id uuid primary key references revenue.deliveries(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  address text,
  status text not null check (status in ('queued', 'skipped', 'failed')),
  detail text,
  created_at timestamptz not null default now()
);
create index if not exists idx_delivery_emails_tenant on inventory.delivery_emails (tenant_id);
alter table inventory.delivery_emails enable row level security;
revoke all on inventory.delivery_emails from public, anon, authenticated;

create or replace function inventory.delivery_email_queue(p_delivery uuid) returns text
language plpgsql security definer set search_path to '' as $$
declare
  d revenue.deliveries; o revenue.orders; cu accounting.customers; c inventory.control_settings;
  v_to text; v_co text; v_ref text; v_head text; v_line text; v_ship text; v_goods text; v_hello text; v_text text; v_html text; v_done boolean;
begin
  select * into d from revenue.deliveries where id = p_delivery;
  if not found or d.status <> 'delivered' then return null; end if;
  c := inventory.controls(d.tenant_id);
  if not c.delivery_email then return null; end if;
  if coalesce(demo.is_demo_tenant(d.tenant_id), false) then return 'not sent (demo company)'; end if;
  select * into o from revenue.orders where id = d.order_id;
  select * into cu from accounting.customers where id = o.customer_id;
  v_to := lower(btrim(coalesce(cu.email, '')));
  if v_to !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_to) > 254 then
    insert into inventory.delivery_emails (delivery_id, tenant_id, status, detail) values (d.id, d.tenant_id, 'skipped', 'The customer has no email address') on conflict do nothing;
    return 'not sent (no email)';
  end if;
  insert into inventory.delivery_emails (delivery_id, tenant_id, address, status) values (d.id, d.tenant_id, v_to, 'queued') on conflict do nothing;
  if not found then return 'already sent'; end if;

  v_co := coalesce(nullif(btrim(marketing.company_name(d.tenant_id)), ''), 'Your supplier');
  v_ref := 'SO-' || lpad(o.number::text, greatest(4, length(o.number::text)), '0');
  v_done := d.received_by is not null;
  v_head := case when v_done then 'Your order was delivered' else 'Your order is on its way' end;
  v_hello := 'Hi ' || coalesce(nullif(btrim(cu.name), ''), 'there') || ',';
  v_line := 'Your order ' || v_ref || ' from ' || v_co
    || case when v_done then ' was delivered on ' || to_char(d.delivered_on, 'FMDD Month YYYY') || ' and signed for by ' || d.received_by || '.'
       else ' left us on ' || to_char(d.delivered_on, 'FMDD Month YYYY') || '.' end;
  select string_agg(trim(trailing '.' from to_char(l.quantity, 'FM999999990.##')) || ' x ' || l.description, E'\n' order by l.line_no) into v_goods
    from (select * from revenue.delivery_lines where delivery_id = d.id order by line_no limit 50) l;
  v_ship := nullif(concat_ws(E'\n', 'Delivery note: ' || inventory.doc_ref(d.tenant_id, 'DN', d.number), 'Carrier: ' || d.carrier, 'Tracking number: ' || d.tracking_number), '');
  v_text := concat_ws(E'\n\n', v_hello, v_line, v_goods, v_ship, c.delivery_note, v_co);
  v_html := marketing.notice_email_html(null, null, v_head,
    marketing.notice_para(v_hello) || marketing.notice_para(v_line) || marketing.notice_para(v_goods) || marketing.notice_para(v_ship) || marketing.notice_para(c.delivery_note),
    null, null, marketing.esc(v_co));
  insert into marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
    values (d.tenant_id, 'transactional', 'email', v_to, left(cu.name, 120), left(v_head || ': ' || v_ref, 200), v_text, v_html, auth.uid());
  return 'queued';
end $$;

create or replace function inventory.delivery_email_try(p_delivery uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  if p_delivery is null then return; end if;
  perform inventory.delivery_email_queue(p_delivery);
exception when others then
  -- The goods have gone: note the failed email and carry on
  raise warning 'Delivery email for % not queued: %', p_delivery, sqlerrm;
  insert into inventory.delivery_emails (delivery_id, tenant_id, status, detail)
    select d.id, d.tenant_id, 'failed', left(sqlerrm, 300) from revenue.deliveries d where d.id = p_delivery on conflict do nothing;
end $$;

create or replace function inventory.on_delivery_out() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  perform inventory.delivery_email_try(new.id);
  return null;
end $$;
drop trigger if exists zz_delivery_email on revenue.deliveries;
create trigger zz_delivery_email after update of status on revenue.deliveries for each row
  when (new.status = 'delivered' and old.status is distinct from 'delivered') execute function inventory.on_delivery_out();

-- Drop-shipped notes are saved as already delivered, so they are emailed once their lines are in
create or replace function pg_temp.patch(p_fn regprocedure, p_find text, p_new text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  if position(p_new in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times: %', p_fn, n, left(p_find, 80); end if;
  execute replace(d, p_find, p_new);
end $$;
select pg_temp.patch('inventory.drop_ship_ship(uuid,uuid,jsonb)'::regprocedure,
$a$  RETURN json_build_object('status', 'shipped', 'delivery_id', v_dn$a$,
$b$  PERFORM inventory.delivery_email_try(v_dn);
  RETURN json_build_object('status', 'shipped', 'delivery_id', v_dn$b$);

-- What the delivery list adds to each note: signed or not, and what happened to the email
create or replace function inventory.delivery_extras(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.require_read(p_tenant);
  return jsonb_build_object(
    'signed', (select coalesce(jsonb_agg(record_id), '[]'::jsonb) from inventory.approval_signatures where tenant_id = p_tenant and kind = 'delivery'),
    'emails', (select coalesce(jsonb_object_agg(delivery_id, jsonb_build_object('status', status, 'detail', detail, 'address', address)), '{}'::jsonb)
      from inventory.delivery_emails where tenant_id = p_tenant));
end $$;

revoke all on function inventory.place_lines(uuid), inventory.delivery_email_queue(uuid), inventory.on_delivery_out(), inventory.delivery_email_try(uuid) from public, anon, authenticated;
revoke all on function inventory.movement_summary(uuid, date, date, uuid, uuid), inventory.stock_document(uuid, text, uuid), inventory.delivery_sign(uuid, uuid, text, text),
  inventory.delivery_extras(uuid) from public, anon;
grant execute on function inventory.movement_summary(uuid, date, date, uuid, uuid), inventory.stock_document(uuid, text, uuid), inventory.delivery_sign(uuid, uuid, text, text),
  inventory.delivery_extras(uuid) to authenticated;
