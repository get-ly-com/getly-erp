-- Undoes 9290: the same edits, the other way round. Run this before undoing 9280.
DO $do$
DECLARE r RECORD; v_def TEXT;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('core.approvals_inbox(uuid)', $q$IF my_role = 'viewer' THEN RETURN$q$, $q$IF my_role = 'viewer' AND NOT hr.leads_team(p_tenant) THEN RETURN$q$),
    ('core.approvals_inbox(uuid)', $q$FROM jsonb_array_elements(items) i), '[]'::json)$q$,
      $q$FROM jsonb_array_elements(items) i WHERE my_role <> 'viewer' OR i->>'kind' IN ('leave', 'overtime', 'rota_claim')), '[]'::json)$q$),
    ('core.approvals_inbox(uuid)', $q$'skipped', to_json(skipped))$q$,
      $q$'skipped', to_json(ARRAY(SELECT s FROM unnest(skipped) s WHERE my_role <> 'viewer' OR s IN ('leave', 'overtime', 'shift claims'))))$q$),
    ('core.approvals_inbox(uuid)', $q$'link', '/saas/hr/rota', 'since'$q$, $q$'link', '/saas/hr/rota?week=' || sh.shift_date, 'since'$q$),
    ('hr.decide_leave(uuid,uuid,text,text)', 'PERFORM accounting.require_member(p_tenant);',
      $q$PERFORM access.check(p_tenant, false, hr.leads_team(p_tenant) OR EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role <> 'viewer'), 'Your role can only view this company');$q$),
    ('planning.morning_get_prefs(uuid)', $q$'approves', EXISTS ($q$, $q$'approves', hr.leads_team(p_tenant) OR EXISTS ($q$)) v(fn, new_text, old_text)
  LOOP
    v_def := pg_get_functiondef(r.fn::regprocedure);
    IF (length(v_def) - length(replace(v_def, r.old_text, ''))) <> length(r.old_text) THEN
      RAISE EXCEPTION '9290 undo: % has changed, check it first', r.fn;
    END IF;
    EXECUTE replace(v_def, r.old_text, r.new_text);
  END LOOP;
END $do$;

DROP FUNCTION hr.leads_team(UUID);
