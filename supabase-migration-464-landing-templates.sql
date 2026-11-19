-- 464: conversion landing page templates per sub-industry, and the block types they use.
-- New blocks: features (benefits grid), steps (how it works), faq (objections), proof (real quotes the
-- owner adds; templates ship it empty with a prompt, never invented reviews), cta (risk-reversal band).

CREATE OR REPLACE FUNCTION marketing.check_page_blocks(p_blocks jsonb)
 RETURNS void LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $function$
DECLARE
  b JSONB;
  it JSONB;
  forms INT := 0;
BEGIN
  IF jsonb_typeof(p_blocks) <> 'array' THEN RAISE EXCEPTION 'The page content is not in the right shape'; END IF;
  IF jsonb_array_length(p_blocks) > 30 THEN RAISE EXCEPTION 'A page can have up to 30 blocks'; END IF;
  FOR b IN SELECT x FROM jsonb_array_elements(p_blocks) x LOOP
    IF coalesce(b->>'type', '') NOT IN ('hero', 'text', 'image', 'form', 'features', 'steps', 'faq', 'proof', 'cta') THEN
      RAISE EXCEPTION 'Unknown block type';
    END IF;
    IF length(coalesce(b->>'heading', '')) > 200 OR length(coalesce(b->>'text', '')) > 5000 THEN
      RAISE EXCEPTION 'Keep headings under 200 characters and text under 5000';
    END IF;
    IF length(coalesce(b->>'button', '')) > 60 THEN RAISE EXCEPTION 'Keep buttons under 60 characters'; END IF;
    IF b->>'type' IN ('hero', 'image') AND nullif(b->>'image', '') IS NOT NULL AND NOT marketing.is_web_link(b->>'image') THEN
      RAISE EXCEPTION 'Each image needs a web address starting with https://';
    END IF;
    IF b->>'type' IN ('features', 'steps', 'faq', 'proof') THEN
      IF jsonb_typeof(coalesce(b->'items', '[]'::jsonb)) <> 'array' OR jsonb_array_length(coalesce(b->'items', '[]'::jsonb)) > 12 THEN
        RAISE EXCEPTION 'A list block holds up to 12 items';
      END IF;
      FOR it IN SELECT x FROM jsonb_array_elements(coalesce(b->'items', '[]'::jsonb)) x LOOP
        IF jsonb_typeof(it) <> 'object' OR length(coalesce(it->>'title', '')) > 200 OR length(coalesce(it->>'text', '')) > 1000 THEN
          RAISE EXCEPTION 'Keep each item title under 200 characters and its text under 1000';
        END IF;
      END LOOP;
    END IF;
    IF b->>'type' = 'form' THEN
      forms := forms + 1;
      IF jsonb_typeof(coalesce(b->'fields', '[]'::jsonb)) <> 'array'
        OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(coalesce(b->'fields', '[]'::jsonb)) f WHERE f NOT IN ('name', 'email', 'phone', 'company', 'message')) THEN
        RAISE EXCEPTION 'Form fields can be name, email, phone, company and message';
      END IF;
      IF length(coalesce(b->>'consent', '')) > 300 THEN RAISE EXCEPTION 'Keep the consent line under 300 characters'; END IF;
    END IF;
  END LOOP;
  IF forms > 1 THEN RAISE EXCEPTION 'A page can have one form'; END IF;
END;
$function$;

CREATE TABLE IF NOT EXISTS marketing.landing_templates (
  code TEXT PRIMARY KEY REFERENCES core.industry_taxonomy(code),
  templates JSONB NOT NULL,         -- [{key, goal, title, description, thanks, blocks}]
  version INT NOT NULL DEFAULT 1,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE marketing.landing_templates ENABLE ROW LEVEL SECURITY;
-- Read only through the functions below
REVOKE ALL ON marketing.landing_templates FROM anon, authenticated;

CREATE OR REPLACE FUNCTION marketing.load_landing_templates(p jsonb)
 RETURNS integer LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $function$
  WITH up AS (
    INSERT INTO marketing.landing_templates (code, templates)
    SELECT k, v FROM jsonb_each(p) e(k, v) WHERE EXISTS (SELECT 1 FROM core.industry_taxonomy WHERE code = k)
    ON CONFLICT (code) DO UPDATE SET templates = excluded.templates, version = marketing.landing_templates.version + 1, updated_at = now()
      WHERE marketing.landing_templates.templates IS DISTINCT FROM excluded.templates
    RETURNING 1)
  SELECT count(*)::int FROM up;
$function$;
REVOKE ALL ON FUNCTION marketing.load_landing_templates(jsonb) FROM PUBLIC, anon, authenticated;

-- Templates for this company's industries first (primary, secondary, specialisations), or any code searched for
CREATE OR REPLACE FUNCTION marketing.landing_template_list(p_tenant uuid, p_code text DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE
  mine TEXT[];
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT array_remove(ARRAY[c.primary_code] || coalesce(c.secondary, '{}') || coalesce(c.specializations, '{}'), NULL)
    INTO mine FROM core.tenant_classification c WHERE c.tenant_id = p_tenant;
  RETURN json_build_object(
    'mine', coalesce((SELECT json_agg(json_build_object('code', t.code, 'name', x.name, 'templates', t.templates) ORDER BY array_position(mine, t.code))
      FROM marketing.landing_templates t JOIN core.industry_taxonomy x ON x.code = t.code
      WHERE t.code = ANY(coalesce(mine, '{}')) OR (p_code IS NOT NULL AND t.code = p_code)), '[]'),
    'all', coalesce((SELECT json_agg(json_build_object('code', t.code, 'name', x.name) ORDER BY x.name)
      FROM marketing.landing_templates t JOIN core.industry_taxonomy x ON x.code = t.code), '[]'));
END;
$function$;
GRANT EXECUTE ON FUNCTION marketing.landing_template_list(uuid, text) TO authenticated;
