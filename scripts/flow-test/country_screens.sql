-- Every trade screen in one country: one company with the country's pack, then for each of the 1,350 trades
-- classify the company as that trade and save a valid record on every one of its screens, plus check that an
-- empty required field is rejected. Core modules are not tested. LOCAL TEST DATABASE ONLY, inside BEGIN ... ROLLBACK.
DO $guard$
BEGIN
  IF to_regclass('supabase_migrations.schema_migrations') IS NOT NULL THEN
    RAISE EXCEPTION 'flowtest is for the local test database only';
  END IF;
END $guard$;

-- precomputed test values per screen (filled as postgres: demo_seed is not open to app users)
CREATE TABLE IF NOT EXISTS flowtest.screen_values (trade text, screen text, link text, name text, data jsonb, req text,
  PRIMARY KEY (trade, screen));
GRANT USAGE ON SCHEMA flowtest TO authenticated;
GRANT SELECT ON flowtest.screen_values, flowtest.trades TO authenticated;

CREATE OR REPLACE FUNCTION flowtest.load_screen_values() RETURNS int LANGUAGE sql AS $$
  TRUNCATE flowtest.screen_values;
  INSERT INTO flowtest.screen_values
  SELECT c.code, s->>'code', s->>'link', s->>'name',
    (SELECT coalesce(jsonb_object_agg(f->>'key', demo_seed.ir_value(f, (o * 37)::int)), '{}')
       FROM jsonb_array_elements(coalesce(s->'fields', '[]')) f),
    (SELECT f->>'key' FROM jsonb_array_elements(coalesce(s->'fields', '[]')) f WHERE (f->>'required')::boolean LIMIT 1)
  FROM core.industry_screens c CROSS JOIN LATERAL jsonb_array_elements(c.screens) WITH ORDINALITY q(s, o)
  JOIN flowtest.trades t ON t.code = c.code
  ON CONFLICT DO NOTHING;
  SELECT count(*)::int FROM flowtest.screen_values;
$$;

CREATE OR REPLACE FUNCTION flowtest.country_screens(p_country text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  uid uuid := gen_random_uuid(); t uuid; cust uuid; itm uuid; tr record; sv record;
  types jsonb; shown int; want int; saved int := 0; problems jsonb := '[]'; np int := 0; rejected boolean;
  ntr int := 0; nscreens int := 0;
BEGIN
  INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, email_confirmed_at)
  VALUES (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'scr-' || uid || '@example.invalid', '', now(), now(), '{}', '{}', now());
  PERFORM flowtest.act_as(uid);
  BEGIN
    t := (public.create_tenant('Flow Test screens ' || p_country)).id;
    PERFORM accounting.install_country_pack(t, upper(p_country));
  EXCEPTION WHEN OTHERS THEN
    PERFORM flowtest.act_as(NULL);
    RETURN jsonb_build_object('country', p_country, 'setup_error', SQLERRM);
  END;
  INSERT INTO accounting.customers (tenant_id, name) VALUES (t, 'Screen test customer') RETURNING id INTO cust;
  INSERT INTO inventory.items (tenant_id, sku, name, price) VALUES (t, 'ST-1', 'Screen test item', 10) RETURNING id INTO itm;

  FOR tr IN SELECT code FROM flowtest.trades ORDER BY code LOOP
    ntr := ntr + 1;
    BEGIN
      PERFORM core.set_classification(t, tr.code, '{}'::text[], '{}'::text[], '{}'::jsonb);
      types := commerce.ir_types(t);
    EXCEPTION WHEN OTHERS THEN
      np := np + 1; problems := problems || jsonb_build_object('trade', tr.code, 'error', 'open screens: ' || SQLERRM); CONTINUE;
    END;
    SELECT count(*) INTO want FROM flowtest.screen_values WHERE trade = tr.code;
    SELECT count(*) INTO shown FROM jsonb_array_elements(types) x
      WHERE x->>'code' IN (SELECT screen FROM flowtest.screen_values WHERE trade = tr.code);
    IF want = 0 OR shown <> want THEN
      np := np + 1; problems := problems || jsonb_build_object('trade', tr.code, 'error', format('screens shown %s of %s', shown, want));
    END IF;
    FOR sv IN SELECT * FROM flowtest.screen_values WHERE trade = tr.code LOOP
      nscreens := nscreens + 1;
      BEGIN
        PERFORM commerce.ir_save(t, null, sv.screen, CASE WHEN sv.link = 'customer' THEN cust END,
          CASE WHEN sv.link = 'item' THEN itm END, sv.name || ' test', sv.data, 'open', null);
        saved := saved + 1;
      EXCEPTION WHEN OTHERS THEN
        np := np + 1; problems := problems || jsonb_build_object('trade', tr.code, 'screen', sv.screen, 'error', SQLERRM);
      END;
      IF sv.req IS NOT NULL THEN
        rejected := false;
        BEGIN
          PERFORM commerce.ir_save(t, null, sv.screen, CASE WHEN sv.link = 'customer' THEN cust END,
            CASE WHEN sv.link = 'item' THEN itm END, 'missing field', sv.data - sv.req, 'open', null);
        EXCEPTION WHEN OTHERS THEN rejected := true; END;
        IF NOT rejected THEN
          np := np + 1; problems := problems || jsonb_build_object('trade', tr.code, 'screen', sv.screen, 'error', 'accepted empty required field ' || sv.req);
        END IF;
      END IF;
    END LOOP;
  END LOOP;
  PERFORM flowtest.act_as(NULL);
  RETURN jsonb_build_object('country', p_country, 'trades', ntr, 'screens', nscreens, 'saved', saved,
    'problem_count', np, 'problems', (SELECT coalesce(jsonb_agg(p), '[]') FROM (SELECT p FROM jsonb_array_elements(problems) p LIMIT 300) z));
END $$;
GRANT EXECUTE ON FUNCTION flowtest.country_screens(text) TO authenticated;
