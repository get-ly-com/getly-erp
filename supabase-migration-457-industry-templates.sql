-- 457: Per-industry starter templates for every industry and sub-industry in core.industry_taxonomy.
-- A template sits on top of its industry pack: the pack brings modules, vocabulary, KPIs, roles and the
-- go-live checklist; the template adds that exact business's starter catalogue, ledger accounts,
-- best practices and three extra go-live steps. Data comes from scripts/industry-templates.py.

CREATE TABLE IF NOT EXISTS core.industry_templates (
  code TEXT PRIMARY KEY REFERENCES core.industry_taxonomy(code) ON DELETE CASCADE,
  tpl JSONB NOT NULL,
  version INT NOT NULL DEFAULT 1,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now());
ALTER TABLE core.industry_templates ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS industry_templates_read ON core.industry_templates;
CREATE POLICY industry_templates_read ON core.industry_templates FOR SELECT TO authenticated USING (true);
GRANT SELECT ON core.industry_templates TO authenticated;

ALTER TABLE core.tenant_industry ADD COLUMN IF NOT EXISTS template TEXT;

-- Loader (service role / SQL editor only): {"<code>": {items, accounts, practices, steps}, ...}
CREATE OR REPLACE FUNCTION core.load_industry_templates(t JSONB)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE n INT;
BEGIN
  INSERT INTO core.industry_templates (code, tpl)
  SELECT e.key, e.value FROM jsonb_each(t) e
  WHERE EXISTS (SELECT 1 FROM core.industry_taxonomy x WHERE x.code = e.key)
  ON CONFLICT (code) DO UPDATE SET tpl = excluded.tpl, version = core.industry_templates.version + 1, updated_at = now()
    WHERE core.industry_templates.tpl IS DISTINCT FROM excluded.tpl;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION core.load_industry_templates(JSONB) FROM PUBLIC, anon, authenticated;

-- Install: the industry pack first, then the template on top. Re-running adds only what is missing.
CREATE OR REPLACE FUNCTION accounting.install_industry_template(p_tenant UUID, p_code TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  tx core.industry_taxonomy; v_pack TEXT; v_tpl JSONB; v_res JSONB;
  a JSONB; i JSONB; v_code INT; v_base INT; v_acc INT := 0; v_items INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO tx FROM core.industry_taxonomy WHERE code = p_code AND level >= 2;
  IF tx.code IS NULL THEN RAISE EXCEPTION 'That industry was not found'; END IF;
  v_pack := coalesce(tx.pack, (SELECT pack FROM core.industry_taxonomy WHERE code = tx.parent));
  IF v_pack IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.industry_packs WHERE code = v_pack) THEN
    RAISE EXCEPTION 'No pack runs this industry yet';
  END IF;
  v_res := accounting.install_industry_pack(p_tenant, v_pack);
  SELECT tpl INTO v_tpl FROM core.industry_templates WHERE code = tx.code;

  IF v_tpl IS NOT NULL THEN
    FOR a IN SELECT * FROM jsonb_array_elements(coalesce(v_tpl->'accounts', '[]')) LOOP
      CONTINUE WHEN a->>'type' NOT IN ('asset', 'liability', 'revenue', 'expense');
      CONTINUE WHEN EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = p_tenant AND lower(x.name) = lower(a->>'name'));
      v_base := CASE a->>'type' WHEN 'asset' THEN 1800 WHEN 'liability' THEN 2800 WHEN 'revenue' THEN 4800 ELSE 6800 END;
      SELECT min(c) INTO v_code FROM generate_series(v_base, v_base + 199) c
       WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = p_tenant AND x.code = c::text);
      CONTINUE WHEN v_code IS NULL;
      INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
      VALUES (p_tenant, v_code::text, left(a->>'name', 120), a->>'type', false, false) ON CONFLICT DO NOTHING;
      v_acc := v_acc + 1;
    END LOOP;

    FOR i IN SELECT * FROM jsonb_array_elements(coalesce(v_tpl->'items', '[]')) LOOP
      CONTINUE WHEN EXISTS (SELECT 1 FROM inventory.items x WHERE x.tenant_id = p_tenant AND lower(x.name) = lower(i->>0));
      INSERT INTO inventory.items (tenant_id, sku, name, price, unit)
      VALUES (p_tenant, 'T-' || upper(left(md5(tx.code || lower(i->>0)), 7)), left(i->>0, 160), 0, nullif(i->>1, ''))
      ON CONFLICT DO NOTHING;
      v_items := v_items + 1;
    END LOOP;
  END IF;

  UPDATE core.tenant_industry SET template = tx.code WHERE tenant_id = p_tenant;
  RETURN v_res || jsonb_build_object('template', tx.name, 'template_accounts', v_acc, 'template_items', v_items,
    'practices', coalesce(jsonb_array_length(v_tpl->'practices'), 0));
END $$;
GRANT EXECUTE ON FUNCTION accounting.install_industry_template(UUID, TEXT) TO authenticated;

-- Fuzzy "type your business" search across all industries, for signup and settings.
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;
CREATE OR REPLACE FUNCTION core.find_industry(p_text TEXT)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH q AS (SELECT lower(btrim(coalesce(p_text, ''))) AS t),
  c AS (
    SELECT x.code, x.name, x.level, p.name AS industry, s.name AS sector, coalesce(x.pack, p.pack) AS pack,
      greatest(extensions.similarity(lower(x.name), q.t), extensions.word_similarity(q.t, lower(x.name || ' ' || coalesce(x.words, ''))),
        CASE WHEN lower(x.name) LIKE '%' || q.t || '%' THEN 0.9 ELSE 0 END) AS score
    FROM core.industry_taxonomy x CROSS JOIN q
    LEFT JOIN core.industry_taxonomy p ON p.code = x.parent
    LEFT JOIN core.industry_taxonomy s ON s.code = p.parent
    WHERE x.level >= 2 AND length(q.t) >= 2)
  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'level', level, 'pack', pack,
      'path', concat_ws(' › ', CASE WHEN level = 3 THEN sector END, industry), 'score', round(score::numeric, 2)) ORDER BY score DESC, level DESC), '[]')
  FROM (SELECT * FROM c WHERE score > 0.25 ORDER BY score DESC, level DESC LIMIT 8) z;
$$;
GRANT EXECUTE ON FUNCTION core.find_industry(TEXT) TO authenticated, anon;

-- Checklist steps 21+ are the template's own steps.
CREATE OR REPLACE FUNCTION core.industry_step(p_tenant uuid, p_step integer, p_done boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_step = -1 THEN
    UPDATE core.tenant_industry SET hidden = p_done WHERE tenant_id = p_tenant;
  ELSIF p_step BETWEEN 0 AND 40 THEN
    UPDATE core.tenant_industry SET done = CASE WHEN p_done
      THEN (SELECT array_agg(DISTINCT x ORDER BY x) FROM unnest(done || p_step::smallint) x)
      ELSE array_remove(done, p_step::smallint) END
    WHERE tenant_id = p_tenant;
  ELSE RAISE EXCEPTION 'Unknown step';
  END IF;
  RETURN core.my_industry(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION core.my_industry(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r RECORD; v_tpl JSONB; v_tname TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT t.code, t.done, t.hidden, t.template, i.name, i.pack INTO r
    FROM core.tenant_industry t JOIN accounting.industry_packs i ON i.code = t.code WHERE t.tenant_id = p_tenant;
  IF r.code IS NULL THEN RETURN jsonb_build_object('code', NULL); END IF;
  IF r.template IS NOT NULL THEN
    SELECT x.name, it.tpl INTO v_tname, v_tpl FROM core.industry_taxonomy x
      LEFT JOIN core.industry_templates it ON it.code = x.code WHERE x.code = r.template;
  END IF;
  RETURN jsonb_build_object('code', r.code, 'name', coalesce(v_tname, r.name), 'pack_name', r.name, 'sector', r.pack->>'sector',
    'template', r.template, 'practices', coalesce(v_tpl->'practices', '[]'),
    'vocabulary', coalesce(r.pack->'vocabulary', '{}'), 'kpis', coalesce(r.pack->'kpis', '[]'),
    'roles', coalesce(r.pack->'roles', '[]'), 'modules', coalesce(r.pack->'modules', '[]'),
    'coming', coalesce(r.pack->'coming', '[]'), 'hidden', r.hidden,
    'checklist', coalesce((
      SELECT jsonb_agg(jsonb_build_object('step', s.step, 'title', s.title, 'href', s.href,
          'manual', s.manual, 'auto', s.auto, 'done', s.manual OR s.auto) ORDER BY s.step)
      FROM (
        SELECT w.n - 1 AS step, w.t AS title, l.href, (w.n - 1)::smallint = ANY (r.done) AS manual,
          coalesce((SELECT core.step_run(p_tenant, c.fn) FROM core.step_checks c
            WHERE c.path = split_part(l.href, '?', 1) AND c.title_key IN (lower(btrim(w.t)), '')
            ORDER BY c.title_key DESC LIMIT 1), false) AS auto
        FROM jsonb_array_elements_text(coalesce(r.pack->'workflows', '[]')) WITH ORDINALITY w(t, n)
        LEFT JOIN LATERAL (SELECT x->>'href' AS href FROM jsonb_array_elements(coalesce(r.pack->'workflow_links', '[]')) x
          WHERE x->>'title' = w.t LIMIT 1) l ON true
        UNION ALL
        SELECT 20 + w.n, w.t, NULL, (20 + w.n)::smallint = ANY (r.done), false
        FROM jsonb_array_elements_text(coalesce(v_tpl->'steps', '[]')) WITH ORDINALITY w(t, n) WHERE w.n <= 20) s), '[]'));
END $$;
