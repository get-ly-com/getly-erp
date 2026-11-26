-- 1522: The 1,339 Marketing landing page templates (marketing.landing_templates, one per trade) can start a shop's
-- home page. Three section types join the shop: features, steps and cta, so a trade page converts without losing
-- blocks. A section still holding a blank like "[your service area]" can't be saved: the live shop never shows one.
CREATE OR REPLACE FUNCTION commerce.clean_sections(p_sections jsonb)
  RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE x jsonb; out jsonb := '[]'::jsonb; v_img text;
BEGIN
  IF p_sections IS NULL OR jsonb_typeof(p_sections) <> 'array' THEN RETURN NULL; END IF;
  IF jsonb_array_length(p_sections) > 15 THEN RAISE EXCEPTION 'Use up to 15 sections'; END IF;
  IF octet_length(p_sections::text) > 40000 THEN RAISE EXCEPTION 'The sections are too long'; END IF;
  IF p_sections::text ~ '\[[^\]"\\]{2,80}\]' THEN
    RAISE EXCEPTION 'Fill in the blanks in square brackets, like [your service area], before you save';
  END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_sections) LOOP
    IF jsonb_typeof(x) <> 'object' OR coalesce(x->>'type', '') NOT IN ('hero', 'trust', 'featured', 'collections', 'products', 'text', 'image_text', 'faq', 'features', 'steps', 'cta') THEN
      RAISE EXCEPTION 'Unknown section';
    END IF;
    v_img := nullif(btrim(coalesce(x->>'image_url', '')), '');
    IF v_img IS NOT NULL AND v_img !~* '^https://[^\s"<>]+$' THEN RAISE EXCEPTION 'Section images need a link starting with https://'; END IF;
    out := out || jsonb_build_array(x);
  END LOOP;
  IF (SELECT count(*) FROM jsonb_array_elements(out) e WHERE e->>'type' = 'products') = 0 THEN
    out := out || jsonb_build_array(jsonb_build_object('id', 'products', 'type', 'products', 'title', 'All products'));
  END IF;
  RETURN out;
END $$;
REVOKE ALL ON FUNCTION commerce.clean_sections(jsonb) FROM PUBLIC, anon;
