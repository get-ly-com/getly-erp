-- Undo 1648: restore the exact pre-1648 planning.agents_overview (pg_get_functiondef, md5 62248d90602baaac91378b6e8d4dae07),
-- re-grant the direct selects that existed, drop the scrub helper.

CREATE OR REPLACE FUNCTION planning.agents_overview(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result JSON;
BEGIN
  PERFORM planning.role_in(p_tenant);
  SELECT json_build_object(
    'role', planning.role_in(p_tenant),
    'base', accounting.base_currency(p_tenant),
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', (SELECT json_agg(json_build_object('agent', a, 'enabled', (planning.agent_setting(p_tenant, a)).enabled,
        'auto_run', (planning.agent_setting(p_tenant, a)).auto_run, 'spend_limit', (planning.agent_setting(p_tenant, a)).spend_limit,
        'last_run', (SELECT max(at) FROM planning.agent_audit WHERE tenant_id = p_tenant AND agent = a AND action IN ('proposed', 'ran'))))
      FROM unnest(planning.agent_keys(true)) a),
    'proposals', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT p.*, u.email AS decided_by_email, c.email AS created_by_email
      FROM planning.agent_proposals p LEFT JOIN auth.users u ON u.id = p.decided_by LEFT JOIN auth.users c ON c.id = p.created_by
      WHERE p.tenant_id = p_tenant AND (p.status = 'pending' OR p.created_at > now() - interval '90 days')
      ORDER BY p.created_at DESC LIMIT 60) x), '[]'::json),
    'audit', coalesce((SELECT json_agg(x ORDER BY x.at DESC) FROM (
      SELECT a.id, a.proposal_id, a.agent, a.at, a.actor_email, a.action, a.detail FROM planning.agent_audit a
      WHERE a.tenant_id = p_tenant ORDER BY a.at DESC LIMIT 100) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$function$
;

revoke all on function planning.agents_overview(uuid) from public, anon;
grant execute on function planning.agents_overview(uuid) to authenticated;

grant select on planning.agent_proposals to authenticated;
grant select on planning.agent_audit to authenticated;

drop function if exists planning.proposal_money_scrub(jsonb, boolean, text);

delete from supabase_migrations.schema_migrations where name = '1648_proposal_money_hidden';

notify pgrst, 'reload schema';
