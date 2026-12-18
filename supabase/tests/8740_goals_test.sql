-- Run directly after 8740_goals.sql in ONE execute_sql call; ends with a rollback.
DO $t$
DECLARE
  T uuid := '36690c5e-9297-452e-af53-3d8031901a92'; P uuid := '5e50290f-ca92-4c06-a11b-1176c04e492e';
  u uuid; g jsonb; g2 jsonb; out text := ''; gid uuid; kid uuid; erp jsonb;
BEGIN
  FOR u IN SELECT user_id FROM public.tenant_members WHERE tenant_id = T LOOP
    PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role','authenticated','aal','aal2')::text, true);
    PERFORM set_config('request.jwt.claim.sub', u::text, true);
    BEGIN PERFORM projects.require_editor(T); EXIT; EXCEPTION WHEN others THEN u := NULL; END;
  END LOOP;
  IF u IS NULL THEN RAISE EXCEPTION 'no editor'; END IF;
  g := projects.save_goal(T, NULL, json_build_object('name','Grow sales','owner_id',u,'due_date',current_date+30,'target_value',50)::jsonb);
  gid := (g->>'id')::uuid; out := out || 'created status=' || (g->>'status') || ' progress=' || (g->>'progress') || '; ';
  BEGIN PERFORM projects.save_goal(T, NULL, '{"name":""}'); out := out||'EMPTY NAME OK; '; EXCEPTION WHEN others THEN out := out||'empty name rejected; '; END;
  BEGIN PERFORM projects.save_goal(T, NULL, '{"name":"x","target_type":"bogus"}'); out := out||'BAD TYPE OK; '; EXCEPTION WHEN others THEN out := out||'bad type rejected; '; END;
  BEGIN PERFORM projects.save_goal(T, NULL, '{"name":"x","target_type":"tasks_done"}'); out := out||'TASKS NO PROJECT OK; '; EXCEPTION WHEN others THEN out := out||'tasks_done needs project; '; END;
  BEGIN PERFORM projects.save_goal(T, NULL, json_build_object('name','x','owner_id',gen_random_uuid())::jsonb); out := out||'STRANGER OWNER OK; '; EXCEPTION WHEN others THEN out := out||'stranger owner rejected; '; END;
  g := projects.check_in_goal(T, gid, NULL, 25, 'Halfway there');
  out := out || 'checkin progress=' || (g->>'progress') || '; ';
  g := projects.save_goal_key(T, gid, NULL, '{"name":"Cash in","kind":"erp","erp_source":"paid_this_quarter","target_value":1000000}');
  g := projects.save_goal_key(T, gid, NULL, '{"name":"Customers","kind":"erp","erp_source":"new_customers_quarter","target_value":10}');
  g := projects.save_goal_key(T, gid, NULL, '{"name":"Pipeline","kind":"erp","erp_source":"open_deals_value","target_value":100000}');
  g := projects.save_goal_key(T, gid, NULL, '{"name":"Hours","kind":"erp","erp_source":"hours_logged_quarter","target_value":500}');
  g := projects.save_goal_key(T, gid, NULL, json_build_object('name','Project done','kind','project','ref_id',P)::jsonb);
  g := projects.save_goal_key(T, gid, NULL, '{"name":"Manual","kind":"manual","target_value":10}');
  out := out || 'keys=' || jsonb_array_length(g->'keys') || ' rolled progress=' || (g->>'progress') || ' status=' || (g->>'status') || '; ';
  BEGIN PERFORM projects.save_goal_key(T, gid, NULL, '{"name":"bad","kind":"erp","erp_source":"drop_table"}'); out := out||'BAD SOURCE OK; '; EXCEPTION WHEN others THEN out := out||'bad erp source rejected; '; END;
  BEGIN PERFORM projects.save_goal_key(T, gid, NULL, json_build_object('name','x','kind','task','ref_id',gen_random_uuid())::jsonb); out := out||'GHOST TASK OK; '; EXCEPTION WHEN others THEN out := out||'ghost task rejected; '; END;
  kid := (SELECT (x->>'id')::uuid FROM jsonb_array_elements(g->'keys') x WHERE x->>'kind'='manual');
  g := projects.check_in_goal(T, gid, kid, 10, 'done');
  BEGIN PERFORM projects.check_in_goal(T, gid, (SELECT (x->>'id')::uuid FROM jsonb_array_elements(g->'keys') x WHERE x->>'kind'='erp' LIMIT 1), 5, NULL); out := out||'ERP HAND EDIT OK; '; EXCEPTION WHEN others THEN out := out||'erp key not hand-editable; '; END;
  out := out || 'history=' || jsonb_array_length(projects.goal_history(T, gid)) || '; ';
  erp := projects.goals_widget(T, NULL);
  out := out || 'widget total=' || (erp->>'total') || '; ';
  BEGIN PERFORM projects.goals_list(gen_random_uuid()); out := out||'OTHER TENANT OK; '; EXCEPTION WHEN others THEN out := out||'other tenant rejected; '; END;
  RAISE EXCEPTION 'TEST RESULT (rolled back): %', out;
END $t$;
