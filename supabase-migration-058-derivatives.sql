-- Run after supabase-migration-055.
-- Derivatives: equity options the company holds or has written, kept per company.
-- * Each row is one option position: ticker, call or put, long (bought) or short (written),
--   number of contracts, shares per contract, strike, expiry and the premium per share.
-- * Positions are valued live in the app (Black-Scholes on the live price, realised volatility and
--   the Treasury curve), so nothing here goes stale.
-- * treasury.deriv_book also returns the FX forwards (treasury.hedges) and the shares the company
--   holds (treasury.positions_on), so the screen loads with one call.
-- Everyone in the company can read; viewers can't change anything (accounting.require_member).

CREATE TABLE treasury.deriv_positions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  symbol TEXT NOT NULL CHECK (symbol ~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$'),
  option_type TEXT NOT NULL CHECK (option_type IN ('call', 'put')),
  -- long: the company bought the option and paid the premium. short: it wrote the option and received it.
  side TEXT NOT NULL CHECK (side IN ('long', 'short')),
  contracts NUMERIC(14, 4) NOT NULL CHECK (contracts > 0),
  multiplier INTEGER NOT NULL DEFAULT 100 CHECK (multiplier BETWEEN 1 AND 10000),
  strike NUMERIC(18, 6) NOT NULL CHECK (strike > 0),
  expiry DATE NOT NULL,
  -- Per share, in the base currency
  premium NUMERIC(18, 6) NOT NULL CHECK (premium >= 0),
  trade_date DATE NOT NULL,
  note TEXT CHECK (char_length(note) <= 300),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (expiry >= trade_date)
);
CREATE INDEX idx_treasury_deriv_positions_tenant ON treasury.deriv_positions (tenant_id, expiry);

ALTER TABLE treasury.deriv_positions ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON treasury.deriv_positions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON treasury.deriv_positions TO authenticated;

CREATE FUNCTION treasury.deriv_book(p_tenant UUID)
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
    'positions', coalesce((
      SELECT json_agg(json_build_object(
        'id', d.id, 'symbol', d.symbol, 'option_type', d.option_type, 'side', d.side,
        'contracts', d.contracts, 'multiplier', d.multiplier, 'strike', d.strike, 'expiry', d.expiry,
        'premium', d.premium, 'trade_date', d.trade_date, 'note', d.note
      ) ORDER BY d.expiry, d.symbol, d.strike)
      FROM treasury.deriv_positions d WHERE d.tenant_id = p_tenant
    ), '[]'::json),
    'forwards', coalesce((
      SELECT json_agg(json_build_object(
        'id', h.id, 'currency', h.currency, 'side', h.side, 'notional', h.notional,
        'contract_rate', h.contract_rate, 'value_date', h.value_date, 'counterparty', h.counterparty
      ) ORDER BY h.value_date)
      FROM treasury.hedges h WHERE h.tenant_id = p_tenant
    ), '[]'::json),
    'holdings', coalesce((
      SELECT json_agg(json_build_object(
        'symbol', p.symbol, 'name', sec.name, 'asset_class', sec.asset_class, 'quantity', round(p.quantity, 6)
      ) ORDER BY p.cost DESC)
      FROM treasury.positions_on(p_tenant) p
      JOIN treasury.securities sec ON sec.tenant_id = p_tenant AND sec.symbol = p.symbol
      WHERE p.quantity > 0
    ), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- p_id NULL adds a position, otherwise it changes that one
CREATE FUNCTION treasury.deriv_save_position(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_symbol TEXT := upper(btrim(coalesce(p_data->>'symbol', '')));
  v_type TEXT := nullif(p_data->>'option_type', '');
  v_side TEXT := coalesce(nullif(p_data->>'side', ''), 'long');
  v_contracts NUMERIC := nullif(p_data->>'contracts', '')::numeric;
  v_mult INTEGER := coalesce(nullif(p_data->>'multiplier', '')::integer, 100);
  v_strike NUMERIC := nullif(p_data->>'strike', '')::numeric;
  v_expiry DATE := nullif(p_data->>'expiry', '')::date;
  v_premium NUMERIC := nullif(p_data->>'premium', '')::numeric;
  v_trade DATE := coalesce(nullif(p_data->>'trade_date', '')::date, current_date);
  v_note TEXT := left(nullif(btrim(coalesce(p_data->>'note', '')), ''), 300);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_symbol !~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$' THEN RAISE EXCEPTION 'Enter a ticker, for example AAPL'; END IF;
  IF v_type IS NULL OR v_type NOT IN ('call', 'put') THEN RAISE EXCEPTION 'Choose call or put'; END IF;
  IF v_side NOT IN ('long', 'short') THEN RAISE EXCEPTION 'Choose bought or written'; END IF;
  IF v_contracts IS NULL OR v_contracts <= 0 THEN RAISE EXCEPTION 'Enter the number of contracts'; END IF;
  IF v_mult < 1 OR v_mult > 10000 THEN RAISE EXCEPTION 'Shares per contract must be between 1 and 10,000'; END IF;
  IF v_strike IS NULL OR v_strike <= 0 THEN RAISE EXCEPTION 'Enter the strike price'; END IF;
  IF v_expiry IS NULL THEN RAISE EXCEPTION 'Enter the expiry date'; END IF;
  IF v_premium IS NULL OR v_premium < 0 THEN RAISE EXCEPTION 'Enter the premium per share'; END IF;
  IF v_trade > current_date THEN RAISE EXCEPTION 'The trade date can''t be in the future'; END IF;
  IF v_expiry < v_trade THEN RAISE EXCEPTION 'The expiry can''t be before the trade date'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO treasury.deriv_positions (tenant_id, symbol, option_type, side, contracts, multiplier, strike, expiry, premium, trade_date, note, created_by)
    VALUES (p_tenant, v_symbol, v_type, v_side, v_contracts, v_mult, v_strike, v_expiry, v_premium, v_trade, v_note, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE treasury.deriv_positions SET symbol = v_symbol, option_type = v_type, side = v_side, contracts = v_contracts,
      multiplier = v_mult, strike = v_strike, expiry = v_expiry, premium = v_premium, trade_date = v_trade, note = v_note
    WHERE id = p_id AND tenant_id = p_tenant
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION treasury.deriv_delete_position(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM treasury.deriv_positions WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION treasury.deriv_book(UUID), treasury.deriv_save_position(UUID, UUID, JSONB),
  treasury.deriv_delete_position(UUID, UUID) FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.deriv_book(UUID), treasury.deriv_save_position(UUID, UUID, JSONB),
  treasury.deriv_delete_position(UUID, UUID) TO authenticated;
NOTIFY pgrst, 'reload schema';
