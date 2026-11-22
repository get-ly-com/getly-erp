-- 220: The owner's morning summary.
-- One email a day per person who switches it on (owners and managers): cash position and shortfall,
-- who owes money, pending agent proposals (each with signed Approve / Reject links) and today's tasks.
--   planning.morning_prefs     per person per company: on/off, send time, time zone, WhatsApp
--   planning.morning_runs      one row per summary made, with how it was sent
--   planning.morning_used      single-use record of every approve/reject link that was used
-- pg_cron runs planning.morning_kick() every 15 minutes; when someone is due it posts to
-- /api/morning/run with the server key. The route asks planning.morning_srv_data for the numbers
-- (worked out as that person, so their access rules apply), has Claude write it plainly, and hands
-- it to planning.morning_srv_send (Resend via pg_net, same as scheduled reports).
-- Additive only.

CREATE TABLE IF NOT EXISTS planning.morning_prefs (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  enabled BOOLEAN NOT NULL DEFAULT true,
  send_time TIME NOT NULL DEFAULT '07:00',
  tz TEXT NOT NULL DEFAULT 'UTC',
  whatsapp BOOLEAN NOT NULL DEFAULT false,
  phone TEXT,
  last_sent_on DATE,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

CREATE TABLE IF NOT EXISTS planning.morning_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  for_date DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'sending', 'sent', 'failed')),
  channel TEXT,
  request_id BIGINT,
  error TEXT,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS morning_runs_tenant_idx ON planning.morning_runs (tenant_id, user_id, started_at DESC);

CREATE TABLE IF NOT EXISTS planning.morning_used (
  jti TEXT PRIMARY KEY,
  tenant_id UUID NOT NULL,
  proposal_id UUID NOT NULL,
  used_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE planning.morning_prefs ENABLE ROW LEVEL SECURITY;
ALTER TABLE planning.morning_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE planning.morning_used ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON planning.morning_prefs, planning.morning_runs, planning.morning_used FROM anon, authenticated;

-- Who may get it: owners and managers of the company
CREATE OR REPLACE FUNCTION planning.morning_allowed(p_tenant UUID, p_user UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = p_user
                  AND m.role IN ('owner', 'admin', 'manager'));
$$;

-- Server work runs "as" the person: auth.uid() and every access rule then apply to them
CREATE OR REPLACE FUNCTION planning.morning_act_as(p_user UUID)
RETURNS VOID LANGUAGE sql SET search_path = '' AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user::text, true);
$$;

-- Settings page
CREATE OR REPLACE FUNCTION planning.morning_get_prefs(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r planning.morning_prefs;
BEGIN
  IF NOT planning.morning_allowed(p_tenant, auth.uid()) THEN
    RETURN jsonb_build_object('allowed', false);
  END IF;
  SELECT * INTO r FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = auth.uid();
  RETURN jsonb_build_object('allowed', true, 'saved', r.user_id IS NOT NULL,
    'enabled', coalesce(r.enabled, false), 'send_time', to_char(coalesce(r.send_time, '07:00'), 'HH24:MI'),
    'tz', coalesce(r.tz, 'UTC'), 'whatsapp', coalesce(r.whatsapp, false), 'phone', r.phone,
    'last_sent_on', r.last_sent_on,
    'recent', coalesce((SELECT jsonb_agg(jsonb_build_object('for_date', x.for_date, 'status', x.status, 'error', x.error) ORDER BY x.started_at DESC)
                          FROM (SELECT * FROM planning.morning_runs WHERE tenant_id = p_tenant AND user_id = auth.uid() ORDER BY started_at DESC LIMIT 5) x), '[]'::jsonb));
END;
$$;

CREATE OR REPLACE FUNCTION planning.morning_save_prefs(p_tenant UUID, p_enabled BOOLEAN, p_send_time TEXT, p_tz TEXT, p_whatsapp BOOLEAN, p_phone TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_time TIME; v_phone TEXT := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), '');
BEGIN
  IF auth.uid() IS NULL OR NOT planning.morning_allowed(p_tenant, auth.uid()) THEN
    RAISE EXCEPTION 'Only owners and managers can get the morning summary' USING ERRCODE = '42501';
  END IF;
  BEGIN v_time := p_send_time::time; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Pick a send time like 07:00'; END;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = p_tz) THEN RAISE EXCEPTION 'Unknown time zone'; END IF;
  IF coalesce(p_whatsapp, false) AND (v_phone IS NULL OR v_phone !~ '^\+?[0-9]{8,15}$') THEN
    RAISE EXCEPTION 'Add a WhatsApp number with the country code, like +447700900123';
  END IF;
  INSERT INTO planning.morning_prefs (tenant_id, user_id, enabled, send_time, tz, whatsapp, phone)
    VALUES (p_tenant, auth.uid(), coalesce(p_enabled, true), v_time, p_tz, coalesce(p_whatsapp, false), v_phone)
  ON CONFLICT (tenant_id, user_id) DO UPDATE SET enabled = excluded.enabled, send_time = excluded.send_time, tz = excluded.tz,
    whatsapp = excluded.whatsapp, phone = excluded.phone, updated_at = now(),
    -- moving the time later today lets today's summary still go out
    last_sent_on = CASE WHEN excluded.send_time <> planning.morning_prefs.send_time OR excluded.tz <> planning.morning_prefs.tz THEN NULL ELSE planning.morning_prefs.last_sent_on END;
  RETURN planning.morning_get_prefs(p_tenant);
END;
$$;

-- The numbers, worked out as the current auth.uid()
CREATE OR REPLACE FUNCTION planning.morning_build(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user UUID := auth.uid();
  v_tz TEXT := coalesce((SELECT tz FROM planning.morning_prefs WHERE tenant_id = p_tenant AND user_id = v_user), 'UTC');
  v_today DATE := (now() AT TIME ZONE v_tz)::date;
  cash JSONB := '[]'::jsonb; aged JSON; owed JSONB := '[]'::jsonb; owed_total NUMERIC := 0; overdue_total NUMERIC := 0;
  tasks JSONB := '[]'::jsonb; props JSONB;
  v_name TEXT; v_company TEXT; v_currency TEXT;
BEGIN
  IF v_user IS NULL OR NOT planning.morning_allowed(p_tenant, v_user) THEN
    RAISE EXCEPTION 'Only owners and managers can get the morning summary' USING ERRCODE = '42501';
  END IF;
  SELECT name INTO v_company FROM public.tenants WHERE id = p_tenant;
  SELECT coalesce(nullif(au.raw_user_meta_data->>'full_name', ''), nullif(au.raw_user_meta_data->>'name', ''), split_part(au.email, '@', 1))
    INTO v_name FROM auth.users au WHERE au.id = v_user;

  BEGIN cash := coalesce(planning.cash_shortfall(p_tenant), '[]'::jsonb);
  EXCEPTION WHEN others THEN cash := '[]'::jsonb; END;

  BEGIN
    aged := accounting.aged_balances(p_tenant, 'receivable');
    SELECT coalesce(jsonb_agg(r ORDER BY (r->>'overdue')::numeric DESC, (r->>'total')::numeric DESC) FILTER (WHERE n <= 8), '[]'::jsonb),
           coalesce(sum((r->>'total')::numeric), 0), coalesce(sum((r->>'overdue')::numeric), 0)
      INTO owed, owed_total, overdue_total
    FROM (
      SELECT jsonb_build_object('name', x->>'name', 'total', (x->>'total')::numeric,
               'overdue', coalesce((x->>'days_1_30')::numeric, 0) + coalesce((x->>'days_31_60')::numeric, 0)
                        + coalesce((x->>'days_61_90')::numeric, 0) + coalesce((x->>'days_over_90')::numeric, 0),
               'over_60', coalesce((x->>'days_61_90')::numeric, 0) + coalesce((x->>'days_over_90')::numeric, 0)) r,
             row_number() OVER (ORDER BY coalesce((x->>'days_1_30')::numeric, 0) + coalesce((x->>'days_31_60')::numeric, 0)
                        + coalesce((x->>'days_61_90')::numeric, 0) + coalesce((x->>'days_over_90')::numeric, 0) DESC, (x->>'total')::numeric DESC) n
      FROM jsonb_array_elements(coalesce((aged::jsonb)->'rows', '[]'::jsonb)) x
      WHERE coalesce((x->>'total')::numeric, 0) > 0
    ) s;
  EXCEPTION WHEN others THEN owed := '[]'::jsonb; END;

  BEGIN
    SELECT coalesce(jsonb_agg(jsonb_build_object('title', t->>'title', 'due_date', t->>'due_date', 'priority', t->>'priority',
             'overdue', (t->>'due_date')::date < v_today) ORDER BY (t->>'due_date')::date, t->>'priority'), '[]'::jsonb)
      INTO tasks
    FROM jsonb_array_elements(coalesce(projects.my_tasks(p_tenant), '[]'::jsonb)) t
    WHERE NOT coalesce((t->>'is_done')::boolean, false) AND (t->>'due_date') IS NOT NULL AND (t->>'due_date')::date <= v_today;
  EXCEPTION WHEN others THEN tasks := '[]'::jsonb; END;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'agent', p.agent, 'title', p.title, 'summary', left(p.summary, 400),
           'total', p.total, 'currency', p.currency, 'items', jsonb_array_length(coalesce(p.items, '[]'::jsonb)), 'created_at', p.created_at)
           ORDER BY p.created_at), '[]'::jsonb)
    INTO props FROM planning.agent_proposals p WHERE p.tenant_id = p_tenant AND p.status = 'pending';

  v_currency := coalesce((SELECT c->>'currency' FROM jsonb_array_elements(cash) c LIMIT 1),
                         (SELECT currency FROM planning.agent_proposals WHERE tenant_id = p_tenant AND currency IS NOT NULL LIMIT 1), 'USD');

  RETURN jsonb_build_object('company', v_company, 'name', v_name, 'date', v_today, 'currency', v_currency, 'tenant', p_tenant, 'user', v_user,
    'cash', cash, 'owed', owed, 'owed_total', owed_total, 'overdue_total', overdue_total, 'proposals', props, 'tasks', tasks);
END;
$$;

-- Signed-in preview (the settings page "See today's summary")
CREATE OR REPLACE FUNCTION planning.morning_preview_data(p_tenant UUID)
RETURNS JSONB LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$ SELECT planning.morning_build(p_tenant); $$;

-- Server: claims who is due now (or one person straight away with p_tenant/p_user)
CREATE OR REPLACE FUNCTION planning.morning_srv_due(p_key TEXT, p_limit INT DEFAULT 20, p_tenant UUID DEFAULT NULL, p_user UUID DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE out JSONB := '[]'::jsonb; r RECORD; v_run UUID;
BEGIN
  PERFORM analytics.check_key(p_key);
  FOR r IN
    SELECT mp.*, (now() AT TIME ZONE mp.tz)::date AS local_day FROM planning.morning_prefs mp
     WHERE (p_tenant IS NOT NULL AND mp.tenant_id = p_tenant AND mp.user_id = p_user)
        OR (p_tenant IS NULL AND mp.enabled
            AND (now() AT TIME ZONE mp.tz)::time >= mp.send_time
            AND (mp.last_sent_on IS NULL OR mp.last_sent_on < (now() AT TIME ZONE mp.tz)::date))
     ORDER BY mp.send_time LIMIT greatest(1, least(coalesce(p_limit, 20), 50))
     FOR UPDATE SKIP LOCKED
  LOOP
    IF NOT planning.morning_allowed(r.tenant_id, r.user_id) THEN
      UPDATE planning.morning_prefs SET enabled = false WHERE tenant_id = r.tenant_id AND user_id = r.user_id; CONTINUE;
    END IF;
    UPDATE planning.morning_prefs SET last_sent_on = r.local_day WHERE tenant_id = r.tenant_id AND user_id = r.user_id;
    INSERT INTO planning.morning_runs (tenant_id, user_id, for_date) VALUES (r.tenant_id, r.user_id, r.local_day) RETURNING id INTO v_run;
    out := out || jsonb_build_object('run', v_run, 'tenant', r.tenant_id, 'user', r.user_id, 'whatsapp', r.whatsapp AND r.phone IS NOT NULL, 'phone', r.phone);
  END LOOP;
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION planning.morning_srv_data(p_key TEXT, p_tenant UUID, p_user UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  PERFORM planning.morning_act_as(p_user);
  RETURN planning.morning_build(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION planning.morning_srv_send(p_key TEXT, p_run UUID, p_subject TEXT, p_html TEXT, p_text TEXT, p_channel TEXT DEFAULT 'email')
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  g planning.morning_runs;
  api_key TEXT := einvoice.get_secret('resend_api_key');
  sender TEXT := einvoice.get_secret('reminder_email_from');
  v_email TEXT; v_company TEXT; v_id BIGINT;
BEGIN
  PERFORM analytics.check_key(p_key);
  SELECT * INTO g FROM planning.morning_runs WHERE id = p_run FOR UPDATE;
  IF g.id IS NULL OR g.status <> 'running' THEN RAISE EXCEPTION 'This summary was already handled'; END IF;
  IF api_key IS NULL OR sender IS NULL THEN
    UPDATE planning.morning_runs SET status = 'failed', error = 'Email sending isn''t set up yet' WHERE id = g.id;
    RETURN jsonb_build_object('status', 'failed');
  END IF;
  SELECT email INTO v_email FROM auth.users WHERE id = g.user_id;
  SELECT name INTO v_company FROM public.tenants WHERE id = g.tenant_id;
  IF v_email IS NULL THEN
    UPDATE planning.morning_runs SET status = 'failed', error = 'No email address' WHERE id = g.id;
    RETURN jsonb_build_object('status', 'failed');
  END IF;
  v_id := net.http_post(url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', '"' || replace(left(coalesce(v_company, 'Get-ly'), 80), '"', '') || '" <' || sender || '>',
      'to', jsonb_build_array(v_email), 'subject', left(p_subject, 200), 'html', left(p_html, 900000), 'text', left(p_text, 200000)),
    headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
    timeout_milliseconds := 10000);
  UPDATE planning.morning_runs SET status = 'sending', channel = coalesce(p_channel, 'email'), request_id = v_id, sent_at = now() WHERE id = g.id;
  RETURN jsonb_build_object('status', 'sending');
END;
$$;

CREATE OR REPLACE FUNCTION planning.morning_srv_fail(p_key TEXT, p_run UUID, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  UPDATE planning.morning_runs SET status = 'failed', error = left(p_error, 500) WHERE id = p_run AND status = 'running';
END;
$$;

-- Server: an approve/reject link was opened and confirmed. The route has checked the signature and
-- expiry; this makes it single-use and calls decide_agent as that person (their role checks apply).
CREATE OR REPLACE FUNCTION planning.morning_srv_decide(p_key TEXT, p_jti TEXT, p_tenant UUID, p_user UUID, p_proposal UUID, p_approve BOOLEAN)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE res JSON;
BEGIN
  PERFORM analytics.check_key(p_key);
  IF p_jti IS NULL OR length(p_jti) < 16 THEN RAISE EXCEPTION 'Bad link'; END IF;
  BEGIN
    INSERT INTO planning.morning_used (jti, tenant_id, proposal_id) VALUES (p_jti, p_tenant, p_proposal);
  EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'This link was already used'; END;
  IF NOT planning.morning_allowed(p_tenant, p_user) THEN RAISE EXCEPTION 'You are no longer a manager of this company' USING ERRCODE = '42501'; END IF;
  PERFORM planning.morning_act_as(p_user);
  res := planning.decide_agent(p_tenant, p_proposal, p_approve, 'From the morning summary', NULL);
  RETURN res;
END;
$$;

-- Server: what a link points at, for the confirm page
CREATE OR REPLACE FUNCTION planning.morning_srv_proposal(p_key TEXT, p_tenant UUID, p_proposal UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM analytics.check_key(p_key);
  RETURN (SELECT jsonb_build_object('title', p.title, 'summary', p.summary, 'status', p.status, 'agent', p.agent,
            'total', p.total, 'currency', p.currency, 'company', t.name)
          FROM planning.agent_proposals p JOIN public.tenants t ON t.id = p.tenant_id
          WHERE p.id = p_proposal AND p.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION planning.morning_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  UPDATE planning.morning_runs g SET status = CASE WHEN r.status_code BETWEEN 200 AND 299 THEN 'sent' ELSE 'failed' END,
         error = CASE WHEN r.status_code BETWEEN 200 AND 299 THEN NULL ELSE 'Email service said ' || coalesce(r.status_code::text, 'nothing') END
    FROM net._http_response r WHERE g.status = 'sending' AND r.id = g.request_id;
  IF k IS NULL OR NOT EXISTS (
       SELECT 1 FROM planning.morning_prefs mp WHERE mp.enabled AND (now() AT TIME ZONE mp.tz)::time >= mp.send_time
          AND (mp.last_sent_on IS NULL OR mp.last_sent_on < (now() AT TIME ZONE mp.tz)::date)) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(url := accounting.app_url() || '/api/morning/run',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION planning.morning_allowed(UUID, UUID), planning.morning_act_as(UUID), planning.morning_build(UUID),
  planning.morning_kick(), planning.morning_get_prefs(UUID), planning.morning_save_prefs(UUID, BOOLEAN, TEXT, TEXT, BOOLEAN, TEXT),
  planning.morning_preview_data(UUID),
  planning.morning_srv_due(TEXT, INT, UUID, UUID), planning.morning_srv_data(TEXT, UUID, UUID),
  planning.morning_srv_send(TEXT, UUID, TEXT, TEXT, TEXT, TEXT), planning.morning_srv_fail(TEXT, UUID, TEXT),
  planning.morning_srv_decide(TEXT, TEXT, UUID, UUID, UUID, BOOLEAN), planning.morning_srv_proposal(TEXT, UUID, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION planning.morning_get_prefs(UUID), planning.morning_save_prefs(UUID, BOOLEAN, TEXT, TEXT, BOOLEAN, TEXT),
  planning.morning_preview_data(UUID) TO authenticated;
-- The server calls these with the anon key; each refuses without the server key
GRANT EXECUTE ON FUNCTION planning.morning_srv_due(TEXT, INT, UUID, UUID), planning.morning_srv_data(TEXT, UUID, UUID),
  planning.morning_srv_send(TEXT, UUID, TEXT, TEXT, TEXT, TEXT), planning.morning_srv_fail(TEXT, UUID, TEXT),
  planning.morning_srv_decide(TEXT, TEXT, UUID, UUID, UUID, BOOLEAN), planning.morning_srv_proposal(TEXT, UUID, UUID) TO anon, authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('morning-summary') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'morning-summary');
  PERFORM cron.schedule('morning-summary', '*/15 * * * *', 'SELECT planning.morning_kick()');
END $$;
