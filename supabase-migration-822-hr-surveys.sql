-- 822: Staff surveys, engagement and eNPS pulse (/saas/hr/surveys).
-- Why new hr tables and not marketing.surveys: marketing.surveys is a customer survey. It is answered through a public
-- link key with no sign-in, its responses (marketing.responses) are keyed by email, CRM contact and event registration,
-- and its questions sit in one jsonb column with no audience, no "one answer per person", no has-responded list and no
-- small-group protection. Staff surveys need all of those, so they get their own tables here. Marketing is untouched.
--
-- How it works
-- - HR managers (owners, admins, or anyone Access lets manage HR) build a survey: title, intro, anonymous (default yes),
--   audience (everyone, one department, or one work location), open and close dates, and an optional repeat every N weeks.
-- - Questions: 0-10 eNPS, 1-5 agreement scale, single choice, free text. A starter set of 11 standard questions is offered.
-- - Opening a survey sends a bell alert to its audience. "Send reminder" alerts only the people who have not answered.
-- - One answer per person per survey: hr.survey_respondents has (survey_id, user_id) as its primary key.
-- - Anonymous surveys store no user id and no time on the answer. hr.survey_respondents (who has answered, the date
--   only) is a separate table with no link to the answer, so nobody can join the two. Department and location are kept
--   on the answer only when that group has at least 5 people, so a small team is never recorded on an answer.
-- - k-anonymity: nothing is shown for fewer than 5 answers (the survey, a question, a department or location).
--   When the hidden groups add up to 1 to 4 answers, the next smallest group is hidden too, so a hidden group can't be
--   worked out by subtracting the visible ones from the total.
-- - Pulse: when a repeating survey closes, the next round opens N weeks after the last one opened (daily job), and the
--   trend shows eNPS and favourable scores across rounds.
-- Tables are read only through these functions; RLS is on and the tables are not granted to anyone.

-- Where each person works, used for survey audiences and the location breakdown
ALTER TABLE hr.employees ADD COLUMN IF NOT EXISTS work_location text CHECK (work_location IS NULL OR length(work_location) <= 120);

CREATE TABLE IF NOT EXISTS hr.surveys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  series_id uuid NOT NULL,                      -- every round of one pulse survey shares this
  round int NOT NULL DEFAULT 1 CHECK (round BETWEEN 1 AND 1000),
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 150),
  intro text CHECK (intro IS NULL OR length(intro) <= 2000),
  anonymous boolean NOT NULL DEFAULT true,
  audience text NOT NULL DEFAULT 'everyone' CHECK (audience IN ('everyone', 'department', 'location')),
  department_id uuid REFERENCES hr.departments(id) ON DELETE SET NULL,
  location text CHECK (location IS NULL OR length(location) <= 120),
  opens_on date NOT NULL DEFAULT current_date,
  closes_on date NOT NULL DEFAULT (current_date + 14),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'open', 'closed')),
  repeat_weeks int CHECK (repeat_weeks IS NULL OR repeat_weeks BETWEEN 1 AND 52),
  opened_at timestamptz,
  closed_at timestamptz,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (closes_on >= opens_on),
  UNIQUE (series_id, round)
);
CREATE INDEX IF NOT EXISTS surveys_tenant_idx ON hr.surveys (tenant_id, status, closes_on);

CREATE TABLE IF NOT EXISTS hr.survey_questions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  survey_id uuid NOT NULL REFERENCES hr.surveys(id) ON DELETE CASCADE,
  position int NOT NULL,
  kind text NOT NULL CHECK (kind IN ('enps', 'scale', 'choice', 'text')),
  body text NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 300),
  options text[] NOT NULL DEFAULT '{}' CHECK (cardinality(options) <= 12),
  required boolean NOT NULL DEFAULT true
);
CREATE INDEX IF NOT EXISTS survey_questions_survey_idx ON hr.survey_questions (survey_id, position);

-- Who has answered. Never joined to the answers.
CREATE TABLE IF NOT EXISTS hr.survey_respondents (
  survey_id uuid NOT NULL REFERENCES hr.surveys(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  responded_on date NOT NULL DEFAULT current_date,
  PRIMARY KEY (survey_id, user_id)
);

-- One answer set. user_id and submitted_at are always empty on anonymous surveys (enforced by a trigger too).
CREATE TABLE IF NOT EXISTS hr.survey_responses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  survey_id uuid NOT NULL REFERENCES hr.surveys(id) ON DELETE CASCADE,
  user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  department_id uuid REFERENCES hr.departments(id) ON DELETE SET NULL,
  location text,
  submitted_at timestamptz,
  UNIQUE (survey_id, user_id)
);
CREATE INDEX IF NOT EXISTS survey_responses_survey_idx ON hr.survey_responses (survey_id);

CREATE TABLE IF NOT EXISTS hr.survey_answers (
  response_id uuid NOT NULL REFERENCES hr.survey_responses(id) ON DELETE CASCADE,
  question_id uuid NOT NULL REFERENCES hr.survey_questions(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  score smallint CHECK (score IS NULL OR score BETWEEN 0 AND 10),
  choice text CHECK (choice IS NULL OR length(choice) <= 200),
  body text CHECK (body IS NULL OR length(body) <= 4000),
  PRIMARY KEY (response_id, question_id)
);
CREATE INDEX IF NOT EXISTS survey_answers_question_idx ON hr.survey_answers (question_id);

ALTER TABLE hr.surveys ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.survey_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.survey_respondents ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.survey_responses ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.survey_answers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.surveys, hr.survey_questions, hr.survey_respondents, hr.survey_responses, hr.survey_answers FROM anon, authenticated;

-- An anonymous survey's answer never carries a person or a time, whatever writes it
CREATE OR REPLACE FUNCTION hr.survey_response_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF (SELECT anonymous FROM hr.surveys WHERE id = NEW.survey_id) THEN
    NEW.user_id := NULL;
    NEW.submitted_at := NULL;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS survey_response_guard ON hr.survey_responses;
CREATE TRIGGER survey_response_guard BEFORE INSERT OR UPDATE ON hr.survey_responses
  FOR EACH ROW EXECUTE FUNCTION hr.survey_response_guard();

-- Helpers ------------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.survey_k() RETURNS int LANGUAGE sql IMMUTABLE SET search_path = '' AS $$ SELECT 5 $$;

CREATE OR REPLACE FUNCTION hr.survey_require_member(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
END $$;

-- Survey managers: owners, admins, or anyone Access lets manage HR
CREATE OR REPLACE FUNCTION hr.survey_admin(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT hr.is_manager(p_tenant)
    OR (access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow');
$$;

-- A person's current department and work location (their active employee record)
CREATE OR REPLACE FUNCTION hr.survey_person(p_tenant uuid, p_user uuid, OUT department_id uuid, OUT location text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT e.department_id, nullif(btrim(e.work_location), '') FROM hr.employees e
  WHERE e.tenant_id = p_tenant AND e.user_id = p_user
  ORDER BY (e.end_date IS NULL OR e.end_date >= current_date) DESC, e.updated_at DESC NULLS LAST LIMIT 1;
$$;

-- Everyone a survey is for: workspace members, narrowed to a department or location
CREATE OR REPLACE FUNCTION hr.survey_audience(s hr.surveys)
RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT m.user_id FROM public.tenant_members m
  WHERE m.tenant_id = s.tenant_id
    AND (s.audience = 'everyone'
      OR (s.audience = 'department' AND (hr.survey_person(s.tenant_id, m.user_id)).department_id = s.department_id)
      OR (s.audience = 'location' AND lower((hr.survey_person(s.tenant_id, m.user_id)).location) = lower(btrim(s.location))));
$$;

CREATE OR REPLACE FUNCTION hr.survey_in_audience(s hr.surveys, p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM hr.survey_audience(s) a WHERE a = p_user);
$$;

-- How many workspace members are in a department or a location (decides whether it is kept on an anonymous answer)
CREATE OR REPLACE FUNCTION hr.survey_group_size(p_tenant uuid, p_department uuid, p_location text)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT count(*)::int FROM public.tenant_members m
  WHERE m.tenant_id = p_tenant
    AND (p_department IS NULL OR (hr.survey_person(p_tenant, m.user_id)).department_id = p_department)
    AND (p_location IS NULL OR lower((hr.survey_person(p_tenant, m.user_id)).location) = lower(p_location));
$$;

-- draft, scheduled (open but not started), open, closed (closed, or past its close date)
CREATE OR REPLACE FUNCTION hr.survey_state(s hr.surveys)
RETURNS text LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT CASE WHEN s.status = 'draft' THEN 'draft'
    WHEN s.status = 'closed' OR s.closes_on < current_date THEN 'closed'
    WHEN s.opens_on > current_date THEN 'scheduled' ELSE 'open' END;
$$;

CREATE OR REPLACE FUNCTION hr.survey_audience_label(s hr.surveys)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE s.audience WHEN 'everyone' THEN 'Everyone'
    WHEN 'department' THEN coalesce((SELECT d.name FROM hr.departments d WHERE d.id = s.department_id), 'A removed department')
    ELSE coalesce(s.location, 'A location') END;
$$;

-- eNPS from a set of 0-10 scores: % promoters (9-10) minus % detractors (0-6). Null under the k limit.
CREATE OR REPLACE FUNCTION hr.survey_enps(p_scores smallint[])
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN coalesce(cardinality(p_scores), 0) < 5 THEN jsonb_build_object('hidden', true, 'answers', coalesce(cardinality(p_scores), 0))
    ELSE jsonb_build_object('hidden', false, 'answers', cardinality(p_scores),
      'score', round(100.0 * ((SELECT count(*) FROM unnest(p_scores) x WHERE x >= 9) - (SELECT count(*) FROM unnest(p_scores) x WHERE x <= 6)) / cardinality(p_scores)),
      'promoters', (SELECT count(*) FROM unnest(p_scores) x WHERE x >= 9),
      'passives', (SELECT count(*) FROM unnest(p_scores) x WHERE x BETWEEN 7 AND 8),
      'detractors', (SELECT count(*) FROM unnest(p_scores) x WHERE x <= 6)) END;
$$;

-- Bell alert to one person (skipped for the person acting)
CREATE OR REPLACE FUNCTION hr.survey_notify(s hr.surveys, p_user uuid, p_title text, p_body text, p_key text)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n int;
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT s.tenant_id, p_user, left(p_title, 200), left(p_body, 1000), '/saas/hr/surveys?take=' || s.id, p_key
  WHERE p_user IS NOT NULL AND p_user IS DISTINCT FROM auth.uid()
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- Tell the audience a survey is open
CREATE OR REPLACE FUNCTION hr.survey_announce(s hr.surveys)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE u uuid; n int := 0;
BEGIN
  FOR u IN SELECT * FROM hr.survey_audience(s) LOOP
    n := n + hr.survey_notify(s, u, 'New staff survey: ' || s.title,
      CASE WHEN s.anonymous THEN 'Your answers are anonymous. ' ELSE '' END || 'Open until ' || to_char(s.closes_on, 'FMMonth FMDD') || '.',
      'survey:open:' || s.id || ':' || u);
  END LOOP;
  RETURN n;
END $$;

-- The standard engagement questions offered as a starting point
CREATE OR REPLACE FUNCTION hr.survey_template()
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT jsonb_agg(jsonb_build_object('kind', k, 'body', b, 'options', '[]'::jsonb, 'required', r) ORDER BY n)
  FROM (VALUES
    (1, 'enps', 'How likely are you to recommend working here to a friend?', true),
    (2, 'scale', 'I am proud to work here.', true),
    (3, 'scale', 'I would still like to be working here in two years.', true),
    (4, 'scale', 'I know what is expected of me at work.', true),
    (5, 'scale', 'I have the tools and resources to do my job well.', true),
    (6, 'scale', 'My manager cares about me as a person.', true),
    (7, 'scale', 'I get recognition when I do good work.', true),
    (8, 'scale', 'I see a path to grow my career here.', true),
    (9, 'scale', 'I can speak up without worrying about what happens next.', true),
    (10, 'scale', 'My workload is manageable most of the time.', true),
    (11, 'text', 'What one thing would make this a better place to work?', false)
  ) AS t(n, k, b, r);
$$;

-- One survey as a list row, with counts. Response counts are not personal, so they show at any size.
CREATE OR REPLACE FUNCTION hr.survey_row(s hr.surveys)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH a AS (SELECT count(*)::int n FROM hr.survey_audience(s)),
       r AS (SELECT count(*)::int n FROM hr.survey_respondents WHERE survey_id = s.id)
  SELECT jsonb_build_object(
    'id', s.id, 'series_id', s.series_id, 'round', s.round, 'title', s.title, 'intro', s.intro, 'anonymous', s.anonymous,
    'audience', s.audience, 'department_id', s.department_id, 'location', s.location, 'audience_label', hr.survey_audience_label(s),
    'opens_on', s.opens_on, 'closes_on', s.closes_on, 'status', s.status, 'state', hr.survey_state(s), 'repeat_weeks', s.repeat_weeks,
    'questions', (SELECT count(*) FROM hr.survey_questions q WHERE q.survey_id = s.id),
    'audience_count', a.n, 'responded', r.n,
    'rate', CASE WHEN greatest(a.n, r.n) > 0 THEN round(100.0 * r.n / greatest(a.n, r.n)) END,
    'enps', hr.survey_enps((SELECT array_agg(x.score) FROM hr.survey_answers x JOIN hr.survey_questions q ON q.id = x.question_id
                             WHERE q.survey_id = s.id AND q.kind = 'enps' AND x.score IS NOT NULL
                               AND q.position = (SELECT min(position) FROM hr.survey_questions WHERE survey_id = s.id AND kind = 'enps'))),
    'created_by', hr.member_name(s.created_by), 'created_at', s.created_at, 'updated_at', s.updated_at)
  FROM a, r;
$$;

-- Read --------------------------------------------------------------------------------------------------------------

-- The page: surveys for the caller, and for managers every survey, departments, locations and the people list
CREATE OR REPLACE FUNCTION hr.survey_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  v_admin := hr.survey_admin(p_tenant);
  RETURN jsonb_build_object(
    'role', CASE WHEN v_admin THEN 'admin' ELSE 'staff' END, 'k', hr.survey_k(), 'today', current_date,
    'for_me', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'title', s.title, 'intro', s.intro, 'anonymous', s.anonymous,
        'closes_on', s.closes_on, 'state', hr.survey_state(s),
        'questions', (SELECT count(*) FROM hr.survey_questions q WHERE q.survey_id = s.id),
        'responded', EXISTS (SELECT 1 FROM hr.survey_respondents r WHERE r.survey_id = s.id AND r.user_id = auth.uid()))
        ORDER BY s.closes_on)
      FROM hr.surveys s WHERE s.tenant_id = p_tenant AND s.status <> 'draft' AND s.opens_on <= current_date
        AND (hr.survey_state(s) = 'open' OR s.closes_on >= current_date - 30)
        AND hr.survey_in_audience(s, auth.uid())), '[]'::jsonb),
    'surveys', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(hr.survey_row(s) ORDER BY s.status = 'closed', s.opens_on DESC, s.created_at DESC)
      FROM hr.surveys s WHERE s.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'departments', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name,
        'people', hr.survey_group_size(p_tenant, d.id, NULL)) ORDER BY d.name)
      FROM hr.departments d WHERE d.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'locations', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(jsonb_build_object('name', l, 'people', hr.survey_group_size(p_tenant, NULL, l)) ORDER BY l)
      FROM (SELECT DISTINCT btrim(e.work_location) l FROM hr.employees e
            WHERE e.tenant_id = p_tenant AND nullif(btrim(e.work_location), '') IS NOT NULL) x), '[]'::jsonb) ELSE '[]'::jsonb END,
    'people', CASE WHEN v_admin THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id),
        'role', m.role, 'is_me', m.user_id = auth.uid(),
        'employee_id', (SELECT e.id FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.user_id = m.user_id
                         ORDER BY (e.end_date IS NULL OR e.end_date >= current_date) DESC, e.updated_at DESC NULLS LAST LIMIT 1),
        'department', (SELECT d.name FROM hr.departments d WHERE d.id = (hr.survey_person(p_tenant, m.user_id)).department_id),
        'location', (hr.survey_person(p_tenant, m.user_id)).location) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'template', hr.survey_template(),
    'can', jsonb_build_object('manage', v_admin, 'delete', v_admin));
END $$;

-- One survey with its questions, for the builder (managers)
CREATE OR REPLACE FUNCTION hr.survey_get(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.surveys; v_answers int;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can open the survey builder');
  SELECT * INTO s FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  SELECT count(*) INTO v_answers FROM hr.survey_responses WHERE survey_id = s.id;
  RETURN hr.survey_row(s) || jsonb_build_object(
    'question_list', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'kind', q.kind, 'body', q.body,
        'options', to_jsonb(q.options), 'required', q.required) ORDER BY q.position)
      FROM hr.survey_questions q WHERE q.survey_id = s.id), '[]'::jsonb),
    'locked', v_answers > 0,
    'rounds', (SELECT count(*) FROM hr.surveys x WHERE x.series_id = s.series_id));
END $$;

-- The take-survey screen for a person in the audience
CREATE OR REPLACE FUNCTION hr.survey_take(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.surveys;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  SELECT * INTO s FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant;
  IF s.id IS NULL OR s.status = 'draft' OR NOT hr.survey_in_audience(s, auth.uid()) THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  RETURN jsonb_build_object('id', s.id, 'title', s.title, 'intro', s.intro, 'anonymous', s.anonymous, 'closes_on', s.closes_on,
    'opens_on', s.opens_on, 'state', hr.survey_state(s),
    'responded', EXISTS (SELECT 1 FROM hr.survey_respondents r WHERE r.survey_id = s.id AND r.user_id = auth.uid()),
    'questions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'kind', q.kind, 'body', q.body,
        'options', to_jsonb(q.options), 'required', q.required) ORDER BY q.position)
      FROM hr.survey_questions q WHERE q.survey_id = s.id), '[]'::jsonb));
END $$;

-- Breakdown of one survey by department or location, with the k limit and complementary hiding
CREATE OR REPLACE FUNCTION hr.survey_breakdown(s hr.surveys, p_by text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH r AS (
    SELECT r.id, coalesce(CASE WHEN p_by = 'department' THEN r.department_id::text ELSE lower(r.location) END, '') AS g,
      CASE WHEN p_by = 'department' THEN coalesce((SELECT d.name FROM hr.departments d WHERE d.id = r.department_id), 'Small teams or no department')
        ELSE coalesce(r.location, 'Small sites or no location') END AS label
    FROM hr.survey_responses r WHERE r.survey_id = s.id),
  grp AS (SELECT g, min(label) AS label, count(*)::int AS n FROM r GROUP BY g),
  hid AS (SELECT coalesce(sum(n) FILTER (WHERE n < hr.survey_k()), 0) AS total FROM grp),
  -- Complementary hiding: hidden groups adding up to 1-4 answers would show as total minus the rest,
  -- so the smallest visible group is hidden with them
  extra AS (SELECT g FROM grp WHERE n >= hr.survey_k() AND (SELECT total FROM hid) BETWEEN 1 AND hr.survey_k() - 1 ORDER BY n, g LIMIT 1),
  fin AS (SELECT grp.*, n >= hr.survey_k() AND g NOT IN (SELECT g FROM extra) AS shown FROM grp),
  sc AS (SELECT r.g, q.id AS question_id, q.kind, q.position, x.score FROM r
         JOIN hr.survey_answers x ON x.response_id = r.id JOIN hr.survey_questions q ON q.id = x.question_id
         WHERE q.kind IN ('enps', 'scale') AND x.score IS NOT NULL),
  first_enps AS (SELECT id FROM hr.survey_questions WHERE survey_id = s.id AND kind = 'enps' ORDER BY position LIMIT 1)
  SELECT coalesce(jsonb_agg(CASE WHEN f.shown THEN jsonb_build_object('key', f.g, 'label', f.label, 'hidden', false, 'responses', f.n,
      'enps', hr.survey_enps((SELECT array_agg(sc.score) FROM sc WHERE sc.g = f.g AND sc.question_id = (SELECT id FROM first_enps))),
      'favourable', (SELECT CASE WHEN count(*) >= hr.survey_k() THEN round(100.0 * count(*) FILTER (WHERE sc.score >= 4) / count(*)) END
                     FROM sc WHERE sc.g = f.g AND sc.kind = 'scale'),
      'questions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', z.question_id, 'average', z.avg) ORDER BY z.position)
                     FROM (SELECT sc.question_id, sc.position, CASE WHEN count(*) >= hr.survey_k() THEN round(avg(sc.score), 2) END AS avg
                           FROM sc WHERE sc.g = f.g GROUP BY sc.question_id, sc.position) z), '[]'::jsonb))
    ELSE jsonb_build_object('key', f.g, 'label', f.label, 'hidden', true) END
    ORDER BY f.shown DESC, f.label), '[]'::jsonb)
  FROM fin f;
$$;

-- Results for managers. Nothing under the k limit is returned at all, not just hidden on screen.
CREATE OR REPLACE FUNCTION hr.survey_results(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.surveys; v_k int := hr.survey_k(); v_n int; v_questions jsonb; v_comments jsonb;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can see survey results');
  SELECT * INTO s FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  SELECT count(*) INTO v_n FROM hr.survey_responses WHERE survey_id = s.id;

  IF v_n >= v_k THEN
    SELECT coalesce(jsonb_agg(CASE WHEN qa.answers >= v_k THEN jsonb_build_object('id', qa.id, 'kind', qa.kind, 'body', qa.body, 'hidden', false,
        'answers', qa.answers, 'average', qa.avg,
        'favourable', CASE WHEN qa.kind = 'scale' THEN round(100.0 * qa.fav / qa.answers) END,
        'distribution', CASE
          WHEN qa.kind = 'scale' THEN (SELECT jsonb_agg(jsonb_build_object('value', v, 'count',
              (SELECT count(*) FROM hr.survey_answers x WHERE x.question_id = qa.id AND x.score = v)) ORDER BY v) FROM generate_series(1, 5) v)
          WHEN qa.kind = 'enps' THEN (SELECT jsonb_agg(jsonb_build_object('value', v, 'count',
              (SELECT count(*) FROM hr.survey_answers x WHERE x.question_id = qa.id AND x.score = v)) ORDER BY v) FROM generate_series(0, 10) v)
          WHEN qa.kind = 'choice' THEN (SELECT jsonb_agg(jsonb_build_object('value', o, 'count',
              (SELECT count(*) FROM hr.survey_answers x WHERE x.question_id = qa.id AND x.choice = o)) ORDER BY i) FROM unnest(qa.options) WITH ORDINALITY AS u(o, i))
          END,
        'enps', CASE WHEN qa.kind = 'enps' THEN hr.survey_enps((SELECT array_agg(x.score) FROM hr.survey_answers x WHERE x.question_id = qa.id AND x.score IS NOT NULL)) END)
      ELSE jsonb_build_object('id', qa.id, 'kind', qa.kind, 'body', qa.body, 'hidden', true) END ORDER BY qa.position), '[]'::jsonb)
      INTO v_questions
    FROM (SELECT q.id, q.kind, q.body, q.position, q.options,
            count(*) FILTER (WHERE x.score IS NOT NULL OR x.choice IS NOT NULL OR nullif(btrim(x.body), '') IS NOT NULL)::int answers,
            round(avg(x.score), 2) avg, count(*) FILTER (WHERE q.kind = 'scale' AND x.score >= 4) fav
          FROM hr.survey_questions q LEFT JOIN hr.survey_answers x ON x.question_id = q.id
          WHERE q.survey_id = s.id GROUP BY q.id) qa;

    -- Comments in a stable order that says nothing about who or when (alphabetical). Names only on named surveys.
    SELECT coalesce(jsonb_agg(jsonb_build_object('question_id', c.question_id, 'body', c.body, 'by', c.by) ORDER BY c.question_id, lower(c.body)), '[]'::jsonb)
      INTO v_comments
    FROM (SELECT x.question_id, x.body, CASE WHEN NOT s.anonymous THEN hr.member_name(r.user_id) END AS by
          FROM hr.survey_answers x JOIN hr.survey_responses r ON r.id = x.response_id JOIN hr.survey_questions q ON q.id = x.question_id
          WHERE r.survey_id = s.id AND q.kind = 'text' AND nullif(btrim(x.body), '') IS NOT NULL
            AND (SELECT count(*) FROM hr.survey_answers y WHERE y.question_id = q.id AND nullif(btrim(y.body), '') IS NOT NULL) >= v_k) c;
  END IF;

  RETURN jsonb_build_object('survey', hr.survey_row(s), 'k', v_k, 'responses', v_n, 'hidden', v_n < v_k,
    'questions', coalesce(v_questions, '[]'::jsonb), 'comments', coalesce(v_comments, '[]'::jsonb),
    'by_department', CASE WHEN v_n >= v_k THEN hr.survey_breakdown(s, 'department') ELSE '[]'::jsonb END,
    'by_location', CASE WHEN v_n >= v_k THEN hr.survey_breakdown(s, 'location') ELSE '[]'::jsonb END,
    'trend', (SELECT jsonb_agg(jsonb_build_object('id', t.id, 'round', t.round, 'opens_on', t.opens_on, 'closes_on', t.closes_on,
        'state', hr.survey_state(t), 'responded', rr.j->'responded', 'rate', rr.j->'rate', 'enps', rr.j->'enps',
        'favourable', (SELECT CASE WHEN count(*) >= v_k AND (SELECT count(*) FROM hr.survey_responses WHERE survey_id = t.id) >= v_k
            THEN round(100.0 * count(*) FILTER (WHERE x.score >= 4) / count(*)) END
          FROM hr.survey_answers x JOIN hr.survey_questions q ON q.id = x.question_id WHERE q.survey_id = t.id AND q.kind = 'scale' AND x.score IS NOT NULL))
        ORDER BY t.round)
      FROM hr.surveys t CROSS JOIN LATERAL (SELECT hr.survey_row(t) AS j) rr
      WHERE t.series_id = s.series_id AND t.tenant_id = p_tenant AND t.status <> 'draft'));
END $$;

-- Write -------------------------------------------------------------------------------------------------------------

-- Create or change a survey and its questions. Questions and the anonymous flag lock once anyone has answered.
CREATE OR REPLACE FUNCTION hr.survey_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s hr.surveys; v_id uuid := nullif(p_data->>'id', '')::uuid; v_locked boolean := false;
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_intro text := nullif(btrim(coalesce(p_data->>'intro', '')), '');
  v_anon boolean := coalesce((p_data->>'anonymous')::boolean, true);
  v_aud text := coalesce(nullif(p_data->>'audience', ''), 'everyone');
  v_dept uuid := nullif(p_data->>'department_id', '')::uuid;
  v_loc text := nullif(btrim(coalesce(p_data->>'location', '')), '');
  v_opens date := coalesce(nullif(p_data->>'opens_on', '')::date, current_date);
  v_closes date := coalesce(nullif(p_data->>'closes_on', '')::date, current_date + 14);
  v_repeat int := nullif(p_data->>'repeat_weeks', '')::int;
  q jsonb; v_pos int := 0; v_kind text; v_opts text[]; v_warn text[] := '{}'; v_size int;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can build surveys');
  IF v_title = '' THEN RAISE EXCEPTION 'Give the survey a title'; END IF;
  IF length(v_title) > 150 THEN RAISE EXCEPTION 'Keep the title under 150 characters'; END IF;
  IF v_aud NOT IN ('everyone', 'department', 'location') THEN RAISE EXCEPTION 'Choose who the survey is for'; END IF;
  IF v_aud = 'department' AND NOT EXISTS (SELECT 1 FROM hr.departments WHERE id = v_dept AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a department'; END IF;
  IF v_aud = 'location' AND v_loc IS NULL THEN RAISE EXCEPTION 'Choose a location'; END IF;
  IF v_aud <> 'department' THEN v_dept := NULL; END IF;
  IF v_aud <> 'location' THEN v_loc := NULL; END IF;
  IF v_closes < v_opens THEN RAISE EXCEPTION 'The close date must be on or after the open date'; END IF;
  IF v_repeat IS NOT NULL AND v_repeat NOT BETWEEN 1 AND 52 THEN RAISE EXCEPTION 'Repeat every 1 to 52 weeks'; END IF;
  IF v_repeat IS NOT NULL AND (v_closes - v_opens) >= v_repeat * 7 THEN
    RAISE EXCEPTION 'A pulse survey must close before the next round opens. Shorten the dates or repeat less often.'; END IF;
  IF jsonb_typeof(coalesce(p_data->'questions', '[]'::jsonb)) <> 'array' OR jsonb_array_length(coalesce(p_data->'questions', '[]'::jsonb)) > 40 THEN
    RAISE EXCEPTION 'A survey can have up to 40 questions'; END IF;

  IF v_id IS NOT NULL THEN
    SELECT * INTO s FROM hr.surveys WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF s.id IS NULL THEN RAISE EXCEPTION 'That survey was not found'; END IF;
    v_locked := EXISTS (SELECT 1 FROM hr.survey_responses WHERE survey_id = s.id)
             OR EXISTS (SELECT 1 FROM hr.survey_respondents WHERE survey_id = s.id);
    IF v_locked AND v_anon <> s.anonymous THEN RAISE EXCEPTION 'People have already answered, so the anonymous setting can''t change'; END IF;
    IF v_locked AND (v_aud <> s.audience OR v_dept IS DISTINCT FROM s.department_id OR v_loc IS DISTINCT FROM s.location) THEN
      RAISE EXCEPTION 'People have already answered, so the audience can''t change'; END IF;
    UPDATE hr.surveys SET title = v_title, intro = v_intro, anonymous = v_anon, audience = v_aud, department_id = v_dept, location = v_loc,
        opens_on = v_opens, closes_on = v_closes, repeat_weeks = v_repeat, updated_at = now()
      WHERE id = s.id RETURNING * INTO s;
  ELSE
    v_id := gen_random_uuid();
    INSERT INTO hr.surveys (id, tenant_id, series_id, title, intro, anonymous, audience, department_id, location, opens_on, closes_on, repeat_weeks)
      VALUES (v_id, p_tenant, v_id, v_title, v_intro, v_anon, v_aud, v_dept, v_loc, v_opens, v_closes, v_repeat) RETURNING * INTO s;
  END IF;

  IF p_data ? 'questions' THEN
    IF v_locked THEN
      IF (SELECT count(*) FROM hr.survey_questions WHERE survey_id = s.id) <> jsonb_array_length(p_data->'questions') THEN
        RAISE EXCEPTION 'People have already answered, so questions can''t be added or removed'; END IF;
    ELSE
      DELETE FROM hr.survey_questions WHERE survey_id = s.id;
      FOR q IN SELECT * FROM jsonb_array_elements(p_data->'questions') LOOP
        v_pos := v_pos + 1;
        v_kind := coalesce(q->>'kind', '');
        IF v_kind NOT IN ('enps', 'scale', 'choice', 'text') THEN RAISE EXCEPTION 'Question %: choose a question type', v_pos; END IF;
        IF btrim(coalesce(q->>'body', '')) = '' THEN RAISE EXCEPTION 'Question %: write the question', v_pos; END IF;
        IF length(btrim(q->>'body')) > 300 THEN RAISE EXCEPTION 'Question %: keep it under 300 characters', v_pos; END IF;
        SELECT coalesce(array_agg(btrim(o) ORDER BY i), '{}') INTO v_opts
          FROM jsonb_array_elements_text(coalesce(q->'options', '[]'::jsonb)) WITH ORDINALITY AS t(o, i) WHERE btrim(o) <> '';
        IF v_kind = 'choice' AND cardinality(v_opts) < 2 THEN RAISE EXCEPTION 'Question %: give at least two choices', v_pos; END IF;
        IF cardinality(v_opts) > 12 THEN RAISE EXCEPTION 'Question %: up to 12 choices', v_pos; END IF;
        IF EXISTS (SELECT 1 FROM unnest(v_opts) o GROUP BY lower(o) HAVING count(*) > 1) THEN RAISE EXCEPTION 'Question %: each choice must be different', v_pos; END IF;
        IF EXISTS (SELECT 1 FROM unnest(v_opts) o WHERE length(o) > 200) THEN RAISE EXCEPTION 'Question %: keep each choice under 200 characters', v_pos; END IF;
        INSERT INTO hr.survey_questions (tenant_id, survey_id, position, kind, body, options, required)
          VALUES (p_tenant, s.id, v_pos, v_kind, btrim(q->>'body'), CASE WHEN v_kind = 'choice' THEN v_opts ELSE '{}' END,
            coalesce((q->>'required')::boolean, v_kind <> 'text'));
      END LOOP;
    END IF;
  END IF;

  SELECT count(*) INTO v_size FROM hr.survey_audience(s);
  IF v_size < hr.survey_k() THEN
    v_warn := v_warn || ('Only ' || v_size || CASE WHEN v_size = 1 THEN ' person is' ELSE ' people are' END
      || ' in this audience. Results show only once at least ' || hr.survey_k() || ' people answer.');
  END IF;
  RETURN jsonb_build_object('id', s.id, 'audience_count', v_size, 'warnings', to_jsonb(v_warn));
END $$;

-- Open (alerts the audience), close, or move back to draft before anyone has answered
CREATE OR REPLACE FUNCTION hr.survey_set_status(p_tenant uuid, p_id uuid, p_status text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.surveys; v_sent int := 0;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can open or close surveys');
  SELECT * INTO s FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF s.id IS NULL THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  IF p_status NOT IN ('draft', 'open', 'closed') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF p_status = s.status THEN RETURN jsonb_build_object('id', s.id, 'status', s.status, 'alerted', 0); END IF;
  IF p_status = 'open' THEN
    IF NOT EXISTS (SELECT 1 FROM hr.survey_questions WHERE survey_id = s.id) THEN RAISE EXCEPTION 'Add at least one question first'; END IF;
    IF s.closes_on < current_date THEN RAISE EXCEPTION 'The close date has passed. Move it to a later date first.'; END IF;
  END IF;
  IF p_status = 'draft' AND EXISTS (SELECT 1 FROM hr.survey_respondents WHERE survey_id = s.id) THEN
    RAISE EXCEPTION 'People have already answered. Close the survey instead.'; END IF;
  UPDATE hr.surveys SET status = p_status,
      opened_at = CASE WHEN p_status = 'open' THEN coalesce(opened_at, now()) ELSE opened_at END,
      closed_at = CASE WHEN p_status = 'closed' THEN now() WHEN p_status = 'open' THEN NULL ELSE closed_at END,
      updated_at = now()
    WHERE id = s.id RETURNING * INTO s;
  IF p_status = 'open' AND s.opens_on <= current_date THEN v_sent := hr.survey_announce(s); END IF;
  RETURN jsonb_build_object('id', s.id, 'status', s.status, 'state', hr.survey_state(s), 'alerted', v_sent);
END $$;

-- Answer a survey, once. Anyone in the audience may answer, so there is no Access write gate here beyond membership.
CREATE OR REPLACE FUNCTION hr.survey_submit(p_tenant uuid, p_id uuid, p_answers jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s hr.surveys; q hr.survey_questions; a jsonb; v_resp uuid; v_dept uuid; v_loc text; v_n int;
  v_score int; v_choice text; v_body text; v_k int := hr.survey_k();
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  SELECT * INTO s FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant FOR SHARE;
  IF s.id IS NULL OR s.status = 'draft' OR NOT hr.survey_in_audience(s, auth.uid()) THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  IF hr.survey_state(s) = 'scheduled' THEN RAISE EXCEPTION 'This survey opens on %', to_char(s.opens_on, 'FMMonth FMDD'); END IF;
  IF hr.survey_state(s) = 'closed' THEN RAISE EXCEPTION 'This survey has closed'; END IF;
  IF jsonb_typeof(coalesce(p_answers, '{}'::jsonb)) <> 'object' THEN RAISE EXCEPTION 'Answers must be an object keyed by question'; END IF;

  -- One per person. The primary key settles races between two tabs.
  INSERT INTO hr.survey_respondents (survey_id, user_id, tenant_id) VALUES (s.id, auth.uid(), p_tenant) ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n = 0 THEN RAISE EXCEPTION 'You have already answered this survey'; END IF;

  -- Department and location go on the answer only when that group has at least k people
  SELECT p.department_id, p.location INTO v_dept, v_loc FROM hr.survey_person(p_tenant, auth.uid()) p;
  IF v_dept IS NOT NULL AND hr.survey_group_size(p_tenant, v_dept, NULL) < v_k THEN v_dept := NULL; END IF;
  IF v_loc IS NOT NULL AND hr.survey_group_size(p_tenant, NULL, v_loc) < v_k THEN v_loc := NULL; END IF;

  INSERT INTO hr.survey_responses (tenant_id, survey_id, user_id, department_id, location, submitted_at)
    VALUES (p_tenant, s.id, CASE WHEN s.anonymous THEN NULL ELSE auth.uid() END, v_dept, v_loc,
      CASE WHEN s.anonymous THEN NULL ELSE now() END)
    RETURNING id INTO v_resp;

  FOR q IN SELECT * FROM hr.survey_questions WHERE survey_id = s.id ORDER BY position LOOP
    a := p_answers->(q.id::text);
    v_score := NULL; v_choice := NULL; v_body := NULL;
    IF a IS NOT NULL AND jsonb_typeof(a) <> 'null' THEN
      IF q.kind IN ('enps', 'scale') THEN
        BEGIN v_score := (a #>> '{}')::int; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Question %: choose a number', q.position; END;
        IF q.kind = 'enps' AND v_score NOT BETWEEN 0 AND 10 THEN RAISE EXCEPTION 'Question %: choose 0 to 10', q.position; END IF;
        IF q.kind = 'scale' AND v_score NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Question %: choose 1 to 5', q.position; END IF;
      ELSIF q.kind = 'choice' THEN
        v_choice := nullif(a #>> '{}', '');
        IF v_choice IS NOT NULL AND NOT v_choice = ANY (q.options) THEN RAISE EXCEPTION 'Question %: choose one of the options', q.position; END IF;
      ELSE
        v_body := nullif(btrim(a #>> '{}'), '');
        IF length(v_body) > 4000 THEN RAISE EXCEPTION 'Question %: keep it under 4,000 characters', q.position; END IF;
      END IF;
    END IF;
    IF q.required AND v_score IS NULL AND v_choice IS NULL AND v_body IS NULL THEN
      RAISE EXCEPTION 'Question % needs an answer', q.position; END IF;
    IF v_score IS NOT NULL OR v_choice IS NOT NULL OR v_body IS NOT NULL THEN
      INSERT INTO hr.survey_answers (response_id, question_id, tenant_id, score, choice, body) VALUES (v_resp, q.id, p_tenant, v_score, v_choice, v_body);
    END IF;
  END LOOP;
  -- Clear any reminder alerts for this survey from the person's bell
  UPDATE crm.notifications SET read_at = coalesce(read_at, now())
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND link = '/saas/hr/surveys?take=' || s.id;
  RETURN jsonb_build_object('ok', true, 'anonymous', s.anonymous);
END $$;

-- Bell reminder to everyone in the audience who has not answered (once a day per person at most)
CREATE OR REPLACE FUNCTION hr.survey_remind(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.surveys; u uuid; v_sent int := 0; v_pending int := 0;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can send survey reminders');
  SELECT * INTO s FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  IF hr.survey_state(s) <> 'open' THEN RAISE EXCEPTION 'Reminders can only go out while the survey is open'; END IF;
  FOR u IN SELECT a FROM hr.survey_audience(s) a
           WHERE NOT EXISTS (SELECT 1 FROM hr.survey_respondents r WHERE r.survey_id = s.id AND r.user_id = a) LOOP
    v_pending := v_pending + 1;
    v_sent := v_sent + hr.survey_notify(s, u, 'Reminder: ' || s.title,
      'There is still time to have your say. ' || CASE WHEN s.anonymous THEN 'Your answers are anonymous. ' ELSE '' END
        || 'Closes ' || to_char(s.closes_on, 'FMMonth FMDD') || '.',
      'survey:remind:' || s.id || ':' || u || ':' || current_date);
  END LOOP;
  RETURN jsonb_build_object('sent', v_sent, 'pending', v_pending);
END $$;

-- Start the next round of a pulse survey now (managers). The daily job does this on its own.
CREATE OR REPLACE FUNCTION hr.survey_next_round_make(s hr.surveys, p_open boolean)
RETURNS hr.surveys LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n hr.surveys; v_len int := s.closes_on - s.opens_on; v_start date;
BEGIN
  v_start := greatest(current_date, s.opens_on + coalesce(s.repeat_weeks, 1) * 7);
  IF NOT p_open THEN v_start := current_date; END IF;
  INSERT INTO hr.surveys (tenant_id, series_id, round, title, intro, anonymous, audience, department_id, location, opens_on, closes_on,
      status, repeat_weeks, opened_at, created_by)
    VALUES (s.tenant_id, s.series_id, (SELECT max(round) + 1 FROM hr.surveys WHERE series_id = s.series_id), s.title, s.intro, s.anonymous,
      s.audience, s.department_id, s.location, v_start, v_start + v_len, CASE WHEN p_open THEN 'open' ELSE 'draft' END, s.repeat_weeks,
      CASE WHEN p_open THEN now() END, s.created_by)
    RETURNING * INTO n;
  INSERT INTO hr.survey_questions (tenant_id, survey_id, position, kind, body, options, required)
    SELECT tenant_id, n.id, position, kind, body, options, required FROM hr.survey_questions WHERE survey_id = s.id;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION hr.survey_next_round(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.surveys; n hr.surveys;
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can start a new round');
  SELECT * INTO s FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant;
  IF s.id IS NULL THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('hr.surveys:' || s.series_id::text));
  SELECT * INTO s FROM hr.surveys WHERE series_id = s.series_id ORDER BY round DESC LIMIT 1;
  IF hr.survey_state(s) IN ('draft', 'open', 'scheduled') THEN RAISE EXCEPTION 'Round % is not closed yet', s.round; END IF;
  n := hr.survey_next_round_make(s, false);
  RETURN jsonb_build_object('id', n.id, 'round', n.round);
END $$;

-- Daily job: close surveys past their close date, and open the next round of pulse surveys when it is due
CREATE OR REPLACE FUNCTION hr.survey_daily()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.surveys; n hr.surveys; v_closed int; v_rounds int := 0; v_announced int := 0;
BEGIN
  UPDATE hr.surveys SET status = 'closed', closed_at = now(), updated_at = now() WHERE status = 'open' AND closes_on < current_date;
  GET DIAGNOSTICS v_closed = ROW_COUNT;
  -- Latest round of each pulse series, closed, whose next round is due
  FOR s IN SELECT DISTINCT ON (series_id) * FROM hr.surveys WHERE repeat_weeks IS NOT NULL ORDER BY series_id, round DESC LOOP
    IF s.status = 'closed' AND s.opens_on + s.repeat_weeks * 7 <= current_date THEN
      n := hr.survey_next_round_make(s, true);
      PERFORM hr.survey_announce(n);
      v_rounds := v_rounds + 1;
    END IF;
  END LOOP;
  -- Surveys opened ahead of their start date: alert the audience on the day they start
  FOR s IN SELECT * FROM hr.surveys WHERE status = 'open' AND opens_on = current_date AND opened_at::date < current_date LOOP
    v_announced := v_announced + hr.survey_announce(s);
  END LOOP;
  RETURN jsonb_build_object('closed', v_closed, 'rounds', v_rounds, 'announced', v_announced);
END $$;

-- Set where a person works (used for location audiences and the location breakdown)
CREATE OR REPLACE FUNCTION hr.survey_set_location(p_tenant uuid, p_employee uuid, p_location text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_loc text := nullif(btrim(coalesce(p_location, '')), '');
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can set work locations');
  IF length(v_loc) > 120 THEN RAISE EXCEPTION 'Keep the location under 120 characters'; END IF;
  UPDATE hr.employees SET work_location = v_loc, updated_at = now() WHERE id = p_employee AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That employee was not found'; END IF;
  RETURN jsonb_build_object('id', p_employee, 'location', v_loc);
END $$;

-- Delete path ---------------------------------------------------------------------------------------------------------

-- Deletes one round with its questions, answers and the has-answered list, and clears its bell alerts
CREATE OR REPLACE FUNCTION hr.survey_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.survey_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.survey_admin(p_tenant), 'Only HR managers can delete a survey');
  DELETE FROM hr.surveys WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That survey was not found'; END IF;
  DELETE FROM crm.notifications WHERE tenant_id = p_tenant AND link = '/saas/hr/surveys?take=' || p_id;
END $$;

REVOKE ALL ON FUNCTION hr.survey_response_guard(), hr.survey_k(), hr.survey_require_member(uuid), hr.survey_admin(uuid),
  hr.survey_person(uuid, uuid), hr.survey_audience(hr.surveys), hr.survey_in_audience(hr.surveys, uuid),
  hr.survey_group_size(uuid, uuid, text), hr.survey_state(hr.surveys), hr.survey_audience_label(hr.surveys), hr.survey_enps(smallint[]),
  hr.survey_notify(hr.surveys, uuid, text, text, text), hr.survey_announce(hr.surveys), hr.survey_template(), hr.survey_row(hr.surveys),
  hr.survey_breakdown(hr.surveys, text), hr.survey_next_round_make(hr.surveys, boolean), hr.survey_daily()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.survey_overview(uuid), hr.survey_get(uuid, uuid), hr.survey_take(uuid, uuid), hr.survey_results(uuid, uuid),
  hr.survey_save(uuid, jsonb), hr.survey_set_status(uuid, uuid, text), hr.survey_submit(uuid, uuid, jsonb), hr.survey_remind(uuid, uuid),
  hr.survey_next_round(uuid, uuid), hr.survey_set_location(uuid, uuid, text), hr.survey_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.survey_overview(uuid), hr.survey_get(uuid, uuid), hr.survey_take(uuid, uuid), hr.survey_results(uuid, uuid),
  hr.survey_save(uuid, jsonb), hr.survey_set_status(uuid, uuid, text), hr.survey_submit(uuid, uuid, jsonb), hr.survey_remind(uuid, uuid),
  hr.survey_next_round(uuid, uuid), hr.survey_set_location(uuid, uuid, text), hr.survey_delete(uuid, uuid)
  TO authenticated;

SELECT cron.schedule('hr-surveys-daily', '35 6 * * *', 'SELECT hr.survey_daily()');

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();

NOTIFY pgrst, 'reload schema';
