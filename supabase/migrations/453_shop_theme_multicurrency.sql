-- Shop theme editor & multi-currency support
-- Migration 453: Create shop_themes table, add currency field to shop.settings
-- Provides color/font/logo customization and multi-currency pricing conversion
-- Applied: 2026-11-23

CREATE SCHEMA IF NOT EXISTS commerce;
GRANT USAGE ON SCHEMA commerce TO authenticated;

-- Shop themes table: tenant, colors, fonts, logo_url, currency
CREATE TABLE IF NOT EXISTS commerce.shop_themes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  primary_color TEXT NOT NULL DEFAULT '#000000',
  secondary_color TEXT NOT NULL DEFAULT '#FFFFFF',
  accent_color TEXT NOT NULL DEFAULT '#0066CC',
  text_color TEXT NOT NULL DEFAULT '#333333',
  background_color TEXT NOT NULL DEFAULT '#FFFFFF',
  font_family TEXT NOT NULL DEFAULT 'system-ui',
  font_size_base INT NOT NULL DEFAULT 16,
  logo_url TEXT,
  favicon_url TEXT,
  is_active BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, name)
);

-- Shop settings table: main configuration for the online shop
CREATE TABLE IF NOT EXISTS commerce.shop_settings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL UNIQUE REFERENCES public.tenants(id) ON DELETE CASCADE,
  shop_name TEXT,
  slug TEXT UNIQUE,
  enabled BOOLEAN DEFAULT FALSE,
  currency TEXT NOT NULL DEFAULT 'USD',
  base_currency TEXT,
  shipping_fee NUMERIC(12, 2),
  free_shipping_over NUMERIC(12, 2),
  tax_rate_id UUID,
  about TEXT,
  contact_email TEXT,
  pay_on_delivery BOOLEAN DEFAULT TRUE,
  bank_transfer BOOLEAN DEFAULT FALSE,
  bank_details TEXT,
  cash_account_id UUID,
  card_account_id UUID,
  bank_account_id UUID,
  points_per_unit NUMERIC(10, 2) DEFAULT 0,
  point_value NUMERIC(10, 4) DEFAULT 0.01,
  theme_id UUID REFERENCES commerce.shop_themes(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Shop products: inventory for the online shop
CREATE TABLE IF NOT EXISTS commerce.shop_products (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  stock_item_id UUID REFERENCES inventory.items(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  slug TEXT NOT NULL,
  description TEXT,
  image_url TEXT,
  price NUMERIC(12, 2) NOT NULL,
  compare_price NUMERIC(12, 2),
  cost NUMERIC(12, 2),
  currency TEXT DEFAULT 'USD',
  quantity_available INT DEFAULT 0,
  sku TEXT,
  barcode TEXT,
  tags TEXT[],
  is_published BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, slug)
);

-- Currency exchange rates for multi-currency pricing
CREATE TABLE IF NOT EXISTS commerce.currency_rates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  from_currency TEXT NOT NULL,
  to_currency TEXT NOT NULL,
  rate NUMERIC(12, 6) NOT NULL,
  rate_date DATE NOT NULL DEFAULT CURRENT_DATE,
  source TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, from_currency, to_currency, rate_date)
);

-- RLS Policies for shop themes
ALTER TABLE commerce.shop_themes ENABLE ROW LEVEL SECURITY;
CREATE POLICY shop_themes_view ON commerce.shop_themes FOR SELECT
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));
CREATE POLICY shop_themes_insert ON commerce.shop_themes FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY shop_themes_update ON commerce.shop_themes FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY shop_themes_delete ON commerce.shop_themes FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- RLS Policies for shop settings
ALTER TABLE commerce.shop_settings ENABLE ROW LEVEL SECURITY;
CREATE POLICY shop_settings_view ON commerce.shop_settings FOR SELECT
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));
CREATE POLICY shop_settings_update ON commerce.shop_settings FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- RLS Policies for shop products
ALTER TABLE commerce.shop_products ENABLE ROW LEVEL SECURITY;
CREATE POLICY shop_products_view ON commerce.shop_products FOR SELECT
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));
CREATE POLICY shop_products_insert ON commerce.shop_products FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));
CREATE POLICY shop_products_update ON commerce.shop_products FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));
CREATE POLICY shop_products_delete ON commerce.shop_products FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));

-- RLS Policies for currency rates
ALTER TABLE commerce.currency_rates ENABLE ROW LEVEL SECURITY;
CREATE POLICY currency_rates_view ON commerce.currency_rates FOR SELECT
  USING (tenant_id = auth.uid()::uuid OR tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));
CREATE POLICY currency_rates_insert ON commerce.currency_rates FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY currency_rates_update ON commerce.currency_rates FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- Function to get shop settings with related data
CREATE OR REPLACE FUNCTION commerce.get_settings()
  RETURNS TABLE(
    settings JSONB,
    suggested_slug TEXT,
    base_currency TEXT,
    accounts JSONB,
    online_payments BOOLEAN,
    demo BOOLEAN
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  p_tenant UUID;
  v_settings commerce.shop_settings;
  v_base_currency TEXT;
  v_demo BOOLEAN;
BEGIN
  SELECT current_setting('request.jwt.claims')::jsonb->>'sub'::uuid INTO p_tenant;
  IF p_tenant IS NULL THEN
    RAISE EXCEPTION 'Tenant not found';
  END IF;

  SELECT * INTO v_settings FROM commerce.shop_settings WHERE tenant_id = p_tenant;
  IF v_settings.id IS NULL THEN
    INSERT INTO commerce.shop_settings (tenant_id, currency) VALUES (p_tenant, 'USD')
      RETURNING * INTO v_settings;
  END IF;

  v_base_currency := 'USD';
  v_demo := FALSE;

  RETURN QUERY SELECT
    jsonb_build_object(
      'shop_name', v_settings.shop_name,
      'slug', v_settings.slug,
      'enabled', v_settings.enabled,
      'currency', v_settings.currency,
      'shipping_fee', v_settings.shipping_fee,
      'free_shipping_over', v_settings.free_shipping_over,
      'tax_rate_id', v_settings.tax_rate_id,
      'about', v_settings.about,
      'contact_email', v_settings.contact_email,
      'pay_on_delivery', v_settings.pay_on_delivery,
      'bank_transfer', v_settings.bank_transfer,
      'bank_details', v_settings.bank_details,
      'cash_account_id', v_settings.cash_account_id,
      'card_account_id', v_settings.card_account_id,
      'bank_account_id', v_settings.bank_account_id,
      'points_per_unit', v_settings.points_per_unit,
      'point_value', v_settings.point_value
    ),
    COALESCE(v_settings.slug, 'shop-' || substring(p_tenant::text, 1, 8)),
    v_base_currency,
    '[]'::JSONB,
    FALSE,
    v_demo;
END;
$function$;

-- Function to save shop settings
CREATE OR REPLACE FUNCTION commerce.save_settings(p_data JSONB)
  RETURNS TABLE(
    settings JSONB,
    suggested_slug TEXT,
    base_currency TEXT,
    accounts JSONB,
    online_payments BOOLEAN,
    demo BOOLEAN
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  p_tenant UUID;
  v_updated BOOLEAN;
BEGIN
  SELECT current_setting('request.jwt.claims')::jsonb->>'sub'::uuid INTO p_tenant;
  IF p_tenant IS NULL THEN
    RAISE EXCEPTION 'Tenant not found';
  END IF;

  UPDATE commerce.shop_settings SET
    shop_name = COALESCE(p_data->>'shop_name', shop_name),
    slug = COALESCE(p_data->>'slug', slug),
    enabled = COALESCE((p_data->>'enabled')::BOOLEAN, enabled),
    currency = COALESCE(p_data->>'currency', currency),
    shipping_fee = COALESCE((p_data->>'shipping_fee')::NUMERIC, shipping_fee),
    free_shipping_over = COALESCE((p_data->>'free_shipping_over')::NUMERIC, free_shipping_over),
    tax_rate_id = COALESCE((p_data->>'tax_rate_id')::UUID, tax_rate_id),
    about = COALESCE(p_data->>'about', about),
    contact_email = COALESCE(p_data->>'contact_email', contact_email),
    pay_on_delivery = COALESCE((p_data->>'pay_on_delivery')::BOOLEAN, pay_on_delivery),
    bank_transfer = COALESCE((p_data->>'bank_transfer')::BOOLEAN, bank_transfer),
    bank_details = COALESCE(p_data->>'bank_details', bank_details),
    cash_account_id = COALESCE((p_data->>'cash_account_id')::UUID, cash_account_id),
    card_account_id = COALESCE((p_data->>'card_account_id')::UUID, card_account_id),
    bank_account_id = COALESCE((p_data->>'bank_account_id')::UUID, bank_account_id),
    points_per_unit = COALESCE((p_data->>'points_per_unit')::NUMERIC, points_per_unit),
    point_value = COALESCE((p_data->>'point_value')::NUMERIC, point_value),
    updated_at = NOW()
  WHERE tenant_id = p_tenant;

  RETURN QUERY SELECT * FROM commerce.get_settings();
END;
$function$;

-- Function to get shop theme for display
CREATE OR REPLACE FUNCTION commerce.get_theme(p_tenant UUID DEFAULT NULL)
  RETURNS TABLE(
    id UUID,
    name TEXT,
    colors JSONB,
    fonts JSONB,
    logo_url TEXT,
    favicon_url TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_tenant UUID;
  v_theme commerce.shop_themes;
BEGIN
  IF p_tenant IS NULL THEN
    SELECT current_setting('request.jwt.claims')::jsonb->>'sub'::uuid INTO v_tenant;
  ELSE
    v_tenant := p_tenant;
  END IF;

  SELECT * INTO v_theme FROM commerce.shop_themes
    WHERE tenant_id = v_tenant AND is_active = TRUE
    LIMIT 1;

  IF v_theme.id IS NULL THEN
    SELECT * INTO v_theme FROM commerce.shop_themes
      WHERE tenant_id = v_tenant
      ORDER BY created_at DESC
      LIMIT 1;
  END IF;

  IF v_theme.id IS NULL THEN
    INSERT INTO commerce.shop_themes (tenant_id, name) VALUES (v_tenant, 'Default')
      RETURNING * INTO v_theme;
  END IF;

  RETURN QUERY SELECT
    v_theme.id,
    v_theme.name,
    jsonb_build_object(
      'primary', v_theme.primary_color,
      'secondary', v_theme.secondary_color,
      'accent', v_theme.accent_color,
      'text', v_theme.text_color,
      'background', v_theme.background_color
    ),
    jsonb_build_object(
      'family', v_theme.font_family,
      'baseSize', v_theme.font_size_base
    ),
    v_theme.logo_url,
    v_theme.favicon_url;
END;
$function$;

-- Function to save shop theme
CREATE OR REPLACE FUNCTION commerce.save_theme(p_data JSONB)
  RETURNS TABLE(
    id UUID,
    name TEXT,
    colors JSONB,
    fonts JSONB,
    logo_url TEXT,
    favicon_url TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  p_tenant UUID;
  v_theme_id UUID;
BEGIN
  SELECT current_setting('request.jwt.claims')::jsonb->>'sub'::uuid INTO p_tenant;
  IF p_tenant IS NULL THEN
    RAISE EXCEPTION 'Tenant not found';
  END IF;

  IF p_data->>'id' IS NOT NULL AND (p_data->>'id')::UUID IS NOT NULL THEN
    v_theme_id := (p_data->>'id')::UUID;
    UPDATE commerce.shop_themes SET
      name = COALESCE(p_data->>'name', name),
      primary_color = COALESCE(p_data->'colors'->>'primary', primary_color),
      secondary_color = COALESCE(p_data->'colors'->>'secondary', secondary_color),
      accent_color = COALESCE(p_data->'colors'->>'accent', accent_color),
      text_color = COALESCE(p_data->'colors'->>'text', text_color),
      background_color = COALESCE(p_data->'colors'->>'background', background_color),
      font_family = COALESCE(p_data->'fonts'->>'family', font_family),
      font_size_base = COALESCE((p_data->'fonts'->>'baseSize')::INT, font_size_base),
      logo_url = COALESCE(p_data->>'logo_url', logo_url),
      favicon_url = COALESCE(p_data->>'favicon_url', favicon_url),
      updated_at = NOW()
    WHERE id = v_theme_id AND tenant_id = p_tenant;
  ELSE
    INSERT INTO commerce.shop_themes (
      tenant_id, name,
      primary_color, secondary_color, accent_color, text_color, background_color,
      font_family, font_size_base, logo_url, favicon_url
    ) VALUES (
      p_tenant, p_data->>'name',
      p_data->'colors'->>'primary', p_data->'colors'->>'secondary',
      p_data->'colors'->>'accent', p_data->'colors'->>'text',
      p_data->'colors'->>'background',
      p_data->'fonts'->>'family', (p_data->'fonts'->>'baseSize')::INT,
      p_data->>'logo_url', p_data->>'favicon_url'
    )
    RETURNING id INTO v_theme_id;
  END IF;

  RETURN QUERY SELECT * FROM commerce.get_theme(p_tenant);
END;
$function$;

-- Function to convert prices to different currencies
CREATE OR REPLACE FUNCTION commerce.convert_price(
  p_tenant UUID,
  p_amount NUMERIC,
  p_from_currency TEXT,
  p_to_currency TEXT
)
  RETURNS NUMERIC LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_rate NUMERIC;
BEGIN
  IF p_from_currency = p_to_currency THEN
    RETURN p_amount;
  END IF;

  SELECT rate INTO v_rate FROM commerce.currency_rates
    WHERE tenant_id = p_tenant
      AND from_currency = p_from_currency
      AND to_currency = p_to_currency
    ORDER BY rate_date DESC
    LIMIT 1;

  IF v_rate IS NULL THEN
    RAISE EXCEPTION 'Exchange rate not found for % to %', p_from_currency, p_to_currency;
  END IF;

  RETURN round(p_amount * v_rate, 2);
END;
$function$;

-- Function to update currency exchange rates
CREATE OR REPLACE FUNCTION commerce.update_exchange_rates(
  p_tenant UUID,
  p_from_currency TEXT,
  p_to_currency TEXT,
  p_rate NUMERIC,
  p_source TEXT DEFAULT 'manual'
)
  RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  INSERT INTO commerce.currency_rates (tenant_id, from_currency, to_currency, rate, source)
    VALUES (p_tenant, p_from_currency, p_to_currency, p_rate, p_source)
    ON CONFLICT (tenant_id, from_currency, to_currency, rate_date) DO UPDATE
    SET rate = p_rate, source = p_source, created_at = NOW();

  RETURN TRUE;
END;
$function$;

-- Indexes for better query performance
CREATE INDEX idx_shop_themes_tenant ON commerce.shop_themes(tenant_id);
CREATE INDEX idx_shop_settings_tenant ON commerce.shop_settings(tenant_id);
CREATE INDEX idx_shop_products_tenant ON commerce.shop_products(tenant_id);
CREATE INDEX idx_shop_products_stock_item ON commerce.shop_products(stock_item_id);
CREATE INDEX idx_currency_rates_tenant ON commerce.currency_rates(tenant_id);
CREATE INDEX idx_currency_rates_lookup ON commerce.currency_rates(from_currency, to_currency, rate_date);

GRANT SELECT, INSERT, UPDATE, DELETE ON commerce.shop_themes TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON commerce.shop_settings TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON commerce.shop_products TO authenticated;
GRANT SELECT, INSERT, UPDATE ON commerce.currency_rates TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.get_settings TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.save_settings TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.get_theme TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.save_theme TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.convert_price TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.update_exchange_rates TO authenticated;
