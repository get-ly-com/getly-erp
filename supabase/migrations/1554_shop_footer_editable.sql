-- 1554: Editable shop footer
--  * Extend commerce.settings with a footer jsonb column containing social links, custom columns, and copyright.
--  * Schema: { about, social: [{platform, url}], columns: [{title, links: [{text, url}]}], copyright }
--  * API: commerce.get_footer(p_tenant) and commerce.save_footer(p_tenant, p_data)

ALTER TABLE commerce.settings ADD COLUMN IF NOT EXISTS footer jsonb;

-- Get footer settings with defaults for the edit page
CREATE OR REPLACE FUNCTION commerce.get_footer(p_tenant uuid)
  RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r commerce.settings; f jsonb;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  SELECT * INTO r FROM commerce.settings WHERE tenant_id = p_tenant;
  IF r.tenant_id IS NULL THEN
    RAISE EXCEPTION 'Save your shop name and web address in Shop settings first';
  END IF;
  f := coalesce(r.footer, '{}'::jsonb);
  RETURN jsonb_build_object(
    'about', coalesce(f->>'about', r.about, ''),
    'social', coalesce(f->'social', '[]'::jsonb),
    'columns', coalesce(f->'columns', '[]'::jsonb),
    'copyright', coalesce(f->>'copyright', 'Copyright ' || to_char(now(), 'YYYY') || ' ' || r.shop_name)
  );
END $$;

-- Save footer settings with validation
CREATE OR REPLACE FUNCTION commerce.save_footer(p_tenant uuid, p_data jsonb)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role text;
  v_about text := nullif(btrim(coalesce(p_data->>'about', '')), '');
  v_copyright text := nullif(btrim(coalesce(p_data->>'copyright', '')), '');
  v_social jsonb;
  v_columns jsonb;
  v_item record;
  v_col int := 0;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the footer');

  -- Validate about text (max 1000 chars for rich text)
  IF v_about IS NOT NULL AND char_length(v_about) > 1000 THEN
    RAISE EXCEPTION 'Keep the about text under 1000 characters';
  END IF;

  -- Validate copyright text (max 200 chars)
  IF v_copyright IS NOT NULL AND char_length(v_copyright) > 200 THEN
    RAISE EXCEPTION 'Keep the copyright text under 200 characters';
  END IF;

  -- Validate and clean social links
  v_social := coalesce(p_data->'social', '[]'::jsonb);
  IF jsonb_typeof(v_social) != 'array' THEN
    RAISE EXCEPTION 'Social must be an array';
  END IF;
  FOR v_item IN SELECT * FROM jsonb_array_elements(v_social) AS item LOOP
    IF NOT (v_item.item ? 'platform' AND v_item.item ? 'url') THEN
      RAISE EXCEPTION 'Each social link must have platform and url';
    END IF;
    IF v_item.item->>'platform' NOT IN ('twitter', 'instagram', 'facebook', 'linkedin', 'youtube', 'tiktok') THEN
      RAISE EXCEPTION 'Invalid platform. Use: twitter, instagram, facebook, linkedin, youtube, tiktok';
    END IF;
    IF v_item.item->>'url' !~* '^https?://[^\s"<>]+$' OR char_length(v_item.item->>'url') > 500 THEN
      RAISE EXCEPTION 'Social links must be valid URLs starting with http or https';
    END IF;
  END LOOP;

  -- Validate and clean columns (max 3)
  v_columns := coalesce(p_data->'columns', '[]'::jsonb);
  IF jsonb_typeof(v_columns) != 'array' THEN
    RAISE EXCEPTION 'Columns must be an array';
  END IF;
  v_col := jsonb_array_length(v_columns);
  IF v_col > 3 THEN
    RAISE EXCEPTION 'Maximum 3 custom columns allowed';
  END IF;
  FOR v_item IN SELECT * FROM jsonb_array_elements(v_columns) AS item LOOP
    IF NOT (v_item.item ? 'title' AND v_item.item ? 'links') THEN
      RAISE EXCEPTION 'Each column must have title and links';
    END IF;
    IF char_length(v_item.item->>'title') > 50 THEN
      RAISE EXCEPTION 'Column titles must be under 50 characters';
    END IF;
    IF jsonb_typeof(v_item.item->'links') != 'array' THEN
      RAISE EXCEPTION 'Links must be an array';
    END IF;
  END LOOP;

  UPDATE commerce.settings SET footer = jsonb_build_object(
    'about', v_about,
    'social', v_social,
    'columns', v_columns,
    'copyright', v_copyright
  ), updated_at = now()
  WHERE tenant_id = p_tenant;

  RETURN commerce.get_footer(p_tenant);
END $$;
