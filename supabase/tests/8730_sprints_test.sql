
DO $t$
DECLARE
  T uuid := '36690c5e-9297-452e-af53-3d8031901a92'; P uuid := '5e50290f-ca92-4c06-a11b-1176c04e492e';
  u uuid; tk uuid; sa jsonb; sb jsonb; r jsonb; ok boolean; out text := ''; sa_id uuid; sb_id uuid;
BEGIN
  FOR u IN SELECT user_id FROM public.tenant_members WHERE tenant_id = T LOOP
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role','authenticated','aal','aal2')::text, true);
    PERFORM set_config('request.jwt.claim.sub', u::text, true);
    BEGIN PERFORM projects.require_editor(T); EXIT; EXCEPTION WHEN others THEN u := NULL; END;
  END LOOP;
  IF u IS NULL THEN RAISE EXCEPTION 'no editor'; END IF;
  SELECT t.id INTO tk FROM projects.tasks t JOIN projects.stages s ON s.id=t.stage_id WHERE t.project_id=P AND NOT s.is_done AND t.parent_id IS NULL LIMIT 1;
  r := projects.save_task(T, tk, '{"points": 5}'::jsonb);
  out := out || 'points=' || (r->>'points') || '; ';
  BEGIN PERFORM projects.save_task(T, tk, '{"points": -1}'); out := out||'NEG ACCEPTED; '; EXCEPTION WHEN others THEN out := out||'neg rejected; '; END;
  BEGIN PERFORM projects.save_task(T, tk, '{"points": "abc"}'); out := out||'TEXT ACCEPTED; '; EXCEPTION WHEN others THEN out := out||'text rejected; '; END;
  sa := projects.save_sprint(T, P, NULL, json_build_object('name','Sprint A','start_date',current_date,'end_date',current_date+13)::jsonb);
  sb := projects.save_sprint(T, P, NULL, json_build_object('name','Sprint B','start_date',current_date+14,'end_date',current_date+27)::jsonb);
  sa_id := (sa->>'id')::uuid; sb_id := (sb->>'id')::uuid;
  BEGIN PERFORM projects.save_sprint(T, P, NULL, '{"name":"x","start_date":"2026-05-02","end_date":"2026-05-01"}'); out := out||'BAD DATES ACCEPTED; '; EXCEPTION WHEN others THEN out := out||'bad dates rejected; '; END;
  BEGIN PERFORM projects.assign_sprint(T, ARRAY[gen_random_uuid()], sa_id); out := out||'GHOST ACCEPTED; '; EXCEPTION WHEN others THEN out := out||'ghost task rejected; '; END;
  BEGIN PERFORM projects.assign_sprint(gen_random_uuid(), ARRAY[tk], sa_id); out := out||'OTHER TENANT OK?; '; EXCEPTION WHEN others THEN out := out||'other tenant rejected; '; END;
  PERFORM projects.assign_sprint(T, ARRAY[tk], sa_id);
  PERFORM projects.start_sprint(T, sa_id);
  BEGIN PERFORM projects.start_sprint(T, sb_id); out := out||'TWO ACTIVE; '; EXCEPTION WHEN others THEN out := out||'second active rejected; '; END;
  r := projects.sprint_board(T, P);
  out := out || 'board sprints=' || jsonb_array_length(r->'sprints') || ' tasks=' || jsonb_array_length(r->'tasks') || '; ';
  r := projects.sprint_burndown(T, sa_id);
  out := out || 'burn days=' || jsonb_array_length(r->'days') || ' scope=' || (r->>'scope') || '; ';
  r := projects.complete_sprint(T, sa_id, sb_id);
  out := out || 'moved=' || (r->>'moved') || ' toB=' || (SELECT count(*) FROM projects.tasks WHERE sprint_id=sb_id) || '; ';
  BEGIN PERFORM projects.complete_sprint(T, sa_id, NULL); out := out||'RECOMPLETE; '; EXCEPTION WHEN others THEN out := out||'recomplete rejected; '; END;
  r := projects.sprint_insights(T, P);
  out := out || 'insight: ' || (r->>'reason') || ' vel=' || jsonb_array_length(r->'velocity') || '; ';
  BEGIN PERFORM projects.delete_sprint(T, sa_id); out := out||'DELETED DONE; '; EXCEPTION WHEN others THEN out := out||'delete completed rejected; '; END;
  RAISE EXCEPTION 'TEST RESULT (rolled back): %', out;
END $t$;
