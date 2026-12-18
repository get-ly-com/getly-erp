-- Run after 8750_task_forms.sql in ONE execute_sql call; ends with a rollback.
DO $t$
DECLARE
  T uuid := '36690c5e-9297-452e-af53-3d8031901a92'; P uuid := '5e50290f-ca92-4c06-a11b-1176c04e492e';
  u uuid; f jsonb; tok text; fid uuid; r jsonb; out text := ''; n0 int; n1 int; i int;
BEGIN
  FOR u IN SELECT user_id FROM public.tenant_members WHERE tenant_id = T LOOP
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role','authenticated','aal','aal2')::text, true);
    PERFORM set_config('request.jwt.claim.sub', u::text, true);
    BEGIN PERFORM projects.require_editor(T); EXIT; EXCEPTION WHEN others THEN u := NULL; END;
  END LOOP;
  IF u IS NULL THEN RAISE EXCEPTION 'no editor'; END IF;
  f := projects.save_form(T, P, NULL, json_build_object('name','Request','mode','public','assignee_id',u,'alert_people',json_build_array(u),'ask_priority',true,
    'fields', json_build_array(json_build_object('label','Budget','type','number','required',true), json_build_object('label','Kind','type','dropdown','options',json_build_array('A','B'))))::jsonb);
  tok := f->>'token'; fid := (f->>'id')::uuid;
  out := out || 'token len=' || length(tok) || ' fields=' || jsonb_array_length(f->'fields') || '; ';
  BEGIN PERFORM projects.save_form(T, P, NULL, '{"name":"x","fields":[{"label":"q","type":"file"}]}'); out := out||'BAD FIELD OK; '; EXCEPTION WHEN others THEN out := out||'bad field type rejected; '; END;
  -- the public door runs as anon with no user
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true); PERFORM set_config('request.jwt.claim.sub', '', true);
  out := out || 'get bad token=' || coalesce(public.project_form_get('nope')::text,'null') || '; ';
  out := out || 'get unknown token=' || coalesce(public.project_form_get(repeat('a',64))::text,'null') || '; ';
  out := out || 'get ok leaks tenant? ' || (public.project_form_get(tok)::text LIKE '%' || T::text || '%') || ' leaks project? ' || (public.project_form_get(tok)::text LIKE '%' || P::text || '%') || '; ';
  SELECT count(*) INTO n0 FROM projects.tasks WHERE project_id = P;
  r := public.project_form_submit(tok, '{"title":"Need a thing","f1":"500","f2":"A","priority":"high"}', 'Jo', NULL);
  out := out || 'submit ok=' || (r->>'success') || '; ';
  r := public.project_form_submit(tok, '{"title":"Missing budget"}', 'Jo', NULL);
  out := out || 'missing required: ' || coalesce(r->>'message','') || '; ';
  r := public.project_form_submit(tok, '{"title":"x","f1":"abc"}', NULL, NULL);
  out := out || 'bad number: ' || coalesce(r->>'message','') || '; ';
  r := public.project_form_submit(tok, '{"title":"x","f1":"1","f2":"Z"}', NULL, NULL);
  out := out || 'bad option: ' || coalesce(r->>'message','') || '; ';
  r := public.project_form_submit(tok, '{"title":"Bot post","f1":"1"}', NULL, 'http://spam');
  out := out || 'honeypot success=' || (r->>'success') || '; ';
  SELECT count(*) INTO n1 FROM projects.tasks WHERE project_id = P;
  out := out || 'tasks created=' || (n1 - n0) || ' (expect 1); ';
  FOR i IN 1..22 LOOP r := public.project_form_submit(tok, '{"title":"flood","f1":"1"}', NULL, NULL); END LOOP;
  out := out || 'after flood: ' || coalesce(r->>'message','accepted') || '; ';
  r := public.project_form_submit('bad', '{}', NULL, NULL);
  out := out || 'bad token submit: ' || (r->>'message') || '; ';
  -- delete the form: link must reveal nothing
  PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role','authenticated','aal','aal2')::text, true);
  PERFORM set_config('request.jwt.claim.sub', u::text, true);
  out := out || 'log rows=' || jsonb_array_length(projects.form_log(T, fid)) || '; ';
  PERFORM projects.delete_form(T, fid);
  PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true); PERFORM set_config('request.jwt.claim.sub', '', true);
  out := out || 'deleted form get=' || coalesce(public.project_form_get(tok)::text,'null') || ' submit=' || (public.project_form_submit(tok,'{"title":"x"}',NULL,NULL)->>'message') || '; ';
  RAISE EXCEPTION 'TEST RESULT (rolled back): %', out;
END $t$;
