-- 1139: pre-deploy role tests for Team chat privacy.
-- A direct message between two people must stay theirs: someone else in the same company gets nothing
-- from search, mentions, file access or joining, even when the message @mentions them. The member must
-- still find it (so the test can't pass by everything returning nothing). The row rules that keep
-- chat rows members-only must also still exist.
-- Runs inside sysadmin.role_tests_body, which always rolls back, so the test DM is never kept.

CREATE OR REPLACE FUNCTION sysadmin.role_tests_chat_privacy(t_a uuid, owner_a uuid, viewer uuid, INOUT passed integer, INOUT failed text)
 RETURNS record
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  mate uuid;
  ch uuid;
  ok boolean;
  tbl text;
BEGIN
  -- Row rules: each chat table keeps RLS on and a members-only read rule
  FOREACH tbl IN ARRAY ARRAY['channels', 'members', 'messages', 'reactions'] LOOP
    IF EXISTS (SELECT 1 FROM pg_class WHERE oid = ('discuss.' || tbl)::regclass AND relrowsecurity)
       AND EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'discuss' AND tablename = tbl AND permissive = 'PERMISSIVE' AND cmd IN ('SELECT', 'ALL'))
       AND NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'discuss' AND tablename = tbl AND permissive = 'PERMISSIVE'
                       AND cmd IN ('SELECT', 'ALL') AND qual !~ 'is_member_of') THEN
      passed := passed + 1;
    ELSE
      failed := failed || E'\n- chat table discuss.' || tbl || ' is no longer members-only to read';
    END IF;
  END LOOP;

  -- A second person in the company to share the DM with (the viewer is the outsider)
  SELECT id INTO mate FROM auth.users
   WHERE id NOT IN (SELECT user_id FROM public.tenant_members WHERE tenant_id = t_a)
     AND id <> viewer AND id <> owner_a LIMIT 1;
  IF mate IS NULL THEN
    failed := failed || E'\n- chat privacy test could not find a spare user to share a DM with';
    RETURN;
  END IF;
  INSERT INTO public.tenant_members (tenant_id, user_id, role) VALUES (t_a, mate, 'viewer');
  INSERT INTO discuss.channels (tenant_id, kind, is_private, dm_key, created_by)
    VALUES (t_a, 'dm', true, (SELECT string_agg(x::text, ',' ORDER BY x::text) FROM unnest(ARRAY[owner_a, mate]) x), owner_a)
    RETURNING id INTO ch;
  INSERT INTO discuss.members (channel_id, tenant_id, user_id) VALUES (ch, t_a, owner_a), (ch, t_a, mate);
  INSERT INTO discuss.messages (tenant_id, channel_id, user_id, kind, body, mentions, attachments)
    VALUES (t_a, ch, owner_a, 'text', 'roletestzebra private note', ARRAY[mate, viewer],
            jsonb_build_array(jsonb_build_object('path', t_a::text || '/' || ch::text || '/note.pdf')));

  -- The member finds it
  PERFORM set_config('request.jwt.claims', json_build_object('sub', mate, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN
    ok := jsonb_array_length(discuss.search(t_a, 'roletestzebra', NULL)) = 1
      AND jsonb_array_length(discuss.my_mentions(t_a)) >= 1
      AND discuss.can_read_file(t_a::text || '/' || ch::text || '/note.pdf');
    IF ok THEN passed := passed + 1; ELSE failed := failed || E'\n- a DM member could not find their own message (search, mentions or file)'; END IF;
  EXCEPTION WHEN others THEN failed := failed || E'\n- a DM member could not read their DM: ' || sqlerrm; END;

  -- Someone else in the company gets nothing, even though the message @mentions them
  PERFORM set_config('request.jwt.claims', json_build_object('sub', viewer, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN
    IF jsonb_array_length(discuss.search(t_a, 'roletestzebra', NULL)) = 0 THEN passed := passed + 1;
    ELSE failed := failed || E'\n- message search showed someone else''s direct message'; END IF;
    IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(discuss.my_mentions(t_a)) e WHERE (e->>'channel_id')::uuid = ch) THEN passed := passed + 1;
    ELSE failed := failed || E'\n- Mentions showed a direct message the person is not in'; END IF;
    IF NOT discuss.can_read_file(t_a::text || '/' || ch::text || '/note.pdf') THEN passed := passed + 1;
    ELSE failed := failed || E'\n- a file in someone else''s direct message could be opened'; END IF;
  EXCEPTION WHEN others THEN failed := failed || E'\n- chat privacy outsider checks errored: ' || sqlerrm; END;
  BEGIN
    PERFORM discuss.join_channel(t_a, ch);
    failed := failed || E'\n- someone joined a direct message they were not in';
  EXCEPTION WHEN others THEN passed := passed + 1; END;
END;
$function$;

REVOKE ALL ON FUNCTION sysadmin.role_tests_chat_privacy(uuid, uuid, uuid, integer, text) FROM PUBLIC, anon, authenticated;

-- Call it from the suite, just before the result is reported
DO $splice$
DECLARE
  d text := pg_get_functiondef('sysadmin.role_tests_body()'::regprocedure);
  marker text := E'  IF failed <> \'\' THEN\n    RAISE EXCEPTION \'ROLE TESTS FAILED';
BEGIN
  IF position('role_tests_chat_privacy' IN d) > 0 THEN RETURN; END IF;
  IF position(marker IN d) = 0 THEN RAISE EXCEPTION '1139: could not find where to add the chat privacy tests'; END IF;
  d := replace(d, marker,
    E'  SELECT x.passed, x.failed INTO passed, failed FROM sysadmin.role_tests_chat_privacy(t_a, owner_a, viewer, passed, failed) x;\n\n' || marker);
  EXECUTE d;
END
$splice$;
