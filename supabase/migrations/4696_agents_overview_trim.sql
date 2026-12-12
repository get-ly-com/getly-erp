-- 4696: planning.agents_overview sent about 225 KB for a company with 60 recent proposals.
-- Half of that was the line items of proposals already decided, which no screen shows:
-- /dashboard/brain/agents only lists their title, result and dates (the drawer loads its own
-- evidence), and /dashboard/brain/autopilot only counts them. Now:
--   * decided proposals (anything not pending) carry item_count instead of items, and no summary;
--   * every proposal drops columns no screen reads: tenant_id, dedupe_key, created_by, decided_by, learned.
-- Pending proposals keep items, summary, skipped and reject_reason: the approval card needs them.
-- Settings, audit and the no-money-access scrub are unchanged.

CREATE OR REPLACE FUNCTION planning.agents_overview(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result json; r text; fin boolean; j jsonb;
  strict_agents constant text[] := array['close', 'collections', 'chase', 'cashwatch', 'credit', 'billcheck', 'payready',
    'prepay', 'margin', 'purchasing', 'cfo', 'markdown', 'quotes', 'renewals', 'projburn', 'subsrisk', 'einvfail', 'shopship'];
begin
  r := planning.role_in(p_tenant);
  select json_build_object(
    'role', planning.role_in(p_tenant),
    'base', accounting.base_currency(p_tenant),
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', (select json_agg(json_build_object('agent', a, 'enabled', (planning.agent_setting(p_tenant, a)).enabled,
        'auto_run', (planning.agent_setting(p_tenant, a)).auto_run, 'spend_limit', (planning.agent_setting(p_tenant, a)).spend_limit,
        'last_run', (select max(at) from planning.agent_audit where tenant_id = p_tenant and agent = a and action in ('proposed', 'ran'))))
      from unnest(planning.agent_keys(true)) a),
    'proposals', coalesce((select json_agg(x.doc order by x.created_at desc) from (
      select p.created_at,
        (to_jsonb(p) - 'tenant_id' - 'dedupe_key' - 'created_by' - 'decided_by' - 'learned'
          - (case when p.status = 'pending' then '{}'::text[] else array['items', 'summary'] end)
          || jsonb_build_object('item_count', coalesce(jsonb_array_length(case when jsonb_typeof(p.items) = 'array' then p.items end), 0),
                                'decided_by_email', u.email, 'created_by_email', c.email)) as doc
      from planning.agent_proposals p left join auth.users u on u.id = p.decided_by left join auth.users c on c.id = p.created_by
      where p.tenant_id = p_tenant and (p.status = 'pending' or p.created_at > now() - interval '90 days')
      order by p.created_at desc limit 60) x), '[]'::json),
    'audit', coalesce((select json_agg(x order by x.at desc) from (
      select a.id, a.proposal_id, a.agent, a.at, a.actor_email, a.action, a.detail from planning.agent_audit a
      where a.tenant_id = p_tenant order by a.at desc limit 100) x), '[]'::json)
  ) into result;

  fin := r in ('owner', 'admin', 'accountant') and access.gate(p_tenant, 'accounting.view') <> 'deny';
  if fin then return result; end if;

  -- No money access: same shape, money removed. Settings (spend_limit) stay as before so saving settings is unchanged.
  j := result::jsonb;
  j := jsonb_set(j, '{proposals}', coalesce((select jsonb_agg(planning.proposal_money_scrub(e, coalesce(e->>'agent', '') = any(strict_agents)) order by n)
         from jsonb_array_elements(j->'proposals') with ordinality t(e, n)), '[]'));
  j := jsonb_set(j, '{audit}', coalesce((select jsonb_agg(planning.proposal_money_scrub(e, coalesce(e->>'agent', '') = any(strict_agents)) order by n)
         from jsonb_array_elements(j->'audit') with ordinality t(e, n)), '[]'));
  j := j || jsonb_build_object('can_see_money', false);
  return j::json;
end;
$function$;
