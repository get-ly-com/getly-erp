-- NOTE: applied live in three parts (441a_behavior_events, 441b_profiles_rfm, 441c_journeys). The applied
-- versions are the source of truth: experience_fits is STABLE (it reads now()), rfm_overview groups by distinct
-- customer email, and journey_tick keeps the wait marker in a local variable. See the Supabase migration history.
-- 441: Journeys engine, behavioural events, funnels and RFM churn scoring.
--  * marketing.behavior_events: clicks, page views, sign-ups and any custom event from the company's
--    own website or app (public tracker at /api/t with the company's site key).
--  * Profiles gain purchases (accounting.invoices): orders, revenue, last order, RFM scores and
--    segment (Champions, Loyal, At risk, Hibernating, New customer, Needs attention) and churn risk.
--  * Journeys: trigger (form, segment, event, purchase, gone quiet) → steps (email, SMS, wait,
--    branch, exit), worked every minute by marketing.journey_tick().

-- ============ Behavioural events ============
ALTER TABLE marketing.settings ADD COLUMN IF NOT EXISTS site_key TEXT;
ALTER TABLE marketing.settings ALTER COLUMN site_key SET DEFAULT marketing.new_token(12);
UPDATE marketing.settings SET site_key = marketing.new_token(12) WHERE site_key IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS settings_site_key ON marketing.settings (site_key);

CREATE TABLE IF NOT EXISTS marketing.behavior_events (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  visitor_id TEXT NOT NULL,
  email TEXT,
  name TEXT NOT NULL,
  props JSONB NOT NULL DEFAULT '{}'::jsonb,
  url TEXT,
  session_id TEXT,
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS behavior_events_tenant ON marketing.behavior_events (tenant_id, name, at DESC);
CREATE INDEX IF NOT EXISTS behavior_events_visitor ON marketing.behavior_events (tenant_id, visitor_id, at);
CREATE INDEX IF NOT EXISTS behavior_events_email ON marketing.behavior_events (tenant_id, lower(email)) WHERE email IS NOT NULL;
ALTER TABLE marketing.behavior_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.behavior_events FROM anon, authenticated;

-- Public, through /api/t: one event from a website or app. The site key names the company.
CREATE OR REPLACE FUNCTION marketing.track_event(p_site TEXT, p_visitor TEXT, p_name TEXT, p_props JSONB, p_url TEXT, p_email TEXT, p_session TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_tenant UUID;
  v_visitor TEXT := CASE WHEN coalesce(p_visitor, '') ~ '^[A-Za-z0-9_-]{8,64}$' THEN p_visitor END;
  v_name TEXT := lower(left(regexp_replace(btrim(coalesce(p_name, '')), '[^A-Za-z0-9_ .:-]', '', 'g'), 60));
  v_email TEXT := CASE WHEN p_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN lower(left(btrim(p_email), 254)) END;
BEGIN
  SELECT tenant_id INTO v_tenant FROM marketing.settings WHERE site_key = p_site;
  IF v_tenant IS NULL OR v_visitor IS NULL OR v_name = '' THEN RETURN; END IF;
  -- Keep a runaway script from flooding the table: 120 events a minute per visitor
  IF (SELECT count(*) FROM marketing.behavior_events WHERE tenant_id = v_tenant AND visitor_id = v_visitor AND at > now() - interval '1 minute') >= 120 THEN RETURN; END IF;
  -- Once someone says who they are, earlier anonymous events become theirs too
  IF v_email IS NOT NULL THEN
    UPDATE marketing.behavior_events SET email = v_email WHERE tenant_id = v_tenant AND visitor_id = v_visitor AND email IS NULL;
  ELSE
    SELECT email INTO v_email FROM marketing.behavior_events WHERE tenant_id = v_tenant AND visitor_id = v_visitor AND email IS NOT NULL ORDER BY at DESC LIMIT 1;
  END IF;
  INSERT INTO marketing.behavior_events (tenant_id, visitor_id, email, name, props, url, session_id)
  VALUES (v_tenant, v_visitor, v_email, v_name,
    CASE WHEN jsonb_typeof(p_props) = 'object' AND length(p_props::text) <= 4000 THEN p_props ELSE '{}'::jsonb END,
    left(nullif(btrim(coalesce(p_url, '')), ''), 500), left(nullif(p_session, ''), 64));
END $$;
REVOKE ALL ON FUNCTION marketing.track_event(TEXT, TEXT, TEXT, JSONB, TEXT, TEXT, TEXT) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION marketing.track_event(TEXT, TEXT, TEXT, JSONB, TEXT, TEXT, TEXT) TO anon;

-- Analytics: top events, live feed, sessions and drop-off
CREATE OR REPLACE FUNCTION marketing.behavior_overview(p_tenant UUID, p_days INT)
RETURNS JSON LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE since TIMESTAMPTZ := now() - make_interval(days => least(greatest(coalesce(p_days, 30), 1), 365));
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  -- Every company gets a site key the first time it opens Analytics
  BEGIN
    INSERT INTO marketing.settings (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  EXCEPTION WHEN others THEN NULL; END;
  RETURN json_build_object(
    'site_key', (SELECT site_key FROM marketing.settings WHERE tenant_id = p_tenant),
    'events', (SELECT count(*) FROM marketing.behavior_events WHERE tenant_id = p_tenant AND at >= since),
    'visitors', (SELECT count(DISTINCT visitor_id) FROM marketing.behavior_events WHERE tenant_id = p_tenant AND at >= since),
    'identified', (SELECT count(DISTINCT email) FROM marketing.behavior_events WHERE tenant_id = p_tenant AND at >= since),
    'sessions', (SELECT count(DISTINCT session_id) FROM marketing.behavior_events WHERE tenant_id = p_tenant AND at >= since),
    'live', (SELECT count(DISTINCT visitor_id) FROM marketing.behavior_events WHERE tenant_id = p_tenant AND at >= now() - interval '5 minutes'),
    'top', coalesce((SELECT json_agg(t) FROM (SELECT name, count(*) n, count(DISTINCT visitor_id) people FROM marketing.behavior_events
      WHERE tenant_id = p_tenant AND at >= since GROUP BY name ORDER BY count(*) DESC LIMIT 25) t), '[]'::json),
    'pages', coalesce((SELECT json_agg(t) FROM (SELECT split_part(url, '?', 1) url, count(*) n,
        -- the last page of a session is where people dropped off
        count(*) FILTER (WHERE last_in_session) exits
      FROM (SELECT url, row_number() OVER (PARTITION BY session_id ORDER BY at DESC) = 1 last_in_session
              FROM marketing.behavior_events WHERE tenant_id = p_tenant AND at >= since AND name = 'page_view' AND url IS NOT NULL) e
      GROUP BY 1 ORDER BY 2 DESC LIMIT 15) t), '[]'::json),
    'feed', coalesce((SELECT json_agg(t) FROM (SELECT name, coalesce(email, left(visitor_id, 10)) who, url, at FROM marketing.behavior_events
      WHERE tenant_id = p_tenant ORDER BY at DESC LIMIT 30) t), '[]'::json),
    'daily', coalesce((SELECT json_agg(t ORDER BY d) FROM (SELECT date_trunc('day', at)::date d, count(*) n, count(DISTINCT visitor_id) people
      FROM marketing.behavior_events WHERE tenant_id = p_tenant AND at >= since GROUP BY 1) t), '[]'::json));
END $$;

-- Funnel: of the people who did step 1, how many then did step 2, then step 3 ... (in order)
CREATE OR REPLACE FUNCTION marketing.funnel(p_tenant UUID, p_steps TEXT[], p_days INT)
RETURNS JSON LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  since TIMESTAMPTZ := now() - make_interval(days => least(greatest(coalesce(p_days, 30), 1), 365));
  i INT; out JSONB := '[]'::jsonb; n INT;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(array_length(p_steps, 1), 0) < 2 OR array_length(p_steps, 1) > 8 THEN RAISE EXCEPTION 'Pick 2 to 8 steps'; END IF;
  CREATE TEMP TABLE IF NOT EXISTS _f (visitor_id TEXT PRIMARY KEY, at TIMESTAMPTZ) ON COMMIT DROP;
  DELETE FROM _f;
  INSERT INTO _f SELECT visitor_id, min(at) FROM marketing.behavior_events
   WHERE tenant_id = p_tenant AND at >= since AND name = lower(p_steps[1]) GROUP BY visitor_id;
  SELECT count(*) INTO n FROM _f;
  out := out || jsonb_build_object('step', lower(p_steps[1]), 'people', n);
  FOR i IN 2 .. array_length(p_steps, 1) LOOP
    UPDATE _f SET at = x.at FROM (
      SELECT f.visitor_id, min(e.at) at FROM _f f JOIN marketing.behavior_events e
        ON e.tenant_id = p_tenant AND e.visitor_id = f.visitor_id AND e.name = lower(p_steps[i]) AND e.at > f.at
       GROUP BY f.visitor_id) x WHERE _f.visitor_id = x.visitor_id;
    DELETE FROM _f WHERE NOT EXISTS (SELECT 1 FROM marketing.behavior_events e WHERE e.tenant_id = p_tenant AND e.visitor_id = _f.visitor_id
      AND e.name = lower(p_steps[i]) AND e.at = _f.at);
    SELECT count(*) INTO n FROM _f;
    out := out || jsonb_build_object('step', lower(p_steps[i]), 'people', n);
  END LOOP;
  RETURN out::json;
END $$;

-- ============ Profiles with purchases, RFM and churn ============
CREATE OR REPLACE FUNCTION marketing.profile_keys(p_tenant UUID, p_search TEXT, p_limit INT)
RETURNS TABLE (k TEXT, at TIMESTAMPTZ) LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT k, max(at) FROM (
    SELECT lower(address) k, coalesce(sent_at, created_at) at FROM marketing.sends WHERE tenant_id = p_tenant AND channel = 'email' AND NOT coalesce(test_mode, false)
    UNION ALL SELECT lower(email), at FROM marketing.touches WHERE tenant_id = p_tenant AND email IS NOT NULL
    UNION ALL SELECT visitor_id, at FROM marketing.touches tt WHERE tenant_id = p_tenant AND email IS NULL AND visitor_id IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM marketing.touches t2 WHERE t2.tenant_id = p_tenant AND t2.visitor_id = tt.visitor_id AND t2.email IS NOT NULL)
    UNION ALL SELECT lower(email), at FROM marketing.behavior_events WHERE tenant_id = p_tenant AND email IS NOT NULL
    UNION ALL SELECT lower(customer_email), coalesce(invoice_date::timestamptz, created_at) FROM accounting.invoices WHERE tenant_id = p_tenant AND customer_email LIKE '%@%'
    UNION ALL SELECT phone, changed_at FROM marketing.wa_consents WHERE tenant_id = p_tenant
    UNION ALL SELECT phone, changed_at FROM marketing.sms_consents WHERE tenant_id = p_tenant
  ) s WHERE k LIKE '%' || lower(btrim(coalesce(p_search, ''))) || '%' GROUP BY k ORDER BY max(at) DESC LIMIT p_limit;
$$;

CREATE OR REPLACE FUNCTION marketing.profile_traits(p_tenant UUID, p_key TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  k TEXT := lower(btrim(coalesce(p_key, '')));
  v_email TEXT; v_phone TEXT; v_visitors TEXT[];
  v_name TEXT;
  sent INT := 0; opened INT := 0; clicked INT := 0; visits INT := 0; forms INT := 0; events INT := 0;
  sms_ok BOOLEAN := false; wa_ok BOOLEAN := false; email_ok BOOLEAN := true;
  last_at TIMESTAMPTZ; v_source TEXT; v_score INT; v_stage TEXT; v_channel TEXT; v_last_event TEXT;
  orders INT := 0; revenue NUMERIC := 0; last_order DATE; r INT; f INT; mo INT; v_rfm TEXT; v_churn TEXT;
  below INT; total INT;
BEGIN
  IF k = '' THEN RETURN NULL; END IF;
  IF k LIKE '%@%' THEN v_email := k;
  ELSIF k ~ '^\+?[0-9 ()-]{6,20}$' THEN v_phone := regexp_replace(k, '[^0-9+]', '', 'g');
  ELSE
    SELECT lower(email) INTO v_email FROM marketing.touches WHERE tenant_id = p_tenant AND visitor_id = k AND email IS NOT NULL ORDER BY at DESC LIMIT 1;
    IF v_email IS NULL THEN
      SELECT lower(email) INTO v_email FROM marketing.behavior_events WHERE tenant_id = p_tenant AND visitor_id = k AND email IS NOT NULL ORDER BY at DESC LIMIT 1;
    END IF;
  END IF;

  SELECT array_agg(DISTINCT visitor_id) INTO v_visitors FROM marketing.touches
   WHERE tenant_id = p_tenant AND visitor_id IS NOT NULL AND (visitor_id = k OR (v_email IS NOT NULL AND lower(email) = v_email));

  IF v_email IS NOT NULL THEN
    SELECT count(*) FILTER (WHERE sent_at IS NOT NULL), count(*) FILTER (WHERE opened_at IS NOT NULL),
           count(*) FILTER (WHERE clicked_at IS NOT NULL), max(greatest(sent_at, opened_at, clicked_at)), max(name)
      INTO sent, opened, clicked, last_at, v_name
      FROM marketing.sends WHERE tenant_id = p_tenant AND lower(address) = v_email AND NOT coalesce(test_mode, false);
    -- Opens and clicks show interest; a send on its own doesn't
    last_at := (SELECT max(greatest(opened_at, clicked_at)) FROM marketing.sends WHERE tenant_id = p_tenant AND lower(address) = v_email AND NOT coalesce(test_mode, false));
    email_ok := NOT coalesce(marketing.suppressed(p_tenant, v_email), false);
    SELECT count(*), sum(coalesce(base_amount, amount)), max(coalesce(invoice_date, created_at::date)), coalesce(v_name, max(customer_name))
      INTO orders, revenue, last_order, v_name
      FROM accounting.invoices WHERE tenant_id = p_tenant AND lower(customer_email) = v_email AND status NOT IN ('draft', 'void', 'cancelled');
  ELSE
    email_ok := false;
  END IF;

  SELECT count(*) FILTER (WHERE kind = 'visit'), count(*) FILTER (WHERE kind = 'form'), greatest(last_at, max(at))
    INTO visits, forms, last_at
    FROM marketing.touches
   WHERE tenant_id = p_tenant AND (visitor_id = ANY (coalesce(v_visitors, '{}')) OR (v_email IS NOT NULL AND lower(email) = v_email));
  SELECT utm_source INTO v_source FROM marketing.touches
   WHERE tenant_id = p_tenant AND utm_source IS NOT NULL
     AND (visitor_id = ANY (coalesce(v_visitors, '{}')) OR (v_email IS NOT NULL AND lower(email) = v_email))
   ORDER BY at DESC LIMIT 1;

  SELECT count(*), greatest(last_at, max(at)), (array_agg(name ORDER BY at DESC))[1] INTO events, last_at, v_last_event
    FROM marketing.behavior_events WHERE tenant_id = p_tenant AND (visitor_id = k OR (v_email IS NOT NULL AND lower(email) = v_email));
  IF last_order IS NOT NULL THEN last_at := greatest(last_at, last_order::timestamptz); END IF;

  IF v_phone IS NOT NULL THEN
    SELECT status = 'opted_in', coalesce(v_name, name) INTO sms_ok, v_name FROM marketing.sms_consents WHERE tenant_id = p_tenant AND phone = v_phone;
    SELECT status = 'opted_in', coalesce(v_name, name) INTO wa_ok, v_name FROM marketing.wa_consents WHERE tenant_id = p_tenant AND phone = v_phone;
  END IF;

  -- RFM, 1 to 5 each. Monetary is ranked against this company's other customers.
  IF coalesce(orders, 0) > 0 THEN
    r := CASE WHEN last_order >= current_date - 30 THEN 5 WHEN last_order >= current_date - 60 THEN 4 WHEN last_order >= current_date - 120 THEN 3
              WHEN last_order >= current_date - 240 THEN 2 ELSE 1 END;
    f := CASE WHEN orders >= 10 THEN 5 WHEN orders >= 5 THEN 4 WHEN orders >= 3 THEN 3 WHEN orders = 2 THEN 2 ELSE 1 END;
    SELECT count(*) FILTER (WHERE rev < revenue), count(*) INTO below, total FROM (
      SELECT sum(coalesce(base_amount, amount)) rev FROM accounting.invoices
       WHERE tenant_id = p_tenant AND customer_email LIKE '%@%' AND status NOT IN ('draft', 'void', 'cancelled') GROUP BY lower(customer_email)) x;
    mo := 1 + floor(4.0 * below / greatest(total, 1))::int;
    v_rfm := CASE
      WHEN r >= 4 AND f >= 4 THEN 'champions'
      WHEN r >= 3 AND f >= 3 THEN 'loyal'
      WHEN r >= 4 AND f = 1 THEN 'new_customer'
      WHEN r <= 2 AND f >= 3 THEN 'at_risk'
      WHEN r = 1 THEN 'hibernating'
      ELSE 'needs_attention' END;
    v_churn := CASE WHEN v_rfm IN ('at_risk', 'hibernating') THEN 'high' WHEN v_rfm = 'needs_attention' THEN 'medium' ELSE 'low' END;
  END IF;

  v_score := least(100, opened * 5 + clicked * 15 + visits * 5 + forms * 25 + least(events, 20) * 2 + coalesce(orders, 0) * 20);
  IF last_at IS NOT NULL AND last_at < now() - interval '90 days' THEN v_score := v_score / 3; END IF;
  v_stage := CASE
    WHEN last_at IS NOT NULL AND last_at < now() - interval '90 days' THEN 'dormant'
    WHEN coalesce(orders, 0) > 0 THEN 'customer'
    WHEN forms > 0 THEN 'lead'
    WHEN v_score >= 30 THEN 'engaged'
    ELSE 'new' END;
  v_channel := CASE
    WHEN coalesce(wa_ok, false) THEN 'whatsapp'
    WHEN email_ok AND (clicked > 0 OR opened >= visits) AND sent > 0 THEN 'email'
    WHEN coalesce(sms_ok, false) THEN 'sms'
    WHEN visits > 0 OR events > 0 THEN 'web'
    WHEN email_ok THEN 'email'
    ELSE 'web' END;

  RETURN jsonb_build_object('key', k, 'email', v_email, 'phone', v_phone, 'name', v_name,
    'emails_sent', sent, 'emails_opened', opened, 'emails_clicked', clicked, 'visits', visits, 'forms', forms,
    'events', events, 'last_event', v_last_event,
    'email_ok', email_ok, 'sms_ok', coalesce(sms_ok, false), 'whatsapp_ok', coalesce(wa_ok, false),
    'orders', coalesce(orders, 0), 'revenue', coalesce(revenue, 0), 'last_order', last_order,
    'rfm', CASE WHEN r IS NULL THEN NULL ELSE jsonb_build_object('r', r, 'f', f, 'm', mo) END, 'rfm_segment', v_rfm, 'churn_risk', v_churn,
    'score', v_score, 'stage', v_stage, 'channel', v_channel, 'source', v_source, 'last_seen', last_at);
END $$;

-- Audiences can now pick RFM segments, churn risk and "did event"
CREATE OR REPLACE FUNCTION marketing.experience_fits(p_audience JSONB, p_traits JSONB)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT (jsonb_array_length(coalesce(p_audience->'stages', '[]')) = 0 OR p_audience->'stages' ? (p_traits->>'stage'))
     AND (jsonb_array_length(coalesce(p_audience->'sources', '[]')) = 0 OR p_audience->'sources' ? lower(coalesce(p_traits->>'source', '')))
     AND (jsonb_array_length(coalesce(p_audience->'channels', '[]')) = 0 OR p_audience->'channels' ? (p_traits->>'channel'))
     AND (jsonb_array_length(coalesce(p_audience->'rfm', '[]')) = 0 OR p_audience->'rfm' ? coalesce(p_traits->>'rfm_segment', ''))
     AND (coalesce(p_audience->>'churn', '') = '' OR p_audience->>'churn' = coalesce(p_traits->>'churn_risk', ''))
     AND (coalesce(p_audience->>'last_event', '') = '' OR lower(p_audience->>'last_event') = coalesce(p_traits->>'last_event', ''))
     AND (coalesce((p_audience->>'inactive_days')::int, 0) = 0
          OR (p_traits->>'last_seen') IS NULL OR (p_traits->>'last_seen')::timestamptz < now() - make_interval(days => (p_audience->>'inactive_days')::int))
     AND coalesce((p_traits->>'score')::int, 0) >= coalesce((p_audience->>'min_score')::int, 0)
     AND coalesce((p_traits->>'score')::int, 0) <= coalesce((p_audience->>'max_score')::int, 100);
$$;

-- RFM board: how many customers sit in each segment, and their revenue
CREATE OR REPLACE FUNCTION marketing.rfm_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(x ORDER BY revenue DESC) FROM (
    SELECT t->>'rfm_segment' segment, count(*) people, sum((t->>'revenue')::numeric) revenue,
      json_agg(json_build_object('key', t->>'key', 'name', t->>'name', 'revenue', t->>'revenue', 'orders', t->>'orders', 'last_order', t->>'last_order')
        ORDER BY (t->>'revenue')::numeric DESC) FILTER (WHERE true) top
    FROM (SELECT marketing.profile_traits(p_tenant, lower(customer_email)) t FROM accounting.invoices
           WHERE tenant_id = p_tenant AND customer_email LIKE '%@%' AND status NOT IN ('draft', 'void', 'cancelled') GROUP BY lower(customer_email) LIMIT 5000) p
    WHERE t->>'rfm_segment' IS NOT NULL GROUP BY 1) x), '[]'::json);
END $$;

-- ============ Journeys ============
-- Journey emails go out through the normal queue
DO $$
DECLARE d TEXT := pg_get_functiondef('marketing.send_queue'::regproc);
BEGIN
  IF position($q$s.kind IN ('campaign', 'test', 'transactional')$q$ IN d) > 0 THEN
    EXECUTE replace(d, $q$s.kind IN ('campaign', 'test', 'transactional')$q$, $q$s.kind IN ('campaign', 'test', 'transactional', 'journey')$q$);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION marketing.journey_check(p_trigger JSONB, p_steps JSONB)
RETURNS VOID LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $$
DECLARE s JSONB; i INT := 0; n INT := jsonb_array_length(coalesce(p_steps, '[]'));
BEGIN
  IF coalesce(p_trigger->>'type', '') NOT IN ('form', 'segment', 'event', 'purchase', 'manual') THEN RAISE EXCEPTION 'Pick what starts the journey'; END IF;
  IF p_trigger->>'type' = 'event' AND coalesce(btrim(p_trigger->>'event'), '') = '' THEN RAISE EXCEPTION 'Name the event that starts it'; END IF;
  IF n = 0 THEN RAISE EXCEPTION 'Add at least one step'; END IF;
  IF n > 40 THEN RAISE EXCEPTION 'A journey can have up to 40 steps'; END IF;
  FOR s IN SELECT * FROM jsonb_array_elements(p_steps) LOOP
    i := i + 1;
    CASE s->>'type'
      WHEN 'email' THEN IF coalesce(btrim(s->>'subject'), '') = '' OR coalesce(btrim(s->>'text'), '') = '' THEN RAISE EXCEPTION 'Step %: an email needs a subject and a message', i; END IF;
      WHEN 'sms' THEN IF coalesce(btrim(s->>'text'), '') = '' THEN RAISE EXCEPTION 'Step %: write the text message', i; END IF;
      WHEN 'wait' THEN IF coalesce((s->>'hours')::numeric, 0) <= 0 OR (s->>'hours')::numeric > 24 * 365 THEN RAISE EXCEPTION 'Step %: wait between 1 hour and a year', i; END IF;
      WHEN 'branch' THEN
        IF coalesce(s->>'if', '') NOT IN ('opened', 'clicked', 'customer', 'stage', 'score', 'event', 'rfm') THEN RAISE EXCEPTION 'Step %: pick a condition', i; END IF;
        IF coalesce((s->>'goto')::int, -1) < 1 OR (s->>'goto')::int > n + 1 THEN RAISE EXCEPTION 'Step %: “go to step” must be between 1 and %', i, n + 1; END IF;
      WHEN 'exit' THEN NULL;
      ELSE RAISE EXCEPTION 'Step %: unknown step', i;
    END CASE;
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION marketing.journey_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(x ORDER BY x.status = 'active' DESC, x.updated_at DESC) FROM (
    SELECT j.id, j.name, j.status, j.trigger, j.steps, j.started_at, j.updated_at,
      (SELECT count(*) FROM marketing.journey_runs r WHERE r.journey_id = j.id) entered,
      (SELECT count(*) FROM marketing.journey_runs r WHERE r.journey_id = j.id AND r.status = 'active') active,
      (SELECT count(*) FROM marketing.journey_runs r WHERE r.journey_id = j.id AND r.status = 'done') finished,
      (SELECT count(*) FROM marketing.journey_runs r WHERE r.journey_id = j.id AND r.status = 'exited') exited,
      (SELECT json_object_agg(node_id, n) FROM (SELECT node_id, count(*) n FROM marketing.journey_steps s WHERE s.journey_id = j.id GROUP BY node_id) z) per_step,
      (SELECT json_build_object('sent', count(*), 'opened', count(opened_at), 'clicked', count(clicked_at)) FROM marketing.sends s WHERE s.journey_id = j.id AND s.kind = 'journey') email
    FROM marketing.journeys j WHERE j.tenant_id = p_tenant) x), '[]'::json);
END $$;

CREATE OR REPLACE FUNCTION marketing.journey_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id UUID;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF length(btrim(coalesce(p_data->>'name', ''))) = 0 THEN RAISE EXCEPTION 'Name the journey'; END IF;
  PERFORM marketing.journey_check(p_data->'trigger', p_data->'steps');
  IF p_id IS NULL THEN
    INSERT INTO marketing.journeys (tenant_id, name, status, trigger, steps, graph, entry, created_by)
    VALUES (p_tenant, btrim(p_data->>'name'), 'draft', p_data->'trigger', p_data->'steps', '{}'::jsonb, p_data->'trigger'->>'type', auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE marketing.journeys SET name = btrim(p_data->>'name'), trigger = p_data->'trigger', steps = p_data->'steps',
      entry = p_data->'trigger'->>'type', updated_at = now()
     WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION marketing.journey_status(p_tenant UUID, p_id UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF p_status NOT IN ('active', 'paused', 'draft') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  -- Starting a journey only lets in people from now on (no flood from history)
  UPDATE marketing.journeys SET status = p_status, updated_at = now(),
    started_at = CASE WHEN p_status = 'active' AND started_at IS NULL THEN now() ELSE started_at END,
    polled_at = CASE WHEN p_status = 'active' AND polled_at IS NULL THEN now() ELSE polled_at END
   WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION marketing.journey_delete(p_tenant UUID, p_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  UPDATE marketing.sends SET status = 'cancelled' WHERE journey_id = p_id AND tenant_id = p_tenant AND status IN ('queued', 'held');
  DELETE FROM marketing.journey_steps WHERE journey_id = p_id AND tenant_id = p_tenant;
  DELETE FROM marketing.journey_runs WHERE journey_id = p_id AND tenant_id = p_tenant;
  DELETE FROM marketing.journeys WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END $$;

-- Put people in by hand (manual journeys, or tests): emails or phones, one per line
CREATE OR REPLACE FUNCTION marketing.journey_enroll(p_tenant UUID, p_id UUID, p_people TEXT)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE n INT;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM marketing.journeys WHERE id = p_id AND tenant_id = p_tenant AND status = 'active') THEN RAISE EXCEPTION 'Start the journey first'; END IF;
  INSERT INTO marketing.journey_runs (tenant_id, journey_id, person_key, email, phone, status, node_id, due_at)
  SELECT p_tenant, p_id, k, CASE WHEN k LIKE '%@%' THEN k END, CASE WHEN k NOT LIKE '%@%' THEN regexp_replace(k, '[^0-9+]', '', 'g') END, 'active', '0', now()
    FROM (SELECT DISTINCT lower(btrim(x)) k FROM regexp_split_to_table(coalesce(p_people, ''), '[\s,;]+') x) y
   WHERE k ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR k ~ '^\+?[0-9]{7,15}$'
   LIMIT 5000
  ON CONFLICT (journey_id, person_key) DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- The engine. Every minute: let new people in, then move everyone whose next step is due.
CREATE OR REPLACE FUNCTION marketing.journey_tick()
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  j RECORD; r RECORD; st JSONB; t JSONB; i INT; guard INT; n_steps INT; outcome TEXT; cond BOOLEAN;
  v_since TIMESTAMPTZ; entered INT := 0; moved INT := 0; rendered RECORD; v_sms UUID; v_mode TEXT; v_status TEXT; v_due TIMESTAMPTZ;
  v_first TEXT;
BEGIN
  -- 1. Entry
  FOR j IN SELECT * FROM marketing.journeys WHERE status = 'active' LOOP
    v_since := coalesce(j.polled_at, j.started_at, now());
    IF j.trigger->>'type' = 'form' THEN
      INSERT INTO marketing.journey_runs (tenant_id, journey_id, person_key, email, status, node_id, due_at)
      SELECT DISTINCT ON (lower(t.email)) j.tenant_id, j.id, lower(t.email), lower(t.email), 'active', '0', now()
        FROM marketing.touches t WHERE t.tenant_id = j.tenant_id AND t.kind = 'form' AND t.email IS NOT NULL AND t.at > v_since
         AND (coalesce(j.trigger->>'page_id', '') = '' OR t.landing_page_id::text = j.trigger->>'page_id')
      ON CONFLICT (journey_id, person_key) DO NOTHING;
    ELSIF j.trigger->>'type' = 'event' THEN
      INSERT INTO marketing.journey_runs (tenant_id, journey_id, person_key, email, status, node_id, due_at)
      SELECT DISTINCT ON (coalesce(e.email, e.visitor_id)) j.tenant_id, j.id, coalesce(e.email, e.visitor_id), e.email, 'active', '0', now()
        FROM marketing.behavior_events e WHERE e.tenant_id = j.tenant_id AND e.name = lower(j.trigger->>'event') AND e.at > v_since
      ON CONFLICT (journey_id, person_key) DO NOTHING;
    ELSIF j.trigger->>'type' = 'purchase' THEN
      INSERT INTO marketing.journey_runs (tenant_id, journey_id, person_key, email, name, status, node_id, due_at)
      SELECT DISTINCT ON (lower(v.customer_email)) j.tenant_id, j.id, lower(v.customer_email), lower(v.customer_email), left(v.customer_name, 200), 'active', '0', now()
        FROM accounting.invoices v WHERE v.tenant_id = j.tenant_id AND v.customer_email LIKE '%@%' AND v.created_at > v_since AND v.status NOT IN ('draft', 'void', 'cancelled')
      ON CONFLICT (journey_id, person_key) DO NOTHING;
    ELSIF j.trigger->>'type' = 'segment' AND v_since < now() - interval '15 minutes' THEN
      -- Segments (incl. "gone quiet" and RFM) are rechecked every 15 minutes
      INSERT INTO marketing.journey_runs (tenant_id, journey_id, person_key, email, phone, name, status, node_id, due_at)
      SELECT j.tenant_id, j.id, tr->>'key', tr->>'email', tr->>'phone', left(tr->>'name', 200), 'active', '0', now()
        FROM (SELECT marketing.profile_traits(j.tenant_id, pk.k) tr FROM marketing.profile_keys(j.tenant_id, '', 3000) pk) x
       WHERE marketing.experience_fits(coalesce(j.trigger->'audience', '{}'), tr)
       LIMIT 1000
      ON CONFLICT (journey_id, person_key) DO NOTHING;
    ELSE
      CONTINUE;
    END IF;
    GET DIAGNOSTICS i = ROW_COUNT;
    entered := entered + i;
    UPDATE marketing.journeys SET polled_at = now() WHERE id = j.id;
  END LOOP;

  -- 2. Steps
  FOR r IN
    SELECT jr.*, jj.steps, jj.name AS jname, jj.trigger AS jtrigger FROM marketing.journey_runs jr JOIN marketing.journeys jj ON jj.id = jr.journey_id
     WHERE jr.status = 'active' AND jr.due_at <= now() AND jj.status = 'active'
     ORDER BY jr.due_at LIMIT 500 FOR UPDATE OF jr SKIP LOCKED
  LOOP
    i := coalesce(nullif(r.node_id, '')::int, 0);
    n_steps := jsonb_array_length(r.steps);
    v_status := 'active'; v_due := now(); guard := 0;
    -- Goal reached (a purchase since they entered) ends the journey early
    IF coalesce((r.jtrigger->>'exit_on_purchase')::boolean, false) AND r.email IS NOT NULL AND EXISTS (
        SELECT 1 FROM accounting.invoices v WHERE v.tenant_id = r.tenant_id AND lower(v.customer_email) = r.email AND v.created_at > r.created_at AND v.status NOT IN ('draft', 'void', 'cancelled')) THEN
      UPDATE marketing.journey_runs SET status = 'exited', reason = 'Bought something (goal reached)', updated_at = now() WHERE id = r.id;
      CONTINUE;
    END IF;
    LOOP
      guard := guard + 1;
      IF guard > 25 THEN EXIT; END IF;
      IF i >= n_steps THEN v_status := 'done'; EXIT; END IF;
      st := r.steps->i;
      outcome := NULL;
      CASE st->>'type'
        WHEN 'wait' THEN
          IF r.waited_node = i::text THEN
            outcome := 'waited'; r.waited_node := NULL;
          ELSE
            r.waited_node := i::text;
            v_due := now() + make_interval(secs => ((st->>'hours')::numeric * 3600)::int);
            EXIT;
          END IF;
        WHEN 'email' THEN
          IF r.email IS NULL THEN outcome := 'skipped: no email';
          ELSIF marketing.suppressed(r.tenant_id, r.email) THEN outcome := 'skipped: unsubscribed';
          ELSE
            SELECT * INTO rendered FROM marketing.render_email(r.tenant_id, st->>'subject', st->>'preheader',
              jsonb_build_array(jsonb_build_object('type', 'text', 'text', st->>'text'))
              || CASE WHEN coalesce(st->>'button', '') <> '' AND marketing.is_web_link(st->>'url')
                      THEN jsonb_build_array(jsonb_build_object('type', 'button', 'label', st->>'button', 'url', st->>'url')) ELSE '[]'::jsonb END);
            v_first := coalesce(marketing.first_name(r.name), '');
            INSERT INTO marketing.sends (tenant_id, kind, channel, journey_id, run_id, node_id, address, name, fields, subject, html, text_body, links, created_by)
            VALUES (r.tenant_id, 'journey', 'email', r.journey_id, r.id, i::text, r.email, r.name, jsonb_build_object('first_name', v_first),
              left(st->>'subject', 200), rendered.html, rendered.text_body, rendered.links, NULL);
            outcome := 'email queued';
          END IF;
        WHEN 'sms' THEN
          IF r.phone IS NULL THEN outcome := 'skipped: no phone';
          ELSIF NOT EXISTS (SELECT 1 FROM marketing.sms_consents k WHERE k.tenant_id = r.tenant_id AND k.phone = r.phone AND k.status = 'opted_in') THEN outcome := 'skipped: not opted in';
          ELSE
            SELECT id INTO v_sms FROM marketing.sms_campaigns WHERE tenant_id = r.tenant_id AND name = left('Journey: ' || r.jname, 100) || ' · step ' || (i + 1);
            v_mode := CASE WHEN coalesce(demo.is_demo_tenant(r.tenant_id), false) THEN 'test'
                           ELSE coalesce((SELECT mode FROM marketing.sms_connections WHERE tenant_id = r.tenant_id), 'test') END;
            IF v_sms IS NULL THEN
              INSERT INTO marketing.sms_campaigns (tenant_id, name, body, status, mode, launched_at)
              VALUES (r.tenant_id, left('Journey: ' || r.jname, 100) || ' · step ' || (i + 1), left(st->>'text', 1000), 'sending', v_mode, now()) RETURNING id INTO v_sms;
            ELSE
              UPDATE marketing.sms_campaigns SET status = 'sending', body = left(st->>'text', 1000), mode = v_mode, finished_at = NULL WHERE id = v_sms;
            END IF;
            INSERT INTO marketing.sms_messages (tenant_id, campaign_id, phone, name) VALUES (r.tenant_id, v_sms, r.phone, r.name) ON CONFLICT DO NOTHING;
            outcome := 'text queued';
          END IF;
        WHEN 'branch' THEN
          t := CASE WHEN st->>'if' IN ('customer', 'stage', 'score', 'event', 'rfm') THEN marketing.profile_traits(r.tenant_id, r.person_key) END;
          cond := CASE st->>'if'
            WHEN 'opened' THEN EXISTS (SELECT 1 FROM marketing.sends s WHERE s.run_id = r.id AND s.opened_at IS NOT NULL)
            WHEN 'clicked' THEN EXISTS (SELECT 1 FROM marketing.sends s WHERE s.run_id = r.id AND s.clicked_at IS NOT NULL)
            WHEN 'customer' THEN coalesce((t->>'orders')::int, 0) > 0
            WHEN 'stage' THEN t->>'stage' = st->>'value'
            WHEN 'score' THEN coalesce((t->>'score')::int, 0) >= coalesce((st->>'value')::int, 0)
            WHEN 'rfm' THEN t->>'rfm_segment' = st->>'value'
            WHEN 'event' THEN EXISTS (SELECT 1 FROM marketing.behavior_events e WHERE e.tenant_id = r.tenant_id AND e.name = lower(st->>'value')
                                       AND (e.visitor_id = r.person_key OR lower(e.email) = r.email) AND e.at > r.created_at)
            ELSE false END;
          outcome := CASE WHEN cond THEN 'yes → step ' || (st->>'goto') ELSE 'no' END;
          INSERT INTO marketing.journey_steps (run_id, node_id, tenant_id, journey_id, outcome) VALUES (r.id, i::text, r.tenant_id, r.journey_id, outcome)
          ON CONFLICT (run_id, node_id) DO UPDATE SET outcome = EXCLUDED.outcome, at = now();
          i := CASE WHEN cond THEN (st->>'goto')::int - 1 ELSE i + 1 END;
          CONTINUE;
        WHEN 'exit' THEN
          v_status := 'exited';
          INSERT INTO marketing.journey_steps (run_id, node_id, tenant_id, journey_id, outcome) VALUES (r.id, i::text, r.tenant_id, r.journey_id, 'left the journey')
          ON CONFLICT (run_id, node_id) DO UPDATE SET outcome = EXCLUDED.outcome, at = now();
          EXIT;
        ELSE outcome := 'skipped: unknown step';
      END CASE;
      INSERT INTO marketing.journey_steps (run_id, node_id, tenant_id, journey_id, outcome) VALUES (r.id, i::text, r.tenant_id, r.journey_id, left(outcome, 200))
      ON CONFLICT (run_id, node_id) DO UPDATE SET outcome = EXCLUDED.outcome, at = now();
      i := i + 1;
    END LOOP;
    UPDATE marketing.journey_runs SET node_id = i::text, waited_node = r.waited_node, due_at = v_due, status = v_status,
      reason = CASE WHEN v_status = 'done' THEN 'Finished every step' ELSE reason END, updated_at = now() WHERE id = r.id;
    moved := moved + 1;
  END LOOP;
  RETURN json_build_object('entered', entered, 'moved', moved);
END $$;

CREATE OR REPLACE FUNCTION marketing.journey_people(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((SELECT json_agg(x) FROM (
    SELECT r.person_key, r.name, r.status, r.node_id, r.due_at, r.reason, r.created_at,
      (SELECT json_agg(json_build_object('step', s.node_id::int + 1, 'outcome', s.outcome, 'at', s.at) ORDER BY s.at) FROM marketing.journey_steps s WHERE s.run_id = r.id) history
      FROM marketing.journey_runs r WHERE r.tenant_id = p_tenant AND r.journey_id = p_id ORDER BY r.created_at DESC LIMIT 100) x), '[]'::json);
END $$;

REVOKE ALL ON FUNCTION marketing.journey_tick(), marketing.journey_check(JSONB, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION marketing.behavior_overview(UUID, INT), marketing.funnel(UUID, TEXT[], INT), marketing.rfm_overview(UUID),
  marketing.journey_list(UUID), marketing.journey_save(UUID, UUID, JSONB), marketing.journey_status(UUID, UUID, TEXT),
  marketing.journey_delete(UUID, UUID), marketing.journey_enroll(UUID, UUID, TEXT), marketing.journey_people(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.behavior_overview(UUID, INT), marketing.funnel(UUID, TEXT[], INT), marketing.rfm_overview(UUID),
  marketing.journey_list(UUID), marketing.journey_save(UUID, UUID, JSONB), marketing.journey_status(UUID, UUID, TEXT),
  marketing.journey_delete(UUID, UUID), marketing.journey_enroll(UUID, UUID, TEXT), marketing.journey_people(UUID, UUID) TO authenticated;

DO $$ BEGIN
  PERFORM cron.schedule('marketing-journeys', '* * * * *', 'select marketing.journey_tick()');
EXCEPTION WHEN others THEN NULL; END $$;
