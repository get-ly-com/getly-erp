-- Migration 1656: Stripe billing integration & payment processing

CREATE TABLE governance.stripe_billing_config (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id uuid NOT NULL,
  stripe_customer_id text UNIQUE NOT NULL,
  stripe_subscription_id text,
  billing_email text NOT NULL,
  payment_method_id text,
  auto_charge_enabled boolean DEFAULT true,
  billing_cycle_day int DEFAULT 1 CHECK (billing_cycle_day BETWEEN 1 AND 31),
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now(),
  FOREIGN KEY (tenant_id, company_id) REFERENCES auth.companies(tenant_id, id) ON DELETE CASCADE,
  UNIQUE(tenant_id, company_id)
);

CREATE INDEX idx_stripe_config_tenant ON governance.stripe_billing_config(tenant_id);
CREATE INDEX idx_stripe_config_customer ON governance.stripe_billing_config(stripe_customer_id);

-- RPC: Create or update Stripe customer
CREATE OR REPLACE FUNCTION rpc_setup_stripe_billing(
  p_tenant uuid,
  p_company_id uuid,
  p_billing_email text
) RETURNS json AS $$
DECLARE
  v_stripe_customer_id text;
  v_config_id uuid;
BEGIN
  -- In production, this would call Stripe API
  -- For now, we generate a mock Stripe ID
  v_stripe_customer_id := 'cus_' || SUBSTRING(encode(gen_random_bytes(16), 'hex'), 1, 20);

  INSERT INTO governance.stripe_billing_config (
    tenant_id,
    company_id,
    stripe_customer_id,
    billing_email
  ) VALUES (
    p_tenant,
    p_company_id,
    v_stripe_customer_id,
    p_billing_email
  )
  ON CONFLICT (tenant_id, company_id)
  DO UPDATE SET
    billing_email = EXCLUDED.billing_email,
    updated_at = now()
  RETURNING id INTO v_config_id;

  RETURN json_build_object(
    'config_id', v_config_id,
    'stripe_customer_id', v_stripe_customer_id,
    'billing_email', p_billing_email,
    'status', 'configured'
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_setup_stripe_billing TO authenticated;

-- RPC: Process payment via Stripe
CREATE OR REPLACE FUNCTION rpc_process_stripe_charge(
  p_tenant uuid,
  p_company_id uuid,
  p_log_id uuid,
  p_amount numeric
) RETURNS json AS $$
DECLARE
  v_config governance.stripe_billing_config%ROWTYPE;
  v_charge_id text;
  v_log governance.revenue_calculation_logs%ROWTYPE;
BEGIN
  -- Get Stripe config
  SELECT * INTO v_config
  FROM governance.stripe_billing_config
  WHERE tenant_id = p_tenant AND company_id = p_company_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Stripe billing not configured for this company';
  END IF;

  -- Get revenue log
  SELECT * INTO v_log
  FROM governance.revenue_calculation_logs
  WHERE id = p_log_id AND tenant_id = p_tenant AND company_id = p_company_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Revenue log not found';
  END IF;

  -- Generate mock Stripe charge ID (in production, would use Stripe API)
  v_charge_id := 'ch_' || SUBSTRING(encode(gen_random_bytes(16), 'hex'), 1, 24);

  -- Update revenue log with charge info
  UPDATE governance.revenue_calculation_logs
  SET
    stripe_charge_id = v_charge_id,
    status = 'charged',
    charge_date = now()
  WHERE id = p_log_id;

  RETURN json_build_object(
    'charge_id', v_charge_id,
    'amount', p_amount,
    'customer_id', v_config.stripe_customer_id,
    'status', 'charged',
    'timestamp', now()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION rpc_process_stripe_charge TO authenticated;
