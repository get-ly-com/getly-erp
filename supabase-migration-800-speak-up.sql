-- 800: Speak-up reports (whistleblowing) in Governance, /saas/governance/speak-up
-- * Anyone in the company can file a report: category, what happened, when, where, who was involved
--   (free text plus named people on the team), and can choose to stay anonymous.
-- * Anonymous: the reporter's identity is never stored. No reporter id, no audit trigger, no notification
--   back to them, and the received date is kept as a date only. They get a case reference and a private
--   follow-up code (only its hash is stored) to check the status, read replies and add information.
-- * Not anonymous: the reporter sees their own reports, the status and the replies in the app.
-- * Owners, admins and named case handlers (grc.speakup_handlers) see all cases, except any case that
--   names them (involved people) or that they filed themselves. That check runs in every handler RPC.
-- * EU Whistleblowing Directive (2019/1937) art. 9(1): acknowledge receipt within 7 days; give feedback
--   within 3 months of the acknowledgement (or of the end of the 7 days if nobody acknowledged).
-- * Tables have RLS on and no grants at all: nothing is readable through the API. Every read and write
--   goes through the SECURITY DEFINER functions below.
-- * Filing and the reporter's own follow-up are not gated by Access Brain on purpose: everyone in the
--   company must always be able to report. Handler actions call access.check, so an explicit deny on
--   governance blocks them.

CREATE TABLE grc.speakup_handlers (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  added_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  added_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);
CREATE INDEX speakup_handlers_user ON grc.speakup_handlers (user_id);

CREATE TABLE grc.speakup_cases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reference TEXT NOT NULL UNIQUE,
  category TEXT NOT NULL CHECK (category IN ('fraud', 'bribery', 'harassment', 'safety', 'data', 'discrimination', 'other')),
  what_happened TEXT NOT NULL CHECK (length(btrim(what_happened)) BETWEEN 1 AND 10000),
  happened_when TEXT NOT NULL DEFAULT '' CHECK (length(happened_when) <= 200),
  happened_where TEXT NOT NULL DEFAULT '' CHECK (length(happened_where) <= 300),
  people_involved TEXT NOT NULL DEFAULT '' CHECK (length(people_involved) <= 2000),
  involved_users UUID[] NOT NULL DEFAULT '{}',
  anonymous BOOLEAN NOT NULL DEFAULT false,
  reporter_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  access_hash TEXT,
  status TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received', 'investigating', 'closed_substantiated', 'closed_unsubstantiated', 'closed_no_action')),
  received_on DATE NOT NULL DEFAULT current_date,
  acknowledged_on DATE,
  feedback_on DATE,
  closed_on DATE,
  CHECK (NOT anonymous OR reporter_id IS NULL),
  CHECK (anonymous OR reporter_id IS NOT NULL OR access_hash IS NULL)
);
CREATE INDEX speakup_cases_tenant ON grc.speakup_cases (tenant_id, status, received_on);
CREATE INDEX speakup_cases_reporter ON grc.speakup_cases (reporter_id) WHERE reporter_id IS NOT NULL;

-- kind: ack and reply go to the reporter, note stays private, status and involved are the log,
-- reporter is a message from the reporter (by_user is never set for those)
CREATE TABLE grc.speakup_messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seq BIGINT GENERATED ALWAYS AS IDENTITY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  case_id UUID NOT NULL REFERENCES grc.speakup_cases(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('ack', 'reply', 'note', 'status', 'involved', 'reporter')),
  body TEXT NOT NULL DEFAULT '' CHECK (length(body) <= 10000),
  to_reporter BOOLEAN NOT NULL DEFAULT false,
  by_user UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (kind <> 'reporter' OR by_user IS NULL)
);
CREATE INDEX speakup_messages_case ON grc.speakup_messages (case_id, seq);
CREATE INDEX speakup_messages_tenant ON grc.speakup_messages (tenant_id);

ALTER TABLE grc.speakup_handlers ENABLE ROW LEVEL SECURITY;
ALTER TABLE grc.speakup_cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE grc.speakup_messages ENABLE ROW LEVEL SECURITY;
-- No permissive policies and no grants: not readable or writable through the API
REVOKE ALL ON grc.speakup_handlers, grc.speakup_cases, grc.speakup_messages FROM PUBLIC, anon, authenticated;

-- ============================================================ helpers
CREATE FUNCTION grc.speakup_ack_due(p_received DATE)
RETURNS DATE
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT p_received + 7; $$;

CREATE FUNCTION grc.speakup_feedback_due(p_received DATE, p_ack DATE)
RETURNS DATE
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT (coalesce(p_ack, p_received + 7) + interval '3 months')::date; $$;

-- Owner, admin or named handler
CREATE FUNCTION grc.speakup_can_handle(p_tenant UUID, p_user UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user AND role IN ('owner', 'admin'))
    OR (EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user)
      AND EXISTS (SELECT 1 FROM grc.speakup_handlers WHERE tenant_id = p_tenant AND user_id = p_user));
$$;

-- Someone named in the case, or who filed it, never handles it
CREATE FUNCTION grc.speakup_conflicted(p_case grc.speakup_cases, p_user UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SET search_path = ''
AS $$ SELECT p_user = ANY (p_case.involved_users) OR p_case.reporter_id IS NOT DISTINCT FROM p_user; $$;

-- Loads a case for a handler, or raises Not found (same message whether it is missing or off limits)
CREATE FUNCTION grc.speakup_handler_case(p_tenant UUID, p_case UUID, p_lock BOOLEAN DEFAULT false)
RETURNS grc.speakup_cases
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases;
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF NOT grc.speakup_can_handle(p_tenant, auth.uid()) THEN RAISE EXCEPTION 'Only case handlers can do that'; END IF;
  IF p_lock THEN
    SELECT * INTO v FROM grc.speakup_cases WHERE id = p_case AND tenant_id = p_tenant FOR UPDATE;
  ELSE
    SELECT * INTO v FROM grc.speakup_cases WHERE id = p_case AND tenant_id = p_tenant;
  END IF;
  IF v.id IS NULL OR grc.speakup_conflicted(v, auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN v;
END;
$$;

-- Bell alert to every handler who may see the case (no details in the alert)
CREATE FUNCTION grc.speakup_notify_handlers(p_case grc.speakup_cases, p_title TEXT, p_body TEXT, p_key TEXT)
RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_case.tenant_id, m.user_id, left(p_title, 200), left(p_body, 1000), '/saas/governance/speak-up?case=' || p_case.id, p_key
  FROM public.tenant_members m
  WHERE m.tenant_id = p_case.tenant_id
    AND grc.speakup_can_handle(p_case.tenant_id, m.user_id)
    AND NOT grc.speakup_conflicted(p_case, m.user_id)
    AND m.user_id IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- What a reporter sees: no handler names, no private notes, closed without the finding
CREATE FUNCTION grc.speakup_reporter_view(p_case grc.speakup_cases)
RETURNS JSON
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object(
    'id', p_case.id, 'reference', p_case.reference, 'category', p_case.category, 'what_happened', p_case.what_happened,
    'happened_when', p_case.happened_when, 'happened_where', p_case.happened_where, 'anonymous', p_case.anonymous,
    'status', CASE WHEN p_case.status LIKE 'closed%' THEN 'closed' ELSE p_case.status END,
    'received_on', p_case.received_on, 'acknowledged_on', p_case.acknowledged_on, 'closed_on', p_case.closed_on,
    'messages', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'from_me', x.kind = 'reporter', 'body', x.body,
        'on', x.at::date) ORDER BY x.seq), '[]'::json)
      FROM grc.speakup_messages x WHERE x.case_id = p_case.id AND (x.to_reporter OR x.kind = 'reporter')));
$$;

-- ============================================================ list
CREATE FUNCTION grc.speakup(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role TEXT := grc.must_read(p_tenant);
  v_handle BOOLEAN := grc.speakup_can_handle(p_tenant, auth.uid());
BEGIN
  RETURN json_build_object(
    'mine', (SELECT coalesce(json_agg(grc.speakup_reporter_view(c) ORDER BY c.received_on DESC, c.reference), '[]'::json)
      FROM grc.speakup_cases c WHERE c.tenant_id = p_tenant AND c.reporter_id = auth.uid()),
    'cases', CASE WHEN v_handle THEN (SELECT coalesce(json_agg(json_build_object(
        'id', c.id, 'reference', c.reference, 'category', c.category, 'summary', left(c.what_happened, 160),
        'anonymous', c.anonymous, 'reporter', CASE WHEN NOT c.anonymous THEN grc.person_name(c.reporter_id) END,
        'status', c.status, 'received_on', c.received_on, 'acknowledged_on', c.acknowledged_on, 'feedback_on', c.feedback_on,
        'closed_on', c.closed_on, 'ack_due', grc.speakup_ack_due(c.received_on),
        'feedback_due', grc.speakup_feedback_due(c.received_on, c.acknowledged_on),
        'last_from_reporter', (SELECT max(x.at)::date FROM grc.speakup_messages x WHERE x.case_id = c.id AND x.kind = 'reporter'))
        ORDER BY c.status LIKE 'closed%', c.received_on DESC, c.reference), '[]'::json)
      FROM grc.speakup_cases c WHERE c.tenant_id = p_tenant AND NOT grc.speakup_conflicted(c, auth.uid())) END,
    'handlers', (SELECT coalesce(json_agg(json_build_object('id', h.user_id, 'name', grc.person_name(h.user_id), 'added_at', h.added_at)
        ORDER BY grc.person_name(h.user_id)), '[]'::json)
      FROM grc.speakup_handlers h JOIN public.tenant_members m ON m.tenant_id = h.tenant_id AND m.user_id = h.user_id
      WHERE h.tenant_id = p_tenant),
    'people', grc.people(p_tenant),
    'can_handle', v_handle,
    'can_manage', v_role IN ('owner', 'admin'));
END;
$$;

CREATE FUNCTION grc.speakup_case(p_tenant UUID, p_case UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c grc.speakup_cases := grc.speakup_handler_case(p_tenant, p_case);
BEGIN
  RETURN json_build_object(
    'id', c.id, 'reference', c.reference, 'category', c.category, 'what_happened', c.what_happened,
    'happened_when', c.happened_when, 'happened_where', c.happened_where, 'people_involved', c.people_involved,
    'involved', (SELECT coalesce(json_agg(json_build_object('id', u, 'name', grc.person_name(u))), '[]'::json) FROM unnest(c.involved_users) u),
    'anonymous', c.anonymous, 'can_reach_reporter', NOT c.anonymous OR c.access_hash IS NOT NULL,
    'reporter', CASE WHEN NOT c.anonymous THEN grc.person_name(c.reporter_id) END,
    'status', c.status, 'received_on', c.received_on, 'acknowledged_on', c.acknowledged_on, 'feedback_on', c.feedback_on,
    'closed_on', c.closed_on, 'ack_due', grc.speakup_ack_due(c.received_on),
    'feedback_due', grc.speakup_feedback_due(c.received_on, c.acknowledged_on),
    'can_delete', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'messages', (SELECT coalesce(json_agg(json_build_object('id', x.id, 'kind', x.kind, 'body', x.body, 'to_reporter', x.to_reporter,
        'by', CASE WHEN x.kind = 'reporter' THEN NULL ELSE grc.person_name(x.by_user) END, 'at', x.at) ORDER BY x.seq), '[]'::json)
      FROM grc.speakup_messages x WHERE x.case_id = c.id));
END;
$$;

-- ============================================================ reporter side
-- Returns the reference, and for anonymous reports a follow-up code shown once
CREATE FUNCTION grc.speakup_file(p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_cat TEXT := coalesce(nullif(p_data->>'category', ''), 'other');
  v_what TEXT := btrim(coalesce(p_data->>'what_happened', ''));
  v_anon BOOLEAN := coalesce((p_data->>'anonymous')::boolean, false);
  v_users UUID[];
  v_ref TEXT;
  v_code TEXT;
  v grc.speakup_cases;
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF v_cat NOT IN ('fraud', 'bribery', 'harassment', 'safety', 'data', 'discrimination', 'other') THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF length(v_what) = 0 THEN RAISE EXCEPTION 'Say what happened'; END IF;
  IF length(v_what) > 10000 THEN RAISE EXCEPTION 'Keep it under 10,000 characters'; END IF;
  SELECT coalesce(array_agg(DISTINCT u), '{}') INTO v_users
  FROM (SELECT grc.uuid_or_null(x) u FROM jsonb_array_elements_text(coalesce(p_data->'involved_users', '[]'::jsonb)) x) s WHERE u IS NOT NULL;
  IF EXISTS (SELECT 1 FROM unnest(v_users) u WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = u)) THEN
    RAISE EXCEPTION 'Choose people on your team';
  END IF;
  LOOP
    v_ref := 'SU-' || upper(encode(extensions.gen_random_bytes(4), 'hex'));
    EXIT WHEN NOT EXISTS (SELECT 1 FROM grc.speakup_cases WHERE reference = v_ref);
  END LOOP;
  IF v_anon THEN
    v_code := upper(encode(extensions.gen_random_bytes(8), 'hex'));
    v_code := substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4) || '-' || substr(v_code, 9, 4) || '-' || substr(v_code, 13, 4);
  END IF;
  INSERT INTO grc.speakup_cases (tenant_id, reference, category, what_happened, happened_when, happened_where, people_involved,
    involved_users, anonymous, reporter_id, access_hash)
  VALUES (p_tenant, v_ref, v_cat, v_what, left(btrim(coalesce(p_data->>'happened_when', '')), 200),
    left(btrim(coalesce(p_data->>'happened_where', '')), 300), left(btrim(coalesce(p_data->>'people_involved', '')), 2000),
    v_users, v_anon, CASE WHEN v_anon THEN NULL ELSE auth.uid() END,
    CASE WHEN v_anon THEN encode(extensions.digest(v_code, 'sha256'), 'hex') END)
  RETURNING * INTO v;
  PERFORM grc.speakup_notify_handlers(v, 'New speak-up report ' || v_ref, 'Acknowledge it within 7 days.', 'speakup-new:' || v.id);
  RETURN json_build_object('id', CASE WHEN v_anon THEN NULL ELSE v.id END, 'reference', v_ref, 'code', v_code);
END;
$$;

-- Anonymous follow-up: reference plus code
CREATE FUNCTION grc.speakup_lookup(p_tenant UUID, p_reference TEXT, p_code TEXT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases;
BEGIN
  PERFORM grc.must_read(p_tenant);
  SELECT * INTO v FROM grc.speakup_cases WHERE tenant_id = p_tenant AND reference = upper(btrim(coalesce(p_reference, '')))
    AND access_hash = encode(extensions.digest(upper(btrim(coalesce(p_code, ''))), 'sha256'), 'hex');
  IF v.id IS NULL THEN RAISE EXCEPTION 'No report matches that reference and code'; END IF;
  RETURN grc.speakup_reporter_view(v);
END;
$$;

-- The reporter adds information. Own report (p_case), or anonymous with reference and code.
CREATE FUNCTION grc.speakup_follow_up(p_tenant UUID, p_case UUID, p_reference TEXT, p_code TEXT, p_body TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases;
  v_body TEXT := btrim(coalesce(p_body, ''));
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF length(v_body) NOT BETWEEN 1 AND 10000 THEN RAISE EXCEPTION 'Write your message'; END IF;
  IF p_case IS NOT NULL THEN
    SELECT * INTO v FROM grc.speakup_cases WHERE id = p_case AND tenant_id = p_tenant AND reporter_id = auth.uid();
  ELSE
    SELECT * INTO v FROM grc.speakup_cases WHERE tenant_id = p_tenant AND reference = upper(btrim(coalesce(p_reference, '')))
      AND access_hash = encode(extensions.digest(upper(btrim(coalesce(p_code, ''))), 'sha256'), 'hex');
  END IF;
  IF v.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  INSERT INTO grc.speakup_messages (tenant_id, case_id, kind, body, to_reporter, by_user, at)
  VALUES (p_tenant, v.id, 'reporter', v_body, false, NULL, CASE WHEN v.anonymous THEN date_trunc('day', now()) ELSE now() END);
  PERFORM grc.speakup_notify_handlers(v, 'New information on ' || v.reference, 'The reporter added a message.',
    'speakup-msg:' || v.id || ':' || to_char(now(), 'YYYYMMDDHH24MISS'));
END;
$$;

-- ============================================================ handler side
CREATE FUNCTION grc.speakup_acknowledge(p_tenant UUID, p_case UUID, p_body TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases := grc.speakup_handler_case(p_tenant, p_case, true);
  v_body TEXT := btrim(coalesce(p_body, ''));
BEGIN
  PERFORM access.check(p_tenant, false, true, 'Only case handlers can do that');
  IF v.acknowledged_on IS NOT NULL THEN RAISE EXCEPTION 'Already acknowledged on %', to_char(v.acknowledged_on, 'Mon DD, YYYY'); END IF;
  IF length(v_body) NOT BETWEEN 1 AND 10000 THEN RAISE EXCEPTION 'Write a short message to the reporter'; END IF;
  UPDATE grc.speakup_cases SET acknowledged_on = current_date WHERE id = v.id;
  INSERT INTO grc.speakup_messages (tenant_id, case_id, kind, body, to_reporter, by_user) VALUES (p_tenant, v.id, 'ack', v_body, true, auth.uid());
  IF v.reporter_id IS NOT NULL THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    VALUES (p_tenant, v.reporter_id, 'Your report ' || v.reference || ' was received', 'A case handler has acknowledged it.',
      '/saas/governance/speak-up', 'speakup-ack:' || v.id)
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
END;
$$;

-- p_to_reporter true: a reply the reporter reads. false: a private note for handlers.
CREATE FUNCTION grc.speakup_message(p_tenant UUID, p_case UUID, p_body TEXT, p_to_reporter BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases := grc.speakup_handler_case(p_tenant, p_case, true);
  v_body TEXT := btrim(coalesce(p_body, ''));
  v_to BOOLEAN := coalesce(p_to_reporter, false);
BEGIN
  PERFORM access.check(p_tenant, false, true, 'Only case handlers can do that');
  IF length(v_body) NOT BETWEEN 1 AND 10000 THEN RAISE EXCEPTION 'Write your message'; END IF;
  IF v_to AND v.anonymous AND v.access_hash IS NULL THEN RAISE EXCEPTION 'This reporter can''t be reached'; END IF;
  INSERT INTO grc.speakup_messages (tenant_id, case_id, kind, body, to_reporter, by_user)
  VALUES (p_tenant, v.id, CASE WHEN v_to THEN 'reply' ELSE 'note' END, v_body, v_to, auth.uid());
  IF v_to THEN
    -- The first reply also counts as the acknowledgement; a reply after that is feedback
    UPDATE grc.speakup_cases SET
      feedback_on = CASE WHEN acknowledged_on IS NOT NULL THEN coalesce(feedback_on, current_date) ELSE feedback_on END,
      acknowledged_on = coalesce(acknowledged_on, current_date)
    WHERE id = v.id;
    IF v.reporter_id IS NOT NULL THEN
      INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
      VALUES (p_tenant, v.reporter_id, 'Update on your report ' || v.reference, 'A case handler replied.', '/saas/governance/speak-up',
        'speakup-reply:' || v.id || ':' || to_char(now(), 'YYYYMMDDHH24MISS'))
      ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
    END IF;
  END IF;
END;
$$;

-- Closing needs a private reason. p_reply, if given, goes to the reporter and counts as feedback.
CREATE FUNCTION grc.speakup_set_status(p_tenant UUID, p_case UUID, p_status TEXT, p_note TEXT, p_reply TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases := grc.speakup_handler_case(p_tenant, p_case, true);
  v_note TEXT := btrim(coalesce(p_note, ''));
  v_reply TEXT := btrim(coalesce(p_reply, ''));
  v_label TEXT;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'Only case handlers can do that');
  v_label := CASE p_status WHEN 'received' THEN 'Received' WHEN 'investigating' THEN 'Investigating'
    WHEN 'closed_substantiated' THEN 'Closed, substantiated' WHEN 'closed_unsubstantiated' THEN 'Closed, not substantiated'
    WHEN 'closed_no_action' THEN 'Closed, no action' END;
  IF v_label IS NULL THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF p_status = v.status THEN RAISE EXCEPTION 'The case is already %', lower(v_label); END IF;
  IF p_status LIKE 'closed%' AND v_note = '' THEN RAISE EXCEPTION 'Say why you are closing it. It stays private to handlers.'; END IF;
  IF v_reply <> '' AND v.anonymous AND v.access_hash IS NULL THEN RAISE EXCEPTION 'This reporter can''t be reached'; END IF;
  IF length(v_note) > 10000 OR length(v_reply) > 10000 THEN RAISE EXCEPTION 'Keep it under 10,000 characters'; END IF;
  UPDATE grc.speakup_cases SET status = p_status,
    closed_on = CASE WHEN p_status LIKE 'closed%' THEN current_date END,
    acknowledged_on = CASE WHEN v_reply <> '' THEN coalesce(acknowledged_on, current_date) ELSE acknowledged_on END,
    feedback_on = CASE WHEN v_reply <> '' THEN coalesce(feedback_on, current_date) ELSE feedback_on END
  WHERE id = v.id;
  INSERT INTO grc.speakup_messages (tenant_id, case_id, kind, body, to_reporter, by_user)
  VALUES (p_tenant, v.id, 'status', v_label || CASE WHEN v_note <> '' THEN ': ' || v_note ELSE '' END, false, auth.uid());
  IF v_reply <> '' THEN
    INSERT INTO grc.speakup_messages (tenant_id, case_id, kind, body, to_reporter, by_user) VALUES (p_tenant, v.id, 'reply', v_reply, true, auth.uid());
  END IF;
  IF v.reporter_id IS NOT NULL AND (v_reply <> '' OR p_status LIKE 'closed%') THEN
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    VALUES (p_tenant, v.reporter_id, 'Update on your report ' || v.reference,
      CASE WHEN p_status LIKE 'closed%' THEN 'The case is closed.' ELSE 'A case handler replied.' END, '/saas/governance/speak-up',
      'speakup-status:' || v.id || ':' || to_char(now(), 'YYYYMMDDHH24MISS'))
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
END;
$$;

-- Name more people in the case. They lose access to it at once. Names can't be removed.
CREATE FUNCTION grc.speakup_add_involved(p_tenant UUID, p_case UUID, p_users UUID[])
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases := grc.speakup_handler_case(p_tenant, p_case, true);
  v_new UUID[];
BEGIN
  PERFORM access.check(p_tenant, false, true, 'Only case handlers can do that');
  SELECT coalesce(array_agg(DISTINCT u), '{}') INTO v_new FROM unnest(coalesce(p_users, '{}')) u WHERE u IS NOT NULL AND NOT u = ANY (v.involved_users);
  IF cardinality(v_new) = 0 THEN RAISE EXCEPTION 'Choose someone who isn''t named yet'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_new) u WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = u)) THEN
    RAISE EXCEPTION 'Choose people on your team';
  END IF;
  UPDATE grc.speakup_cases SET involved_users = involved_users || v_new WHERE id = v.id;
  INSERT INTO grc.speakup_messages (tenant_id, case_id, kind, body, to_reporter, by_user)
  VALUES (p_tenant, v.id, 'involved', 'Named in the case: ' || (SELECT string_agg(grc.person_name(u), ', ') FROM unnest(v_new) u), false, auth.uid());
END;
$$;

-- Owners and admins (not named in the case) can delete it with all its messages
CREATE FUNCTION grc.speakup_delete(p_tenant UUID, p_case UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v grc.speakup_cases;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  v := grc.speakup_handler_case(p_tenant, p_case, true);
  DELETE FROM grc.speakup_cases WHERE id = v.id AND tenant_id = p_tenant;
END;
$$;

-- Owners and admins choose the case handlers
CREATE FUNCTION grc.speakup_set_handler(p_tenant UUID, p_user UUID, p_on BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(p_on, false) THEN
    PERFORM grc.team_user(p_tenant, p_user);
    IF p_user IS NULL THEN RAISE EXCEPTION 'Choose someone on your team'; END IF;
    INSERT INTO grc.speakup_handlers (tenant_id, user_id, added_by) VALUES (p_tenant, p_user, auth.uid()) ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM grc.speakup_handlers WHERE tenant_id = p_tenant AND user_id = p_user;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
END;
$$;

-- ============================================================ daily alerts for late acknowledgements and feedback
CREATE FUNCTION grc.speakup_alerts()
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c grc.speakup_cases;
BEGIN
  FOR c IN SELECT * FROM grc.speakup_cases WHERE status NOT LIKE 'closed%' LOOP
    IF c.acknowledged_on IS NULL AND current_date >= grc.speakup_ack_due(c.received_on) - 2 THEN
      PERFORM grc.speakup_notify_handlers(c, 'Acknowledge ' || c.reference,
        CASE WHEN current_date > grc.speakup_ack_due(c.received_on) THEN 'The 7 days to acknowledge it have passed.' ELSE 'Acknowledge it within 7 days of receipt.' END,
        'speakup-ackdue:' || c.id || ':' || CASE WHEN current_date > grc.speakup_ack_due(c.received_on) THEN 'late' ELSE 'soon' END);
    END IF;
    IF c.feedback_on IS NULL AND current_date >= grc.speakup_feedback_due(c.received_on, c.acknowledged_on) - 14 THEN
      PERFORM grc.speakup_notify_handlers(c, 'Give feedback on ' || c.reference,
        CASE WHEN current_date > grc.speakup_feedback_due(c.received_on, c.acknowledged_on) THEN 'The 3 months to give feedback have passed.' ELSE 'Feedback is due within 3 months.' END,
        'speakup-fbdue:' || c.id || ':' || CASE WHEN current_date > grc.speakup_feedback_due(c.received_on, c.acknowledged_on) THEN 'late' ELSE 'soon' END);
    END IF;
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION
  grc.speakup_ack_due(DATE), grc.speakup_feedback_due(DATE, DATE), grc.speakup_can_handle(UUID, UUID),
  grc.speakup_conflicted(grc.speakup_cases, UUID), grc.speakup_handler_case(UUID, UUID, BOOLEAN),
  grc.speakup_notify_handlers(grc.speakup_cases, TEXT, TEXT, TEXT), grc.speakup_reporter_view(grc.speakup_cases),
  grc.speakup(UUID), grc.speakup_case(UUID, UUID), grc.speakup_file(UUID, JSONB), grc.speakup_lookup(UUID, TEXT, TEXT),
  grc.speakup_follow_up(UUID, UUID, TEXT, TEXT, TEXT), grc.speakup_acknowledge(UUID, UUID, TEXT),
  grc.speakup_message(UUID, UUID, TEXT, BOOLEAN), grc.speakup_set_status(UUID, UUID, TEXT, TEXT, TEXT),
  grc.speakup_add_involved(UUID, UUID, UUID[]), grc.speakup_delete(UUID, UUID), grc.speakup_set_handler(UUID, UUID, BOOLEAN),
  grc.speakup_alerts()
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
  grc.speakup(UUID), grc.speakup_case(UUID, UUID), grc.speakup_file(UUID, JSONB), grc.speakup_lookup(UUID, TEXT, TEXT),
  grc.speakup_follow_up(UUID, UUID, TEXT, TEXT, TEXT), grc.speakup_acknowledge(UUID, UUID, TEXT),
  grc.speakup_message(UUID, UUID, TEXT, BOOLEAN), grc.speakup_set_status(UUID, UUID, TEXT, TEXT, TEXT),
  grc.speakup_add_involved(UUID, UUID, UUID[]), grc.speakup_delete(UUID, UUID), grc.speakup_set_handler(UUID, UUID, BOOLEAN)
  TO authenticated;

SELECT cron.schedule('speakup-alerts', '45 6 * * *', 'SELECT grc.speakup_alerts()');
NOTIFY pgrst, 'reload schema';
