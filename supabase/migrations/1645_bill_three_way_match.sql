-- 1645 Bill three-way match, one result per supplier bill.
-- Builds on what exists: procure.match_rows (PO vs receipts vs bills per line), procure.cfg (company tolerances,
-- default 0% quantity / 2% price), procure.bill_exceptions (bill lines not on the order), ap_bill_approvals overrides
-- and procure.bill_holds releases (approved exceptions). Adds no tables. Rules only.
-- It only reports. It never holds, blocks or pays a bill; people decide.

create or replace function procure.bill_match(p_tenant uuid, p_bill uuid default null)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  s procure.settings;
  b record;
  lines jsonb;
  dup jsonb;
  extra jsonb;
  st text;
  approved boolean;
  out jsonb := '[]'::jsonb;
begin
  perform procure.require_read(p_tenant);
  s := procure.cfg(p_tenant);

  if p_bill is not null and not exists (select 1 from accounting.bills x where x.id = p_bill and x.tenant_id = p_tenant) then
    raise exception 'Bill not found';
  end if;

  for b in
    select x.*, v.name as vendor, x.amount - coalesce(x.amount_paid, 0) as balance
    from accounting.bills x left join accounting.vendors v on v.id = x.vendor_id
    where x.tenant_id = p_tenant
      and (case when p_bill is null then x.status in ('draft', 'open', 'partial') and x.amount - coalesce(x.amount_paid, 0) > 0
                else x.id = p_bill end)
    order by x.due_date nulls last, x.bill_date
    limit case when p_bill is null then 500 else 1 end
  loop
    -- Possible duplicate: same supplier, and same bill number / supplier reference, or same amount within 7 days.
    select jsonb_build_object('bill_id', o.id, 'bill_number', o.bill_number, 'vendor_ref', o.vendor_ref, 'amount', o.amount,
             'bill_date', o.bill_date, 'status', o.status,
             'reason', case when lower(btrim(coalesce(o.vendor_ref, ''))) <> '' and lower(btrim(o.vendor_ref)) = lower(btrim(coalesce(b.vendor_ref, '')))
                              then 'same supplier reference'
                            when lower(btrim(o.bill_number)) = lower(btrim(b.bill_number)) then 'same bill number'
                            else 'same amount within 7 days' end)
      into dup
    from accounting.bills o
    where o.tenant_id = p_tenant and o.id <> b.id and o.vendor_id = b.vendor_id and o.status <> 'void'
      and ((lower(btrim(coalesce(o.vendor_ref, ''))) <> '' and lower(btrim(o.vendor_ref)) = lower(btrim(coalesce(b.vendor_ref, ''))))
        or lower(btrim(o.bill_number)) = lower(btrim(b.bill_number))
        or (o.amount = b.amount and abs(o.bill_date - b.bill_date) <= 7))
    order by o.created_at limit 1;

    lines := '[]'::jsonb; extra := '[]'::jsonb;
    if b.po_id is not null then
      select coalesce(jsonb_agg(jsonb_build_object(
          'description', m.description, 'stock', m.stock, 'ordered', m.ordered, 'received', m.received, 'billed', m.billed,
          'po_price', m.po_price, 'bill_price', m.bill_price, 'po_amount', m.po_amount, 'billed_amount', m.billed_amount,
          'price_diff_pct', m.price_diff_pct,
          'issue', case when m.stock and m.billed > 0 and m.received <= 0 then 'not_received'
                        when m.over_received or m.over_ordered then 'quantity_variance'
                        when m.price_over then 'price_variance' end)), '[]'::jsonb)
        into lines
      from procure.match_rows(p_tenant, b.po_id, b.id, b.line_items) m where m.on_this_bill;

      select coalesce(jsonb_agg(e->>'message'), '[]'::jsonb) into extra
      from jsonb_array_elements(procure.bill_exceptions(p_tenant, b.id, b.line_items)) e where e->>'kind' = 'extra';
    end if;

    st := case
      when dup is not null then 'possible_duplicate'
      when b.po_id is null then 'no_po'
      when exists (select 1 from jsonb_array_elements(lines) l where l->>'issue' = 'not_received') then 'not_received'
      when exists (select 1 from jsonb_array_elements(lines) l where l->>'issue' = 'quantity_variance') or jsonb_array_length(extra) > 0 then 'quantity_variance'
      when exists (select 1 from jsonb_array_elements(lines) l where l->>'issue' = 'price_variance') then 'price_variance'
      else 'matched' end;

    approved := exists (select 1 from accounting.ap_bill_approvals a where a.bill_id = b.id and a.tenant_id = p_tenant and a.override_at is not null)
      or exists (select 1 from procure.bill_holds h where h.bill_id = b.id and h.tenant_id = p_tenant and h.released_at is not null
                   and h.lines_hash = md5(b.line_items::text));

    out := out || jsonb_build_object(
      'bill_id', b.id, 'bill_number', b.bill_number, 'vendor_ref', b.vendor_ref, 'vendor', b.vendor, 'bill_date', b.bill_date,
      'due_date', b.due_date, 'bill_status', b.status, 'amount', b.amount, 'balance', b.balance, 'currency', b.currency,
      'po_id', b.po_id, 'po_number', (select p.po_number from accounting.purchase_orders p where p.id = b.po_id),
      'status', st, 'duplicate_of', dup, 'lines', lines, 'not_on_order', extra,
      'approved_exception', approved and st <> 'matched',
      'pay_ready', st = 'matched' or approved);
  end loop;

  return jsonb_build_object('qty_tolerance_pct', s.qty_tolerance_pct, 'price_tolerance_pct', s.price_tolerance_pct,
    'bills', out,
    'counts', (select coalesce(jsonb_object_agg(k, n), '{}'::jsonb) from (select x->>'status' k, count(*) n from jsonb_array_elements(out) x group by 1) c),
    'pay_ready', (select coalesce(jsonb_agg(x->'bill_id'), '[]'::jsonb) from jsonb_array_elements(out) x where (x->>'pay_ready')::boolean));
end;
$function$;

revoke all on function procure.bill_match(uuid, uuid) from public, anon;
grant execute on function procure.bill_match(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
