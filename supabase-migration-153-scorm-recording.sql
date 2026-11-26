-- 153: SCORM 1.2 courses and kept meeting recordings
--
-- 1. SCORM. A package (zip) is uploaded to the private "scorm" bucket, unzipped by a Next API route
--    and stored under <company id>/<course id>/<file>. The app serves those files from its own site
--    (/api/scorm/...), so the course inside the frame can talk to the SCORM API the launch page
--    provides. A SCORM course is an ordinary learning.courses row, so assigning it, learning paths and
--    certificates work exactly as for built-in courses.
-- 2. Meeting recordings. Normally a recording is deleted once it has been turned into text. If the
--    person ticks "keep the recording", the file stays in meeting-audio and is listed here for playback.

-- 1. SCORM ---------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS learning.scorm_packages (
  course_id UUID PRIMARY KEY REFERENCES learning.courses(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  launch_path TEXT NOT NULL CHECK (length(launch_path) BETWEEN 1 AND 500 AND launch_path !~ '\.\.' AND launch_path !~ '^/'),
  version TEXT NOT NULL DEFAULT '1.2' CHECK (length(version) <= 40),
  files INT NOT NULL DEFAULT 0 CHECK (files >= 0),
  bytes BIGINT NOT NULL DEFAULT 0 CHECK (bytes >= 0),
  uploaded_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS scorm_packages_tenant ON learning.scorm_packages (tenant_id);

CREATE TABLE IF NOT EXISTS learning.scorm_progress (
  assignment_id UUID PRIMARY KEY REFERENCES learning.assignments(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lesson_status TEXT NOT NULL DEFAULT 'not attempted'
    CHECK (lesson_status IN ('passed', 'completed', 'failed', 'incomplete', 'browsed', 'not attempted')),
  score_raw NUMERIC(6,2),
  score_min NUMERIC(6,2),
  score_max NUMERIC(6,2),
  lesson_location TEXT CHECK (length(lesson_location) <= 255),
  suspend_data TEXT CHECK (length(suspend_data) <= 64000),
  total_seconds INT NOT NULL DEFAULT 0 CHECK (total_seconds >= 0),
  sessions INT NOT NULL DEFAULT 0,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS scorm_progress_tenant ON learning.scorm_progress (tenant_id);

ALTER TABLE learning.scorm_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE learning.scorm_progress ENABLE ROW LEVEL SECURITY;
-- Reached only through the functions below
REVOKE ALL ON learning.scorm_packages, learning.scorm_progress FROM PUBLIC, anon, authenticated;

INSERT INTO storage.buckets (id, name, public, file_size_limit)
VALUES ('scorm', 'scorm', false, 524288000)
ON CONFLICT (id) DO NOTHING;

-- Files live under <company id>/...; every member can read (people taking the course), only owners
-- and admins can add or remove packages
DROP POLICY IF EXISTS scorm_select ON storage.objects;
CREATE POLICY scorm_select ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'scorm' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS scorm_insert ON storage.objects;
CREATE POLICY scorm_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'scorm' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));
DROP POLICY IF EXISTS scorm_update ON storage.objects;
CREATE POLICY scorm_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'scorm' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));
DROP POLICY IF EXISTS scorm_delete ON storage.objects;
CREATE POLICY scorm_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'scorm' AND (storage.foldername(name))[1] IN
    (SELECT m.tenant_id::text FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid()) AND m.role IN ('owner', 'admin')));

-- Creates the course for a new package (or replaces the package of an existing SCORM course).
-- Called by the import route before it stores the files, so the files can go under the course id.
CREATE OR REPLACE FUNCTION learning.scorm_register(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_course UUID := nullif(p_data->>'course_id', '')::uuid;
  v_title TEXT := left(btrim(coalesce(p_data->>'title', '')), 160);
  v_launch TEXT := btrim(coalesce(p_data->>'launch_path', ''));
  v_version TEXT := left(coalesce(nullif(btrim(p_data->>'version'), ''), '1.2'), 40);
BEGIN
  PERFORM learning.require_manager(p_tenant);
  IF length(v_title) = 0 THEN
    v_title := 'SCORM course';
  END IF;
  IF length(v_launch) = 0 OR length(v_launch) > 500 OR v_launch ~ '\.\.' OR v_launch ~ '^/' THEN
    RAISE EXCEPTION 'The package doesn’t say which page to open first';
  END IF;
  IF v_course IS NULL THEN
    INSERT INTO learning.courses (tenant_id, title, summary, status, is_required, pass_mark, default_due_days, created_by)
      VALUES (p_tenant, v_title, nullif(left(btrim(coalesce(p_data->>'summary', '')), 2000), ''), 'published',
        coalesce((p_data->>'is_required')::boolean, false), NULL, 14, auth.uid())
      RETURNING id INTO v_course;
  ELSE
    PERFORM learning.course_of(p_tenant, v_course);
  END IF;
  INSERT INTO learning.scorm_packages (course_id, tenant_id, launch_path, version, files, bytes, uploaded_by)
    VALUES (v_course, p_tenant, v_launch, v_version, coalesce((p_data->>'files')::int, 0), coalesce((p_data->>'bytes')::bigint, 0), auth.uid())
    ON CONFLICT (course_id) DO UPDATE SET launch_path = excluded.launch_path, version = excluded.version,
      files = excluded.files, bytes = excluded.bytes, uploaded_by = excluded.uploaded_by, created_at = now();
  RETURN json_build_object('course_id', v_course, 'title', v_title);
END;
$$;

-- Everything the launch page needs. p_id is an assignment (taking the course) or, for owners and
-- admins, a course id (previewing it, nothing saved).
CREATE OR REPLACE FUNCTION learning.scorm_launch(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a learning.assignments;
  c learning.courses;
  pkg learning.scorm_packages;
  prog learning.scorm_progress;
  person hr.employees;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Course not found';
  END IF;
  IF EXISTS (SELECT 1 FROM learning.assignments WHERE id = p_id AND tenant_id = p_tenant) THEN
    a := learning.assignment_of(p_tenant, p_id, false);
    SELECT * INTO c FROM learning.courses WHERE id = a.course_id;
  ELSE
    SELECT * INTO c FROM learning.courses WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Course not found';
    END IF;
    PERFORM learning.require_manager(p_tenant);
  END IF;
  SELECT * INTO pkg FROM learning.scorm_packages WHERE course_id = c.id;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  IF a.id IS NOT NULL THEN
    SELECT * INTO prog FROM learning.scorm_progress WHERE assignment_id = a.id;
    SELECT * INTO person FROM hr.employees WHERE id = a.employee_id;
  END IF;
  RETURN json_build_object(
    'course', json_build_object('id', c.id, 'title', c.title, 'summary', c.summary, 'pass_mark', c.pass_mark),
    'launch_url', '/api/scorm/' || p_tenant || '/' || c.id || '/' || pkg.launch_path,
    'version', pkg.version,
    'preview', a.id IS NULL,
    'assignment', CASE WHEN a.id IS NOT NULL THEN json_build_object('id', a.id, 'status', a.status, 'state', learning.state_of(a),
      'is_mine', person.user_id = auth.uid(), 'person', btrim(person.first_name || ' ' || person.last_name),
      'certificate_id', (SELECT id FROM learning.certificates WHERE assignment_id = a.id)) END,
    'progress', CASE WHEN prog.assignment_id IS NOT NULL THEN json_build_object('lesson_status', prog.lesson_status,
      'score_raw', prog.score_raw, 'score_min', prog.score_min, 'score_max', prog.score_max, 'lesson_location', prog.lesson_location,
      'suspend_data', prog.suspend_data, 'total_seconds', prog.total_seconds, 'sessions', prog.sessions) END,
    'student', CASE WHEN person.id IS NOT NULL THEN json_build_object('id', person.id, 'name', btrim(person.last_name || ', ' || person.first_name)) END
  );
END;
$$;

-- Saves what the course reported (LMSCommit / LMSFinish). Passed or completed finishes the training,
-- which issues the certificate and moves any learning path on. If the course has a pass mark and
-- reports a score, the score must reach it.
CREATE OR REPLACE FUNCTION learning.scorm_save(p_tenant UUID, p_assignment UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  a learning.assignments := learning.assignment_of(p_tenant, p_assignment, true);
  c learning.courses;
  v_status TEXT := lower(btrim(coalesce(p_data->>'lesson_status', '')));
  v_raw NUMERIC := nullif(p_data->>'score_raw', '')::numeric;
  v_min NUMERIC := nullif(p_data->>'score_min', '')::numeric;
  v_max NUMERIC := nullif(p_data->>'score_max', '')::numeric;
  v_seconds INT := greatest(0, least(coalesce(nullif(p_data->>'session_seconds', '')::int, 0), 86400));
  v_finish BOOLEAN := coalesce((p_data->>'finish')::boolean, false);
  v_pct INT;
  v_done BOOLEAN := false;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM learning.scorm_packages WHERE course_id = a.course_id) THEN
    RAISE EXCEPTION 'This isn’t a SCORM course';
  END IF;
  IF v_status NOT IN ('passed', 'completed', 'failed', 'incomplete', 'browsed', 'not attempted') THEN
    v_status := NULL;
  END IF;
  IF v_raw IS NOT NULL AND (v_raw < -10000 OR v_raw > 10000) THEN v_raw := NULL; END IF;
  IF v_min IS NOT NULL AND (v_min < -10000 OR v_min > 10000) THEN v_min := NULL; END IF;
  IF v_max IS NOT NULL AND (v_max < -10000 OR v_max > 10000) THEN v_max := NULL; END IF;
  IF length(p_data->>'suspend_data') > 64000 THEN
    RAISE EXCEPTION 'The course tried to save more than SCORM 1.2 allows';
  END IF;

  INSERT INTO learning.scorm_progress AS p (assignment_id, tenant_id, lesson_status, score_raw, score_min, score_max,
      lesson_location, suspend_data, total_seconds, sessions)
    VALUES (a.id, p_tenant, coalesce(v_status, 'incomplete'), v_raw, v_min, v_max, left(p_data->>'lesson_location', 255),
      p_data->>'suspend_data', CASE WHEN v_finish THEN v_seconds ELSE 0 END, CASE WHEN v_finish THEN 1 ELSE 0 END)
    ON CONFLICT (assignment_id) DO UPDATE SET
      -- Once passed or completed, a later "incomplete" from a replay doesn't undo it
      lesson_status = CASE WHEN p.lesson_status IN ('passed', 'completed') AND coalesce(v_status, '') NOT IN ('passed', 'completed', 'failed')
        THEN p.lesson_status ELSE coalesce(v_status, p.lesson_status) END,
      score_raw = coalesce(v_raw, p.score_raw), score_min = coalesce(v_min, p.score_min), score_max = coalesce(v_max, p.score_max),
      lesson_location = coalesce(left(p_data->>'lesson_location', 255), p.lesson_location),
      suspend_data = coalesce(p_data->>'suspend_data', p.suspend_data),
      total_seconds = p.total_seconds + CASE WHEN v_finish THEN v_seconds ELSE 0 END,
      sessions = p.sessions + CASE WHEN v_finish THEN 1 ELSE 0 END,
      updated_at = now();

  UPDATE learning.assignments SET started_at = coalesce(started_at, now()) WHERE id = a.id AND status = 'assigned';

  SELECT * INTO c FROM learning.courses WHERE id = a.course_id;
  SELECT CASE WHEN p.score_raw IS NULL THEN NULL
      WHEN coalesce(p.score_max, 100) > coalesce(p.score_min, 0)
        THEN round(100 * (p.score_raw - coalesce(p.score_min, 0)) / (coalesce(p.score_max, 100) - coalesce(p.score_min, 0)))::int
      ELSE round(p.score_raw)::int END,
    p.lesson_status IN ('passed', 'completed')
    INTO v_pct, v_done
    FROM learning.scorm_progress p WHERE p.assignment_id = a.id;
  v_pct := CASE WHEN v_pct IS NULL THEN NULL ELSE greatest(0, least(100, v_pct)) END;

  IF v_done AND c.pass_mark IS NOT NULL AND v_pct IS NOT NULL AND v_pct < c.pass_mark THEN
    v_done := false;
  END IF;
  IF v_done AND a.status = 'assigned' THEN
    v_done := learning.try_complete(a.id, 'online', v_pct);
  ELSE
    v_done := a.status = 'completed';
  END IF;
  RETURN json_build_object('completed', v_done, 'score', v_pct,
    'certificate_id', (SELECT id FROM learning.certificates WHERE assignment_id = a.id));
END;
$$;

REVOKE ALL ON FUNCTION learning.scorm_register(UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION learning.scorm_launch(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION learning.scorm_save(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION learning.scorm_register(UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION learning.scorm_launch(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION learning.scorm_save(UUID, UUID, JSONB) TO authenticated;

-- 2. Kept meeting recordings --------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS scheduler.meeting_recordings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  meeting_id UUID NOT NULL REFERENCES scheduler.meetings(id) ON DELETE CASCADE,
  path TEXT NOT NULL UNIQUE CHECK (length(path) <= 300 AND path !~ '\.\.'),
  mime_type TEXT NOT NULL DEFAULT 'video/webm' CHECK (length(mime_type) <= 80),
  bytes BIGINT NOT NULL DEFAULT 0 CHECK (bytes >= 0),
  seconds INT NOT NULL DEFAULT 0 CHECK (seconds >= 0),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS meeting_recordings_meeting ON scheduler.meeting_recordings (tenant_id, meeting_id, created_at DESC);
ALTER TABLE scheduler.meeting_recordings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON scheduler.meeting_recordings FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION scheduler.save_meeting_recording(p_tenant UUID, p_meeting UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_path TEXT := coalesce(p_data->>'path', '');
  v_id UUID;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer') THEN
    RAISE EXCEPTION 'Only people who can edit can keep recordings' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.meetings WHERE id = p_meeting AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Meeting not found';
  END IF;
  IF v_path NOT LIKE p_tenant::text || '/' || p_meeting::text || '/%' OR v_path ~ '\.\.' OR length(v_path) > 300 THEN
    RAISE EXCEPTION 'Upload the recording again';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'meeting-audio' AND name = v_path) THEN
    RAISE EXCEPTION 'That recording couldn’t be found. Upload it again.';
  END IF;
  INSERT INTO scheduler.meeting_recordings (tenant_id, meeting_id, path, mime_type, bytes, seconds, created_by)
    VALUES (p_tenant, p_meeting, v_path, left(coalesce(nullif(p_data->>'mime_type', ''), 'video/webm'), 80),
      greatest(0, coalesce((p_data->>'bytes')::bigint, 0)), greatest(0, coalesce((p_data->>'seconds')::int, 0)), auth.uid())
    ON CONFLICT (path) DO NOTHING
    RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION scheduler.list_meeting_recordings(p_tenant UUID, p_meeting UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Meeting not found';
  END IF;
  RETURN coalesce((SELECT json_agg(json_build_object('id', r.id, 'path', r.path, 'mime_type', r.mime_type, 'bytes', r.bytes,
      'seconds', r.seconds, 'created_at', r.created_at,
      'by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = r.created_by))
      ORDER BY r.created_at DESC)
    FROM scheduler.meeting_recordings r WHERE r.tenant_id = p_tenant AND r.meeting_id = p_meeting), '[]'::json);
END;
$$;

-- Removes the row; the page then removes the file (storage policies allow members who can edit)
CREATE OR REPLACE FUNCTION scheduler.delete_meeting_recording(p_tenant UUID, p_recording UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r scheduler.meeting_recordings;
BEGIN
  SELECT * INTO r FROM scheduler.meeting_recordings WHERE id = p_recording AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Recording not found';
  END IF;
  IF NOT (r.created_by = auth.uid() OR EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant
      AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'))) THEN
    RAISE EXCEPTION 'Only the person who recorded it or an admin can delete it' USING ERRCODE = '42501';
  END IF;
  DELETE FROM scheduler.meeting_recordings WHERE id = r.id;
  RETURN json_build_object('path', r.path);
END;
$$;

REVOKE ALL ON FUNCTION scheduler.save_meeting_recording(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.list_meeting_recordings(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scheduler.delete_meeting_recording(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION scheduler.save_meeting_recording(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.list_meeting_recordings(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.delete_meeting_recording(UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
