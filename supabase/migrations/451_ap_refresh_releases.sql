-- "Check existing bills" only ever added bills to the approval queue. When a rule was raised or
-- deleted, bills already waiting stayed stuck even though no rule covered them any more (found by
-- the 2026-11-17 workflow test). It now also releases pending approvals that no rule covers and that
-- have no three-way match exceptions, and logs it. Applied to production 2026-11-17.
CREATE OR REPLACE FUNCTION accounting.ap_refresh_approvals(p_tenant uuid)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  n integer := 0;
  b record;
  v_match jsonb;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR b IN SELECT id FROM accounting.bills WHERE tenant_id = p_tenant AND status IN ('open', 'partial')
      AND NOT EXISTS (SELECT 1 FROM accounting.ap_bill_approvals a WHERE a.bill_id = bills.id) LOOP
    IF accounting.ap_queue_bill(p_tenant, b.id) THEN n := n + 1; END IF;
  END LOOP;

  FOR b IN SELECT a.bill_id, bl.vendor_id, bl.base_amount FROM accounting.ap_bill_approvals a
      JOIN accounting.bills bl ON bl.id = a.bill_id
     WHERE a.tenant_id = p_tenant AND a.status = 'pending' AND bl.status IN ('open', 'partial') LOOP
    IF accounting.ap_matching_rule(p_tenant, b.vendor_id, b.base_amount) IS NULL THEN
      v_match := accounting.ap_match_result(p_tenant, b.bill_id);
      IF v_match->>'status' <> 'exceptions' THEN
        UPDATE accounting.ap_bill_approvals SET status = 'approved', rule_id = NULL, decided_at = now(),
               comment = 'No approval rule covers this bill any more'
         WHERE bill_id = b.bill_id;
        INSERT INTO accounting.ap_approval_log (tenant_id, bill_id, action, user_id, comment)
          VALUES (p_tenant, b.bill_id, 'approved', auth.uid(), 'Released: no approval rule covers this bill any more');
        n := n + 1;
      END IF;
    END IF;
  END LOOP;
  RETURN n;
END;
$function$;
