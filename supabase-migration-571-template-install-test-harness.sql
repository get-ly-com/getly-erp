-- 571: QA harness, Northwind Supplies (Demo) only.
-- qa.template_test(n): installs the prebuilt template of n industries (one per distinct pack) as the owner,
--   each inside a sub-transaction that is always rolled back, and reports the result or error.
-- qa.pack_types_test(): saves one record (KEPT) in every record type that comes from the tenant's
--   installed packs (not core.industry_screens), e.g. 510 family attendance, 511 coworking door_access.
CREATE OR REPLACE FUNCTION qa.template_test(p_n int)
RETURNS TABLE(code text, pack text, ok boolean, result jsonb, err text)
LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $$
DECLARE tn uuid := '57ac5e69-0b2e-45da-98b1-fb99e77f1d74'; own uuid; x record;
BEGIN
  IF current_user NOT IN ('postgres','service_role','supabase_admin') THEN RAISE EXCEPTION 'qa only'; END IF;
  SELECT user_id INTO own FROM public.tenant_members WHERE tenant_id = tn AND role = 'owner' LIMIT 1;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', own, 'role', 'authenticated')::text, true);
  FOR x IN
    SELECT DISTINCT ON (pk) t.code c, pk FROM (
      SELECT t.code, coalesce(t.pack, p.pack) pk FROM core.industry_taxonomy t
      LEFT JOIN core.industry_taxonomy p ON p.code = t.parent
      JOIN core.industry_templates tp ON tp.code = t.code WHERE t.level >= 2) t
    WHERE pk IS NOT NULL ORDER BY pk, md5(t.code) LIMIT p_n
  LOOP
    code := x.c; pack := x.pk; result := NULL; err := NULL;
    BEGIN
      SET LOCAL ROLE authenticated;
      result := accounting.install_industry_template(tn, x.c);
      RAISE EXCEPTION USING ERRCODE = 'QA001', MESSAGE = 'rollback';
    EXCEPTION WHEN SQLSTATE 'QA001' THEN NULL;
              WHEN others THEN err := SQLERRM;
    END;
    ok := err IS NULL; RETURN NEXT;
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION qa.pack_types_test()
RETURNS TABLE(pack text, screen text, ok boolean, fields int, kept int, err text)
LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $$
DECLARE tn uuid := '57ac5e69-0b2e-45da-98b1-fb99e77f1d74'; own uuid; cu uuid; it uuid; sc jsonb; f jsonb; d jsonb; r jsonb; tl jsonb; kk int; nf int; seed int := 5000;
BEGIN
  IF current_user NOT IN ('postgres','service_role','supabase_admin') THEN RAISE EXCEPTION 'qa only'; END IF;
  SELECT user_id INTO own FROM public.tenant_members WHERE tenant_id = tn AND role = 'owner' LIMIT 1;
  SELECT x.id INTO cu FROM accounting.customers x WHERE x.tenant_id = tn ORDER BY x.created_at LIMIT 1;
  SELECT x.id INTO it FROM inventory.items x WHERE x.tenant_id = tn ORDER BY x.created_at LIMIT 1;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', own, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;
  tl := commerce.ir_types(tn);
  FOR sc IN SELECT t FROM jsonb_array_elements(tl) t WHERE NOT coalesce((t->>'screen')::boolean, false) LOOP
    seed := seed + 1; d := '{}'; nf := 0; kk := 0; err := NULL;
    FOR f IN SELECT * FROM jsonb_array_elements(sc->'fields') LOOP
      d := d || jsonb_build_object(f->>'key', qa.fake_value(f, seed)); nf := nf + 1;
    END LOOP;
    BEGIN
      r := commerce.ir_save(tn, NULL, sc->>'code', CASE WHEN sc->>'link' = 'customer' THEN cu END,
            CASE WHEN sc->>'link' = 'item' THEN it END, (sc->>'name') || ' - Northwind test ' || seed, d, 'open', NULL);
      RESET ROLE;
      SELECT x.data INTO r FROM commerce.ir_records x WHERE x.id = (r->>'id')::uuid;
      SET LOCAL ROLE authenticated;
      SELECT count(*) INTO kk FROM jsonb_each(d) e WHERE r->e.key = e.value
        OR (jsonb_typeof(e.value) = 'number' AND (r->>e.key)::numeric = (e.value#>>'{}')::numeric);
      IF kk < nf THEN err := 'lost: ' || (SELECT string_agg(e.key, ',') FROM jsonb_each(d) e WHERE r->e.key IS DISTINCT FROM e.value); END IF;
    EXCEPTION WHEN others THEN err := SQLERRM;
    END;
    pack := sc->>'pack'; screen := sc->>'code'; ok := err IS NULL; fields := nf; kept := kk;
    RETURN NEXT;
  END LOOP;
  RESET ROLE;
END $$;
REVOKE ALL ON FUNCTION qa.template_test(int) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION qa.pack_types_test() FROM public, anon, authenticated;
