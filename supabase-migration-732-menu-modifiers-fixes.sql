-- 732: fixes to 731
-- 1. price_lines appended an empty {} line when a line had no modifiers (jsonb array || object || object).
--    Parenthesise so the modifiers merge into the line object.
-- 2. Clearer message when a required option group is not chosen.
DO $$
DECLARE d TEXT;
BEGIN
  d := pg_get_functiondef('commerce.price_lines(uuid, jsonb, boolean)'::regprocedure);
  d := replace(d, 'v_out := v_out || jsonb_build_object(', 'v_out := v_out || (jsonb_build_object(');
  d := replace(d, '|| CASE WHEN v_mod IS NOT NULL THEN jsonb_build_object(''modifiers'', v_mod->''chosen'') ELSE ''{}''::jsonb END;',
                  '|| CASE WHEN v_mod IS NOT NULL THEN jsonb_build_object(''modifiers'', v_mod->''chosen'') ELSE ''{}''::jsonb END);');
  IF position('(jsonb_build_object(' IN d) = 0 THEN RAISE EXCEPTION 'price_lines patch did not apply'; END IF;
  EXECUTE d;

  d := pg_get_functiondef('commerce.menu_price_modifiers(uuid, uuid, jsonb)'::regprocedure);
  d := replace(d, 'RAISE EXCEPTION ''Choose % for %'', lower(g.name), v_name;', 'RAISE EXCEPTION ''% needs a choice: %'', v_name, g.name;');
  d := replace(d, 'RAISE EXCEPTION ''Choose up to % for % on %'', g.max_choices, lower(g.name), v_name;', 'RAISE EXCEPTION ''% allows up to % choices for %'', v_name, g.max_choices, g.name;');
  EXECUTE d;
END $$;
