-- 570: QA harness for the full industry screen test (Northwind Supplies (Demo) only).
-- qa.screen_test(p_from, p_n): for industry_screens codes ordered by code, rows p_from..p_from+p_n-1,
-- puts each code as the demo tenant's primary trade, then as the owner (role authenticated, JWT sub)
-- calls commerce.ir_types + commerce.ir_save for every screen with realistic values in every field
-- and checks every field came back unchanged. Records are KEPT. Classification is restored after.
-- Callable only by postgres / service_role.
CREATE SCHEMA IF NOT EXISTS qa;
REVOKE ALL ON SCHEMA qa FROM public, anon, authenticated;
GRANT USAGE ON SCHEMA qa TO authenticated; -- needed while the harness runs as authenticated

CREATE OR REPLACE FUNCTION qa.fake_value(f jsonb, seed int)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $$
DECLARE k text := lower(f->>'key'); l text := f->>'label'; o jsonb := f->'options'; h int := abs(hashtext(k || seed::text));
  people text[] := ARRAY['Aisha Rahman','Daniel Okafor','Maria Lopez','Hiroshi Tanaka','Fatima Al Zahra','James Whitfield','Priya Nair','Lukas Becker','Sofia Rossi','Omar Haddad','Grace Mensah','Chen Wei'];
  places text[] := ARRAY['Unit 4, 22 Harbour Road, Dubai','18 King Street, Manchester','Plot 7, Industrial Area, Nairobi','45 Collins Street, Melbourne','12 Rue de Rivoli, Paris','Warehouse B, Jebel Ali Free Zone'];
  notes text[] := ARRAY['Checked on site with the client; no issues found, next review in three months.','Customer asked for a follow-up call next week to confirm the schedule.','Work completed as agreed; photos attached and signed off by the supervisor.','Minor wear noted, parts ordered from the usual supplier.'];
BEGIN
  CASE f->>'type'
  WHEN 'select' THEN RETURN o->(h % greatest(jsonb_array_length(o),1));
  WHEN 'check' THEN RETURN to_jsonb(true);
  WHEN 'date' THEN RETURN to_jsonb(((date '2026-01-05') + (h % 300))::text);
  WHEN 'datetime' THEN RETURN to_jsonb(to_char(timestamp '2026-03-02 08:00' + make_interval(days => h % 200, mins => (h % 40) * 15), 'YYYY-MM-DD"T"HH24:MI'));
  WHEN 'longtext' THEN RETURN to_jsonb(notes[1 + h % 4]);
  WHEN 'number' THEN
    IF k ~ '(pct|percent|rate|score|ratio|grade|rating)' THEN RETURN to_jsonb(40 + h % 55);
    ELSIF k ~ '(temp|celsius)' THEN RETURN to_jsonb(4 + h % 30);
    ELSIF k ~ 'year' THEN RETURN to_jsonb(2018 + h % 8);
    ELSIF k ~ '(amount|cost|price|fee|value|total|paid|budget|salary|rent|revenue|capital|charge|deposit|premium|fare|wage|spend|invoice)' THEN RETURN to_jsonb(round((150 + h % 9850)::numeric + (h % 100) / 100.0, 2));
    ELSIF k ~ '(hours|hrs|duration|minutes|mins|days|nights|weeks|months)' THEN RETURN to_jsonb(1 + h % 12);
    ELSE RETURN to_jsonb(1 + h % 480);
    END IF;
  ELSE -- text
    IF k ~ 'email' THEN RETURN to_jsonb('accounts' || (h % 90) || '@northwind-demo.example');
    ELSIF k ~ '(phone|mobile|tel)' THEN RETURN to_jsonb('+971 50 ' || lpad((h % 9000000 + 1000000)::text, 7, '0'));
    ELSIF k ~ '(name|person|contact|customer|client|patient|guest|member|driver|inspector|technician|officer|staff|employee|tenant|owner|student|teacher|doctor|by$|assigned|supervisor|manager)' THEN RETURN to_jsonb(people[1 + h % 12]);
    ELSIF k ~ '(address|location|site|venue|destination|origin|route|area|zone|room|bay|branch)' THEN RETURN to_jsonb(places[1 + h % 6]);
    ELSIF k ~ '(_no$|number|_ref|ref$|code|serial|plate|vin|id$|licen|permit|policy|batch|lot|tag)' THEN RETURN to_jsonb('NW-' || upper(left(regexp_replace(k, '[^a-z]', '', 'g'), 3)) || '-' || (10000 + h % 89999));
    ELSE RETURN to_jsonb(l || ' - ' || (ARRAY['standard','north warehouse','client brief','Q3 plan','as agreed','priority'])[1 + h % 6]);
    END IF;
  END CASE;
END $$;

CREATE OR REPLACE FUNCTION qa.screen_test(p_from int, p_n int)
RETURNS TABLE(code text, screen text, ok boolean, fields int, kept int, err text)
LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $$
DECLARE tn uuid := '57ac5e69-0b2e-45da-98b1-fb99e77f1d74'; own uuid; cu uuid; it uuid;
  orig core.tenant_classification; c record; sc jsonb; f jsonb; d jsonb; r jsonb; tl jsonb; kk int; nf int; seed int := 0;
BEGIN
  IF current_user NOT IN ('postgres','service_role','supabase_admin') THEN RAISE EXCEPTION 'qa only'; END IF;
  SELECT user_id INTO own FROM public.tenant_members WHERE tenant_id = tn AND role = 'owner' LIMIT 1;
  SELECT x.id INTO cu FROM accounting.customers x WHERE x.tenant_id = tn ORDER BY x.created_at LIMIT 1;
  SELECT x.id INTO it FROM inventory.items x WHERE x.tenant_id = tn ORDER BY x.created_at LIMIT 1;
  SELECT * INTO orig FROM core.tenant_classification WHERE tenant_id = tn;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', own, 'role', 'authenticated')::text, true);
  FOR c IN SELECT s.code, s.screens FROM core.industry_screens s ORDER BY s.code OFFSET p_from LIMIT p_n LOOP
    UPDATE core.tenant_classification SET primary_code = c.code, secondary = '{}', specializations = '{}' WHERE tenant_id = tn;
    SET LOCAL ROLE authenticated;
    BEGIN tl := commerce.ir_types(tn); EXCEPTION WHEN others THEN tl := '[]'; END;
    FOR sc IN SELECT * FROM jsonb_array_elements(c.screens) LOOP
      seed := seed + 1; d := '{}'; nf := 0; kk := 0; err := NULL;
      FOR f IN SELECT * FROM jsonb_array_elements(sc->'fields') LOOP
        d := d || jsonb_build_object(f->>'key', qa.fake_value(f, seed)); nf := nf + 1;
      END LOOP;
      BEGIN
        IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(tl) t WHERE t->>'code' = sc->>'code') THEN RAISE EXCEPTION 'screen missing from ir_types'; END IF;
        r := commerce.ir_save(tn, NULL, sc->>'code', CASE WHEN sc->>'link' = 'customer' THEN cu END,
              CASE WHEN sc->>'link' = 'item' THEN it END, (sc->>'name') || ' - Northwind test ' || seed, d, 'open', NULL);
        RESET ROLE; -- read the stored row back (authenticated has no direct table access, by design)
        SELECT x.data INTO r FROM commerce.ir_records x WHERE x.id = (r->>'id')::uuid;
        SET LOCAL ROLE authenticated;
        SELECT count(*) INTO kk FROM jsonb_each(d) e WHERE r->e.key = e.value
          OR (jsonb_typeof(e.value) = 'number' AND (r->>e.key)::numeric = (e.value#>>'{}')::numeric);
        IF kk < nf THEN err := 'lost: ' || (SELECT string_agg(e.key, ',') FROM jsonb_each(d) e WHERE r->e.key IS DISTINCT FROM e.value); END IF;
      EXCEPTION WHEN others THEN err := SQLERRM;
      END;
      code := c.code; screen := sc->>'code'; ok := err IS NULL; fields := nf; kept := kk;
      RETURN NEXT;
    END LOOP;
    RESET ROLE;
  END LOOP;
  UPDATE core.tenant_classification SET primary_code = orig.primary_code, secondary = orig.secondary, specializations = orig.specializations WHERE tenant_id = tn;
END $$;
REVOKE ALL ON FUNCTION qa.screen_test(int,int) FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION qa.fake_value(jsonb,int) TO authenticated;
