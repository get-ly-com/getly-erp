-- Run after supabase-migration-055.
-- Fixed income: the individual bonds, T-bills and CDs the company owns.
-- * One row per holding in treasury.bond_holdings, with the terms needed to price it properly:
--   coupon, how often it pays, maturity, day count, face amount, and the clean price paid.
-- * spread_bp is the extra yield over Treasuries used to price anything that isn't a Treasury.
-- * Pricing, yields, duration and the rate shock are worked out in the app (frontend/lib/bonds.ts)
--   off the live Treasury curve. Bond ETFs held in the Portfolio (asset class 'bond') are returned
--   alongside so the screen can show the whole fixed income book.

CREATE TABLE treasury.bond_holdings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  -- CUSIP (9 characters) or ISIN (12), optional
  identifier TEXT CHECK (identifier ~ '^([A-Z0-9]{9}|[A-Z]{2}[A-Z0-9]{9}[0-9])$'),
  issuer_type TEXT NOT NULL DEFAULT 'treasury' CHECK (issuer_type IN ('treasury', 'agency', 'corporate', 'municipal', 'cd')),
  rating TEXT CHECK (char_length(rating) <= 10),
  coupon NUMERIC(7, 4) NOT NULL DEFAULT 0 CHECK (coupon BETWEEN 0 AND 30),
  -- Payments a year; 0 pays everything at maturity (T-bills, most CDs)
  frequency SMALLINT NOT NULL DEFAULT 2 CHECK (frequency IN (0, 1, 2, 4, 12)),
  issue_date DATE,
  maturity DATE NOT NULL,
  face NUMERIC(16, 2) NOT NULL CHECK (face > 0),
  purchase_date DATE NOT NULL,
  -- Clean price paid, per 100 of face
  purchase_price NUMERIC(10, 5) NOT NULL CHECK (purchase_price > 0 AND purchase_price < 300),
  day_count TEXT NOT NULL DEFAULT 'act/act' CHECK (day_count IN ('act/act', '30/360', 'act/360', 'act/365')),
  spread_bp NUMERIC(7, 2) NOT NULL DEFAULT 0 CHECK (spread_bp BETWEEN -500 AND 5000),
  notes TEXT CHECK (char_length(notes) <= 500),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (maturity > purchase_date),
  CHECK (issue_date IS NULL OR issue_date <= purchase_date)
);
CREATE INDEX idx_treasury_bond_holdings_tenant ON treasury.bond_holdings (tenant_id, maturity);

ALTER TABLE treasury.bond_holdings ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON treasury.bond_holdings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON treasury.bond_holdings TO authenticated;

-- Everything the Fixed income screens need in one call
CREATE FUNCTION treasury.bond_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM treasury.require_reader(p_tenant);
  SELECT json_build_object(
    'base', accounting.base_currency(p_tenant),
    'as_of', current_date,
    'holdings', coalesce((
      SELECT json_agg(json_build_object(
        'id', b.id, 'name', b.name, 'identifier', b.identifier, 'issuer_type', b.issuer_type, 'rating', b.rating,
        'coupon', b.coupon, 'frequency', b.frequency, 'issue_date', b.issue_date, 'maturity', b.maturity,
        'face', b.face, 'purchase_date', b.purchase_date, 'purchase_price', b.purchase_price,
        'day_count', b.day_count, 'spread_bp', b.spread_bp, 'notes', b.notes
      ) ORDER BY b.maturity, b.name)
      FROM treasury.bond_holdings b WHERE b.tenant_id = p_tenant
    ), '[]'::json),
    -- Bond funds from the Portfolio, priced live on screen
    'etfs', coalesce((
      SELECT json_agg(json_build_object('symbol', p.symbol, 'name', sec.name, 'quantity', round(p.quantity, 6), 'cost', round(p.cost, 2)) ORDER BY p.cost DESC)
      FROM treasury.positions_on(p_tenant) p
      JOIN treasury.securities sec ON sec.tenant_id = p_tenant AND sec.symbol = p.symbol
      WHERE sec.asset_class = 'bond' AND p.quantity > 0
    ), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION treasury.bond_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_name TEXT := nullif(btrim(coalesce(p_data->>'name', '')), '');
  v_ident TEXT := nullif(upper(regexp_replace(coalesce(p_data->>'identifier', ''), '\s', '', 'g')), '');
  v_type TEXT := coalesce(nullif(p_data->>'issuer_type', ''), 'treasury');
  v_rating TEXT := nullif(upper(btrim(coalesce(p_data->>'rating', ''))), '');
  v_coupon NUMERIC := coalesce(nullif(p_data->>'coupon', '')::numeric, 0);
  v_freq INT := coalesce(nullif(p_data->>'frequency', '')::int, 2);
  v_issue DATE := nullif(p_data->>'issue_date', '')::date;
  v_maturity DATE := nullif(p_data->>'maturity', '')::date;
  v_face NUMERIC := nullif(p_data->>'face', '')::numeric;
  v_bought DATE := nullif(p_data->>'purchase_date', '')::date;
  v_price NUMERIC := nullif(p_data->>'purchase_price', '')::numeric;
  v_dc TEXT := coalesce(nullif(p_data->>'day_count', ''), 'act/act');
  v_spread NUMERIC := coalesce(nullif(p_data->>'spread_bp', '')::numeric, 0);
  v_notes TEXT := nullif(btrim(coalesce(p_data->>'notes', '')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_name IS NULL THEN RAISE EXCEPTION 'Enter a name for the holding'; END IF;
  IF v_ident IS NOT NULL AND v_ident !~ '^([A-Z0-9]{9}|[A-Z]{2}[A-Z0-9]{9}[0-9])$' THEN
    RAISE EXCEPTION 'A CUSIP has 9 letters or digits and an ISIN has 12. Leave it blank if you don''t have one.';
  END IF;
  IF v_type NOT IN ('treasury', 'agency', 'corporate', 'municipal', 'cd') THEN RAISE EXCEPTION 'Choose the type of issuer'; END IF;
  IF v_coupon < 0 OR v_coupon > 30 THEN RAISE EXCEPTION 'Enter a coupon between 0%% and 30%%'; END IF;
  IF v_freq NOT IN (0, 1, 2, 4, 12) THEN RAISE EXCEPTION 'Choose how often it pays interest'; END IF;
  IF v_maturity IS NULL THEN RAISE EXCEPTION 'Enter the maturity date'; END IF;
  IF v_face IS NULL OR v_face <= 0 THEN RAISE EXCEPTION 'Enter the face amount'; END IF;
  IF v_bought IS NULL THEN RAISE EXCEPTION 'Enter the date you bought it'; END IF;
  IF v_bought > current_date THEN RAISE EXCEPTION 'The purchase date can''t be in the future'; END IF;
  IF v_maturity <= v_bought THEN RAISE EXCEPTION 'The maturity date must be after the purchase date'; END IF;
  IF v_issue IS NOT NULL AND v_issue > v_bought THEN RAISE EXCEPTION 'The issue date can''t be after the purchase date'; END IF;
  IF v_price IS NULL OR v_price <= 0 OR v_price >= 300 THEN RAISE EXCEPTION 'Enter the price paid per 100 of face, for example 99.25'; END IF;
  IF v_dc NOT IN ('act/act', '30/360', 'act/360', 'act/365') THEN RAISE EXCEPTION 'Choose a day count'; END IF;
  IF v_spread < -500 OR v_spread > 5000 THEN RAISE EXCEPTION 'Enter a spread between -500 and 5,000 basis points'; END IF;
  IF v_type = 'treasury' THEN v_spread := 0; END IF;

  IF p_id IS NULL THEN
    INSERT INTO treasury.bond_holdings (tenant_id, name, identifier, issuer_type, rating, coupon, frequency, issue_date, maturity,
      face, purchase_date, purchase_price, day_count, spread_bp, notes, created_by)
    VALUES (p_tenant, left(v_name, 120), v_ident, v_type, left(v_rating, 10), v_coupon, v_freq, v_issue, v_maturity,
      round(v_face, 2), v_bought, v_price, v_dc, v_spread, left(v_notes, 500), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE treasury.bond_holdings SET name = left(v_name, 120), identifier = v_ident, issuer_type = v_type, rating = left(v_rating, 10),
      coupon = v_coupon, frequency = v_freq, issue_date = v_issue, maturity = v_maturity, face = round(v_face, 2),
      purchase_date = v_bought, purchase_price = v_price, day_count = v_dc, spread_bp = v_spread, notes = left(v_notes, 500), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION treasury.bond_delete(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM treasury.bond_holdings WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION treasury.bond_overview(UUID), treasury.bond_save(UUID, UUID, JSONB), treasury.bond_delete(UUID, UUID) FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.bond_overview(UUID), treasury.bond_save(UUID, UUID, JSONB), treasury.bond_delete(UUID, UUID) TO authenticated;
NOTIFY pgrst, 'reload schema';
