-- 4700: Multi-Currency & FX Rules
-- Auto-convert order amounts to base currency for rule evaluation

CREATE TABLE core_automation.fx_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  currency_from text NOT NULL,
  currency_to text NOT NULL,
  rate numeric(18, 8) NOT NULL,
  source text DEFAULT 'ecb',
  fetched_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT valid_currencies CHECK (currency_from ~ '^[A-Z]{3}$' AND currency_to ~ '^[A-Z]{3}$'),
  UNIQUE (tenant_id, currency_from, currency_to)
);

CREATE INDEX idx_fx_rates_tenant ON core_automation.fx_rates(tenant_id, fetched_at DESC);

CREATE TABLE core_automation.base_currency (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  base_currency text NOT NULL DEFAULT 'USD',
  updated_at timestamptz DEFAULT now()
);

-- Convert any amount to base currency for rule evaluation
CREATE OR REPLACE FUNCTION core_automation.convert_to_base_currency(
  p_tenant_id uuid,
  p_amount numeric,
  p_from_currency text
) RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_base_currency text;
  v_rate numeric;
BEGIN
  SELECT base_currency INTO v_base_currency FROM core_automation.base_currency
   WHERE tenant_id = p_tenant_id;

  IF v_base_currency IS NULL THEN
    v_base_currency := 'USD';
  END IF;

  IF p_from_currency = v_base_currency THEN
    RETURN p_amount;
  END IF;

  SELECT rate INTO v_rate FROM core_automation.fx_rates
   WHERE tenant_id = p_tenant_id
     AND currency_from = p_from_currency
     AND currency_to = v_base_currency
   ORDER BY fetched_at DESC LIMIT 1;

  IF v_rate IS NULL THEN
    RETURN p_amount;
  END IF;

  RETURN round(p_amount * v_rate, 2);
END;
$$;

-- Multi-currency approval rule
CREATE OR REPLACE FUNCTION core_automation.evaluate_multicurrency_rule(
  p_tenant_id uuid,
  p_amount numeric,
  p_currency text,
  p_threshold numeric
) RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_base_amount numeric;
BEGIN
  v_base_amount := core_automation.convert_to_base_currency(p_tenant_id, p_amount, p_currency);
  RETURN v_base_amount <= p_threshold;
END;
$$;

COMMENT ON TABLE core_automation.fx_rates IS 'Live FX rates for multi-currency rules. Auto-fetched daily.';
COMMENT ON FUNCTION core_automation.convert_to_base_currency IS 'Convert order amount to tenant base currency for consistent rule evaluation.';
