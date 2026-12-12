-- 4907: "My work" inbox. One read for the signed-in person across all modules:
--   - their open to-dos (crm.activities owned by them), with the agent and screen link
--     the workforce agents write into the body ("Open: <link>", "From the <agent> agent.")
--   - agent proposals waiting for a decision (managers only; decide_agent checks again)
--   - what agents finished on their own in the last 7 days (auto runs and 4906 approvals)
--   - the owner's "finish on its own" limits (4906), owners only
-- Plus planning.my_work_done to tick off one of your own to-dos.

CREATE OR REPLACE FUNCTION planning.my_work(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  me uuid := auth.uid();
  v_role text;
  v_manager boolean := false;
  v_todos jsonb; v_props jsonb; v_done jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT m.role INTO v_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = me;
  BEGIN
    PERFORM accounting.require_manager(p_tenant);
    v_manager := true;
  EXCEPTION WHEN OTHERS THEN v_manager := false;
  END;

  SELECT coalesce(jsonb_agg(t ORDER BY t->>'sort'), '[]'::jsonb) INTO v_todos FROM (
    SELECT jsonb_build_object(
      'id', a.id, 'subject', a.subject, 'due_on', a.due_on,
      'overdue', a.due_on < current_date, 'today', a.due_on = current_date,
      'why', nullif(btrim(split_part(coalesce(a.body, ''), chr(10), 1)), ''),
      'link', substring(coalesce(a.body, '') FROM 'Open: (/[^[:space:]]+)'),
      'agent', substring(coalesce(a.body, '') FROM 'From the ([a-z_ -]+) agent\.$'),
      'module', r.module,
      'sort', coalesce(a.due_on::text, '9999') || a.created_at::text) AS t
    FROM crm.activities a
    LEFT JOIN planning.agent_registry r ON r.key = substring(coalesce(a.body, '') FROM 'From the ([a-z_]+) agent\.$')
    WHERE a.tenant_id = p_tenant AND a.kind = 'task' AND a.done_at IS NULL AND a.owner_id = me
    ORDER BY a.due_on NULLS LAST, a.created_at
    LIMIT 150
  ) s;

  IF v_manager THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id, 'agent', p.agent, 'name', coalesce(r.name, initcap(replace(p.agent, '_', ' '))),
        'module', r.module, 'title', p.title, 'items', jsonb_array_length(coalesce(p.items, '[]'::jsonb)),
        'created_at', p.created_at) ORDER BY p.created_at DESC), '[]'::jsonb) INTO v_props
    FROM (SELECT * FROM planning.agent_proposals WHERE tenant_id = p_tenant AND status = 'pending'
          ORDER BY created_at DESC LIMIT 50) p
    LEFT JOIN planning.agent_registry r ON r.key = p.agent;
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'agent', p.agent, 'name', coalesce(r.name, initcap(replace(p.agent, '_', ' '))),
      'title', p.title, 'at', p.executed_at, 'auto', coalesce(p.auto, false),
      'message', p.result->>'message', 'did', coalesce(p.result->'did', '[]'::jsonb),
      'undone', p.result ? 'undone_at') ORDER BY p.executed_at DESC), '[]'::jsonb) INTO v_done
  FROM (SELECT * FROM planning.agent_proposals
        WHERE tenant_id = p_tenant AND status = 'done' AND executed_at > now() - interval '7 days'
          AND (coalesce(auto, false) OR coalesce((result->>'done_by_agent')::int, 0) > 0)
        ORDER BY executed_at DESC LIMIT 20) p
  LEFT JOIN planning.agent_registry r ON r.key = p.agent;

  RETURN jsonb_build_object(
    'role', v_role, 'manager', v_manager, 'owner', v_role = 'owner',
    'todos', v_todos,
    'counts', jsonb_build_object(
      'open', jsonb_array_length(v_todos),
      'overdue', (SELECT count(*) FROM jsonb_array_elements(v_todos) x WHERE (x->>'overdue')::boolean),
      'today', (SELECT count(*) FROM jsonb_array_elements(v_todos) x WHERE (x->>'today')::boolean),
      'proposals', coalesce(jsonb_array_length(v_props), 0)),
    'proposals', coalesce(v_props, '[]'::jsonb),
    'done_for_you', v_done,
    'limits', CASE WHEN v_role = 'owner' THEN planning.act_limits_list(p_tenant) END);
END $$;

CREATE OR REPLACE FUNCTION planning.my_work_done(p_tenant uuid, p_activity uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE n int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE crm.activities SET done_at = now(), updated_at = now()
   WHERE id = p_activity AND tenant_id = p_tenant AND kind = 'task' AND owner_id = auth.uid() AND done_at IS NULL;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'This to-do isn''t on your list any more'; END IF;
  RETURN jsonb_build_object('done', true);
END $$;

REVOKE ALL ON FUNCTION planning.my_work(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.my_work_done(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.my_work(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.my_work_done(uuid, uuid) TO authenticated;
