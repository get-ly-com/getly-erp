-- Undoes 9280. The email is switched off for staff who had it on; their time and time zone stay saved.
UPDATE planning.morning_prefs p SET enabled = false WHERE enabled AND NOT planning.morning_allowed(p.tenant_id, p.user_id);

DO $do$
DECLARE r RECORD; v_new TEXT;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('planning.morning_get_prefs(uuid)', $q$'allowed', true, 'full', planning.morning_allowed(p_tenant, auth.uid()),
    'approves', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer'),$q$, $q$'allowed', true,$q$),
    ('planning.morning_save_prefs(uuid,boolean,text,text,boolean,text)', 'Only people in this company can get the morning email', 'Only owners and managers can get the morning summary'),
    ('planning.morning_srv_due(text,integer,uuid,uuid)', NULL, NULL)) v(fn, new_text, old_text)
  LOOP
    v_new := replace(pg_get_functiondef(r.fn::regprocedure), 'NOT planning.morning_member(', 'NOT planning.morning_allowed(');
    IF r.new_text IS NOT NULL THEN v_new := replace(v_new, r.new_text, r.old_text); END IF;
    EXECUTE v_new;
  END LOOP;
END $do$;

DROP FUNCTION planning.morning_build(UUID);
ALTER FUNCTION planning.morning_build_company(UUID) RENAME TO morning_build;
DROP FUNCTION planning.morning_srv_skip(TEXT, UUID, TEXT);
DROP FUNCTION planning.morning_blocked(UUID);
DROP FUNCTION planning.morning_mine(UUID);
DROP FUNCTION planning.morning_member(UUID, UUID);

UPDATE planning.morning_runs SET status = 'failed', error = coalesce(error, 'Not sent: nothing was waiting') WHERE status = 'skipped';
ALTER TABLE planning.morning_runs DROP CONSTRAINT morning_runs_status_check;
ALTER TABLE planning.morning_runs ADD CONSTRAINT morning_runs_status_check CHECK (status IN ('running', 'sending', 'sent', 'failed'));
