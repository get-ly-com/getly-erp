-- 1542 Shop theme layout fields: header, products per row, card style, product page, heading face, button shape.
-- These definitions were applied to the database by an earlier session (as "1531" store layouts) without a file in
-- the repo. This file records them so a fresh database gets the same functions. Safe to re-run.

CREATE OR REPLACE FUNCTION commerce.get_theme(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r commerce.settings; t jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO r FROM commerce.settings WHERE tenant_id = p_tenant;
  t := coalesce(r.theme, '{}'::jsonb);
  RETURN jsonb_build_object(
    'saved', r.tenant_id IS NOT NULL,
    'tenant_id', p_tenant,
    'shop_name', r.shop_name, 'slug', r.slug, 'enabled', coalesce(r.enabled, false), 'about', r.about,
    'logo_url', r.logo_url,
    'brand_color', coalesce(r.brand_color, '#1f6feb'),
    'preset', coalesce(t->>'preset', 'clean'),
    'background', coalesce(t->>'background', '#ffffff'),
    'text', coalesce(t->>'text', '#16181d'),
    'font', coalesce(t->>'font', 'system'),
    'corners', coalesce(t->>'corners', 'soft'),
    'hero', coalesce(t->>'hero', 'plain'),
    'density', coalesce(t->>'density', 'roomy'),
    'cards', coalesce(t->>'cards', 'framed'),
    'photo', coalesce(t->>'photo', 'landscape'),
    'header', coalesce(t->>'header', 'left'),
    'grid', coalesce(t->>'grid', '4'),
    'card', coalesce(t->>'card', 'under'),
    'pdp', coalesce(t->>'pdp', 'split'),
    'type', coalesce(t->>'type', 'grotesk'),
    'btn', coalesce(t->>'btn', 'pill'),
    'announcement', t->>'announcement',
    'sections', t->'sections',
    'updated_at', r.updated_at);
END $function$;

CREATE OR REPLACE FUNCTION commerce.save_theme(p_tenant uuid, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_role text;
  v_logo text := nullif(btrim(coalesce(p_data->>'logo_url', '')), '');
  v_brand text := lower(btrim(coalesce(p_data->>'brand_color', '')));
  v_bg text := lower(btrim(coalesce(p_data->>'background', '#ffffff')));
  v_text text := lower(btrim(coalesce(p_data->>'text', '#16181d')));
  v_font text := coalesce(p_data->>'font', 'system');
  v_corners text := coalesce(p_data->>'corners', 'soft');
  v_hero text := coalesce(p_data->>'hero', 'plain');
  v_density text := coalesce(p_data->>'density', 'roomy');
  v_cards text := coalesce(p_data->>'cards', 'framed');
  v_photo text := coalesce(p_data->>'photo', 'landscape');
  v_header text := coalesce(p_data->>'header', 'left');
  v_grid text := coalesce(p_data->>'grid', '4');
  v_card text := coalesce(p_data->>'card', 'under');
  v_pdp text := coalesce(p_data->>'pdp', 'split');
  v_type text := coalesce(p_data->>'type', 'grotesk');
  v_btn text := coalesce(p_data->>'btn', 'pill');
  v_preset text := left(coalesce(nullif(btrim(p_data->>'preset'), ''), 'custom'), 40);
  v_note text := nullif(btrim(coalesce(p_data->>'announcement', '')), '');
  v_sections jsonb := commerce.clean_sections(p_data->'sections');
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the shop theme');
  IF NOT EXISTS (SELECT 1 FROM commerce.settings WHERE tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Save your shop name and web address in Shop settings first';
  END IF;
  IF v_brand !~ '^#[0-9a-f]{6}$' OR v_bg !~ '^#[0-9a-f]{6}$' OR v_text !~ '^#[0-9a-f]{6}$' THEN
    RAISE EXCEPTION 'Pick colours like #1f6feb';
  END IF;
  IF v_font NOT IN ('system', 'serif', 'rounded', 'mono') THEN RAISE EXCEPTION 'Pick one of the listed fonts'; END IF;
  IF v_corners NOT IN ('square', 'soft', 'round') THEN RAISE EXCEPTION 'Pick square, soft or round corners'; END IF;
  IF v_hero NOT IN ('plain', 'banner', 'bold', 'center') THEN RAISE EXCEPTION 'Pick one of the listed welcome styles'; END IF;
  IF v_density NOT IN ('compact', 'roomy', 'spacious') THEN RAISE EXCEPTION 'Pick compact, roomy or spacious'; END IF;
  IF v_cards NOT IN ('framed', 'flat', 'elevated') THEN RAISE EXCEPTION 'Pick framed, flat or lifted cards'; END IF;
  IF v_photo NOT IN ('square', 'landscape', 'portrait') THEN RAISE EXCEPTION 'Pick square, wide or tall photos'; END IF;
  IF v_header NOT IN ('left', 'centre', 'minimal', 'drawer') THEN RAISE EXCEPTION 'Pick one of the listed header styles'; END IF;
  IF v_grid NOT IN ('2', '3', '4', '5') THEN RAISE EXCEPTION 'Pick 2, 3, 4 or 5 products per row'; END IF;
  IF v_card NOT IN ('under', 'overlay', 'list') THEN RAISE EXCEPTION 'Pick one of the listed card styles'; END IF;
  IF v_pdp NOT IN ('split', 'stacked', 'wide') THEN RAISE EXCEPTION 'Pick one of the listed product page layouts'; END IF;
  IF v_type NOT IN ('grotesk', 'editorial', 'soft', 'technical') THEN RAISE EXCEPTION 'Pick one of the listed type styles'; END IF;
  IF v_btn NOT IN ('pill', 'square', 'soft') THEN RAISE EXCEPTION 'Pick one of the listed button shapes'; END IF;
  IF v_preset !~ '^[a-z0-9-]+$' THEN v_preset := 'custom'; END IF;
  IF v_logo IS NOT NULL AND (v_logo !~* '^https://[^\s"<>]+$' OR char_length(v_logo) > 500) THEN
    RAISE EXCEPTION 'The logo needs to be a web link starting with https://';
  END IF;
  IF char_length(v_note) > 120 THEN RAISE EXCEPTION 'Keep the announcement under 120 characters'; END IF;
  UPDATE commerce.settings SET logo_url = v_logo, brand_color = v_brand,
    theme = jsonb_build_object('preset', v_preset, 'background', v_bg, 'text', v_text, 'font', v_font, 'corners', v_corners,
      'hero', v_hero, 'density', v_density, 'cards', v_cards, 'photo', v_photo, 'header', v_header, 'grid', v_grid,
      'card', v_card, 'pdp', v_pdp, 'type', v_type, 'btn', v_btn, 'announcement', v_note, 'sections', v_sections),
    updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN commerce.get_theme(p_tenant);
END $function$;
