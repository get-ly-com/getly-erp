-- 1545 Refresh the 100 demo shops in place: shop name, colour, theme and home page (products untouched).
-- Data: https://get-ly.com/demo-shops/data.json (same file 1544 loads from). Only touches shops whose slug starts
-- with demo- and whose company is a member-less demo company, so a real shop can never be changed by it.

CREATE OR REPLACE FUNCTION commerce.demo_shops_refresh(p jsonb)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s jsonb; n int := 0; done int;
BEGIN
  IF p IS NULL OR jsonb_typeof(p) <> 'array' THEN RAISE EXCEPTION 'Expected an array of demo shops'; END IF;
  FOR s IN SELECT * FROM jsonb_array_elements(p) LOOP
    UPDATE commerce.settings st SET shop_name = s->>'shop', brand_color = s->>'brand', about = s->>'about',
        theme = ((s->'theme')::jsonb - 'sections'::text) || jsonb_build_object('sections', commerce.clean_sections(s->'sections')), updated_at = now()
      FROM public.tenants t
      WHERE st.slug = s->>'slug' AND st.slug LIKE 'demo-%' AND t.id = st.tenant_id AND t.name ~* 'demo'
        AND NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = st.tenant_id);
    GET DIAGNOSTICS done = ROW_COUNT;
    n := n + done;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION commerce.demo_shops_refresh(jsonb) FROM PUBLIC, anon, authenticated;
