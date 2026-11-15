-- 204: Registry agents (202, 203) run every morning with the existing 06:15 job. They only propose; a person
-- approves. Runs as the company owner, for every non-demo company where the agent isn't switched off or paused.
DO $x$ DECLARE src TEXT; out TEXT;
BEGIN
  src := pg_get_functiondef('planning.run_agents_scheduled()'::regprocedure);
  IF src ~ 'agent_registry' THEN RETURN; END IF;
  out := replace(src, E'  PERFORM set_config(''request.jwt.claims'', '''', true);\n  RETURN n;',
E'  -- Registry agents: daily proposals for every company, run as its owner.
  FOR s IN
    SELECT t.tenant_id, r.key AS agent, (SELECT m.user_id FROM public.tenant_members m WHERE m.tenant_id = t.tenant_id AND m.role = ''owner''
      ORDER BY m.user_id LIMIT 1) AS run_as
    FROM (SELECT DISTINCT tenant_id FROM public.tenant_members) t CROSS JOIN planning.agent_registry r
    WHERE NOT coalesce(demo.is_demo_tenant(t.tenant_id), false)
      AND (planning.agent_setting(t.tenant_id, r.key)).enabled
      AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals p WHERE p.tenant_id = t.tenant_id AND p.agent = r.key AND p.created_at::date = current_date)
  LOOP
    CONTINUE WHEN s.run_as IS NULL;
    BEGIN
      PERFORM set_config(''request.jwt.claims'', json_build_object(''sub'', s.run_as, ''role'', ''authenticated'',
        ''email'', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING ''Agent % for % failed: %'', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config(''request.jwt.claims'', '''', true);
  RETURN n;');
  IF out = src THEN RAISE EXCEPTION 'scheduler hook not placed'; END IF;
  EXECUTE out;
END $x$;
