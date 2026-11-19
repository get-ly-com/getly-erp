-- 460: Work screens per sub-industry (5,000+). Each level-3 industry in core.industry_taxonomy gets 3-5 record
--   types (same shape as pack->'record_types', see 431) in core.industry_screens. A company gets the screens of
--   its primary, secondary and specialisation industries on /saas/accounting/records, on top of its pack's types.
--   Running totals (balance) now work for item-linked screens too. Data: migration 461 (scripts/industry-screens.py).
-- Additive only.

CREATE TABLE IF NOT EXISTS core.industry_screens (
  code TEXT PRIMARY KEY REFERENCES core.industry_taxonomy(code) ON DELETE CASCADE,
  screens JSONB NOT NULL DEFAULT '[]',
  version INT NOT NULL DEFAULT 1,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE core.industry_screens ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS industry_screens_read ON core.industry_screens;
CREATE POLICY industry_screens_read ON core.industry_screens FOR SELECT TO authenticated USING (true);
GRANT SELECT ON core.industry_screens TO authenticated;

CREATE OR REPLACE FUNCTION core.load_industry_screens(p jsonb) RETURNS int
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  WITH up AS (
    INSERT INTO core.industry_screens (code, screens)
    SELECT k, v FROM jsonb_each(p) e(k, v) WHERE EXISTS (SELECT 1 FROM core.industry_taxonomy WHERE code = k)
    ON CONFLICT (code) DO UPDATE SET screens = excluded.screens, version = core.industry_screens.version + 1, updated_at = now()
      WHERE core.industry_screens.screens IS DISTINCT FROM excluded.screens
    RETURNING 1)
  SELECT count(*)::int FROM up;
$$;
REVOKE ALL ON FUNCTION core.load_industry_screens(jsonb) FROM public, anon, authenticated;

-- Record types for a tenant: industry screens first (primary, then secondary/specialisations), then pack types.
-- A screen code wins over a pack type with the same code.
CREATE OR REPLACE FUNCTION commerce.ir_types(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN coalesce((
    SELECT jsonb_agg(t ORDER BY src, grp, t->>'name') FROM (
      SELECT DISTINCT ON (t->>'code') t, src, grp FROM (
        SELECT rt || jsonb_build_object('pack', x.code, 'pack_name', x.name, 'screen', true) t, c.ord src, x.name grp
        FROM core.tenant_classification tc
        CROSS JOIN LATERAL unnest(ARRAY[tc.primary_code] || coalesce(tc.secondary, '{}') || coalesce(tc.specializations, '{}'))
          WITH ORDINALITY c(code, ord)
        JOIN core.industry_taxonomy x ON x.code = c.code
        JOIN core.industry_screens s ON s.code = c.code
        CROSS JOIN LATERAL jsonb_array_elements(s.screens) rt
        WHERE tc.tenant_id = p_tenant
        UNION ALL
        SELECT rt || jsonb_build_object('pack', ip.code, 'pack_name', ip.name), 100000, ip.name
        FROM accounting.industry_packs ip
        CROSS JOIN LATERAL jsonb_array_elements(coalesce(ip.pack->'record_types', '[]')) rt
        WHERE ip.code IN (SELECT code FROM accounting.tenant_packs WHERE tenant_id = p_tenant AND kind = 'industry'
                          UNION SELECT code FROM core.tenant_industry WHERE tenant_id = p_tenant)
      ) a ORDER BY t->>'code', src) b), '[]');
END $$;

-- Running totals per customer, or per item for item-linked screens. 'in' is optional (pure running total).
CREATE OR REPLACE FUNCTION commerce.ir_balances(p_tenant uuid, p_type text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t jsonb; fin text; fout text;
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  t := commerce.ir_type(p_tenant, p_type);
  IF t IS NULL OR NOT t ? 'balance' THEN RETURN '[]'; END IF;
  fin := t->'balance'->>'out'; fout := t->'balance'->>'in';
  IF t->>'link' = 'item' THEN
    RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('customer_id', i.id, 'customer', i.name, 'balance', b.bal) ORDER BY b.bal DESC)
      FROM (SELECT item_id, sum(coalesce((data->>fin)::numeric, 0) - coalesce((data->>fout)::numeric, 0)) bal
            FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = p_type AND status <> 'cancelled' AND item_id IS NOT NULL
            GROUP BY item_id) b JOIN inventory.items i ON i.id = b.item_id WHERE b.bal <> 0), '[]');
  END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('customer_id', c.id, 'customer', c.name, 'balance', b.bal) ORDER BY b.bal DESC)
    FROM (SELECT customer_id, sum(coalesce((data->>fin)::numeric, 0) - coalesce((data->>fout)::numeric, 0)) bal
          FROM commerce.ir_records WHERE tenant_id = p_tenant AND type_code = p_type AND status <> 'cancelled' AND customer_id IS NOT NULL
          GROUP BY customer_id) b JOIN accounting.customers c ON c.id = b.customer_id WHERE b.bal <> 0), '[]');
END $$;

-- Industry page: add the sub-industry's screens.
CREATE OR REPLACE FUNCTION core.industry_template(p_code text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('code', x.code, 'name', x.name, 'level', x.level, 'naics', x.naics, 'nace', x.nace,
    'industry', p.name, 'industry_code', p.code, 'sector', s.name,
    'pack', coalesce(x.pack, p.pack), 'pack_name', ip.name, 'vocabulary', coalesce(ip.pack->'vocabulary', '{}'),
    'kpis', coalesce(ip.pack->'kpis', '[]'), 'modules', coalesce(ip.pack->'modules', '[]'), 'roles', coalesce(ip.pack->'roles', '[]'),
    'workflows', coalesce(ip.pack->'workflows', '[]'), 'coming', coalesce(ip.pack->'coming', '[]'),
    'tpl', coalesce(t.tpl, '{}'),
    'screens', CASE WHEN x.level = 3 THEN coalesce(sc.screens, '[]') ELSE coalesce((
      SELECT jsonb_agg(jsonb_build_object('code', y.code, 'name', y.name, 'count', jsonb_array_length(z.screens)) ORDER BY y.sort)
      FROM core.industry_taxonomy y JOIN core.industry_screens z ON z.code = y.code WHERE y.parent = x.code), '[]') END,
    'siblings', (SELECT coalesce(jsonb_agg(jsonb_build_object('code', y.code, 'name', y.name) ORDER BY y.sort), '[]')
                 FROM core.industry_taxonomy y WHERE y.parent = x.parent AND y.code <> x.code AND x.level = 3))
  FROM core.industry_taxonomy x
  LEFT JOIN core.industry_taxonomy p ON p.code = x.parent
  LEFT JOIN core.industry_taxonomy s ON s.code = p.parent
  LEFT JOIN accounting.industry_packs ip ON ip.code = coalesce(x.pack, p.pack)
  LEFT JOIN core.industry_templates t ON t.code = x.code
  LEFT JOIN core.industry_screens sc ON sc.code = x.code
  WHERE x.code = p_code AND x.level >= 2;
$$;
