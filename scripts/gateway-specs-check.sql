
-- Checks a company's settings for one of the extra gateways against commerce.gateway_specs:
-- every required field filled, matching its pattern or choice list, and the secret's test/live prefix.
CREATE OR REPLACE FUNCTION commerce.check_extra_gateway(p_provider TEXT, p_mode TEXT, p_config JSONB, p_secret TEXT)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE g commerce.gateway_specs; f JSONB; v TEXT; ok BOOLEAN; pre TEXT;
BEGIN
  SELECT * INTO g FROM commerce.gateway_specs WHERE code = p_provider;
  IF NOT FOUND THEN RETURN; END IF;
  FOR f IN SELECT * FROM jsonb_array_elements(g.fields) LOOP
    v := btrim(coalesce(p_config->>(f->>'key'), ''));
    IF v = '' THEN
      IF NOT coalesce((f->>'optional')::boolean, false) THEN RAISE EXCEPTION 'Add your % %', g.name, lower(f->>'label'); END IF;
      CONTINUE;
    END IF;
    IF char_length(v) > 300 THEN RAISE EXCEPTION 'The % % is too long', g.name, lower(f->>'label'); END IF;
    IF jsonb_typeof(f->'options') = 'array' AND NOT (f->'options') ? v THEN RAISE EXCEPTION 'Choose the % %', g.name, lower(f->>'label'); END IF;
    IF coalesce(f->>'pattern', '') <> '' THEN
      BEGIN ok := v ~ (f->>'pattern'); EXCEPTION WHEN others THEN ok := true; END;   -- a pattern Postgres can't read is not enforced
      IF NOT ok THEN RAISE EXCEPTION 'That doesn''t look like a % %. Check you copied it from your % dashboard.', g.name, lower(f->>'label'), g.name; END IF;
    END IF;
  END LOOP;
  pre := g.key_prefix->>p_mode;
  IF coalesce(pre, '') <> '' AND coalesce(p_secret, '') <> '' THEN
    BEGIN ok := p_secret ~ ('^(' || pre || ')'); EXCEPTION WHEN others THEN ok := true; END;
    IF NOT ok THEN RAISE EXCEPTION 'That doesn''t look like a % % key. Check you copied the % key.', g.name, p_mode, p_mode; END IF;
  END IF;
  IF coalesce(p_secret, '') <> '' AND char_length(p_secret) > 4000 THEN RAISE EXCEPTION 'That key is too long'; END IF;
END $$;
REVOKE ALL ON FUNCTION commerce.check_extra_gateway(text, text, jsonb, text) FROM PUBLIC, anon, authenticated;

-- save_card_connector accepts every gateway in commerce.gateway_specs and runs the check above
DO $$
DECLARE v_def TEXT := pg_get_functiondef('commerce.save_card_connector(uuid,text,text,jsonb,text,text,boolean)'::regprocedure);
BEGIN
  IF position('check_extra_gateway' IN v_def) = 0 THEN
    v_def := replace(v_def, '  IF p_provider NOT IN (''test'',', '  IF NOT EXISTS (SELECT 1 FROM commerce.gateway_specs gs WHERE gs.code = p_provider) AND p_provider NOT IN (''test'',');
    v_def := replace(v_def, '  IF p_provider = ''antom'' THEN', '  PERFORM commerce.check_extra_gateway(p_provider, p_mode, p_config, p_secret);' || E'\n' || '  IF p_provider = ''antom'' THEN');
    IF position('check_extra_gateway' IN v_def) = 0 OR position('gs.code = p_provider' IN v_def) = 0 THEN
      RAISE EXCEPTION 'save_card_connector did not match the expected text; not patched';
    END IF;
    EXECUTE v_def;
  END IF;
END $$;
