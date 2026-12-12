-- 4610: core_automation hardening + real order approval engine
-- Replaces the stubbed orchestrator from 4850_godmode_final with real checks,
-- locks the schema down (RLS on, execute revoked), adds the deferred order trigger.

-- ---------- 1. Lockdown ----------
REVOKE ALL ON SCHEMA core_automation FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA core_automation TO authenticated, service_role;

REVOKE ALL ON ALL TABLES IN SCHEMA core_automation FROM PUBLIC, anon, authenticated;
GRANT ALL ON ALL TABLES IN SCHEMA core_automation TO service_role;

DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.relname,
           EXISTS (SELECT 1 FROM pg_attribute a
                    WHERE a.attrelid = c.oid AND a.attname = 'tenant_id' AND NOT a.attisdropped) AS has_tenant
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'core_automation' AND c.relkind = 'r'
  LOOP
    EXECUTE format('ALTER TABLE core_automation.%I ENABLE ROW LEVEL SECURITY', r.relname);
    IF r.has_tenant THEN
      EXECUTE format('DROP POLICY IF EXISTS member_read ON core_automation.%I', r.relname);
      EXECUTE format(
        'CREATE POLICY member_read ON core_automation.%I FOR SELECT TO authenticated USING (accounting.is_member_of(tenant_id))',
        r.relname);
      EXECUTE format('GRANT SELECT ON core_automation.%I TO authenticated', r.relname);
    END IF;
  END LOOP;
END $$;

ALTER DEFAULT PRIVILEGES IN SCHEMA core_automation REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- ---------- 2. Remove misleading stubs ----------
DROP VIEW IF EXISTS core_automation.godmode_stats;
DROP VIEW IF EXISTS core_automation.autonomous_processing_summary;
DROP VIEW IF EXISTS core_automation.approval_dashboard;
DROP FUNCTION IF EXISTS core_automation.evaluate_velocity_rules(uuid, uuid, numeric, jsonb);
DROP FUNCTION IF EXISTS core_automation.validate_order_for_approval(uuid, uuid);
DROP FUNCTION IF EXISTS core_automation.check_inventory(uuid, jsonb);
DROP FUNCTION IF EXISTS core_automation.process_autonomous_order(uuid, uuid);
DROP FUNCTION IF EXISTS core_automation.process_order_autonomous_godmode(uuid, uuid, uuid, numeric, text, text, jsonb);

CREATE UNIQUE INDEX IF NOT EXISTS uq_order_decisions_tenant_order
  ON core_automation.order_decisions(tenant_id, order_id);

-- Checksum: digest lives in extensions; callers run with search_path ''.
CREATE OR REPLACE FUNCTION core_automation.compute_decision_checksum(
  p_tenant_id uuid, p_order_id uuid, p_decision text, p_rule_id uuid, p_decision_time timestamptz
) RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT encode(extensions.digest(
    p_tenant_id::text || '||' || p_order_id::text || '||' || p_decision || '||' ||
    coalesce(p_rule_id::text, 'null') || '||' || p_decision_time::text, 'sha256'), 'hex');
$$;

-- ---------- 3. Currency: no silent 1:1 fallback ----------
CREATE OR REPLACE FUNCTION core_automation.convert_to_base_currency(
  p_tenant_id uuid, p_amount numeric, p_from_currency text
) RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_base text;
  v_rate numeric;
BEGIN
  SELECT base_currency INTO v_base FROM core_automation.base_currency WHERE tenant_id = p_tenant_id;
  v_base := coalesce(v_base, 'USD');
  IF upper(coalesce(p_from_currency, v_base)) = v_base THEN
    RETURN p_amount;
  END IF;
  SELECT rate INTO v_rate FROM core_automation.fx_rates
   WHERE tenant_id = p_tenant_id AND currency_from = upper(p_from_currency) AND currency_to = v_base
   ORDER BY fetched_at DESC LIMIT 1;
  IF v_rate IS NULL THEN
    RETURN NULL;  -- caller escalates: unknown rate
  END IF;
  RETURN round(p_amount * v_rate, 2);
END;
$$;

-- ---------- 4. Rule evaluation (min/max/countries) ----------
CREATE OR REPLACE FUNCTION core_automation.evaluate_approval_rules(
  p_tenant_id uuid, p_order_id uuid, p_policy_id uuid, p_evaluation_data jsonb
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_rule record;
  v_amount numeric := (p_evaluation_data->>'base_amount')::numeric;
  v_country text := upper(coalesce(p_evaluation_data->>'country', ''));
  v_ok boolean;
BEGIN
  FOR v_rule IN
    SELECT id, rule_name, rule_type, condition
      FROM core_automation.approval_rules
     WHERE policy_id = p_policy_id AND tenant_id = p_tenant_id AND is_active
     ORDER BY priority, created_at
  LOOP
    v_ok := true;
    IF v_rule.condition ? 'amount_threshold'
       AND NOT (v_amount < (v_rule.condition->>'amount_threshold')::numeric) THEN v_ok := false; END IF;
    IF v_rule.condition ? 'amount_threshold_min'
       AND NOT (v_amount >= (v_rule.condition->>'amount_threshold_min')::numeric) THEN v_ok := false; END IF;
    IF v_rule.condition ? 'amount_threshold_max'
       AND NOT (v_amount < (v_rule.condition->>'amount_threshold_max')::numeric) THEN v_ok := false; END IF;
    IF v_rule.condition ? 'countries'
       AND NOT (v_country IN (SELECT upper(jsonb_array_elements_text(v_rule.condition->'countries')))) THEN v_ok := false; END IF;
    IF v_ok THEN
      RETURN jsonb_build_object('decision', v_rule.rule_type, 'matched_rule_id', v_rule.id,
                                'matched_rule_name', v_rule.rule_name, 'reason', 'Rule matched: ' || v_rule.rule_name);
    END IF;
  END LOOP;
  RETURN jsonb_build_object('decision', NULL, 'reason', 'No rule matched');
END;
$$;

-- ---------- 5. Velocity (real) ----------
CREATE OR REPLACE FUNCTION core_automation.check_velocity(
  p_tenant_id uuid, p_customer_id uuid, p_new_amount numeric
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_rule record;
  v_count integer;
  v_sum numeric;
  v_violations jsonb := '[]'::jsonb;
BEGIN
  IF p_customer_id IS NULL THEN
    RETURN jsonb_build_object('has_violations', false, 'violations', v_violations, 'skipped', 'no customer');
  END IF;
  FOR v_rule IN
    SELECT * FROM core_automation.velocity_rules WHERE tenant_id = p_tenant_id AND is_active
  LOOP
    SELECT count(*), coalesce(sum(amount), 0) INTO v_count, v_sum
      FROM core_automation.order_velocity_log
     WHERE tenant_id = p_tenant_id AND customer_id = p_customer_id AND event_type = 'order_placed'
       AND created_at > now() - make_interval(mins => v_rule.window_minutes);
    IF (v_rule.rule_type = 'orders_per_window' AND v_count + 1 > v_rule.limit_value)
       OR (v_rule.rule_type = 'amount_per_window' AND v_sum + p_new_amount > v_rule.limit_value) THEN
      v_violations := v_violations || jsonb_build_object(
        'rule', v_rule.rule_name, 'action', v_rule.action, 'severity', v_rule.severity,
        'orders_in_window', v_count, 'amount_in_window', v_sum);
    END IF;
  END LOOP;
  RETURN jsonb_build_object('has_violations', jsonb_array_length(v_violations) > 0, 'violations', v_violations);
END;
$$;

-- ---------- 6. Stock + cost from inventory.items ----------
-- Items: [{"item_id": uuid?, "sku": text?, "qty": int}]
-- p_stock_deducted: true when called after the sale already reduced stock (order trigger).
CREATE OR REPLACE FUNCTION core_automation.check_stock(
  p_tenant_id uuid, p_items jsonb, p_stock_deducted boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_line jsonb;
  v_qty integer;
  v_item record;
  v_short jsonb := '[]'::jsonb;
  v_unmatched integer := 0;
  v_cost numeric := 0;
BEGIN
  FOR v_line IN SELECT * FROM jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) LOOP
    v_qty := coalesce((v_line->>'qty')::integer, 1);
    SELECT id, sku, quantity, avg_cost INTO v_item
      FROM inventory.items
     WHERE tenant_id = p_tenant_id
       AND (id = nullif(v_line->>'item_id', '')::uuid OR (v_line->>'item_id' IS NULL AND sku = v_line->>'sku'))
     LIMIT 1;
    IF v_item.id IS NULL THEN
      v_unmatched := v_unmatched + 1;
      CONTINUE;
    END IF;
    IF (p_stock_deducted AND v_item.quantity < 0) OR (NOT p_stock_deducted AND v_item.quantity < v_qty) THEN
      v_short := v_short || jsonb_build_object('sku', v_item.sku, 'wanted', v_qty, 'on_hand', v_item.quantity);
    END IF;
    v_cost := v_cost + coalesce(v_item.avg_cost, 0) * v_qty;
  END LOOP;
  RETURN jsonb_build_object(
    'short', v_short, 'has_shortage', jsonb_array_length(v_short) > 0,
    'unmatched_lines', v_unmatched,
    'cost', CASE WHEN v_unmatched = 0 AND jsonb_array_length(coalesce(p_items, '[]'::jsonb)) > 0 THEN v_cost END);
END;
$$;

-- ---------- 7. Supplier pick honours coverage ----------
CREATE OR REPLACE FUNCTION core_automation.find_best_supplier(
  p_tenant_id uuid, p_order_country text, p_order_items jsonb, p_total_amount numeric
) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((
    SELECT jsonb_build_object('best_supplier_id', s.id, 'supplier_name', s.supplier_name)
      FROM core_automation.suppliers s
     WHERE s.tenant_id = p_tenant_id AND s.is_active
       AND (cardinality(s.coverage_countries) = 0 OR upper(p_order_country) = ANY (s.coverage_countries))
       AND p_total_amount >= coalesce(s.min_order_amount, 0)
     ORDER BY s.reliability_score DESC NULLS LAST, s.average_fulfillment_hours ASC NULLS LAST
     LIMIT 1), jsonb_build_object('best_supplier_id', NULL));
$$;

-- ---------- 8. The orchestrator ----------
CREATE OR REPLACE FUNCTION core_automation.process_order_autonomous_godmode(
  p_tenant_id uuid, p_order_id uuid, p_customer_id uuid, p_order_amount numeric,
  p_order_currency text, p_order_country text, p_order_items jsonb,
  p_stock_deducted boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_existing record;
  v_policy_id uuid;
  v_base numeric;
  v_rules jsonb;
  v_velocity jsonb;
  v_stock jsonb;
  v_dup boolean := false;
  v_items_hash text := encode(extensions.digest(coalesce(p_order_items, '[]'::jsonb)::text, 'sha256'), 'hex');
  v_decision text;
  v_reason text;
  v_exception_type text;
  v_severity text;
  v_data jsonb;
  v_decision_id uuid;
  v_exception_id uuid;
  v_supplier jsonb;
  v_margin numeric;
BEGIN
  SELECT id, decision, decision_reason INTO v_existing
    FROM core_automation.order_decisions WHERE tenant_id = p_tenant_id AND order_id = p_order_id;
  IF FOUND THEN
    RETURN jsonb_build_object('decision', v_existing.decision, 'reason', v_existing.decision_reason,
                              'decision_id', v_existing.id, 'already_decided', true);
  END IF;

  SELECT id INTO v_policy_id FROM core_automation.approval_policies
   WHERE tenant_id = p_tenant_id AND is_active ORDER BY created_at DESC LIMIT 1;
  IF v_policy_id IS NULL THEN
    RETURN jsonb_build_object('decision', NULL, 'reason', 'No active approval policy; nothing recorded');
  END IF;

  v_base := core_automation.convert_to_base_currency(p_tenant_id, p_order_amount, p_order_currency);
  v_velocity := core_automation.check_velocity(p_tenant_id, p_customer_id, coalesce(v_base, p_order_amount));
  v_stock := core_automation.check_stock(p_tenant_id, p_order_items, p_stock_deducted);

  IF p_customer_id IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM core_automation.order_similarity_cache
       WHERE tenant_id = p_tenant_id AND customer_id = p_customer_id AND order_id <> p_order_id
         AND items_hash = v_items_hash AND amount = p_order_amount
         AND created_at > now() - interval '24 hours') INTO v_dup;
  END IF;

  v_data := jsonb_build_object(
    'customer_id', p_customer_id, 'amount', p_order_amount, 'currency', upper(p_order_currency),
    'base_amount', v_base, 'country', upper(p_order_country), 'items', p_order_items,
    'velocity', v_velocity, 'stock', v_stock, 'duplicate_24h', v_dup);

  -- Order of precedence: hard blockers first, then the policy rules.
  IF v_base IS NULL THEN
    v_decision := 'escalated'; v_reason := 'No FX rate for ' || upper(p_order_currency);
    v_exception_type := 'missing_data'; v_severity := 'medium';
  ELSIF (v_velocity->>'has_violations')::boolean THEN
    v_decision := CASE WHEN v_velocity->'violations' @> '[{"action":"auto_reject"}]' THEN 'rejected'
                       WHEN v_velocity->'violations' @> '[{"action":"escalate"}]' THEN 'escalated'
                       ELSE 'flagged' END;
    v_reason := 'Velocity limit hit: ' || (v_velocity->'violations'->0->>'rule');
    v_exception_type := 'fraud_detected'; v_severity := 'high';
  ELSIF v_dup THEN
    v_decision := 'flagged'; v_reason := 'Same customer, items and amount within 24 hours';
    v_exception_type := 'duplicate'; v_severity := 'high';
  ELSIF (v_stock->>'has_shortage')::boolean THEN
    v_decision := 'escalated'; v_reason := 'Not enough stock for ' || (v_stock->'short'->0->>'sku');
    v_exception_type := 'missing_data'; v_severity := 'medium';
  ELSE
    v_rules := core_automation.evaluate_approval_rules(p_tenant_id, p_order_id, v_policy_id, v_data);
    v_decision := CASE v_rules->>'decision'
                    WHEN 'auto_approve' THEN 'approved'
                    WHEN 'auto_reject'  THEN 'rejected'
                    WHEN 'flag'         THEN 'flagged'
                    ELSE 'escalated' END;
    v_reason := v_rules->>'reason';
    v_exception_type := CASE WHEN v_base >= 5000 THEN 'amount_exceeds_threshold' ELSE 'policy_mismatch' END;
    v_severity := CASE WHEN v_base >= 5000 THEN 'high' ELSE 'medium' END;
  END IF;

  v_decision_id := core_automation.record_approval_decision(
    p_tenant_id, p_order_id, v_decision, v_reason, v_policy_id,
    (v_rules->>'matched_rule_id')::uuid, v_rules->>'matched_rule_name', v_data);

  IF v_decision <> 'approved' THEN
    INSERT INTO core_automation.exception_queue (tenant_id, order_id, exception_type, severity, details, priority_at)
    VALUES (p_tenant_id, p_order_id, v_exception_type, v_severity,
            jsonb_build_object('decision', v_decision, 'reason', v_reason, 'decision_id', v_decision_id),
            now() + CASE v_severity WHEN 'critical' THEN interval '15 minutes' WHEN 'high' THEN interval '1 hour'
                                    ELSE interval '4 hours' END)
    RETURNING id INTO v_exception_id;
  ELSE
    v_supplier := core_automation.find_best_supplier(p_tenant_id, p_order_country, p_order_items, coalesce(v_base, 0));
  END IF;

  IF p_customer_id IS NOT NULL THEN
    INSERT INTO core_automation.order_velocity_log (tenant_id, customer_id, event_type, order_id, amount)
    VALUES (p_tenant_id, p_customer_id, 'order_placed', p_order_id, coalesce(v_base, p_order_amount));
    INSERT INTO core_automation.order_similarity_cache (tenant_id, order_id, customer_id, amount, items_hash, shipping_address_hash)
    VALUES (p_tenant_id, p_order_id, p_customer_id, p_order_amount, v_items_hash, '');
  END IF;

  IF (v_stock->>'cost') IS NOT NULL AND v_base > 0 THEN
    v_margin := round(100 * (v_base - (v_stock->>'cost')::numeric) / v_base, 1);
  END IF;

  RETURN jsonb_build_object(
    'decision', v_decision, 'reason', v_reason, 'decision_id', v_decision_id,
    'exception_id', v_exception_id, 'base_amount', v_base,
    'margin_percent', v_margin, 'supplier', v_supplier);
END;
$$;

-- Wrapper for a real commerce order.
CREATE OR REPLACE FUNCTION core_automation.process_autonomous_order(
  p_tenant_id uuid, p_order_id uuid, p_stock_deducted boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_order record;
  v_items jsonb;
BEGIN
  SELECT id, customer_id, total, currency, country INTO v_order
    FROM commerce.orders WHERE id = p_order_id AND tenant_id = p_tenant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('decision', NULL, 'reason', 'Order not found');
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', item_id, 'sku', sku, 'qty', quantity) ORDER BY position), '[]'::jsonb)
    INTO v_items FROM commerce.order_lines WHERE order_id = p_order_id AND tenant_id = p_tenant_id;
  RETURN core_automation.process_order_autonomous_godmode(
    p_tenant_id, p_order_id, v_order.customer_id, v_order.total,
    v_order.currency, v_order.country, v_items, p_stock_deducted);
END;
$$;

-- ---------- 9. Order trigger: runs at commit so lines exist; never blocks the sale ----------
CREATE OR REPLACE FUNCTION core_automation.tg_order_autonomous_approval()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.status = 'cancelled' OR NOT EXISTS (
       SELECT 1 FROM core_automation.approval_policies WHERE tenant_id = NEW.tenant_id AND is_active) THEN
    RETURN NULL;
  END IF;
  BEGIN
    PERFORM core_automation.process_autonomous_order(NEW.tenant_id, NEW.id, true);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'core_automation approval failed for order %: %', NEW.id, SQLERRM;
  END;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS tg_order_autonomous_approval ON commerce.orders;
CREATE CONSTRAINT TRIGGER tg_order_autonomous_approval
  AFTER INSERT ON commerce.orders
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION core_automation.tg_order_autonomous_approval();

-- ---------- 10. One honest monitoring view ----------
CREATE VIEW core_automation.approval_dashboard WITH (security_invoker = true) AS
SELECT od.tenant_id, od.order_id, od.decision, od.decision_reason, od.decision_time,
       (od.evaluated_data->>'base_amount')::numeric AS base_amount,
       od.evaluated_data->>'currency' AS currency, od.evaluated_data->>'country' AS country,
       od.rule_name, od.checksum
  FROM core_automation.order_decisions od;
GRANT SELECT ON core_automation.approval_dashboard TO authenticated;

CREATE OR REPLACE FUNCTION core_automation.get_approval_metrics(p_tenant_id uuid, p_days integer DEFAULT 30)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'period_days', p_days,
    'total_decisions', count(*),
    'approved', count(*) FILTER (WHERE decision = 'approved'),
    'escalated', count(*) FILTER (WHERE decision = 'escalated'),
    'flagged', count(*) FILTER (WHERE decision = 'flagged'),
    'rejected', count(*) FILTER (WHERE decision = 'rejected'),
    'autonomy_percent', CASE WHEN count(*) > 0
      THEN round(100.0 * count(*) FILTER (WHERE decision = 'approved') / count(*), 1) ELSE 0 END)
  FROM core_automation.order_decisions
  WHERE tenant_id = p_tenant_id AND decision_time > now() - make_interval(days => p_days);
$$;

-- ---------- 11. Execute only for service role ----------
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core_automation FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA core_automation TO service_role;

-- ---------- 12. Northwind defaults: large orders and velocity limits ----------
INSERT INTO core_automation.approval_rules (policy_id, tenant_id, rule_type, rule_name, description, priority, condition, action)
SELECT p.id, p.tenant_id, 'escalate', 'escalate_large_5000_plus', 'Orders of 5,000 or more need a person', 30,
       '{"amount_threshold_min": 5000}'::jsonb, '{"action": "escalate"}'::jsonb
  FROM core_automation.approval_policies p
 WHERE p.tenant_id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74' AND p.is_active
   AND NOT EXISTS (SELECT 1 FROM core_automation.approval_rules r
                    WHERE r.policy_id = p.id AND r.rule_name = 'escalate_large_5000_plus');

INSERT INTO core_automation.velocity_rules (tenant_id, rule_name, rule_type, limit_value, window_minutes, action, severity)
VALUES ('57ac5e69-0b2e-45da-98b1-fb99e77f1d74', 'More than 10 orders a day', 'orders_per_window', 10, 1440, 'flag', 'high'),
       ('57ac5e69-0b2e-45da-98b1-fb99e77f1d74', 'More than 10,000 a day', 'amount_per_window', 10000, 1440, 'escalate', 'high')
ON CONFLICT (tenant_id, rule_type) DO NOTHING;

-- ---------- 13. Remove test rows written by the stub on 2026-12-12 ----------
DELETE FROM core_automation.order_velocity_log
 WHERE tenant_id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74'
   AND order_id IN ('550e8400-e29b-41d4-a716-446655440001', '550e8400-e29b-41d4-a716-446655440002',
                    '550e8400-e29b-41d4-a716-446655440003', '550e8400-e29b-41d4-a716-446655440004');
