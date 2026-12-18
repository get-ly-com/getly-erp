-- Run after 8770_project_folders.sql in ONE execute_sql call; ends with a rollback.
DO $t$
DECLARE
  T uuid := '36690c5e-9297-452e-af53-3d8031901a92'; P uuid := '5e50290f-ca92-4c06-a11b-1176c04e492e';
  u uuid; f1 uuid; f2 uuid; f3 uuid; out text := ''; r jsonb;
BEGIN
  FOR u IN SELECT user_id FROM public.tenant_members WHERE tenant_id = T LOOP
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role','authenticated','aal','aal2')::text, true);
    PERFORM set_config('request.jwt.claim.sub', u::text, true);
    BEGIN PERFORM projects.require_editor(T); EXIT; EXCEPTION WHEN others THEN u := NULL; END;
  END LOOP;
  IF u IS NULL THEN RAISE EXCEPTION 'no editor'; END IF;
  f1 := (projects.save_folder(T, NULL, '{"name":"Clients"}')->>'id')::uuid;
  f2 := (projects.save_folder(T, NULL, json_build_object('name','Acme','parent_id',f1)::jsonb)->>'id')::uuid;
  BEGIN PERFORM projects.save_folder(T, NULL, json_build_object('name','Too deep','parent_id',f2)::jsonb); out := out||'THREE LEVELS OK; '; EXCEPTION WHEN others THEN out := out||'third level rejected; '; END;
  BEGIN PERFORM projects.save_folder(T, f1, json_build_object('parent_id',f2)::jsonb); out := out||'CYCLE OK; '; EXCEPTION WHEN others THEN out := out||'cycle rejected; '; END;
  BEGIN PERFORM projects.save_folder(T, NULL, '{"name":""}'); out := out||'EMPTY OK; '; EXCEPTION WHEN others THEN out := out||'empty name rejected; '; END;
  PERFORM projects.move_project_to_folder(T, P, f2);
  r := projects.folders_list(T);
  out := out || 'folders=' || jsonb_array_length(r) || ' parent count=' || (SELECT x->>'project_count' FROM jsonb_array_elements(r) x WHERE (x->>'id')::uuid = f1) || ' child count=' || (SELECT x->>'project_count' FROM jsonb_array_elements(r) x WHERE (x->>'id')::uuid = f2) || '; ';
  BEGIN PERFORM projects.move_project_to_folder(T, P, gen_random_uuid()); out := out||'GHOST FOLDER OK; '; EXCEPTION WHEN others THEN out := out||'ghost folder rejected; '; END;
  PERFORM projects.delete_folder(T, f2);
  out := out || 'after delete project folder=' || coalesce((SELECT folder_id::text FROM projects.projects WHERE id=P),'none') || '; ';
  BEGIN PERFORM projects.folders_list(gen_random_uuid()); out := out||'OTHER TENANT OK; '; EXCEPTION WHEN others THEN out := out||'other tenant rejected; '; END;
  RAISE EXCEPTION 'TEST RESULT (rolled back): %', out;
END $t$;
