-- Undo 8960. Roll back 8963, 8962, 8961 and the screens first. Stock changes still waiting for approval, signatures,
-- the settings and who is assigned to which warehouse are lost. Stock already moved stays moved.
create or replace function pg_temp.unpatch(p_fn regprocedure, p_find text, p_old text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times. Undo the later change first', p_fn, n; end if;
  execute replace(d, p_find, p_old);
end $$;
select pg_temp.unpatch('inventory.adjust_stock(uuid,uuid,int,text,numeric,boolean,uuid)'::regprocedure,
$a$  PERFORM inventory.stock_change_guard(p_tenant, p_item, p_change, p_unit_cost, p_reason, p_opening, p_location, NULL);
  cost := CASE WHEN p_change > 0 AND p_unit_cost IS NOT NULL THEN p_change * p_unit_cost END;$a$,
$b$  cost := CASE WHEN p_change > 0 AND p_unit_cost IS NOT NULL THEN p_change * p_unit_cost END;$b$);
select pg_temp.unpatch('inventory.consume_lot(uuid,uuid,int,text)'::regprocedure,
$a$  PERFORM inventory.stock_change_guard(p_tenant, lot.item_id, -p_quantity, NULL, p_reason, false, lot.location_id, lot.id);
  v_reason := 'Lot ' || lot.lot_number$a$,
$b$  v_reason := 'Lot ' || lot.lot_number$b$);
select pg_temp.unpatch('inventory.apply_count(uuid,uuid)'::regprocedure,
$a$  -- A count can set any quantity, so once changes need approval, counts do too
  IF auth.uid() IS NOT NULL AND ((inventory.controls(p_tenant)).approve_counts OR (inventory.controls(p_tenant)).adjust_approval <> 'off') AND NOT inventory.is_stock_manager(p_tenant) THEN
    RAISE EXCEPTION 'An owner or admin applies stock counts in this company. Save it and ask them to check it.';
  END IF;
  SELECT * INTO place FROM inventory.locations WHERE id = sheet.location_id;$a$,
$b$  SELECT * INTO place FROM inventory.locations WHERE id = sheet.location_id;$b$);
select pg_temp.unpatch('core.approvals_inbox(uuid)'::regprocedure,
$a$  BEGIN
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
    'items', coalesce((SELECT json_agg(i ORDER BY$a$,
$b$  RETURN json_build_object(
    'items', coalesce((SELECT json_agg(i ORDER BY$b$);
drop trigger if exists a_staff_place on inventory.movements;
drop trigger if exists a_staff_place on inventory.counts;
drop trigger if exists a_staff_place on procure.receipts;
drop trigger if exists a_staff_place on revenue.deliveries;
drop trigger if exists a_staff_place_done on inventory.counts;
drop trigger if exists a_staff_place_done on revenue.deliveries;
drop trigger if exists a_staff_place_done on revenue.returns;
drop trigger if exists a_staff_place on inventory.supplier_returns;
drop trigger if exists a_staff_place_done on inventory.supplier_returns;
drop trigger if exists a_signature_check on inventory.transfers;
drop function if exists inventory.set_location_staff(uuid, uuid, uuid[]), inventory.location_staff_overview(uuid), inventory.staff_place_check(), inventory.staff_place(uuid, uuid), inventory.require_place(uuid, uuid),
  inventory.transfer_signature_check(), inventory.transfer_approve_signed(uuid, uuid, text, text, text), inventory.my_stock_rules(uuid),
  inventory.stock_changes_overview(uuid, text), inventory.stock_change_withdraw(uuid, uuid), inventory.stock_change_reject(uuid, uuid, text),
  inventory.stock_change_approve(uuid, uuid, text, text, text), inventory.request_stock_change(uuid, uuid, int, text, numeric, uuid, uuid),
  inventory.do_stock_change(uuid, inventory.stock_changes), inventory.stock_change_guard(uuid, uuid, int, numeric, text, boolean, uuid, uuid),
  inventory.stock_change_check(uuid, uuid, int, numeric), inventory.record_stock_change(uuid, uuid, uuid, uuid, int, numeric, numeric, text, text),
  inventory.save_signature(uuid, text, uuid, text, text), inventory.save_control_settings(uuid, jsonb), inventory.control_settings_get(uuid),
  inventory.is_stock_manager(uuid), inventory.controls(uuid);
drop table if exists inventory.location_staff, inventory.approval_signatures, inventory.stock_changes, inventory.control_settings;
