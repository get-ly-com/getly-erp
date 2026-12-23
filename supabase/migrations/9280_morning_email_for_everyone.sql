-- 9280: The morning email for every person, not only owners and managers.
-- Each person switches it on for themselves (off until they do) and gets their own shift, the
-- approvals waiting for them and their tasks. Cash, who owes money, yesterday's figures and agent
-- decisions stay with the people planning.morning_allowed already lets in.
--   planning.morning_member    who may switch it on: anyone in the company
--   planning.morning_mine      the person's own part, worked out as auth.uid()
--   planning.morning_blocked   why the company's sign-in rules stop this read, or null
--   planning.morning_srv_skip  server: no email went out today, and why
-- The scheduled email reads as the person without two-step sign-in (4650 left that on purpose), so in
-- a company whose rules need it, or outside working hours, staff details are not put in an email: the
-- day is recorded as not sent, with the reason. Owners then get what they got before 9280.
-- Apply after the app: the older app would show a staff member's email with empty money sections.

CREATE OR REPLACE FUNCTION planning.morning_member(p_tenant UUID, p_user UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = p_user);
$$;

CREATE OR REPLACE FUNCTION planning.morning_blocked(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF access.signin_ok(p_tenant) THEN RETURN NULL; END IF;
  RETURN CASE access.policy_block(p_tenant)
    WHEN 'mfa' THEN 'Your company needs two-step sign-in to see this, so it can''t go in a scheduled email'
    WHEN 'hours' THEN 'The send time is outside your company''s working hours. Choose a later time'
    ELSE 'Your company''s sign-in rules don''t allow this in a scheduled email' END;
END;
$$;

-- Today's shift, approvals and tasks of the current auth.uid(). A part that can't be read is named in
-- "failed", so the email says so instead of claiming there is nothing.
CREATE OR REPLACE FUNCTION planning.morning_mine(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := auth.uid();
  v_today DATE;
  v_shifts JSONB := '[]'::jsonb; v_approvals JSONB := '[]'::jsonb; v_tasks JSONB := '[]'::jsonb;
  v_inbox JSONB; v_failed TEXT[] := '{}';
BEGIN
  IF v_user IS NULL OR NOT planning.morning_member(p_tenant, v_user) THEN
    RAISE EXCEPTION 'Not found' USING ERRCODE = '42501';
  END IF;
  v_today := (now() AT TIME ZONE planning.morning_safe_tz(
    (SELECT tz FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = v_user), p_tenant, v_user))::date;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('start', to_char(s.start_time, 'HH24:MI'), 'end', to_char(s.end_time, 'HH24:MI'),
             'role', nullif(btrim(s.role), ''), 'location', nullif(btrim(s.location), '')) ORDER BY s.start_time), '[]'::jsonb)
      INTO v_shifts
    FROM hr.rota_shifts s
    WHERE s.tenant_id = p_tenant AND s.shift_date = v_today AND s.published AND s.employee_id = hr.rota_me(p_tenant);
  EXCEPTION WHEN others THEN v_failed := v_failed || 'shifts'::text;
  END;

  -- The same list as Today, without the ones this person snoozed there
  BEGIN
    v_inbox := core.approvals_inbox(p_tenant)::jsonb;
    SELECT coalesce(jsonb_agg(jsonb_build_object('title', i->>'title', 'detail', i->>'detail', 'link', i->>'link', 'since', i->>'since') ORDER BY o), '[]'::jsonb)
      INTO v_approvals
    FROM jsonb_array_elements(coalesce(v_inbox->'items', '[]'::jsonb)) WITH ORDINALITY x(i, o)
    WHERE NOT EXISTS (SELECT 1 FROM core.today_snoozes z WHERE z.tenant_id = p_tenant AND z.user_id = v_user
                        AND z.item_key = i->>'key' AND z.snoozed_until > now());
    IF jsonb_array_length(coalesce(v_inbox->'skipped', '[]'::jsonb)) > 0 THEN v_failed := v_failed || 'approvals'::text; END IF;
  EXCEPTION WHEN others THEN v_failed := v_failed || 'approvals'::text;
  END;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('title', t->>'title', 'due_date', t->>'due_date', 'priority', t->>'priority',
             'overdue', (t->>'due_date')::date < v_today) ORDER BY (t->>'due_date')::date, t->>'priority'), '[]'::jsonb)
      INTO v_tasks
    FROM jsonb_array_elements(coalesce(projects.my_tasks(p_tenant), '[]'::jsonb)) t
    WHERE NOT coalesce((t->>'is_done')::boolean, false) AND (t->>'due_date') IS NOT NULL AND (t->>'due_date')::date <= v_today;
  EXCEPTION WHEN others THEN v_failed := v_failed || 'tasks'::text;
  END;

  RETURN jsonb_build_object('date', v_today, 'shifts', v_shifts, 'approvals', v_approvals, 'tasks', v_tasks, 'failed', to_jsonb(v_failed));
END;
$$;

-- What it did before, under its own name: the company part, for owners and managers only
ALTER FUNCTION planning.morning_build(UUID) RENAME TO morning_build_company;

CREATE FUNCTION planning.morning_build(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE mine JSONB; v_user UUID := auth.uid(); v_blocked TEXT;
BEGIN
  IF v_user IS NULL OR NOT planning.morning_member(p_tenant, v_user) THEN
    RAISE EXCEPTION 'Not found' USING ERRCODE = '42501';
  END IF;
  v_blocked := planning.morning_blocked(p_tenant);
  IF v_blocked IS NOT NULL THEN
    IF planning.morning_allowed(p_tenant, v_user) THEN
      RETURN planning.morning_build_company(p_tenant) || '{"scope": "company", "failed": ["approvals"]}'::jsonb;
    END IF;
    RETURN jsonb_build_object('scope', 'personal', 'blocked', v_blocked);
  END IF;
  mine := planning.morning_mine(p_tenant);
  IF planning.morning_allowed(p_tenant, v_user) THEN
    RETURN planning.morning_build_company(p_tenant) || mine || jsonb_build_object('scope', 'company');
  END IF;
  RETURN mine || jsonb_build_object('scope', 'personal', 'tenant', p_tenant, 'user', v_user,
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'name', (SELECT coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), nullif(u.raw_user_meta_data->>'name', ''), split_part(u.email, '@', 1))
               FROM auth.users u WHERE u.id = v_user),
    'currency', 'USD', 'cash', '[]'::jsonb, 'owed', '[]'::jsonb, 'owed_total', 0, 'overdue_total', 0, 'proposals', '[]'::jsonb);
END;
$$;

ALTER TABLE planning.morning_runs DROP CONSTRAINT morning_runs_status_check;
ALTER TABLE planning.morning_runs ADD CONSTRAINT morning_runs_status_check
  CHECK (status IN ('running', 'sending', 'sent', 'failed', 'skipped'));

CREATE OR REPLACE FUNCTION planning.morning_srv_skip(p_key TEXT, p_run UUID, p_reason TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  UPDATE planning.morning_runs SET status = 'skipped', error = left(p_reason, 500) WHERE id = p_run AND status = 'running';
END;
$$;

-- Settings and sending: open to everyone in the company. The live bodies are edited in place, so
-- anything added to them since stays; a body that no longer matches stops the migration.
DO $do$
DECLARE r RECORD; v_def TEXT; v_new TEXT;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('planning.morning_get_prefs(uuid)', $q$'allowed', true,$q$, $q$'allowed', true, 'full', planning.morning_allowed(p_tenant, auth.uid()),
    'approves', EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer'),$q$),
    ('planning.morning_save_prefs(uuid,boolean,text,text,boolean,text)', 'Only owners and managers can get the morning summary', 'Only people in this company can get the morning email'),
    ('planning.morning_srv_due(text,integer,uuid,uuid)', NULL, NULL)) v(fn, old_text, new_text)
  LOOP
    v_def := pg_get_functiondef(r.fn::regprocedure);
    v_new := replace(v_def, 'NOT planning.morning_allowed(', 'NOT planning.morning_member(');
    IF v_new = v_def THEN RAISE EXCEPTION '9280: % has changed, check it first', r.fn; END IF;
    IF r.old_text IS NOT NULL THEN
      IF position(r.old_text IN v_new) = 0 THEN RAISE EXCEPTION '9280: % has changed, check it first', r.fn; END IF;
      v_new := replace(v_new, r.old_text, r.new_text);
    END IF;
    EXECUTE v_new;
  END LOOP;
END $do$;

REVOKE ALL ON FUNCTION planning.morning_member(UUID, UUID), planning.morning_blocked(UUID), planning.morning_mine(UUID), planning.morning_build(UUID),
  planning.morning_build_company(UUID), planning.morning_srv_skip(TEXT, UUID, TEXT) FROM PUBLIC, anon, authenticated;
-- The server calls this with the anon key; it refuses without the server key
GRANT EXECUTE ON FUNCTION planning.morning_srv_skip(TEXT, UUID, TEXT) TO anon, authenticated;
