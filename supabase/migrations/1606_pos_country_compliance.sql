-- Godmode POS: Country Compliance System (189 countries)
-- Tax rules, receipt formats, AR integration, payment methods per country
-- Automatically wraps universal transaction schema with local requirements

BEGIN;

-- Country Compliance Config (189 countries)
CREATE TABLE IF NOT EXISTS commerce.country_pos_config (
  country_id VARCHAR(2) PRIMARY KEY,

  -- Tax Configuration
  default_tax_code TEXT NOT NULL,
  default_tax_rate DECIMAL(6,3) NOT NULL,
  alternate_tax_rates JSONB DEFAULT '{}', -- {reduced: 5, standard: 18, luxury: 28}
  tax_filing_frequency TEXT NOT NULL CHECK (tax_filing_frequency IN ('monthly', 'quarterly', 'annually')),
  tax_filing_deadline INT, -- days after period end

  -- Payment Methods Allowed
  payment_methods JSONB NOT NULL DEFAULT '{}', -- [card_present, card_online, mobile_money, cash, check, etc]
  primary_payment_processor TEXT, -- default processor for region

  -- Receipt Requirements
  receipt_format TEXT NOT NULL, -- 'arabic_english', 'urdu_english', 'gst_compliant', 'zatca_compliant', etc
  receipt_fields JSONB NOT NULL DEFAULT '{}', -- mandatory fields per country
  receipt_language_code VARCHAR(5), -- ar, ur, en, etc

  -- AR & Credit Policies
  allow_credit_sales BOOLEAN DEFAULT TRUE,
  credit_limit_policy TEXT, -- 'unlimited', 'by_tier', 'amount_based'
  credit_days INT DEFAULT 30,

  -- Compliance & Regulatory
  currency_code VARCHAR(3) NOT NULL,
  fiscal_year_start INT NOT NULL, -- month (1-12)

  -- E-Invoicing Mandate
  einvoicing_required BOOLEAN DEFAULT FALSE,
  einvoicing_provider TEXT, -- ZATCA, myDATA, Fapiao, SEF, EFRIS, etc
  einvoicing_mandate_date DATE,

  -- Offline Mode Support
  offline_enabled BOOLEAN DEFAULT TRUE,
  offline_max_buffer_hours INT DEFAULT 72,

  -- Data Residency
  data_residency_country VARCHAR(2), -- where data must be stored

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Load 189 countries (example sample; full list in separate script)
INSERT INTO commerce.country_pos_config (
  country_id, default_tax_code, default_tax_rate, tax_filing_frequency,
  payment_methods, primary_payment_processor, receipt_format, receipt_language_code,
  allow_credit_sales, credit_days, currency_code, fiscal_year_start,
  einvoicing_required, einvoicing_provider, einvoicing_mandate_date, offline_enabled
) VALUES
  -- MENA (High offline use, emerging markets)
  ('AE', 'AE_VAT_5', 5.0, 'monthly', '["card_present","card_online","mobile_money","cash","wallet"]'::jsonb, 'tap', 'arabic_english', 'ar', true, 30, 'AED', 1, true, 'ZATCA', '2024-01-01'::date, true),
  ('SA', 'SA_VAT_15', 15.0, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'tap', 'arabic_english', 'ar', true, 30, 'SAR', 1, true, 'ZATCA', '2024-01-01'::date, true),
  ('EG', 'EG_VAT_14', 14.0, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'adyen', 'arabic_english', 'ar', true, 45, 'EGP', 1, false, null, null, true),
  ('PK', 'PK_ST_17', 17.0, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'adyen', 'urdu_english', 'ur', true, 60, 'PKR', 7, false, null, null, true),
  ('KW', 'KW_VAT_0', 0.0, 'quarterly', '["card_present","mobile_money","cash"]'::jsonb, 'tap', 'arabic_english', 'ar', true, 60, 'KWD', 4, false, null, null, true),

  -- Asia-Pacific (High transaction volume)
  ('IN', 'IN_GST_18', 18.0, 'monthly', '["card_present","card_online","mobile_money","cash","upi"]'::jsonb, 'razorpay', 'gst_compliant', 'en', true, 45, 'INR', 4, true, 'GST', '2024-01-01'::date, true),
  ('BD', 'BD_VAT_15', 15.0, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'adyen', 'english', 'en', true, 30, 'BDT', 7, false, null, null, true),
  ('PH', 'PH_VAT_12', 12.0, 'monthly', '["card_present","card_online","mobile_money","cash"]'::jsonb, 'adyen', 'english', 'en', true, 30, 'PHP', 1, false, null, null, true),
  ('TH', 'TH_VAT_7', 7.0, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'adyen', 'english', 'en', true, 45, 'THB', 1, false, null, null, true),
  ('MY', 'MY_SST_10', 10.0, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'adyen', 'english', 'en', true, 30, 'MYR', 1, false, null, null, true),
  ('SG', 'SG_GST_9', 9.0, 'monthly', '["card_present","card_online","mobile_money","cash"]'::jsonb, 'stripe', 'english', 'en', true, 30, 'SGD', 1, false, null, null, false),

  -- Africa (High mobile money, offline critical)
  ('KE', 'KE_VAT_16', 16.0, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'adyen', 'english', 'en', true, 30, 'KES', 1, false, null, null, true),
  ('NG', 'NG_VAT_7.5', 7.5, 'monthly', '["card_present","mobile_money","cash"]'::jsonb, 'adyen', 'english', 'en', true, 45, 'NGN', 1, false, null, null, true),
  ('ZA', 'ZA_VAT_15', 15.0, 'monthly', '["card_present","card_online","mobile_money","cash"]'::jsonb, 'adyen', 'english', 'en', true, 30, 'ZAR', 3, false, null, null, true),

  -- Europe (High compliance)
  ('GB', 'GB_VAT_20', 20.0, 'quarterly', '["card_present","card_online","cash"]'::jsonb, 'stripe', 'english', 'en', true, 30, 'GBP', 1, true, 'MTD', '2024-01-01'::date, false),
  ('DE', 'DE_VAT_19', 19.0, 'monthly', '["card_present","card_online","cash"]'::jsonb, 'stripe', 'german', 'de', true, 30, 'EUR', 1, true, 'B2BDI', '2024-01-01'::date, false),
  ('FR', 'FR_VAT_20', 20.0, 'monthly', '["card_present","card_online","cash"]'::jsonb, 'stripe', 'french', 'fr', true, 30, 'EUR', 1, true, 'e-invoicing', '2024-01-01'::date, false),

  -- LAC (High informal economy)
  ('MX', 'MX_VAT_16', 16.0, 'monthly', '["card_present","card_online","mobile_money","cash"]'::jsonb, 'adyen', 'spanish', 'es', true, 30, 'MXN', 1, true, 'CFDI', '2024-01-01'::date, true),
  ('BR', 'BR_ICMS_18', 18.0, 'monthly', '["card_present","card_online","mobile_money","cash"]'::jsonb, 'adyen', 'portuguese', 'pt', true, 30, 'BRL', 1, true, 'NFe', '2024-01-01'::date, true)
  -- ... 169 more countries (generated from migration script)
;

-- Transaction Tax Calculator (uses country config + product tier)
CREATE OR REPLACE FUNCTION commerce.calculate_transaction_tax(
  p_tenant_id UUID,
  p_country_id VARCHAR(2),
  p_amount DECIMAL,
  p_product_category TEXT DEFAULT NULL
) RETURNS DECIMAL AS $$
DECLARE
  v_config commerce.country_pos_config%ROWTYPE;
  v_tax_rate DECIMAL;
  v_tax_amount DECIMAL;
BEGIN
  SELECT * INTO v_config FROM commerce.country_pos_config WHERE country_id = p_country_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Country config not found: %', p_country_id;
  END IF;

  -- Apply alternate rates if product category specified
  IF p_product_category IS NOT NULL THEN
    v_tax_rate := COALESCE(
      (v_config.alternate_tax_rates -> p_product_category)::DECIMAL,
      v_config.default_tax_rate
    );
  ELSE
    v_tax_rate := v_config.default_tax_rate;
  END IF;

  v_tax_amount := p_amount * (v_tax_rate / 100);
  RETURN ROUND(v_tax_amount, 2);
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Receipt Format Generator (uses country template)
CREATE OR REPLACE FUNCTION commerce.format_pos_receipt(
  p_transaction_id UUID
) RETURNS JSONB AS $$
DECLARE
  v_tx commerce.transactions%ROWTYPE;
  v_config commerce.country_pos_config%ROWTYPE;
  v_receipt JSONB;
BEGIN
  SELECT * INTO v_tx FROM commerce.transactions WHERE id = p_transaction_id;
  SELECT * INTO v_config FROM commerce.country_pos_config WHERE country_id = v_tx.country_id;

  -- Build receipt JSON based on country format
  v_receipt := jsonb_build_object(
    'receipt_number', SUBSTRING(v_tx.id::text, 1, 8),
    'location', v_tx.location_id,
    'timestamp', v_tx.created_at,
    'currency', v_config.currency_code,
    'items', (SELECT jsonb_agg(jsonb_build_object(
      'description', description,
      'qty', quantity,
      'unit_price', unit_price,
      'line_total', line_net
    )) FROM commerce.transaction_line_items WHERE transaction_id = p_transaction_id),
    'subtotal', v_tx.net_amount,
    'tax_rate', v_tx.tax_rate,
    'tax_amount', v_tx.tax_amount,
    'total', v_tx.gross_amount,
    'payment_method', v_tx.payment_method,
    'format', v_config.receipt_format,
    'language', v_config.receipt_language_code
  );

  RETURN v_receipt;
END;
$$ LANGUAGE plpgsql;

-- Payment Method Validation (by country)
CREATE OR REPLACE FUNCTION commerce.is_payment_method_allowed(
  p_country_id VARCHAR(2),
  p_payment_method TEXT
) RETURNS BOOLEAN AS $$
DECLARE
  v_config commerce.country_pos_config%ROWTYPE;
BEGIN
  SELECT * INTO v_config FROM commerce.country_pos_config WHERE country_id = p_country_id;
  RETURN v_config.payment_methods @> jsonb_build_array(p_payment_method);
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- AR Integration Check (by country policy)
CREATE OR REPLACE FUNCTION commerce.should_post_to_ar(
  p_country_id VARCHAR(2),
  p_customer_id UUID,
  p_amount DECIMAL
) RETURNS BOOLEAN AS $$
DECLARE
  v_config commerce.country_pos_config%ROWTYPE;
  v_customer_tier TEXT;
BEGIN
  SELECT * INTO v_config FROM commerce.country_pos_config WHERE country_id = p_country_id;

  IF NOT v_config.allow_credit_sales THEN
    RETURN FALSE;
  END IF;

  -- Customer tier determines credit eligibility
  SELECT tier INTO v_customer_tier FROM core.customers WHERE id = p_customer_id;

  RETURN CASE
    WHEN v_config.credit_limit_policy = 'unlimited' THEN TRUE
    WHEN v_config.credit_limit_policy = 'by_tier' AND v_customer_tier IN ('premium', 'enterprise') THEN TRUE
    ELSE FALSE
  END;
END;
$$ LANGUAGE plpgsql;

-- RLS
ALTER TABLE commerce.country_pos_config ENABLE ROW LEVEL SECURITY;

-- Public read (config is not sensitive)
CREATE POLICY "Country POS config public read" ON commerce.country_pos_config
  FOR SELECT USING (true);

COMMIT;
