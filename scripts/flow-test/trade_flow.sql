-- Trade-only flow test: for one of the 1,350 trades, open a fresh company and test ONLY the trade layer
-- (trade template, pack, trade screens, saving + validating trade records). Core modules are not tested here.
-- LOCAL TEST DATABASE ONLY. Use inside BEGIN ... ROLLBACK.
DO $guard$
BEGIN
  IF to_regclass('supabase_migrations.schema_migrations') IS NOT NULL THEN
    RAISE EXCEPTION 'flowtest is for the local test database only';
  END IF;
END $guard$;

CREATE OR REPLACE FUNCTION flowtest.trade_flow(p_trade text)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  uid uuid := gen_random_uuid();
  tr record; itm uuid; r jsonb := '[]'; t uuid; cust uuid; v jsonb; types jsonb; ty jsonb; f jsonb; d jsonb;
  want int; got int; ok int := 0; bad int := 0; errs jsonb := '[]'; req text; idx int := 0; rejected boolean;
BEGIN
  SELECT * INTO tr FROM flowtest.trades WHERE code = p_trade;
  IF tr.code IS NULL THEN RETURN jsonb_build_array(flowtest.res('trade exists', false, to_jsonb(p_trade))); END IF;
  r := r || flowtest.res('trade has a pack', tr.pack IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.industry_packs WHERE code = tr.pack), to_jsonb(tr.pack));

  INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, email_confirmed_at)
  VALUES (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'trade-' || uid || '@example.invalid', '', now(), now(), '{}', '{}', now());
  PERFORM flowtest.act_as(uid);
  BEGIN
    t := (public.create_tenant('Flow Test ' || tr.name)).id;
    PERFORM accounting.install_country_pack(t, 'AE');
  EXCEPTION WHEN OTHERS THEN RETURN r || flowtest.res('setup company (not under test)', false, to_jsonb(SQLERRM)); END;

  -- 1. install the trade (template + pack)
  BEGIN
    v := accounting.install_industry_template(t, tr.code);
    r := r || flowtest.res('install trade template', true, v);
  EXCEPTION WHEN OTHERS THEN RETURN r || flowtest.res('install trade template', false, to_jsonb(SQLERRM)); END;

  -- 2. company is marked as this trade
  PERFORM flowtest.act_as(NULL);
  r := r || flowtest.res('company recorded as this trade',
        EXISTS (SELECT 1 FROM core.tenant_industry WHERE tenant_id = t AND template = tr.code));
  r := r || flowtest.res('trade template has content',
        EXISTS (SELECT 1 FROM core.industry_templates WHERE code = tr.code AND (jsonb_array_length(coalesce(tpl->'accounts','[]')) + jsonb_array_length(coalesce(tpl->'items','[]'))) > 0));
  SELECT coalesce(jsonb_array_length(screens), 0) INTO want FROM core.industry_screens WHERE code = tr.code;
  PERFORM flowtest.act_as(uid);

  -- 3. trade screens show up for the company
  BEGIN
    types := commerce.ir_types(t);
    SELECT count(*) INTO got FROM jsonb_array_elements(types) x
      WHERE x->>'code' IN (SELECT s->>'code' FROM core.industry_screens c, jsonb_array_elements(c.screens) s WHERE c.code = tr.code);
    r := r || flowtest.res('trade screens appear after signup install', coalesce(want,0) > 0 AND got = want, jsonb_build_object('expected', want, 'shown', got));
    -- workaround so the rest can be tested: classify the company as the trade
    PERFORM core.set_classification(t, tr.code, '{}'::text[], '{}'::text[], '{}'::jsonb);
    types := commerce.ir_types(t);
    SELECT count(*) INTO got FROM jsonb_array_elements(types) x
      WHERE x->>'code' IN (SELECT s->>'code' FROM core.industry_screens c, jsonb_array_elements(c.screens) s WHERE c.code = tr.code);
    r := r || flowtest.res('trade screens appear after classification', coalesce(want,0) > 0 AND got = want, jsonb_build_object('expected', want, 'shown', got));
  EXCEPTION WHEN OTHERS THEN RETURN r || flowtest.res('trade screens appear', false, to_jsonb(SQLERRM)); END;

  -- 4. save one valid record on every trade screen
  INSERT INTO accounting.customers (tenant_id, name) VALUES (t, 'Trade test customer') RETURNING id INTO cust;
  INSERT INTO inventory.items (tenant_id, sku, name, price) VALUES (t, 'TT-1', 'Trade test item', 10) RETURNING id INTO itm;
  PERFORM flowtest.act_as(NULL);
  SELECT jsonb_agg(x || jsonb_build_object('_d', (SELECT coalesce(jsonb_object_agg(ff.v->>'key', demo_seed.ir_value(ff.v, (o*37)::int)),'{}')
          FROM jsonb_array_elements(coalesce(x->'fields','[]')) ff(v)))) INTO types
    FROM jsonb_array_elements(types) WITH ORDINALITY q(x, o);
  PERFORM flowtest.act_as(uid);
  FOR ty IN SELECT value FROM jsonb_array_elements(coalesce(types,'[]')) LOOP
    idx := idx + 1;
    d := ty->'_d';
    BEGIN
      PERFORM commerce.ir_save(t, null, ty->>'code', CASE WHEN ty->>'link' = 'customer' THEN cust END, CASE WHEN ty->>'link' = 'item' THEN itm END,
                               (ty->>'name') || ' test', d, 'open', null);
      ok := ok + 1;
    EXCEPTION WHEN OTHERS THEN bad := bad + 1; errs := errs || jsonb_build_object('screen', ty->>'code', 'error', SQLERRM);
    END;
    -- 5. a required field left empty must be rejected
    SELECT x->>'key' INTO req FROM jsonb_array_elements(coalesce(ty->'fields','[]')) x WHERE (x->>'required')::boolean LIMIT 1;
    IF req IS NOT NULL THEN
      rejected := false;
      BEGIN
        PERFORM commerce.ir_save(t, null, ty->>'code', CASE WHEN ty->>'link' = 'customer' THEN cust END, CASE WHEN ty->>'link' = 'item' THEN itm END,
                                 'missing field', d - req, 'open', null);
      EXCEPTION WHEN OTHERS THEN rejected := true; END;
      IF NOT rejected THEN errs := errs || jsonb_build_object('screen', ty->>'code', 'error', 'accepted record with empty required field ' || req); bad := bad + 1; END IF;
    END IF;
  END LOOP;
  r := r || flowtest.res('save + validate records on every trade screen', bad = 0 AND ok > 0,
        jsonb_build_object('saved', ok, 'problems', bad, 'errors', errs));
  PERFORM flowtest.act_as(NULL);
  RETURN r;
END $$;
