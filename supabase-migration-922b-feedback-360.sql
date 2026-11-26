-- 922b: 360 feedback (HR > 360 feedback, /saas/hr/feedback)
--
-- HR, or a person's line manager, starts a feedback round about one employee: a short set of rating (1 to 5) and
-- written questions, a due date and the people asked (their manager, peers, direct reports, others, and the
-- person themselves if wanted). Each rater answers in the app from "Asked of me" and gets a bell note.
--
-- Anonymity: nobody, HR included, can read one rater's answers (RLS on hr.feedback_raters is the rater only, and
-- no RPC returns them). Results show averages and comments per group. Peers, reports and others are each shown
-- only when the group has at least anonymous_min answers (default 3); smaller groups are pooled into "Others",
-- and if that pool is still too small its ratings and comments are held back. Self and manager answers are shown
-- as such, and the form tells the manager so. Comments come back in a shuffled order.
--
-- Who sees results: HR, whoever started the round and the person's line manager. The person sees them only when
-- the round is closed and "share with the person" is on.

CREATE TABLE hr.feedback_rounds (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subject_employee_id UUID NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 160),
  message TEXT CHECK (length(message) <= 2000),
  due_on DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  anonymous_min INT NOT NULL DEFAULT 3 CHECK (anonymous_min BETWEEN 2 AND 10),
  share_with_subject BOOLEAN NOT NULL DEFAULT false,
  questions JSONB NOT NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX feedback_rounds_tenant ON hr.feedback_rounds (tenant_id, status);
CREATE INDEX feedback_rounds_subject ON hr.feedback_rounds (subject_employee_id);

CREATE TABLE hr.feedback_raters (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  round_id UUID NOT NULL REFERENCES hr.feedback_rounds(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  relationship TEXT NOT NULL CHECK (relationship IN ('self', 'manager', 'peer', 'report', 'other')),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'submitted')),
  answers JSONB NOT NULL DEFAULT '{}'::jsonb,
  submitted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (round_id, user_id)
);
CREATE INDEX feedback_raters_user ON hr.feedback_raters (user_id, status);
CREATE INDEX feedback_raters_tenant ON hr.feedback_raters (tenant_id);

CREATE FUNCTION hr.fb_employee_name(p_employee UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT btrim(coalesce(first_name, '') || ' ' || coalesce(last_name, '')) FROM hr.employees WHERE id = p_employee $$;

-- HR, whoever started the round, or the subject's line manager
CREATE FUNCTION hr.fb_can_manage(p_tenant UUID, p_round UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND EXISTS (
      SELECT 1 FROM hr.feedback_rounds r JOIN hr.employees e ON e.id = r.subject_employee_id
      LEFT JOIN hr.employees m ON m.id = e.manager_id
      WHERE r.id = p_round AND r.tenant_id = p_tenant
        AND (hr.oo_is_hr(p_tenant) OR r.created_by = auth.uid() OR m.user_id = auth.uid()));
$$;

CREATE FUNCTION hr.fb_can_read_round(p_tenant UUID, p_round UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT hr.fb_can_manage(p_tenant, p_round)
    OR EXISTS (SELECT 1 FROM hr.feedback_raters x WHERE x.round_id = p_round AND x.tenant_id = p_tenant AND x.user_id = auth.uid())
    OR EXISTS (SELECT 1 FROM hr.feedback_rounds r JOIN hr.employees e ON e.id = r.subject_employee_id
               WHERE r.id = p_round AND r.tenant_id = p_tenant AND e.user_id = auth.uid() AND r.status = 'closed' AND r.share_with_subject);
$$;

CREATE FUNCTION hr.fb_default_questions()
RETURNS JSONB LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT '[
    {"id": "q1", "kind": "rating", "text": "Communicates clearly and keeps people informed"},
    {"id": "q2", "kind": "rating", "text": "Works well with others and helps the team"},
    {"id": "q3", "kind": "rating", "text": "Delivers good work on time"},
    {"id": "q4", "kind": "rating", "text": "Takes ownership and solves problems"},
    {"id": "q5", "kind": "rating", "text": "Treats people with respect"},
    {"id": "q6", "kind": "text", "text": "What should this person keep doing?"},
    {"id": "q7", "kind": "text", "text": "What could they do differently or better?"}
  ]'::jsonb;
$$;

CREATE FUNCTION hr.fb_notify(p_tenant UUID, p_user UUID, p_title TEXT, p_body TEXT, p_link TEXT, p_key TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p_tenant, p_user, left(p_title, 200), left(p_body, 1000), p_link, p_key
  WHERE p_user IS NOT NULL AND p_user IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
END $$;

ALTER TABLE hr.feedback_rounds ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON hr.feedback_rounds FOR SELECT TO authenticated USING (hr.fb_can_read_round(tenant_id, id));
ALTER TABLE hr.feedback_raters ENABLE ROW LEVEL SECURITY;
CREATE POLICY own_rows ON hr.feedback_raters FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
REVOKE ALL ON hr.feedback_rounds, hr.feedback_raters FROM PUBLIC, anon;
GRANT SELECT ON hr.feedback_rounds, hr.feedback_raters TO authenticated;
CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON hr.feedback_rounds FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ============================================================ overview
CREATE FUNCTION hr.feedback_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_hr BOOLEAN; v_me_emp UUID; v_has_reports BOOLEAN;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  v_hr := hr.oo_is_hr(p_tenant);
  SELECT id INTO v_me_emp FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() AND end_date IS NULL LIMIT 1;
  v_has_reports := v_me_emp IS NOT NULL AND EXISTS (SELECT 1 FROM hr.employees WHERE tenant_id = p_tenant AND manager_id = v_me_emp AND end_date IS NULL);

  RETURN json_build_object(
    'can_manage', v_hr,
    'can_start', v_hr OR v_has_reports,
    'default_questions', hr.fb_default_questions(),
    'people', grc.people(p_tenant),
    'tasks', (SELECT coalesce(json_agg(json_build_object(
        'rater_id', x.id, 'round_id', r.id, 'title', r.title, 'message', coalesce(r.message, ''), 'due_on', r.due_on,
        'subject', hr.fb_employee_name(r.subject_employee_id), 'relationship', x.relationship, 'status', x.status,
        'submitted_at', x.submitted_at, 'questions', r.questions, 'answers', x.answers, 'open', r.status = 'open')
        ORDER BY (x.status = 'pending') DESC, r.due_on NULLS LAST), '[]'::json)
      FROM hr.feedback_raters x JOIN hr.feedback_rounds r ON r.id = x.round_id
      WHERE x.tenant_id = p_tenant AND x.user_id = auth.uid() AND (r.status = 'open' OR x.status = 'submitted')),
    'rounds', (SELECT coalesce(json_agg(json_build_object(
        'id', r.id, 'title', r.title, 'message', coalesce(r.message, ''), 'due_on', r.due_on, 'status', r.status,
        'subject_employee_id', r.subject_employee_id, 'subject', hr.fb_employee_name(r.subject_employee_id),
        'anonymous_min', r.anonymous_min, 'share_with_subject', r.share_with_subject, 'questions', r.questions,
        'created_by', grc.person_name(r.created_by), 'created_at', r.created_at, 'closed_at', r.closed_at,
        'can_manage', hr.fb_can_manage(p_tenant, r.id), 'about_me', e.user_id = auth.uid(),
        'asked', (SELECT count(*) FROM hr.feedback_raters x WHERE x.round_id = r.id),
        'answered', (SELECT count(*) FROM hr.feedback_raters x WHERE x.round_id = r.id AND x.status = 'submitted'),
        'raters', CASE WHEN hr.fb_can_manage(p_tenant, r.id) THEN (SELECT coalesce(json_agg(json_build_object(
            'id', x.id, 'user_id', x.user_id, 'name', grc.person_name(x.user_id), 'relationship', x.relationship, 'status', x.status)
            ORDER BY x.relationship, grc.person_name(x.user_id)), '[]'::json) FROM hr.feedback_raters x WHERE x.round_id = r.id) ELSE '[]'::json END)
        ORDER BY (r.status = 'open') DESC, r.created_at DESC), '[]'::json)
      FROM hr.feedback_rounds r JOIN hr.employees e ON e.id = r.subject_employee_id
      WHERE r.tenant_id = p_tenant AND (hr.fb_can_manage(p_tenant, r.id) OR (e.user_id = auth.uid() AND r.status = 'closed' AND r.share_with_subject))),
    'employees', CASE WHEN v_hr OR v_has_reports THEN (SELECT coalesce(json_agg(json_build_object(
        'id', e.id, 'name', btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), 'job_title', coalesce(e.job_title, ''),
        'user_id', e.user_id, 'manager_user_id', m.user_id,
        'report_user_ids', (SELECT coalesce(json_agg(r.user_id), '[]'::json) FROM hr.employees r WHERE r.manager_id = e.id AND r.end_date IS NULL AND r.user_id IS NOT NULL))
        ORDER BY e.first_name, e.last_name), '[]'::json)
      FROM hr.employees e LEFT JOIN hr.employees m ON m.id = e.manager_id
      WHERE e.tenant_id = p_tenant AND e.end_date IS NULL AND (v_hr OR e.manager_id = v_me_emp)) ELSE '[]'::json END
  );
END $$;

-- ============================================================ start or edit a round (with its raters)
CREATE FUNCTION hr.feedback_round_save(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID := p_id;
  v_round hr.feedback_rounds;
  v_subject UUID := nullif(p_data->>'subject_employee_id', '')::uuid;
  v_subject_user UUID;
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_questions JSONB := '[]'::jsonb;
  v_q JSONB; v_n INT := 0; v_kind TEXT; v_text TEXT;
  v_rater JSONB; v_user UUID; v_rel TEXT; v_keep UUID[] := '{}';
  v_me_emp UUID; v_role TEXT;
BEGIN
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');

  IF v_id IS NOT NULL THEN
    SELECT * INTO v_round FROM hr.feedback_rounds WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND OR NOT hr.fb_can_manage(p_tenant, v_id) THEN RAISE EXCEPTION 'Feedback round not found'; END IF;
    IF v_round.status <> 'open' THEN RAISE EXCEPTION 'Reopen the round before changing it'; END IF;
    v_subject := v_round.subject_employee_id;
  ELSE
    IF v_subject IS NULL THEN RAISE EXCEPTION 'Choose who the feedback is about'; END IF;
    SELECT id INTO v_me_emp FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() AND end_date IS NULL LIMIT 1;
    IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = v_subject AND tenant_id = p_tenant AND end_date IS NULL
                   AND (hr.oo_is_hr(p_tenant) OR (v_me_emp IS NOT NULL AND manager_id = v_me_emp))) THEN
      RAISE EXCEPTION 'You can start feedback for your own direct reports. HR can start it for anyone.';
    END IF;
  END IF;
  SELECT user_id INTO v_subject_user FROM hr.employees WHERE id = v_subject;

  IF length(v_title) = 0 OR length(v_title) > 160 THEN RAISE EXCEPTION 'Give the round a title of up to 160 characters'; END IF;
  IF length(p_data->>'message') > 2000 THEN RAISE EXCEPTION 'Keep the message under 2,000 characters'; END IF;
  IF coalesce(nullif(p_data->>'anonymous_min', '')::int, 3) NOT BETWEEN 2 AND 10 THEN RAISE EXCEPTION 'Choose between 2 and 10 answers to keep a group anonymous'; END IF;

  IF jsonb_typeof(p_data->'questions') = 'array' AND jsonb_array_length(p_data->'questions') > 0 THEN
    IF jsonb_array_length(p_data->'questions') > 20 THEN RAISE EXCEPTION 'Use up to 20 questions'; END IF;
    FOR v_q IN SELECT * FROM jsonb_array_elements(p_data->'questions') LOOP
      v_n := v_n + 1;
      v_kind := coalesce(v_q->>'kind', 'rating');
      v_text := btrim(coalesce(v_q->>'text', ''));
      IF v_kind NOT IN ('rating', 'text') THEN RAISE EXCEPTION 'Each question is a rating or a written answer'; END IF;
      IF length(v_text) = 0 OR length(v_text) > 300 THEN RAISE EXCEPTION 'Question % needs text of up to 300 characters', v_n; END IF;
      v_questions := v_questions || jsonb_build_object('id', coalesce(nullif(v_q->>'id', ''), 'q' || v_n), 'kind', v_kind, 'text', v_text);
    END LOOP;
    IF (SELECT count(DISTINCT q->>'id') FROM jsonb_array_elements(v_questions) q) <> v_n THEN RAISE EXCEPTION 'Two questions have the same id'; END IF;
  ELSE
    v_questions := hr.fb_default_questions();
  END IF;
  -- Questions can't change once someone has answered
  IF v_id IS NOT NULL AND v_questions IS DISTINCT FROM v_round.questions
     AND EXISTS (SELECT 1 FROM hr.feedback_raters WHERE round_id = v_id AND (status = 'submitted' OR answers <> '{}'::jsonb)) THEN
    RAISE EXCEPTION 'Someone has already answered, so the questions can''t change';
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO hr.feedback_rounds (tenant_id, subject_employee_id, title, questions, created_by)
      VALUES (p_tenant, v_subject, v_title, v_questions, auth.uid()) RETURNING id INTO v_id;
  END IF;
  UPDATE hr.feedback_rounds SET title = v_title, message = nullif(btrim(p_data->>'message'), ''),
    due_on = nullif(p_data->>'due_on', '')::date, anonymous_min = coalesce(nullif(p_data->>'anonymous_min', '')::int, 3),
    share_with_subject = coalesce((p_data->>'share_with_subject')::boolean, false), questions = v_questions, updated_at = now()
  WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO v_round;

  IF jsonb_typeof(p_data->'raters') = 'array' THEN
    IF jsonb_array_length(p_data->'raters') > 60 THEN RAISE EXCEPTION 'Ask up to 60 people'; END IF;
    FOR v_rater IN SELECT * FROM jsonb_array_elements(p_data->'raters') LOOP
      v_user := nullif(v_rater->>'user_id', '')::uuid;
      v_rel := coalesce(v_rater->>'relationship', 'peer');
      IF v_user IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_user) THEN
        RAISE EXCEPTION 'Everyone asked must be in your team';
      END IF;
      IF v_rel NOT IN ('self', 'manager', 'peer', 'report', 'other') THEN RAISE EXCEPTION 'Choose how each person works with them'; END IF;
      IF (v_rel = 'self') <> (v_user IS NOT DISTINCT FROM v_subject_user) THEN
        RAISE EXCEPTION 'Only the person themselves can give self feedback, and they can only give it as self';
      END IF;
      v_keep := v_keep || v_user;
      INSERT INTO hr.feedback_raters (tenant_id, round_id, user_id, relationship)
        VALUES (p_tenant, v_id, v_user, v_rel)
        ON CONFLICT (round_id, user_id) DO UPDATE SET relationship = EXCLUDED.relationship, updated_at = now()
          WHERE hr.feedback_raters.status = 'pending';
      PERFORM hr.fb_notify(p_tenant, v_user, 'Feedback asked of you: ' || hr.fb_employee_name(v_subject),
        coalesce(v_round.message, 'Share your feedback by ' || coalesce(to_char(v_round.due_on, 'FMDD Mon YYYY'), 'the due date') || '.'),
        '/saas/hr/feedback?answer=' || v_id, 'fb-ask-' || v_id);
    END LOOP;
    -- People taken off the list who haven't answered are removed; answers already given stay
    DELETE FROM hr.feedback_raters WHERE round_id = v_id AND tenant_id = p_tenant AND status = 'pending' AND NOT (user_id = ANY (v_keep));
  END IF;
  RETURN v_id;
END $$;

-- ============================================================ a rater saves or sends their answers
CREATE FUNCTION hr.feedback_respond(p_tenant UUID, p_rater UUID, p_answers JSONB, p_submit BOOLEAN DEFAULT false)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE x hr.feedback_raters; r hr.feedback_rounds; q JSONB; v_clean JSONB := '{}'::jsonb; v_a JSONB; v_rating INT; v_text TEXT; v_missing INT := 0;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO x FROM hr.feedback_raters WHERE id = p_rater AND tenant_id = p_tenant AND user_id = auth.uid() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Feedback request not found'; END IF;
  SELECT * INTO r FROM hr.feedback_rounds WHERE id = x.round_id;
  IF r.status <> 'open' THEN RAISE EXCEPTION 'This round is closed'; END IF;
  IF x.status = 'submitted' THEN RAISE EXCEPTION 'You already sent your feedback'; END IF;
  FOR q IN SELECT * FROM jsonb_array_elements(r.questions) LOOP
    v_a := p_answers -> (q->>'id');
    IF q->>'kind' = 'rating' THEN
      v_rating := nullif(v_a->>'rating', '')::int;
      IF v_rating IS NOT NULL AND v_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Ratings are 1 to 5'; END IF;
      IF v_rating IS NULL THEN v_missing := v_missing + 1; END IF;
    ELSE
      v_rating := NULL;
    END IF;
    v_text := nullif(btrim(coalesce(v_a->>'text', '')), '');
    IF length(v_text) > 4000 THEN RAISE EXCEPTION 'Keep each answer under 4,000 characters'; END IF;
    IF v_rating IS NOT NULL OR v_text IS NOT NULL THEN
      v_clean := v_clean || jsonb_build_object(q->>'id', jsonb_strip_nulls(jsonb_build_object('rating', v_rating, 'text', v_text)));
    END IF;
  END LOOP;
  IF p_submit AND v_missing > 0 THEN RAISE EXCEPTION 'Give a rating for every rating question'; END IF;
  UPDATE hr.feedback_raters SET answers = v_clean, status = CASE WHEN p_submit THEN 'submitted' ELSE 'pending' END,
    submitted_at = CASE WHEN p_submit THEN now() END, updated_at = now()
  WHERE id = p_rater AND tenant_id = p_tenant;
  RETURN json_build_object('status', CASE WHEN p_submit THEN 'submitted' ELSE 'pending' END);
END $$;

-- ============================================================ results (anonymised)
CREATE FUNCTION hr.feedback_results(p_tenant UUID, p_round UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.feedback_rounds; v_min INT; v_groups JSON; v_questions JSON; v_rows JSONB;
BEGIN
  SELECT * INTO r FROM hr.feedback_rounds WHERE id = p_round AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Feedback round not found'; END IF;
  IF NOT (hr.fb_can_manage(p_tenant, p_round) OR EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = r.subject_employee_id AND e.user_id = auth.uid()
          AND r.status = 'closed' AND r.share_with_subject)) THEN
    RAISE EXCEPTION 'Feedback round not found';
  END IF;
  v_min := r.anonymous_min;

  -- Work out which bucket each submitted answer lands in (no temp table, so this stays read only)
  WITH s AS (SELECT id, relationship, answers FROM hr.feedback_raters WHERE round_id = p_round AND status = 'submitted'),
  c AS (SELECT relationship, count(*) n FROM s GROUP BY relationship),
  pooled AS (SELECT coalesce(sum(n), 0) n FROM c WHERE relationship IN ('peer', 'report', 'other') AND n < v_min)
  SELECT coalesce(jsonb_agg(jsonb_build_object('rater', s.id, 'answers', s.answers, 'bucket',
    CASE WHEN s.relationship IN ('self', 'manager') THEN s.relationship
         WHEN (SELECT n FROM c WHERE c.relationship = s.relationship) >= v_min THEN s.relationship
         WHEN (SELECT n FROM pooled) >= v_min THEN 'others'
         ELSE 'hidden' END)), '[]'::jsonb)
  INTO v_rows FROM s;

  SELECT coalesce(json_agg(json_build_object('bucket', bucket, 'answers', n) ORDER BY array_position(ARRAY['self', 'manager', 'peer', 'report', 'other', 'others', 'hidden'], bucket)), '[]'::json)
  INTO v_groups FROM (SELECT bucket, count(*) n FROM jsonb_to_recordset(v_rows) AS f(rater UUID, bucket TEXT, answers JSONB) GROUP BY bucket) g;

  SELECT coalesce(json_agg(json_build_object(
      'id', q->>'id', 'kind', q->>'kind', 'text', q->>'text',
      'overall', (SELECT round(avg((f.answers -> (q->>'id') ->> 'rating')::numeric), 2) FROM jsonb_to_recordset(v_rows) AS f(rater UUID, bucket TEXT, answers JSONB) WHERE f.bucket NOT IN ('self', 'hidden')),
      'overall_count', (SELECT count(*) FROM jsonb_to_recordset(v_rows) AS f(rater UUID, bucket TEXT, answers JSONB) WHERE f.bucket NOT IN ('self', 'hidden') AND f.answers -> (q->>'id') ? 'rating'),
      'by_group', (SELECT coalesce(json_agg(json_build_object('bucket', b.bucket, 'average', b.avg, 'count', b.n)
          ORDER BY array_position(ARRAY['self', 'manager', 'peer', 'report', 'other', 'others'], b.bucket)), '[]'::json)
        FROM (SELECT f.bucket, round(avg((f.answers -> (q->>'id') ->> 'rating')::numeric), 2) avg, count(*) FILTER (WHERE f.answers -> (q->>'id') ? 'rating') n
              FROM jsonb_to_recordset(v_rows) AS f(rater UUID, bucket TEXT, answers JSONB) WHERE f.bucket <> 'hidden' GROUP BY f.bucket) b),
      'comments', (SELECT coalesce(json_agg(json_build_object('bucket', f.bucket, 'text', f.answers -> (q->>'id') ->> 'text')
          ORDER BY md5(f.rater::text || (q->>'id'))), '[]'::json)
        FROM jsonb_to_recordset(v_rows) AS f(rater UUID, bucket TEXT, answers JSONB) WHERE f.bucket <> 'hidden' AND coalesce(f.answers -> (q->>'id') ->> 'text', '') <> '')
    ) ORDER BY o), '[]'::json)
  INTO v_questions FROM jsonb_array_elements(r.questions) WITH ORDINALITY AS t(q, o);

  RETURN json_build_object('round_id', r.id, 'title', r.title, 'subject', hr.fb_employee_name(r.subject_employee_id), 'status', r.status,
    'anonymous_min', v_min, 'groups', v_groups, 'questions', v_questions,
    'asked', (SELECT count(*) FROM hr.feedback_raters WHERE round_id = p_round),
    'answered', (SELECT count(*) FROM hr.feedback_raters WHERE round_id = p_round AND status = 'submitted'),
    'hidden', (SELECT count(*) FROM jsonb_to_recordset(v_rows) AS f(rater UUID, bucket TEXT, answers JSONB) WHERE bucket = 'hidden'));
END $$;

-- ============================================================ close / reopen, remind, delete
CREATE FUNCTION hr.feedback_round_status(p_tenant UUID, p_round UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.feedback_rounds; v_user UUID;
BEGIN
  IF NOT hr.fb_can_manage(p_tenant, p_round) THEN RAISE EXCEPTION 'Feedback round not found'; END IF;
  PERFORM access.check(p_tenant, false, true, 'Not allowed');
  IF p_status NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'Choose open or closed'; END IF;
  UPDATE hr.feedback_rounds SET status = p_status, closed_at = CASE WHEN p_status = 'closed' THEN now() END, updated_at = now()
  WHERE id = p_round AND tenant_id = p_tenant RETURNING * INTO r;
  IF p_status = 'closed' AND r.share_with_subject THEN
    SELECT user_id INTO v_user FROM hr.employees WHERE id = r.subject_employee_id;
    PERFORM hr.fb_notify(p_tenant, v_user, 'Your 360 feedback is ready', r.title, '/saas/hr/feedback?results=' || r.id, 'fb-ready-' || r.id);
  END IF;
END $$;

CREATE FUNCTION hr.feedback_remind(p_tenant UUID, p_round UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.feedback_rounds; x RECORD; n INT := 0;
BEGIN
  IF NOT hr.fb_can_manage(p_tenant, p_round) THEN RAISE EXCEPTION 'Feedback round not found'; END IF;
  SELECT * INTO r FROM hr.feedback_rounds WHERE id = p_round;
  IF r.status <> 'open' THEN RAISE EXCEPTION 'This round is closed'; END IF;
  FOR x IN SELECT user_id FROM hr.feedback_raters WHERE round_id = p_round AND status = 'pending' LOOP
    PERFORM hr.fb_notify(p_tenant, x.user_id, 'Reminder: feedback for ' || hr.fb_employee_name(r.subject_employee_id),
      'Please share your feedback' || coalesce(' by ' || to_char(r.due_on, 'FMDD Mon YYYY'), '') || '.',
      '/saas/hr/feedback?answer=' || r.id, 'fb-remind-' || r.id || '-' || current_date);
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

CREATE FUNCTION hr.feedback_round_delete(p_tenant UUID, p_round UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT hr.fb_can_manage(p_tenant, p_round) THEN RAISE EXCEPTION 'Feedback round not found'; END IF;
  PERFORM access.check(p_tenant, true, true, 'Not allowed');
  DELETE FROM hr.feedback_rounds WHERE id = p_round AND tenant_id = p_tenant;
END $$;

REVOKE EXECUTE ON FUNCTION hr.fb_employee_name(UUID), hr.fb_can_manage(UUID, UUID), hr.fb_can_read_round(UUID, UUID), hr.fb_default_questions(),
  hr.fb_notify(UUID, UUID, TEXT, TEXT, TEXT, TEXT), hr.feedback_overview(UUID), hr.feedback_round_save(UUID, UUID, JSONB),
  hr.feedback_respond(UUID, UUID, JSONB, BOOLEAN), hr.feedback_results(UUID, UUID), hr.feedback_round_status(UUID, UUID, TEXT),
  hr.feedback_remind(UUID, UUID), hr.feedback_round_delete(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.fb_can_manage(UUID, UUID), hr.fb_can_read_round(UUID, UUID), hr.feedback_overview(UUID), hr.feedback_round_save(UUID, UUID, JSONB),
  hr.feedback_respond(UUID, UUID, JSONB, BOOLEAN), hr.feedback_results(UUID, UUID), hr.feedback_round_status(UUID, UUID, TEXT),
  hr.feedback_remind(UUID, UUID), hr.feedback_round_delete(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
