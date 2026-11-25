-- 817: Staff requests, the internal IT and facilities desk (/saas/hr/requests).
-- Anyone in the workspace raises a request (IT hardware, software and access, building and facilities, an HR question,
-- a finance question or anything else) with a title, description, priority and location. Each category has a default
-- person and a team in settings. The request goes to the default person, or to the team's unassigned queue.
-- A due time comes from the per-priority targets in settings (defaults: urgent 4 hours, high 1 day, normal 3 days,
-- low 5 days, counted in calendar hours from when it was raised). Status runs new, in progress, waiting on requester,
-- resolved, closed. The thread holds replies the requester sees, internal notes they never see, and a log of changes.
-- When it is resolved the requester can rate it 1 to 5.
-- Who sees what: owners and admins (or anyone Access lets manage HR) see every request and change settings. A desk agent
-- (on a category's team, its default person, or the assignee) sees the requests of their categories and the ones given
-- to them. Everyone else sees only the requests they raised, without internal notes.
-- In-app alerts (crm.notifications, the bell): the assignee on assignment, the team when a request lands unassigned,
-- the requester on a reply or a status change, and the assignee when the requester replies.
-- Tables are read only through these functions; RLS is on and the tables are not granted to anyone.

CREATE TABLE IF NOT EXISTS hr.desk_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  urgent_hours int NOT NULL DEFAULT 4 CHECK (urgent_hours BETWEEN 1 AND 2000),
  high_hours int NOT NULL DEFAULT 24 CHECK (high_hours BETWEEN 1 AND 2000),
  normal_hours int NOT NULL DEFAULT 72 CHECK (normal_hours BETWEEN 1 AND 2000),
  low_hours int NOT NULL DEFAULT 120 CHECK (low_hours BETWEEN 1 AND 2000),
  updated_by uuid DEFAULT auth.uid(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS hr.desk_categories (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  category text NOT NULL CHECK (category IN ('it_hardware', 'software_access', 'facilities', 'hr_question', 'finance_question', 'other')),
  assignee_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,   -- default person
  team_ids uuid[] NOT NULL DEFAULT '{}',                           -- people who work this category's queue
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, category)
);

CREATE TABLE IF NOT EXISTS hr.desk_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  requester_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  category text NOT NULL CHECK (category IN ('it_hardware', 'software_access', 'facilities', 'hr_question', 'finance_question', 'other')),
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  description text CHECK (description IS NULL OR length(description) <= 10000),
  priority text NOT NULL DEFAULT 'normal' CHECK (priority IN ('low', 'normal', 'high', 'urgent')),
  location text CHECK (location IS NULL OR length(location) <= 200),
  assignee_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'in_progress', 'waiting', 'resolved', 'closed')),
  due_at timestamptz,
  first_response_at timestamptz,
  resolved_at timestamptz,
  closed_at timestamptz,
  rating smallint CHECK (rating IS NULL OR rating BETWEEN 1 AND 5),
  rating_comment text CHECK (rating_comment IS NULL OR length(rating_comment) <= 2000),
  rated_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS desk_requests_tenant_idx ON hr.desk_requests (tenant_id, status, due_at);
CREATE INDEX IF NOT EXISTS desk_requests_requester_idx ON hr.desk_requests (tenant_id, requester_id);
CREATE INDEX IF NOT EXISTS desk_requests_assignee_idx ON hr.desk_requests (tenant_id, assignee_id);
CREATE INDEX IF NOT EXISTS desk_requests_resolved_idx ON hr.desk_requests (tenant_id, resolved_at);

CREATE TABLE IF NOT EXISTS hr.desk_comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  request_id uuid NOT NULL REFERENCES hr.desk_requests(id) ON DELETE CASCADE,
  author_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  kind text NOT NULL DEFAULT 'comment' CHECK (kind IN ('comment', 'change')),
  internal boolean NOT NULL DEFAULT false,
  body text NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 10000),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS desk_comments_request_idx ON hr.desk_comments (request_id, created_at);

ALTER TABLE hr.desk_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.desk_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.desk_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.desk_comments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.desk_settings, hr.desk_categories, hr.desk_requests, hr.desk_comments FROM anon, authenticated;

-- Helpers ------------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.desk_require_member(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT hr.is_member(p_tenant) THEN RAISE EXCEPTION 'You are not a member of this workspace' USING ERRCODE = '42501'; END IF;
END $$;

-- Desk managers: owners, admins, or anyone Access lets manage HR
CREATE OR REPLACE FUNCTION hr.desk_admin(p_tenant uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT hr.is_manager(p_tenant)
    OR (access.base_role(p_tenant, auth.uid()) IS NOT NULL AND access.gate(p_tenant, 'hr.manage') = 'allow');
$$;

-- The categories the caller works as an agent (default person or on the team)
CREATE OR REPLACE FUNCTION hr.desk_my_categories(p_tenant uuid)
RETURNS text[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(array_agg(category), '{}') FROM hr.desk_categories
  WHERE tenant_id = p_tenant AND (assignee_id = auth.uid() OR auth.uid() = ANY (team_ids));
$$;

CREATE OR REPLACE FUNCTION hr.desk_is_member_user(p_tenant uuid, p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user);
$$;

-- How the caller sees one request: 'admin', 'agent', 'requester' or null
CREATE OR REPLACE FUNCTION hr.desk_role(p_tenant uuid, r hr.desk_requests)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF r.id IS NULL OR r.tenant_id <> p_tenant THEN RETURN NULL; END IF;
  IF hr.desk_admin(p_tenant) THEN RETURN 'admin'; END IF;
  IF r.assignee_id = auth.uid() OR r.category = ANY (hr.desk_my_categories(p_tenant)) THEN RETURN 'agent'; END IF;
  IF r.requester_id = auth.uid() THEN RETURN 'requester'; END IF;
  RETURN NULL;
END $$;

-- Target hours for a priority, from settings or the defaults
CREATE OR REPLACE FUNCTION hr.desk_target_hours(p_tenant uuid, p_priority text)
RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE p_priority
    WHEN 'urgent' THEN coalesce((SELECT urgent_hours FROM hr.desk_settings WHERE tenant_id = p_tenant), 4)
    WHEN 'high' THEN coalesce((SELECT high_hours FROM hr.desk_settings WHERE tenant_id = p_tenant), 24)
    WHEN 'low' THEN coalesce((SELECT low_hours FROM hr.desk_settings WHERE tenant_id = p_tenant), 120)
    ELSE coalesce((SELECT normal_hours FROM hr.desk_settings WHERE tenant_id = p_tenant), 72) END;
$$;

CREATE OR REPLACE FUNCTION hr.desk_word(p_kind text, p_key text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_kind
    WHEN 'status' THEN CASE p_key WHEN 'new' THEN 'New' WHEN 'in_progress' THEN 'In progress' WHEN 'waiting' THEN 'Waiting on requester'
      WHEN 'resolved' THEN 'Resolved' WHEN 'closed' THEN 'Closed' END
    WHEN 'category' THEN CASE p_key WHEN 'it_hardware' THEN 'IT hardware' WHEN 'software_access' THEN 'Software and access'
      WHEN 'facilities' THEN 'Building and facilities' WHEN 'hr_question' THEN 'HR question' WHEN 'finance_question' THEN 'Finance question'
      WHEN 'other' THEN 'Other' END
    WHEN 'priority' THEN CASE p_key WHEN 'low' THEN 'Low' WHEN 'normal' THEN 'Normal' WHEN 'high' THEN 'High' WHEN 'urgent' THEN 'Urgent' END
  END;
$$;

-- One bell alert (skipped for the person acting)
CREATE OR REPLACE FUNCTION hr.desk_notify(r hr.desk_requests, p_user uuid, p_title text, p_body text, p_key text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT r.tenant_id, p_user, left(p_title, 200), left(p_body, 1000), '/saas/hr/requests?id=' || r.id, p_key
  WHERE p_user IS NOT NULL AND p_user IS DISTINCT FROM auth.uid()
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = r.tenant_id AND m.user_id = p_user)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- Alert the new assignee, or the category team when nobody is assigned
CREATE OR REPLACE FUNCTION hr.desk_notify_assignment(r hr.desk_requests)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_team uuid[]; u uuid; v_word text := 'Request ' || r.number || ': ' || r.title;
BEGIN
  IF r.assignee_id IS NOT NULL THEN
    PERFORM hr.desk_notify(r, r.assignee_id, 'A staff request was given to you', v_word,
      'desk:assign:' || r.id || ':' || r.assignee_id || ':' || extract(epoch FROM now())::bigint);
  ELSE
    SELECT team_ids INTO v_team FROM hr.desk_categories WHERE tenant_id = r.tenant_id AND category = r.category;
    FOREACH u IN ARRAY coalesce(v_team, '{}') LOOP
      PERFORM hr.desk_notify(r, u, 'New ' || lower(hr.desk_word('category', r.category)) || ' request, not yet assigned', v_word,
        'desk:queue:' || r.id || ':' || u);
    END LOOP;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION hr.desk_log(r hr.desk_requests, p_body text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO hr.desk_comments (tenant_id, request_id, kind, internal, body) VALUES (r.tenant_id, r.id, 'change', false, p_body);
$$;

-- One request as JSON. Requesters get the public comment count only.
CREATE OR REPLACE FUNCTION hr.desk_json(r hr.desk_requests, p_role text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'id', r.id, 'number', r.number, 'category', r.category, 'title', r.title, 'description', r.description,
    'priority', r.priority, 'location', r.location, 'status', r.status,
    'requester_id', r.requester_id, 'requester', hr.member_name(r.requester_id),
    'assignee_id', r.assignee_id, 'assignee', hr.member_name(r.assignee_id),
    'due_at', r.due_at, 'overdue', r.status IN ('new', 'in_progress') AND r.due_at < now(),
    'first_response_at', r.first_response_at, 'resolved_at', r.resolved_at, 'closed_at', r.closed_at,
    'rating', r.rating, 'rating_comment', r.rating_comment, 'created_at', r.created_at, 'updated_at', r.updated_at,
    'mine', r.requester_id = auth.uid(), 'assigned_to_me', r.assignee_id = auth.uid(), 'my_role', p_role,
    'comments', (SELECT count(*) FROM hr.desk_comments c WHERE c.request_id = r.id AND c.kind = 'comment' AND (p_role <> 'requester' OR NOT c.internal)));
$$;

-- Read --------------------------------------------------------------------------------------------------------------

-- The page: the caller's own requests, their queue (agents and managers), stats, settings and the people list
CREATE OR REPLACE FUNCTION hr.desk_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_admin boolean; v_cats text[]; v_agent boolean; v_mine jsonb; v_queue jsonb; v_stats jsonb; s hr.desk_settings;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  v_admin := hr.desk_admin(p_tenant);
  v_cats := hr.desk_my_categories(p_tenant);
  v_agent := v_admin OR cardinality(v_cats) > 0
    OR EXISTS (SELECT 1 FROM hr.desk_requests WHERE tenant_id = p_tenant AND assignee_id = auth.uid());

  SELECT coalesce(jsonb_agg(hr.desk_json(r, 'requester') ORDER BY r.status IN ('resolved', 'closed'), r.created_at DESC), '[]'::jsonb) INTO v_mine
    FROM hr.desk_requests r WHERE r.tenant_id = p_tenant AND r.requester_id = auth.uid();

  IF v_agent THEN
    WITH q AS (SELECT r.* FROM hr.desk_requests r WHERE r.tenant_id = p_tenant
                 AND (v_admin OR r.assignee_id = auth.uid() OR r.category = ANY (v_cats)))
    SELECT coalesce((SELECT jsonb_agg(hr.desk_json(q, CASE WHEN v_admin THEN 'admin' ELSE 'agent' END)
                       ORDER BY q.status IN ('resolved', 'closed'), q.due_at NULLS LAST, q.created_at DESC) FROM q), '[]'::jsonb),
           jsonb_build_object(
             'open', (SELECT count(*) FROM q WHERE q.status IN ('new', 'in_progress', 'waiting')),
             'unassigned', (SELECT count(*) FROM q WHERE q.status IN ('new', 'in_progress', 'waiting') AND q.assignee_id IS NULL),
             'overdue', (SELECT count(*) FROM q WHERE q.status IN ('new', 'in_progress') AND q.due_at < now()),
             'mine', (SELECT count(*) FROM q WHERE q.status IN ('new', 'in_progress', 'waiting') AND q.assignee_id = auth.uid()),
             'resolved_30d', (SELECT count(*) FROM q WHERE q.resolved_at >= now() - interval '30 days'),
             'avg_resolve_hours_30d', (SELECT round((avg(extract(epoch FROM q.resolved_at - q.created_at)) / 3600)::numeric, 1)
                                       FROM q WHERE q.resolved_at >= now() - interval '30 days'),
             'avg_rating_30d', (SELECT round(avg(q.rating)::numeric, 1) FROM q WHERE q.rated_at >= now() - interval '30 days'),
             'rated_30d', (SELECT count(*) FROM q WHERE q.rated_at >= now() - interval '30 days'))
      INTO v_queue, v_stats;
  END IF;

  SELECT * INTO s FROM hr.desk_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'role', CASE WHEN v_admin THEN 'admin' WHEN v_agent THEN 'agent' ELSE 'staff' END,
    'me', auth.uid(), 'now', now(), 'my_categories', to_jsonb(v_cats),
    'mine', v_mine, 'queue', coalesce(v_queue, '[]'::jsonb), 'stats', v_stats,
    'settings', jsonb_build_object(
      'targets', jsonb_build_object('urgent', coalesce(s.urgent_hours, 4), 'high', coalesce(s.high_hours, 24),
        'normal', coalesce(s.normal_hours, 72), 'low', coalesce(s.low_hours, 120)),
      'categories', (SELECT jsonb_agg(jsonb_build_object('category', k.c, 'label', hr.desk_word('category', k.c),
          'assignee_id', dc.assignee_id, 'assignee', hr.member_name(dc.assignee_id),
          'team_ids', to_jsonb(coalesce(dc.team_ids, '{}')),
          'team', coalesce((SELECT jsonb_agg(hr.member_name(t)) FROM unnest(dc.team_ids) t), '[]'::jsonb)) ORDER BY k.n)
        FROM unnest(ARRAY['it_hardware', 'software_access', 'facilities', 'hr_question', 'finance_question', 'other']) WITH ORDINALITY AS k(c, n)
        LEFT JOIN hr.desk_categories dc ON dc.tenant_id = p_tenant AND dc.category = k.c)),
    'people', CASE WHEN v_agent THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id),
        'role', m.role, 'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]'::jsonb) ELSE '[]'::jsonb END,
    'can', jsonb_build_object('settings', v_admin, 'delete', v_admin));
END $$;

-- One request with its thread. Requesters never get internal notes.
CREATE OR REPLACE FUNCTION hr.desk_get(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r hr.desk_requests; v_role text;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  SELECT * INTO r FROM hr.desk_requests WHERE id = p_id AND tenant_id = p_tenant;
  v_role := hr.desk_role(p_tenant, r);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That request was not found'; END IF;
  RETURN hr.desk_json(r, v_role) || jsonb_build_object(
    'thread', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'internal', c.internal, 'body', c.body,
        'by', hr.member_name(c.author_id), 'by_requester', c.author_id = r.requester_id, 'mine', c.author_id = auth.uid(),
        'created_at', c.created_at) ORDER BY c.created_at)
      FROM hr.desk_comments c WHERE c.request_id = r.id AND (v_role <> 'requester' OR NOT c.internal)), '[]'::jsonb),
    'can', jsonb_build_object(
      'work', v_role IN ('admin', 'agent'),
      'note', v_role IN ('admin', 'agent'),
      'reply', v_role IN ('admin', 'agent') OR (v_role = 'requester' AND r.status <> 'closed'),
      'reopen', v_role = 'requester' AND r.status = 'resolved',
      'close', v_role = 'requester' AND r.status <> 'closed',
      'rate', v_role = 'requester' AND r.status IN ('resolved', 'closed') AND r.resolved_at IS NOT NULL,
      'delete', v_role = 'admin'));
END $$;

-- Write -------------------------------------------------------------------------------------------------------------

-- Anyone in the workspace raises a request. It goes to the category's default person, else the team queue.
CREATE OR REPLACE FUNCTION hr.desk_submit(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r hr.desk_requests; v_number int;
  v_category text := coalesce(nullif(p_data->>'category', ''), 'other');
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_desc text := nullif(btrim(coalesce(p_data->>'description', '')), '');
  v_priority text := coalesce(nullif(p_data->>'priority', ''), 'normal');
  v_location text := nullif(btrim(coalesce(p_data->>'location', '')), '');
  v_assignee uuid;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'You cannot raise requests in this workspace');
  IF hr.desk_word('category', v_category) IS NULL THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF v_priority NOT IN ('low', 'normal', 'high', 'urgent') THEN RAISE EXCEPTION 'Choose a priority'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Give the request a short title'; END IF;
  IF length(v_title) > 200 THEN RAISE EXCEPTION 'Keep the title under 200 characters'; END IF;
  SELECT assignee_id INTO v_assignee FROM hr.desk_categories WHERE tenant_id = p_tenant AND category = v_category;
  IF v_assignee IS NOT NULL AND NOT hr.desk_is_member_user(p_tenant, v_assignee) THEN v_assignee := NULL; END IF;

  PERFORM pg_advisory_xact_lock(hashtext('hr.desk_requests:' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO v_number FROM hr.desk_requests WHERE tenant_id = p_tenant;
  INSERT INTO hr.desk_requests (tenant_id, number, requester_id, category, title, description, priority, location, assignee_id, due_at)
    VALUES (p_tenant, v_number, auth.uid(), v_category, v_title, v_desc, v_priority, v_location, v_assignee,
      now() + make_interval(hours => hr.desk_target_hours(p_tenant, v_priority)))
    RETURNING * INTO r;
  PERFORM hr.desk_notify_assignment(r);
  RETURN jsonb_build_object('id', r.id, 'number', r.number, 'due_at', r.due_at, 'assignee', hr.member_name(r.assignee_id));
END $$;

-- Agents and managers change the details: category, title, description, priority (moves the due time) and location
CREATE OR REPLACE FUNCTION hr.desk_update(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r hr.desk_requests; v_role text; v_changes text[] := '{}';
  v_category text; v_title text; v_desc text; v_priority text; v_location text;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  SELECT * INTO r FROM hr.desk_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  v_role := hr.desk_role(p_tenant, r);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That request was not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role IN ('admin', 'agent'), 'Only the desk team can change a request');
  v_category := coalesce(nullif(p_data->>'category', ''), r.category);
  v_title := btrim(coalesce(p_data->>'title', r.title));
  v_desc := CASE WHEN p_data ? 'description' THEN nullif(btrim(coalesce(p_data->>'description', '')), '') ELSE r.description END;
  v_priority := coalesce(nullif(p_data->>'priority', ''), r.priority);
  v_location := CASE WHEN p_data ? 'location' THEN nullif(btrim(coalesce(p_data->>'location', '')), '') ELSE r.location END;
  IF hr.desk_word('category', v_category) IS NULL THEN RAISE EXCEPTION 'Choose a category'; END IF;
  IF v_priority NOT IN ('low', 'normal', 'high', 'urgent') THEN RAISE EXCEPTION 'Choose a priority'; END IF;
  IF v_title = '' THEN RAISE EXCEPTION 'Give the request a short title'; END IF;

  IF v_category <> r.category THEN v_changes := v_changes || ('Category changed to ' || hr.desk_word('category', v_category)); END IF;
  IF v_priority <> r.priority THEN v_changes := v_changes || ('Priority changed to ' || hr.desk_word('priority', v_priority)); END IF;
  UPDATE hr.desk_requests SET category = v_category, title = v_title, description = v_desc, location = v_location, priority = v_priority,
      due_at = CASE WHEN v_priority <> r.priority THEN r.created_at + make_interval(hours => hr.desk_target_hours(p_tenant, v_priority)) ELSE due_at END,
      updated_at = now()
    WHERE id = r.id RETURNING * INTO r;
  IF cardinality(v_changes) > 0 THEN PERFORM hr.desk_log(r, array_to_string(v_changes, '. ')); END IF;
  RETURN jsonb_build_object('id', r.id, 'due_at', r.due_at);
END $$;

-- Give the request to someone (or nobody). Agents and managers only. The new assignee gets a bell alert.
CREATE OR REPLACE FUNCTION hr.desk_assign(p_tenant uuid, p_id uuid, p_user uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r hr.desk_requests; v_role text;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  SELECT * INTO r FROM hr.desk_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  v_role := hr.desk_role(p_tenant, r);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That request was not found'; END IF;
  PERFORM access.check(p_tenant, false, v_role IN ('admin', 'agent'), 'Only the desk team can assign a request');
  IF p_user IS NOT NULL AND NOT hr.desk_is_member_user(p_tenant, p_user) THEN RAISE EXCEPTION 'Choose someone in this workspace'; END IF;
  IF p_user IS NOT DISTINCT FROM r.assignee_id THEN RETURN jsonb_build_object('id', r.id, 'changed', false); END IF;
  UPDATE hr.desk_requests SET assignee_id = p_user,
      status = CASE WHEN status = 'new' AND p_user IS NOT NULL AND p_user = auth.uid() THEN 'in_progress' ELSE status END,
      updated_at = now()
    WHERE id = r.id RETURNING * INTO r;
  PERFORM hr.desk_log(r, CASE WHEN p_user IS NULL THEN 'Unassigned' ELSE 'Assigned to ' || coalesce(hr.member_name(p_user), 'someone') END);
  IF p_user IS NOT NULL THEN PERFORM hr.desk_notify_assignment(r); END IF;
  RETURN jsonb_build_object('id', r.id, 'changed', true, 'status', r.status);
END $$;

-- Move the status. Agents and managers: any status. The requester: close it, or reopen it once resolved.
CREATE OR REPLACE FUNCTION hr.desk_set_status(p_tenant uuid, p_id uuid, p_status text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r hr.desk_requests; v_role text; v_old text;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  SELECT * INTO r FROM hr.desk_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  v_role := hr.desk_role(p_tenant, r);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That request was not found'; END IF;
  IF hr.desk_word('status', p_status) IS NULL THEN RAISE EXCEPTION 'Choose a status'; END IF;
  PERFORM access.check(p_tenant, false,
    v_role IN ('admin', 'agent')
      OR (v_role = 'requester' AND (p_status = 'closed' OR (p_status = 'in_progress' AND r.status = 'resolved'))),
    'You can close your request, or reopen it once it is resolved');
  IF p_status = r.status THEN RETURN jsonb_build_object('id', r.id, 'status', r.status); END IF;
  v_old := r.status;
  UPDATE hr.desk_requests SET status = p_status,
      resolved_at = CASE WHEN p_status = 'resolved' THEN now() WHEN p_status = 'closed' THEN resolved_at ELSE NULL END,
      closed_at = CASE WHEN p_status = 'closed' THEN now() ELSE NULL END,
      first_response_at = CASE WHEN v_role IN ('admin', 'agent') AND auth.uid() <> requester_id THEN coalesce(first_response_at, now()) ELSE first_response_at END,
      rating = CASE WHEN p_status IN ('resolved', 'closed') THEN rating END,
      rating_comment = CASE WHEN p_status IN ('resolved', 'closed') THEN rating_comment END,
      rated_at = CASE WHEN p_status IN ('resolved', 'closed') THEN rated_at END,
      updated_at = now()
    WHERE id = r.id RETURNING * INTO r;
  PERFORM hr.desk_log(r, CASE WHEN v_role = 'requester' AND p_status = 'in_progress' THEN 'Reopened by the requester'
    WHEN v_role = 'requester' THEN 'Closed by the requester' ELSE 'Status changed to ' || hr.desk_word('status', p_status) END);
  IF auth.uid() <> r.requester_id THEN
    PERFORM hr.desk_notify(r, r.requester_id,
      CASE p_status WHEN 'resolved' THEN 'Your request was resolved' WHEN 'waiting' THEN 'Your request needs a reply from you'
        ELSE 'Your request is now ' || lower(hr.desk_word('status', p_status)) END,
      'Request ' || r.number || ': ' || r.title, 'desk:status:' || r.id || ':' || p_status || ':' || extract(epoch FROM now())::bigint);
  ELSIF r.assignee_id IS NOT NULL THEN
    PERFORM hr.desk_notify(r, r.assignee_id, CASE WHEN p_status = 'in_progress' THEN 'A request was reopened' ELSE 'A request was closed by the requester' END,
      'Request ' || r.number || ': ' || r.title, 'desk:status:' || r.id || ':' || p_status || ':' || extract(epoch FROM now())::bigint);
  END IF;
  RETURN jsonb_build_object('id', r.id, 'status', r.status, 'was', v_old);
END $$;

-- Add to the thread. Internal notes are for the desk team only. A reply from the desk alerts the requester; a reply
-- from the requester alerts the assignee and moves a waiting request back to in progress.
CREATE OR REPLACE FUNCTION hr.desk_comment(p_tenant uuid, p_id uuid, p_body text, p_internal boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r hr.desk_requests; v_role text; v_id uuid; v_internal boolean := coalesce(p_internal, false); v_desk boolean;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  SELECT * INTO r FROM hr.desk_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  v_role := hr.desk_role(p_tenant, r);
  IF v_role IS NULL THEN RAISE EXCEPTION 'That request was not found'; END IF;
  v_desk := v_role IN ('admin', 'agent');
  PERFORM access.check(p_tenant, false, v_desk OR (v_role = 'requester' AND NOT v_internal AND r.status <> 'closed'),
    CASE WHEN v_internal THEN 'Only the desk team can add internal notes' ELSE 'This request is closed. Raise a new one if you still need help.' END);
  IF btrim(coalesce(p_body, '')) = '' THEN RAISE EXCEPTION 'Write a message first'; END IF;
  IF length(p_body) > 10000 THEN RAISE EXCEPTION 'Keep the message under 10,000 characters'; END IF;
  INSERT INTO hr.desk_comments (tenant_id, request_id, internal, body) VALUES (p_tenant, r.id, v_internal, btrim(p_body)) RETURNING id INTO v_id;

  IF v_desk AND auth.uid() <> r.requester_id THEN
    IF NOT v_internal THEN
      UPDATE hr.desk_requests SET first_response_at = coalesce(first_response_at, now()),
          status = CASE WHEN status = 'new' THEN 'in_progress' ELSE status END, updated_at = now()
        WHERE id = r.id RETURNING * INTO r;
      PERFORM hr.desk_notify(r, r.requester_id, 'New reply on your request', 'Request ' || r.number || ': ' || left(btrim(p_body), 300),
        'desk:reply:' || v_id);
    ELSE
      UPDATE hr.desk_requests SET updated_at = now() WHERE id = r.id;
    END IF;
  ELSIF NOT v_internal THEN
    UPDATE hr.desk_requests SET status = CASE WHEN status = 'waiting' THEN 'in_progress' ELSE status END, updated_at = now()
      WHERE id = r.id RETURNING * INTO r;
    PERFORM hr.desk_notify(r, r.assignee_id, 'The requester replied', 'Request ' || r.number || ': ' || left(btrim(p_body), 300),
      'desk:reply:' || v_id);
  END IF;
  RETURN jsonb_build_object('id', v_id, 'status', r.status);
END $$;

-- The requester rates a resolved request, 1 to 5, with an optional comment
CREATE OR REPLACE FUNCTION hr.desk_rate(p_tenant uuid, p_id uuid, p_rating int, p_comment text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r hr.desk_requests;
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  SELECT * INTO r FROM hr.desk_requests WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF r.id IS NULL OR hr.desk_role(p_tenant, r) IS NULL THEN RAISE EXCEPTION 'That request was not found'; END IF;
  PERFORM access.check(p_tenant, false, r.requester_id = auth.uid(), 'Only the person who raised the request can rate it');
  IF r.status NOT IN ('resolved', 'closed') OR r.resolved_at IS NULL THEN RAISE EXCEPTION 'You can rate a request once it is resolved'; END IF;
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Choose a rating from 1 to 5'; END IF;
  UPDATE hr.desk_requests SET rating = p_rating, rating_comment = nullif(btrim(coalesce(p_comment, '')), ''), rated_at = now(), updated_at = now()
    WHERE id = r.id RETURNING * INTO r;
  PERFORM hr.desk_notify(r, r.assignee_id, 'Your request was rated ' || p_rating || ' out of 5', 'Request ' || r.number || ': ' || r.title,
    'desk:rate:' || r.id || ':' || extract(epoch FROM now())::bigint);
  RETURN jsonb_build_object('id', r.id, 'rating', r.rating);
END $$;

-- Settings: the per-priority targets in hours, and each category's default person and team (managers only)
CREATE OR REPLACE FUNCTION hr.desk_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t jsonb := coalesce(p_data->'targets', '{}'::jsonb); c jsonb; v_cat text; v_assignee uuid; v_team uuid[];
  v_u int := coalesce(nullif(t->>'urgent', '')::int, 4); v_h int := coalesce(nullif(t->>'high', '')::int, 24);
  v_n int := coalesce(nullif(t->>'normal', '')::int, 72); v_l int := coalesce(nullif(t->>'low', '')::int, 120);
  v_warn text[] := '{}';
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.desk_admin(p_tenant), 'Only owners and admins can change the request desk settings');
  IF least(v_u, v_h, v_n, v_l) < 1 OR greatest(v_u, v_h, v_n, v_l) > 2000 THEN RAISE EXCEPTION 'Targets must be between 1 and 2,000 hours'; END IF;
  IF NOT (v_u <= v_h AND v_h <= v_n AND v_n <= v_l) THEN
    v_warn := v_warn || 'A higher priority has a longer target than a lower one. Check the targets.'::text;
  END IF;
  INSERT INTO hr.desk_settings (tenant_id, urgent_hours, high_hours, normal_hours, low_hours)
    VALUES (p_tenant, v_u, v_h, v_n, v_l)
    ON CONFLICT (tenant_id) DO UPDATE SET urgent_hours = excluded.urgent_hours, high_hours = excluded.high_hours,
      normal_hours = excluded.normal_hours, low_hours = excluded.low_hours, updated_by = auth.uid(), updated_at = now();

  FOR c IN SELECT * FROM jsonb_array_elements(coalesce(p_data->'categories', '[]'::jsonb)) LOOP
    v_cat := c->>'category';
    IF hr.desk_word('category', v_cat) IS NULL THEN RAISE EXCEPTION 'Unknown category %', coalesce(v_cat, ''); END IF;
    v_assignee := nullif(c->>'assignee_id', '')::uuid;
    IF v_assignee IS NOT NULL AND NOT hr.desk_is_member_user(p_tenant, v_assignee) THEN
      RAISE EXCEPTION 'The default person for % must be in this workspace', hr.desk_word('category', v_cat);
    END IF;
    SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_team FROM jsonb_array_elements_text(coalesce(c->'team_ids', '[]'::jsonb)) x;
    IF EXISTS (SELECT 1 FROM unnest(v_team) u WHERE NOT hr.desk_is_member_user(p_tenant, u)) THEN
      RAISE EXCEPTION 'Everyone on the % team must be in this workspace', lower(hr.desk_word('category', v_cat));
    END IF;
    IF v_assignee IS NULL AND cardinality(v_team) = 0 THEN
      v_warn := v_warn || (hr.desk_word('category', v_cat) || ' has no one set, so only owners and admins see those requests.');
    END IF;
    INSERT INTO hr.desk_categories (tenant_id, category, assignee_id, team_ids) VALUES (p_tenant, v_cat, v_assignee, v_team)
      ON CONFLICT (tenant_id, category) DO UPDATE SET assignee_id = excluded.assignee_id, team_ids = excluded.team_ids, updated_at = now();
  END LOOP;
  RETURN jsonb_build_object('warnings', to_jsonb(v_warn));
END $$;

-- Delete path ---------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION hr.desk_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.desk_require_member(p_tenant);
  PERFORM access.check(p_tenant, true, hr.desk_admin(p_tenant), 'Only owners and admins can delete a request');
  DELETE FROM hr.desk_requests WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
  DELETE FROM crm.notifications WHERE tenant_id = p_tenant AND link = '/saas/hr/requests?id=' || p_id;
END $$;

REVOKE ALL ON FUNCTION hr.desk_require_member(uuid), hr.desk_admin(uuid), hr.desk_my_categories(uuid), hr.desk_is_member_user(uuid, uuid),
  hr.desk_role(uuid, hr.desk_requests), hr.desk_target_hours(uuid, text), hr.desk_word(text, text),
  hr.desk_notify(hr.desk_requests, uuid, text, text, text), hr.desk_notify_assignment(hr.desk_requests), hr.desk_log(hr.desk_requests, text),
  hr.desk_json(hr.desk_requests, text)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.desk_overview(uuid), hr.desk_get(uuid, uuid), hr.desk_submit(uuid, jsonb), hr.desk_update(uuid, uuid, jsonb),
  hr.desk_assign(uuid, uuid, uuid), hr.desk_set_status(uuid, uuid, text), hr.desk_comment(uuid, uuid, text, boolean),
  hr.desk_rate(uuid, uuid, int, text), hr.desk_save_settings(uuid, jsonb), hr.desk_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.desk_overview(uuid), hr.desk_get(uuid, uuid), hr.desk_submit(uuid, jsonb), hr.desk_update(uuid, uuid, jsonb),
  hr.desk_assign(uuid, uuid, uuid), hr.desk_set_status(uuid, uuid, text), hr.desk_comment(uuid, uuid, text, boolean),
  hr.desk_rate(uuid, uuid, int, text), hr.desk_save_settings(uuid, jsonb), hr.desk_delete(uuid, uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
