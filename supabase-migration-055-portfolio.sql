-- Run after supabase-migration-054.
-- Portfolio: what the company has invested its spare cash in, worked out from its own trades.
-- * Every buy and sell is recorded in treasury.trades. Positions, average cost and realised gains
--   are worked out from them (average cost method), so nothing can drift out of step.
-- * A sell can't be for more than is held on that date, and deleting a trade that would leave a
--   later sell short is refused.
-- * Each security has an asset class, and the company sets a target weight per class plus a
--   benchmark (SPY by default) for the Portfolio screens.
-- * Prices and history come live from the app's /api/finance/quotes route.

CREATE TABLE treasury.securities (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  symbol TEXT NOT NULL CHECK (symbol ~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$'),
  name TEXT CHECK (char_length(name) <= 160),
  asset_class TEXT NOT NULL DEFAULT 'equity' CHECK (asset_class IN ('equity', 'bond', 'cash', 'alternative')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, symbol)
);

CREATE TABLE treasury.trades (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  symbol TEXT NOT NULL,
  side TEXT NOT NULL CHECK (side IN ('buy', 'sell')),
  quantity NUMERIC(18, 6) NOT NULL CHECK (quantity > 0),
  price NUMERIC(18, 6) NOT NULL CHECK (price > 0),
  fees NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (fees >= 0),
  trade_date DATE NOT NULL,
  note TEXT CHECK (char_length(note) <= 300),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (tenant_id, symbol) REFERENCES treasury.securities (tenant_id, symbol) ON DELETE CASCADE
);
CREATE INDEX idx_treasury_trades_tenant ON treasury.trades (tenant_id, symbol, trade_date);

CREATE TABLE treasury.targets (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  asset_class TEXT NOT NULL CHECK (asset_class IN ('equity', 'bond', 'cash', 'alternative')),
  target_pct NUMERIC(5, 2) NOT NULL CHECK (target_pct BETWEEN 0 AND 100),
  PRIMARY KEY (tenant_id, asset_class)
);

ALTER TABLE treasury.settings ADD COLUMN benchmark TEXT NOT NULL DEFAULT 'SPY' CHECK (benchmark ~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$');

ALTER TABLE treasury.securities ENABLE ROW LEVEL SECURITY;
ALTER TABLE treasury.trades ENABLE ROW LEVEL SECURITY;
ALTER TABLE treasury.targets ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON treasury.securities FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON treasury.trades FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON treasury.targets FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON treasury.securities, treasury.trades, treasury.targets TO authenticated;

-- Positions on a date (or today), by the average cost method. A sell takes cost out at the
-- average cost at that moment; the rest of the sale price, less fees, is the realised gain.
CREATE FUNCTION treasury.positions_on(p_tenant UUID, p_date DATE DEFAULT NULL)
RETURNS TABLE (symbol TEXT, quantity NUMERIC, cost NUMERIC, realised NUMERIC, first_trade DATE, short_on DATE)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t RECORD;
  cur TEXT := NULL;
  q NUMERIC := 0; c NUMERIC := 0; r NUMERIC := 0; f DATE; s DATE;
BEGIN
  FOR t IN
    SELECT tr.symbol, tr.side, tr.quantity, tr.price, tr.fees, tr.trade_date
    FROM treasury.trades tr
    WHERE tr.tenant_id = p_tenant AND (p_date IS NULL OR tr.trade_date <= p_date)
    -- Buys before sells on the same day
    ORDER BY tr.symbol, tr.trade_date, (tr.side = 'sell'), tr.created_at
  LOOP
    IF cur IS DISTINCT FROM t.symbol THEN
      IF cur IS NOT NULL THEN
        symbol := cur; quantity := q; cost := c; realised := r; first_trade := f; short_on := s; RETURN NEXT;
      END IF;
      cur := t.symbol; q := 0; c := 0; r := 0; f := t.trade_date; s := NULL;
    END IF;
    IF t.side = 'buy' THEN
      q := q + t.quantity;
      c := c + t.quantity * t.price + t.fees;
    ELSE
      IF t.quantity > q + 0.0000001 AND s IS NULL THEN s := t.trade_date; END IF;
      IF q > 0 THEN
        r := r + t.quantity * t.price - t.fees - c * least(t.quantity / q, 1);
        c := c - c * least(t.quantity / q, 1);
      END IF;
      q := greatest(q - t.quantity, 0);
    END IF;
  END LOOP;
  IF cur IS NOT NULL THEN
    symbol := cur; quantity := q; cost := c; realised := r; first_trade := f; short_on := s; RETURN NEXT;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION treasury.positions_on(UUID, DATE) FROM public, anon, authenticated;

CREATE FUNCTION treasury.portfolio(p_tenant UUID)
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
    'benchmark', coalesce((SELECT benchmark FROM treasury.settings WHERE tenant_id = p_tenant), 'SPY'),
    'positions', coalesce((
      SELECT json_agg(json_build_object(
        'symbol', p.symbol, 'name', sec.name, 'asset_class', sec.asset_class,
        'quantity', round(p.quantity, 6), 'cost', round(p.cost, 2),
        'avg_cost', CASE WHEN p.quantity > 0 THEN round(p.cost / p.quantity, 6) END,
        'realised', round(p.realised, 2), 'first_trade', p.first_trade
      ) ORDER BY p.cost DESC)
      FROM treasury.positions_on(p_tenant) p
      JOIN treasury.securities sec ON sec.tenant_id = p_tenant AND sec.symbol = p.symbol
    ), '[]'::json),
    'trades', coalesce((
      SELECT json_agg(t ORDER BY t.trade_date DESC, t.created_at DESC)
      FROM (SELECT id, symbol, side, quantity, price, fees, trade_date, note, created_at
            FROM treasury.trades WHERE tenant_id = p_tenant ORDER BY trade_date DESC, created_at DESC LIMIT 300) t
    ), '[]'::json),
    'targets', coalesce((SELECT json_object_agg(asset_class, target_pct) FROM treasury.targets WHERE tenant_id = p_tenant), '{}'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION treasury.record_trade(p_tenant UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_symbol TEXT := upper(btrim(coalesce(p_data->>'symbol', '')));
  v_side TEXT := coalesce(nullif(p_data->>'side', ''), 'buy');
  v_qty NUMERIC := nullif(p_data->>'quantity', '')::numeric;
  v_price NUMERIC := nullif(p_data->>'price', '')::numeric;
  v_fees NUMERIC := coalesce(nullif(p_data->>'fees', '')::numeric, 0);
  v_date DATE := coalesce(nullif(p_data->>'trade_date', '')::date, current_date);
  v_class TEXT := nullif(p_data->>'asset_class', '');
  v_name TEXT := nullif(left(btrim(coalesce(p_data->>'name', '')), 160), '');
  v_short DATE;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_symbol !~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$' THEN RAISE EXCEPTION 'Enter a ticker, for example VTI'; END IF;
  IF v_side NOT IN ('buy', 'sell') THEN RAISE EXCEPTION 'Choose buy or sell'; END IF;
  IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Enter a quantity above zero'; END IF;
  IF v_price IS NULL OR v_price <= 0 THEN RAISE EXCEPTION 'Enter the price per share'; END IF;
  IF v_fees < 0 THEN RAISE EXCEPTION 'Fees can''t be below zero'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The trade date can''t be in the future'; END IF;
  IF v_class IS NOT NULL AND v_class NOT IN ('equity', 'bond', 'cash', 'alternative') THEN RAISE EXCEPTION 'Choose an asset class'; END IF;

  IF NOT EXISTS (SELECT 1 FROM treasury.securities WHERE tenant_id = p_tenant AND symbol = v_symbol) THEN
    IF v_side = 'sell' THEN RAISE EXCEPTION 'You don''t hold %', v_symbol; END IF;
    INSERT INTO treasury.securities (tenant_id, symbol, name, asset_class) VALUES (p_tenant, v_symbol, v_name, coalesce(v_class, 'equity'));
  ELSIF v_name IS NOT NULL THEN
    UPDATE treasury.securities SET name = coalesce(name, v_name) WHERE tenant_id = p_tenant AND symbol = v_symbol;
  END IF;

  INSERT INTO treasury.trades (tenant_id, symbol, side, quantity, price, fees, trade_date, note, created_by)
  VALUES (p_tenant, v_symbol, v_side, v_qty, v_price, round(v_fees, 2), v_date, left(nullif(btrim(coalesce(p_data->>'note', '')), ''), 300), auth.uid())
  RETURNING id INTO v_id;

  SELECT p.short_on INTO v_short FROM treasury.positions_on(p_tenant) p WHERE p.symbol = v_symbol;
  IF v_short IS NOT NULL THEN
    RAISE EXCEPTION 'That sells more % than you held on %', v_symbol, to_char(v_short, 'DD Mon YYYY');
  END IF;
  RETURN v_id;
END;
$$;

CREATE FUNCTION treasury.delete_trade(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_symbol TEXT;
  v_short DATE;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM treasury.trades WHERE id = p_id AND tenant_id = p_tenant RETURNING symbol INTO v_symbol;
  IF v_symbol IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT p.short_on INTO v_short FROM treasury.positions_on(p_tenant) p WHERE p.symbol = v_symbol;
  IF v_short IS NOT NULL THEN
    RAISE EXCEPTION 'Deleting it would leave the sale on % selling more than you held. Delete that sale first.', to_char(v_short, 'DD Mon YYYY');
  END IF;
  -- A security with no trades left goes too
  DELETE FROM treasury.securities s WHERE s.tenant_id = p_tenant AND s.symbol = v_symbol
    AND NOT EXISTS (SELECT 1 FROM treasury.trades t WHERE t.tenant_id = p_tenant AND t.symbol = v_symbol);
END;
$$;

CREATE FUNCTION treasury.set_asset_class(p_tenant UUID, p_symbol TEXT, p_class TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_class NOT IN ('equity', 'bond', 'cash', 'alternative') THEN RAISE EXCEPTION 'Choose an asset class'; END IF;
  UPDATE treasury.securities SET asset_class = p_class WHERE tenant_id = p_tenant AND symbol = p_symbol;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- p_targets: {"equity": 50, "bond": 30, "cash": 15, "alternative": 5}, adding up to 100
CREATE FUNCTION treasury.set_targets(p_tenant UUID, p_targets JSONB, p_benchmark TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  total NUMERIC;
  v_bench TEXT := upper(btrim(coalesce(p_benchmark, 'SPY')));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_targets) <> 'object' THEN RAISE EXCEPTION 'Enter the targets'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(p_targets) k WHERE k NOT IN ('equity', 'bond', 'cash', 'alternative')) THEN
    RAISE EXCEPTION 'Choose an asset class';
  END IF;
  SELECT coalesce(sum(value::numeric), 0) INTO total FROM jsonb_each_text(p_targets);
  IF abs(total - 100) > 0.01 THEN RAISE EXCEPTION 'Targets add up to %, not 100%%', round(total, 2) || '%'; END IF;
  IF v_bench !~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$' THEN RAISE EXCEPTION 'Enter a benchmark ticker, for example SPY'; END IF;

  DELETE FROM treasury.targets WHERE tenant_id = p_tenant;
  INSERT INTO treasury.targets (tenant_id, asset_class, target_pct)
    SELECT p_tenant, key, value::numeric FROM jsonb_each_text(p_targets) WHERE value::numeric > 0;
  INSERT INTO treasury.settings (tenant_id, benchmark) VALUES (p_tenant, v_bench)
  ON CONFLICT (tenant_id) DO UPDATE SET benchmark = excluded.benchmark, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION treasury.portfolio(UUID), treasury.record_trade(UUID, JSONB), treasury.delete_trade(UUID, UUID),
  treasury.set_asset_class(UUID, TEXT, TEXT), treasury.set_targets(UUID, JSONB, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.portfolio(UUID), treasury.record_trade(UUID, JSONB), treasury.delete_trade(UUID, UUID),
  treasury.set_asset_class(UUID, TEXT, TEXT), treasury.set_targets(UUID, JSONB, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';
