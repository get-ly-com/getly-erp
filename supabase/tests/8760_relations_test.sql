-- Run after 8760_task_relations.sql in ONE execute_sql call; ends with a rollback.
DO $t$
DECLARE
  T uuid := '36690c5e-9297-452e-af53-3d8031901a92'; P uuid := '5e50290f-ca92-4c06-a11b-1176c04e492e';
  u uuid; a uuid; b uuid; c uuid; o uuid; out text := ''; r jsonb; stg uuid;
BEGIN
  FOR u IN SELECT user_id FROM public.tenant_members WHERE tenant_id = T LOOP
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role','authenticated','aal','aal2')::text, true);
    PERFORM set_config('request.jwt.claim.sub', u::text, true);
    BEGIN PERFORM projects.require_editor(T); EXIT; EXCEPTION WHEN others THEN u := NULL; END;
  END LOOP;
  IF u IS NULL THEN RAISE EXCEPTION 'no editor'; END IF;
  a := (projects.save_task(T, NULL, json_build_object('project_id',P,'title','Keep me')::jsonb)->>'id')::uuid;
  b := (projects.save_task(T, NULL, json_build_object('project_id',P,'title','Duplicate')::jsonb)->>'id')::uuid;
  c := (projects.save_task(T, NULL, json_build_object('project_id',P,'title','Related one')::jsonb)->>'id')::uuid;
  PERFORM projects.add_comment(T, b, 'comment on dup', NULL);
  PERFORM projects.add_task_relation(T, b, a, 'duplicate');
  PERFORM projects.add_task_relation(T, b, c, 'related');
  BEGIN PERFORM projects.add_task_relation(T, a, b, 'related'); out := out||'REVERSE PAIR OK; '; EXCEPTION WHEN others THEN out := out||'reverse pair rejected; '; END;
  BEGIN PERFORM projects.add_task_relation(T, a, a, 'related'); out := out||'SELF OK; '; EXCEPTION WHEN others THEN out := out||'self link rejected; '; END;
  BEGIN PERFORM projects.add_task_relation(T, a, c, 'bogus'); out := out||'BAD KIND OK; '; EXCEPTION WHEN others THEN out := out||'bad kind rejected; '; END;
  BEGIN PERFORM projects.add_task_relation(gen_random_uuid(), a, c, 'related'); out := out||'OTHER TENANT OK; '; EXCEPTION WHEN others THEN out := out||'other tenant rejected; '; END;
  out := out || 'relations of dup=' || jsonb_array_length(projects.task_relations_of(T, b)) || '; ';
  r := projects.merge_tasks(T, a, b);
  out := out || 'merge comments=' || (r->>'comments') || '; ';
  out := out || 'dup gone=' || (NOT EXISTS (SELECT 1 FROM projects.tasks WHERE id=b)) || '; ';
  out := out || 'survivor comments=' || (SELECT count(*) FROM projects.task_comments WHERE task_id=a) || '; ';
  out := out || 'survivor relations=' || jsonb_array_length(projects.task_relations_of(T, a)) || '; ';
  BEGIN PERFORM projects.merge_tasks(T, a, a); out := out||'SELF MERGE OK; '; EXCEPTION WHEN others THEN out := out||'self merge rejected; '; END;
  SELECT t.id INTO o FROM projects.tasks t WHERE t.tenant_id = T AND t.project_id <> P LIMIT 1;
  IF o IS NOT NULL THEN
    BEGIN PERFORM projects.merge_tasks(T, a, o); out := out||'CROSS PROJECT OK; '; EXCEPTION WHEN others THEN out := out||'cross-project merge rejected: ' || SQLERRM || '; '; END;
  ELSE out := out || '(no task in another project to test cross-project); '; END IF;
  RAISE EXCEPTION 'TEST RESULT (rolled back): %', out;
END $t$;
