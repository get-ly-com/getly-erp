-- Run after supabase-migration-055.
-- Attribution: the fund used as the benchmark for each asset class.
-- * The Attribution screen measures the portfolio against the company's target weights
--   (treasury.targets). Each asset class in that benchmark is priced by one proxy fund, for
--   example VTI for equities. The company can change them; classes without a row use the defaults.
-- * Returns and attribution are worked out in the app from treasury.trades and live prices.

CREATE TABLE treasury.attr_proxies (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  asset_class TEXT NOT NULL CHECK (asset_class IN ('equity', 'bond', 'cash', 'alternative')),
  symbol TEXT NOT NULL CHECK (symbol ~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$'),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, asset_class)
);

ALTER TABLE treasury.attr_proxies ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON treasury.attr_proxies FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON treasury.attr_proxies TO authenticated;

-- The proxy for every asset class: the company's choice, or the default
CREATE FUNCTION treasury.attribution_proxies(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM treasury.require_reader(p_tenant);
  SELECT json_object_agg(d.asset_class, coalesce(p.symbol, d.symbol)) INTO result
  FROM (VALUES ('equity', 'VTI'), ('bond', 'AGG'), ('cash', 'BIL'), ('alternative', 'GLD')) AS d (asset_class, symbol)
  LEFT JOIN treasury.attr_proxies p ON p.tenant_id = p_tenant AND p.asset_class = d.asset_class;
  RETURN result;
END;
$$;

CREATE FUNCTION treasury.set_attr_proxies(p_tenant UUID, p_proxies JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  bad TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_proxies) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Enter a fund for each asset class'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(p_proxies) k WHERE k NOT IN ('equity', 'bond', 'cash', 'alternative')) THEN
    RAISE EXCEPTION 'Choose an asset class';
  END IF;
  SELECT value INTO bad FROM jsonb_each_text(p_proxies)
   WHERE upper(btrim(value)) !~ '^[A-Z0-9][A-Z0-9.\-^=]{0,14}$' LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION '"%" isn''t a ticker. Enter one like VTI', bad; END IF;

  INSERT INTO treasury.attr_proxies (tenant_id, asset_class, symbol, updated_by)
    SELECT p_tenant, key, upper(btrim(value)), auth.uid() FROM jsonb_each_text(p_proxies)
  ON CONFLICT (tenant_id, asset_class) DO UPDATE SET symbol = excluded.symbol, updated_by = excluded.updated_by, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION treasury.attribution_proxies(UUID), treasury.set_attr_proxies(UUID, JSONB) FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.attribution_proxies(UUID), treasury.set_attr_proxies(UUID, JSONB) TO authenticated;

-- Demo company: the defaults, written out so they show as the company's choice
INSERT INTO treasury.attr_proxies (tenant_id, asset_class, symbol, updated_by)
SELECT '57ac5e69-0b2e-45da-98b1-fb99e77f1d74', d.asset_class, d.symbol, '684da5d4-b128-4226-b8b8-e191b2544688'
FROM (VALUES ('equity', 'VTI'), ('bond', 'AGG'), ('cash', 'BIL'), ('alternative', 'GLD')) AS d (asset_class, symbol)
WHERE EXISTS (SELECT 1 FROM public.tenants WHERE id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74')
ON CONFLICT DO NOTHING;

DELETE FROM demo.snapshot WHERE tbl = 'treasury.attr_proxies'::regclass;
INSERT INTO demo.snapshot
SELECT 'treasury.attr_proxies'::regclass, jsonb_agg(to_jsonb(x))
FROM treasury.attr_proxies x WHERE tenant_id = '57ac5e69-0b2e-45da-98b1-fb99e77f1d74'
HAVING count(*) > 0;

NOTIFY pgrst, 'reload schema';
