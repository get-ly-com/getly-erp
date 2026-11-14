-- Run after supabase-migration-055.
-- Trading desk: a watchlist per company and an order book on top of the Portfolio trades.
-- * Orders are recorded in Get-ly only. Nothing is ever sent to a broker.
-- * A market order fills at once at the live price the screen sends, through
--   treasury.record_trade, so positions, average cost and the oversell check are exactly the
--   Portfolio ones.
-- * A limit order stays open. Each price refresh on the screen calls desk_fill_order with the
--   latest price; the database checks again that the price crosses the limit, is close to it,
--   and that the US market is open, before it records the trade.
-- * Cancel works on open orders only. A limit sell that can no longer be filled (the shares were
--   sold another way) is cancelled with the reason instead of failing on every refresh.

CREATE TABLE treasury.desk_watchlist (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  symbol TEXT NOT NULL CHECK (symbol ~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$'),
  added_by UUID,
  added_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, symbol)
);

CREATE TABLE treasury.desk_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  symbol TEXT NOT NULL CHECK (symbol ~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$'),
  name TEXT CHECK (char_length(name) <= 160),
  asset_class TEXT CHECK (asset_class IN ('equity', 'bond', 'cash', 'alternative')),
  side TEXT NOT NULL CHECK (side IN ('buy', 'sell')),
  order_type TEXT NOT NULL CHECK (order_type IN ('market', 'limit')),
  quantity NUMERIC(18, 6) NOT NULL CHECK (quantity > 0),
  limit_price NUMERIC(18, 6) CHECK (limit_price > 0),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'filled', 'cancelled')),
  fill_price NUMERIC(18, 6) CHECK (fill_price > 0),
  filled_at TIMESTAMPTZ,
  trade_id UUID REFERENCES treasury.trades(id) ON DELETE SET NULL,
  cancelled_at TIMESTAMPTZ,
  cancel_reason TEXT CHECK (char_length(cancel_reason) <= 300),
  note TEXT CHECK (char_length(note) <= 300),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (order_type = 'market' OR limit_price IS NOT NULL),
  CHECK (status <> 'filled' OR fill_price IS NOT NULL)
);
CREATE INDEX idx_treasury_desk_orders_tenant ON treasury.desk_orders (tenant_id, status, created_at DESC);
CREATE INDEX idx_treasury_desk_orders_trade ON treasury.desk_orders (trade_id);

ALTER TABLE treasury.desk_watchlist ENABLE ROW LEVEL SECURITY;
ALTER TABLE treasury.desk_orders ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON treasury.desk_watchlist FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON treasury.desk_orders FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON treasury.desk_watchlist, treasury.desk_orders TO authenticated;

-- US stock market regular hours, 9:30 to 16:00 New York time on weekdays. Exchange holidays are
-- not known here; on those days Yahoo's quote time stops moving and the screen shows closed.
CREATE FUNCTION treasury.desk_market_open()
RETURNS BOOLEAN
LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT extract(isodow FROM now() AT TIME ZONE 'America/New_York') < 6
     AND (now() AT TIME ZONE 'America/New_York')::time >= time '09:30'
     AND (now() AT TIME ZONE 'America/New_York')::time < time '16:00';
$$;

-- Everything the Trading desk needs in one call
CREATE FUNCTION treasury.desk(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM treasury.require_reader(p_tenant);
  RETURN json_build_object(
    'portfolio', treasury.portfolio(p_tenant),
    'market_open', treasury.desk_market_open(),
    'watchlist', coalesce((
      SELECT json_agg(json_build_object('symbol', w.symbol, 'added_at', w.added_at) ORDER BY w.added_at, w.symbol)
      FROM treasury.desk_watchlist w WHERE w.tenant_id = p_tenant
    ), '[]'::json),
    'orders', coalesce((
      SELECT json_agg(o ORDER BY (o.status = 'open') DESC, o.created_at DESC)
      FROM (SELECT id, symbol, name, side, order_type, quantity, limit_price, status, fill_price, filled_at,
                   trade_id, cancelled_at, cancel_reason, note, created_at
            FROM treasury.desk_orders WHERE tenant_id = p_tenant ORDER BY (status = 'open') DESC, created_at DESC LIMIT 200) o
    ), '[]'::json)
  );
END;
$$;

CREATE FUNCTION treasury.desk_watch_add(p_tenant UUID, p_symbol TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_symbol TEXT := upper(btrim(coalesce(p_symbol, '')));
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_symbol !~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$' THEN RAISE EXCEPTION 'Enter a ticker, for example NVDA'; END IF;
  IF EXISTS (SELECT 1 FROM treasury.desk_watchlist WHERE tenant_id = p_tenant AND symbol = v_symbol) THEN
    RAISE EXCEPTION '% is already on the watchlist', v_symbol;
  END IF;
  IF (SELECT count(*) FROM treasury.desk_watchlist WHERE tenant_id = p_tenant) >= 25 THEN
    RAISE EXCEPTION 'The watchlist holds up to 25 tickers. Remove one first.';
  END IF;
  INSERT INTO treasury.desk_watchlist (tenant_id, symbol, added_by) VALUES (p_tenant, v_symbol, auth.uid());
END;
$$;

CREATE FUNCTION treasury.desk_watch_remove(p_tenant UUID, p_symbol TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM treasury.desk_watchlist WHERE tenant_id = p_tenant AND symbol = upper(btrim(coalesce(p_symbol, '')));
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

-- p_data: {symbol, side, order_type, quantity, limit_price, price (live price, market orders), name, asset_class, note}
-- Returns the order with its status: a market order comes back filled, a limit order open.
CREATE FUNCTION treasury.desk_place_order(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_trade UUID;
  v_symbol TEXT := upper(btrim(coalesce(p_data->>'symbol', '')));
  v_side TEXT := coalesce(nullif(p_data->>'side', ''), 'buy');
  v_type TEXT := coalesce(nullif(p_data->>'order_type', ''), 'market');
  v_qty NUMERIC := nullif(p_data->>'quantity', '')::numeric;
  v_limit NUMERIC := nullif(p_data->>'limit_price', '')::numeric;
  v_price NUMERIC := nullif(p_data->>'price', '')::numeric;
  v_name TEXT := nullif(left(btrim(coalesce(p_data->>'name', '')), 160), '');
  v_class TEXT := nullif(p_data->>'asset_class', '');
  v_note TEXT := left(nullif(btrim(coalesce(p_data->>'note', '')), ''), 300);
  v_held NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_symbol !~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$' THEN RAISE EXCEPTION 'Enter a ticker, for example NVDA'; END IF;
  IF v_side NOT IN ('buy', 'sell') THEN RAISE EXCEPTION 'Choose buy or sell'; END IF;
  IF v_type NOT IN ('market', 'limit') THEN RAISE EXCEPTION 'Choose a market or limit order'; END IF;
  IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Enter a quantity above zero'; END IF;
  IF v_class IS NOT NULL AND v_class NOT IN ('equity', 'bond', 'cash', 'alternative') THEN RAISE EXCEPTION 'Choose an asset class'; END IF;

  IF v_side = 'sell' THEN
    SELECT p.quantity INTO v_held FROM treasury.positions_on(p_tenant) p WHERE p.symbol = v_symbol;
    IF coalesce(v_held, 0) <= 0 THEN RAISE EXCEPTION 'You don''t hold %', v_symbol; END IF;
    IF v_qty > v_held + 0.0000001 THEN
      RAISE EXCEPTION 'You hold % %, so you can''t sell %', trim_scale(v_held), v_symbol, trim_scale(v_qty);
    END IF;
  END IF;

  IF v_type = 'limit' THEN
    IF v_limit IS NULL OR v_limit <= 0 THEN RAISE EXCEPTION 'Enter a limit price above zero'; END IF;
    INSERT INTO treasury.desk_orders (tenant_id, symbol, name, asset_class, side, order_type, quantity, limit_price, note, created_by)
    VALUES (p_tenant, v_symbol, v_name, v_class, v_side, 'limit', v_qty, v_limit, v_note, auth.uid())
    RETURNING id INTO v_id;
    RETURN json_build_object('id', v_id, 'status', 'open');
  END IF;

  IF v_price IS NULL OR v_price <= 0 THEN RAISE EXCEPTION 'There''s no live price for %, so a market order can''t fill. Try again in a minute.', v_symbol; END IF;
  -- The same rules as a trade recorded on Portfolio, including the oversell check
  v_trade := treasury.record_trade(p_tenant, jsonb_build_object(
    'symbol', v_symbol, 'side', v_side, 'quantity', v_qty, 'price', v_price, 'fees', 0, 'trade_date', current_date,
    'name', v_name, 'asset_class', v_class, 'note', coalesce(v_note, 'Market order on the trading desk')));
  INSERT INTO treasury.desk_orders (tenant_id, symbol, name, asset_class, side, order_type, quantity, status, fill_price, filled_at, trade_id, note, created_by)
  VALUES (p_tenant, v_symbol, v_name, v_class, v_side, 'market', v_qty, 'filled', v_price, now(), v_trade, v_note, auth.uid())
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'status', 'filled', 'fill_price', v_price, 'trade_id', v_trade);
END;
$$;

-- Fills an open limit order at p_price, the latest live price, if it is a fair fill:
-- the market is open, the price is at or better than the limit, and within 20% of it
-- (a price further away is more likely a bad quote than a real fill).
-- Returns {status: 'filled' | 'open' | 'cancelled', ...}; 'open' means not filled yet.
CREATE FUNCTION treasury.desk_fill_order(p_tenant UUID, p_id UUID, p_price NUMERIC)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  o treasury.desk_orders;
  v_trade UUID;
  v_reason TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM treasury.desk_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF o.status <> 'open' THEN RETURN json_build_object('status', o.status, 'fill_price', o.fill_price); END IF;
  IF p_price IS NULL OR p_price <= 0 THEN RAISE EXCEPTION 'Enter the price per share'; END IF;
  IF NOT treasury.desk_market_open() THEN
    RETURN json_build_object('status', 'open', 'reason', 'The market is closed');
  END IF;
  IF (o.side = 'buy' AND p_price > o.limit_price) OR (o.side = 'sell' AND p_price < o.limit_price) THEN
    RETURN json_build_object('status', 'open', 'reason', 'The price hasn''t reached the limit');
  END IF;
  IF abs(p_price - o.limit_price) > o.limit_price * 0.2 THEN
    RAISE EXCEPTION 'That price is more than 20%% away from the limit of %, so the order wasn''t filled. It stays open.', round(o.limit_price, 2);
  END IF;

  BEGIN
    v_trade := treasury.record_trade(p_tenant, jsonb_build_object(
      'symbol', o.symbol, 'side', o.side, 'quantity', o.quantity, 'price', p_price, 'fees', 0, 'trade_date', current_date,
      'name', o.name, 'asset_class', o.asset_class,
      'note', coalesce(o.note, 'Limit order on the trading desk, limit ' || trim_scale(o.limit_price))));
  EXCEPTION WHEN raise_exception THEN
    -- For example the shares were sold another way since the order was placed
    GET STACKED DIAGNOSTICS v_reason = MESSAGE_TEXT;
    UPDATE treasury.desk_orders SET status = 'cancelled', cancelled_at = now(), cancel_reason = left('Couldn''t fill: ' || v_reason, 300)
    WHERE id = o.id;
    RETURN json_build_object('status', 'cancelled', 'reason', v_reason);
  END;

  UPDATE treasury.desk_orders SET status = 'filled', fill_price = p_price, filled_at = now(), trade_id = v_trade WHERE id = o.id;
  RETURN json_build_object('status', 'filled', 'fill_price', p_price, 'trade_id', v_trade);
END;
$$;

CREATE FUNCTION treasury.desk_cancel_order(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_status TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT status INTO v_status FROM treasury.desk_orders WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status = 'filled' THEN RAISE EXCEPTION 'This order has already filled. Delete the trade on Portfolio to undo it.'; END IF;
  IF v_status = 'cancelled' THEN RAISE EXCEPTION 'This order is already cancelled'; END IF;
  UPDATE treasury.desk_orders SET status = 'cancelled', cancelled_at = now(), cancel_reason = 'Cancelled' WHERE id = p_id;
END;
$$;

REVOKE ALL ON FUNCTION treasury.desk_market_open(), treasury.desk(UUID), treasury.desk_watch_add(UUID, TEXT),
  treasury.desk_watch_remove(UUID, TEXT), treasury.desk_place_order(UUID, JSONB), treasury.desk_fill_order(UUID, UUID, NUMERIC),
  treasury.desk_cancel_order(UUID, UUID) FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.desk_market_open(), treasury.desk(UUID), treasury.desk_watch_add(UUID, TEXT),
  treasury.desk_watch_remove(UUID, TEXT), treasury.desk_place_order(UUID, JSONB), treasury.desk_fill_order(UUID, UUID, NUMERIC),
  treasury.desk_cancel_order(UUID, UUID) TO authenticated;
NOTIFY pgrst, 'reload schema';

-- Demo company (Northwind Supplies): a watchlist, one open limit order a little under the market,
-- one cancelled order, and the September AAPL sale shown as a filled limit order. Then the demo
-- snapshot gets these two tables so a demo reset puts them back.
INSERT INTO treasury.desk_watchlist (tenant_id, symbol, added_at)
SELECT '57ac5e69-0b2e-45da-98b1-fb99e77f1d74', s, timestamptz '2026-10-01 14:00+00' + (n || ' minutes')::interval
FROM unnest(ARRAY['NVDA', 'AMZN', 'GOOGL', 'JPM', 'TLT']) WITH ORDINALITY AS w(s, n)
WHERE EXISTS (SELECT 1 FROM public.tenants WHERE id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74');

INSERT INTO treasury.desk_orders (tenant_id, symbol, name, asset_class, side, order_type, quantity, limit_price, status,
  fill_price, filled_at, trade_id, cancelled_at, cancel_reason, note, created_at)
SELECT '57ac5e69-0b2e-45da-98b1-fb99e77f1d74', v.* FROM (VALUES
  ('NVDA', 'NVIDIA Corporation', 'equity', 'buy', 'limit', 10::numeric, 175::numeric, 'open', NULL::numeric, NULL::timestamptz, NULL::uuid,
    NULL::timestamptz, NULL, 'Start a position if it dips to 175', timestamptz '2026-11-05 15:10+00'),
  ('MSFT', 'Microsoft Corporation', 'equity', 'sell', 'limit', 5, 560, 'cancelled', NULL, NULL, NULL,
    timestamptz '2026-10-29 18:30+00', 'Cancelled', 'Trim at 560', timestamptz '2026-10-20 14:45+00'),
  ('AAPL', 'Apple Inc.', 'equity', 'sell', 'limit', 10, 325, 'filled', 325.13, timestamptz '2026-09-01 14:32+00',
    (SELECT id FROM treasury.trades WHERE id = 'bbf07fab-b61a-4b3a-a6ad-93163fa5759f'),
    NULL, NULL, 'Took some profit', timestamptz '2026-08-27 15:00+00')
) AS v(symbol, name, asset_class, side, order_type, quantity, limit_price, status, fill_price, filled_at, trade_id, cancelled_at, cancel_reason, note, created_at)
WHERE EXISTS (SELECT 1 FROM public.tenants WHERE id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74');

DELETE FROM demo.snapshot WHERE tbl IN ('treasury.desk_watchlist'::regclass, 'treasury.desk_orders'::regclass);
INSERT INTO demo.snapshot
SELECT 'treasury.desk_watchlist'::regclass, jsonb_agg(to_jsonb(x)) FROM treasury.desk_watchlist x
WHERE tenant_id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74' HAVING count(*) > 0;
INSERT INTO demo.snapshot
SELECT 'treasury.desk_orders'::regclass, jsonb_agg(to_jsonb(x)) FROM treasury.desk_orders x
WHERE tenant_id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74' HAVING count(*) > 0;
