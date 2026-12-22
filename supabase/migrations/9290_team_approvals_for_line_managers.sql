-- 9290: Line managers with the basic staff role see their team's requests on Today.
-- Role "viewer" got an empty core.approvals_inbox, even when people report to them. Now a viewer who
-- leads a team gets the three kinds they may decide: leave, overtime and shift claims. Expenses and
-- bills stay out: approving those writes to the books, which this role may not do.
-- hr.decide_leave also refused them, although hr.leave_deciders sends the request to that manager and
-- nobody else, so it could sit undecided. They may now decide leave for their own team only: the
-- check further down in that function is unchanged, and so are company access and sign-in rules.
-- Shift claims now link to the week of the shift; the rota opened on this week and hid later ones.
-- The live bodies are edited in place, so anything added to them since stays; a body that no longer
-- matches stops the migration.

-- True only for a current member of the company: the staff record keeps its login after someone is removed
CREATE OR REPLACE FUNCTION hr.leads_team(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.tenant_members tm
    JOIN hr.employees m ON m.tenant_id = p_tenant AND m.user_id = tm.user_id
    JOIN hr.employees r ON r.manager_id = m.id AND r.tenant_id = p_tenant
    WHERE tm.tenant_id = p_tenant AND tm.user_id = auth.uid() AND r.user_id IS DISTINCT FROM auth.uid()
      AND (r.end_date IS NULL OR r.end_date >= current_date));
$$;
REVOKE ALL ON FUNCTION hr.leads_team(UUID) FROM PUBLIC, anon, authenticated;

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
    ('planning.morning_get_prefs(uuid)', $q$'approves', EXISTS ($q$, $q$'approves', hr.leads_team(p_tenant) OR EXISTS ($q$)) v(fn, old_text, new_text)
  LOOP
    v_def := pg_get_functiondef(r.fn::regprocedure);
    IF (length(v_def) - length(replace(v_def, r.old_text, ''))) <> length(r.old_text) THEN
      RAISE EXCEPTION '9290: % has changed, check it first', r.fn;
    END IF;
    EXECUTE replace(v_def, r.old_text, r.new_text);
  END LOOP;
END $do$;
