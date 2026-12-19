-- 4604: Integration Hook - Trigger Autonomous Approval on Order Creation
-- When a sales order is saved, automatically run it through the approval engine.
-- This is the critical integration point that makes the system autonomous.

-- Trigger function: Called whenever an order is created
CREATE OR REPLACE FUNCTION core_automation.on_order_created()
  RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_approval_result jsonb;
  v_should_auto_process boolean;
BEGIN
  -- Check if tenant has approval automation enabled (flag in approval_policies)
  SELECT EXISTS(
    SELECT 1 FROM core_automation.approval_policies
     WHERE tenant_id = NEW.tenant_id AND is_active = true
  ) INTO v_should_auto_process;

  IF v_should_auto_process THEN
    -- Async: Process in background (use pg_net for fire-and-forget)
    -- In production, this should be a background job/queue
    -- For now, process synchronously but log any errors
    BEGIN
      v_approval_result := core_automation.process_autonomous_order(NEW.tenant_id, NEW.id);

      -- If order was approved, we could auto-create an invoice here
      -- IF v_approval_result->>'decision' = 'approved' THEN
      --   PERFORM accounting.create_invoice_from_order(NEW.tenant_id, NEW.id);
      -- END IF;
    EXCEPTION WHEN OTHERS THEN
      -- Log error but don't fail the order creation
      RAISE WARNING 'Autonomous approval failed for order %: %', NEW.id, SQLERRM;
    END;
  END IF;

  RETURN NEW;
END;
$$;

-- Attach trigger to commerce.orders (create this trigger only if commerce schema exists)
-- Note: This assumes commerce.orders table exists from prior migrations
DO $$
BEGIN
  IF EXISTS (
    SELECT FROM information_schema.tables
    WHERE table_schema = 'commerce' AND table_name = 'orders'
  ) THEN
    -- Drop old trigger if it exists
    DROP TRIGGER IF EXISTS tg_order_autonomous_approval ON commerce.orders;

    -- Create new trigger
    CREATE TRIGGER tg_order_autonomous_approval
      AFTER INSERT ON commerce.orders
      FOR EACH ROW
      EXECUTE FUNCTION core_automation.on_order_created();
  END IF;
END $$;

-- Dashboard view: Autonomous approval decisions
CREATE OR REPLACE VIEW core_automation.approval_dashboard AS
SELECT
  od.id,
  od.tenant_id,
  od.order_id,
  od.decision,
  od.decision_reason,
  od.decision_time,
  od.applied_by_service_key,
  (SELECT u.email FROM auth.users u WHERE u.id = od.applied_by_user) AS applied_by_email,
  od.evaluated_data->>'amount' AS order_amount,
  od.evaluated_data->>'country' AS order_country,
  od.rule_name,
  od.checksum,
  od.can_appeal,
  CASE
    WHEN now() > od.decision_time + '30 days'::interval THEN 'expired'
    WHEN od.appealed_at IS NOT NULL THEN 'appealed'
    ELSE 'active'
  END AS status
FROM core_automation.order_decisions od
ORDER BY od.decision_time DESC;

GRANT SELECT ON core_automation.approval_dashboard TO authenticated;

COMMENT ON FUNCTION core_automation.on_order_created IS 'Trigger function: Automatically processes new orders through approval engine if tenant has approvals enabled.';
COMMENT ON VIEW core_automation.approval_dashboard IS 'Real-time view of all approval decisions. Used for monitoring, auditing, and analytics.';
