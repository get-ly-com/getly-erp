-- 1532: M-Pesa C2B callbacks must name the connection's own BusinessShortCode (2026-11-24 audit).
-- Partial fix: the URL token is still the only secret. Confirm payments through Daraja's transaction
-- status API before recording them as paid.
DO $$
DECLARE d text; chk text;
BEGIN
  chk := 'IF c.shortcode IS NOT NULL AND coalesce(p_data->>''shortcode'', '''') <> '''' AND regexp_replace(c.shortcode, ''\s'', '''', ''g'') <> regexp_replace(p_data->>''shortcode'', ''\s'', '''', ''g'') THEN RETURN %s; END IF;';

  d := pg_get_functiondef('accounting.mm_srv_record(text,text,jsonb)'::regprocedure);
  d := regexp_replace(d, 'url_token = p_token;', 'url_token = p_token; ' || format(chk, '''{"outcome":"unknown"}''::jsonb'), 'g');
  IF position('p_data->>''shortcode''' IN d) = 0 THEN RAISE EXCEPTION 'mm_srv_record patch did not apply'; END IF;
  EXECUTE d;

  d := pg_get_functiondef('accounting.mm_srv_validate(text,text,jsonb)'::regprocedure);
  d := regexp_replace(d, 'url_token = p_token;', 'url_token = p_token; ' || format(chk, '''{"accept":false,"known":false}''::jsonb'), 'g');
  IF position('p_data->>''shortcode''' IN d) = 0 THEN RAISE EXCEPTION 'mm_srv_validate patch did not apply'; END IF;
  EXECUTE d;
END $$;
