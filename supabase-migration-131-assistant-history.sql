-- 131: saved Assistant conversations, private to the person who asked them

CREATE TABLE IF NOT EXISTS core.assistant_threads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  user_id uuid NOT NULL DEFAULT auth.uid(),
  title text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS assistant_threads_owner_idx ON core.assistant_threads (tenant_id, user_id, updated_at DESC);

CREATE TABLE IF NOT EXISTS core.assistant_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  thread_id uuid NOT NULL REFERENCES core.assistant_threads(id) ON DELETE CASCADE,
  question text NOT NULL,
  answer text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS assistant_messages_thread_idx ON core.assistant_messages (thread_id, created_at);

ALTER TABLE core.assistant_threads ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.assistant_messages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS assistant_threads_own ON core.assistant_threads;
CREATE POLICY assistant_threads_own ON core.assistant_threads FOR ALL TO authenticated
  USING (user_id = auth.uid()
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = assistant_threads.tenant_id AND m.user_id = auth.uid()))
  WITH CHECK (user_id = auth.uid()
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = assistant_threads.tenant_id AND m.user_id = auth.uid()));

DROP POLICY IF EXISTS assistant_messages_own ON core.assistant_messages;
CREATE POLICY assistant_messages_own ON core.assistant_messages FOR ALL TO authenticated
  USING (EXISTS (SELECT 1 FROM core.assistant_threads t WHERE t.id = assistant_messages.thread_id AND t.user_id = auth.uid()))
  WITH CHECK (EXISTS (SELECT 1 FROM core.assistant_threads t WHERE t.id = assistant_messages.thread_id AND t.user_id = auth.uid()));

REVOKE ALL ON core.assistant_threads, core.assistant_messages FROM PUBLIC, anon;

-- Helper: the caller must belong to the company
CREATE OR REPLACE FUNCTION core.assistant_require_member(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are not a member of this company' USING ERRCODE = '42501';
  END IF;
END $$;

-- Save one question and answer. Starts a conversation when p_thread is null.
CREATE OR REPLACE FUNCTION core.assistant_save_turn(p_tenant uuid, p_question text, p_answer text, p_thread uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_thread uuid := p_thread; v_title text;
BEGIN
  PERFORM core.assistant_require_member(p_tenant);
  IF coalesce(trim(p_question), '') = '' OR p_answer IS NULL THEN
    RAISE EXCEPTION 'A question and an answer are needed';
  END IF;
  IF v_thread IS NULL THEN
    v_title := left(regexp_replace(trim(p_question), '\s+', ' ', 'g'), 80);
    INSERT INTO core.assistant_threads (tenant_id, user_id, title)
    VALUES (p_tenant, auth.uid(), v_title) RETURNING id INTO v_thread;
  ELSE
    UPDATE core.assistant_threads SET updated_at = now()
     WHERE id = v_thread AND tenant_id = p_tenant AND user_id = auth.uid();
    IF NOT FOUND THEN RAISE EXCEPTION 'That conversation was not found'; END IF;
  END IF;
  INSERT INTO core.assistant_messages (thread_id, question, answer)
  VALUES (v_thread, left(p_question, 4000), left(p_answer, 40000));
  RETURN v_thread;
END $$;

-- My 30 most recent conversations
CREATE OR REPLACE FUNCTION core.assistant_list_threads(p_tenant uuid)
RETURNS TABLE (id uuid, title text, created_at timestamptz, updated_at timestamptz, turns int)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.assistant_require_member(p_tenant);
  RETURN QUERY
    SELECT t.id, t.title, t.created_at, t.updated_at,
           (SELECT count(*)::int FROM core.assistant_messages m WHERE m.thread_id = t.id)
      FROM core.assistant_threads t
     WHERE t.tenant_id = p_tenant AND t.user_id = auth.uid()
     ORDER BY t.updated_at DESC
     LIMIT 30;
END $$;

-- One conversation with its turns, oldest first
CREATE OR REPLACE FUNCTION core.assistant_get_thread(p_tenant uuid, p_thread uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v jsonb;
BEGIN
  PERFORM core.assistant_require_member(p_tenant);
  SELECT jsonb_build_object('id', t.id, 'title', t.title, 'updated_at', t.updated_at,
           'turns', coalesce((SELECT jsonb_agg(jsonb_build_object('question', m.question, 'answer', m.answer, 'created_at', m.created_at) ORDER BY m.created_at, m.id)
                                FROM core.assistant_messages m WHERE m.thread_id = t.id), '[]'::jsonb))
    INTO v
    FROM core.assistant_threads t
   WHERE t.id = p_thread AND t.tenant_id = p_tenant AND t.user_id = auth.uid();
  IF v IS NULL THEN RAISE EXCEPTION 'That conversation was not found'; END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION core.assistant_rename_thread(p_tenant uuid, p_thread uuid, p_title text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.assistant_require_member(p_tenant);
  IF coalesce(trim(p_title), '') = '' THEN RAISE EXCEPTION 'Give the conversation a name'; END IF;
  UPDATE core.assistant_threads SET title = left(trim(p_title), 120)
   WHERE id = p_thread AND tenant_id = p_tenant AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'That conversation was not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION core.assistant_delete_thread(p_tenant uuid, p_thread uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.assistant_require_member(p_tenant);
  DELETE FROM core.assistant_threads WHERE id = p_thread AND tenant_id = p_tenant AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'That conversation was not found'; END IF;
END $$;

REVOKE ALL ON FUNCTION core.assistant_require_member(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.assistant_save_turn(uuid, text, text, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.assistant_list_threads(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.assistant_get_thread(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.assistant_rename_thread(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.assistant_delete_thread(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.assistant_save_turn(uuid, text, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.assistant_list_threads(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.assistant_get_thread(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.assistant_rename_thread(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.assistant_delete_thread(uuid, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
