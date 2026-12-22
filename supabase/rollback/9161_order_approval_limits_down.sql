-- Undo 9161. Order limits, recorded approvals and their signatures are lost. One owner or admin approves every order again.
CREATE OR REPLACE FUNCTION accounting.decide_purchase_order(p_tenant uuid, p_order uuid, p_approve boolean, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  purchase accounting.purchase_orders;
BEGIN
  PERFORM accounting.require_manager(p_tenant);

  SELECT * INTO purchase FROM accounting.purchase_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR purchase.status <> 'pending' THEN
    RAISE EXCEPTION 'Only pending orders can be decided';
  END IF;

  IF p_approve AND purchase.requested_by = auth.uid() AND EXISTS (
    SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND role IN ('owner', 'admin') AND user_id <> auth.uid()
  ) THEN
    RAISE EXCEPTION 'Someone else must approve your own order';
  END IF;

  UPDATE accounting.purchase_orders
    SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      decided_by = auth.uid(), decided_at = now(), decision_note = nullif(trim(p_note), '')
    WHERE id = p_order;
END;
$function$
;
drop function if exists accounting.order_approval_state(uuid, uuid), accounting.decide_purchase_order_signed(uuid, uuid, boolean, text, text, text),
  procure.order_limits(uuid), procure.save_order_limits(uuid, jsonb), accounting.po_approval_block(accounting.purchase_orders, uuid, text),
  accounting.po_approval_need(accounting.purchase_orders), accounting.po_rule(accounting.purchase_orders);
drop trigger if exists a_approval_round on accounting.purchase_orders;
drop function if exists accounting.po_approval_round();
drop table if exists accounting.purchase_order_approvals, procure.order_approval_rules;
alter table accounting.purchase_orders drop column if exists approval_round;
