-- 4695: brain.workforce_org ran past the 8 second limit for signed-in users (PostgREST error 57014),
-- so the Agent org section of /dashboard/brain/agents showed a 500. The 'reports' count called
-- agent_catalog() and agent_lead() again for every agent (N x N calls). Now each agent's lead is
-- worked out once, and the reports and open-task counts come from grouped totals. Same output.

CREATE OR REPLACE FUNCTION brain.workforce_org(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_role text := brain.role_in(p_tenant);
begin
  if v_role is null then raise exception 'Company not found'; end if;
  return json_build_object('role', v_role, 'can_edit', v_role in ('owner', 'admin'),
    'agents', coalesce((
      with cat as materialized (
        select c.agent, c.family, c.name, brain.agent_lead(p_tenant, c.agent) as lead
        from brain.agent_catalog() c
      ),
      rep as (select cat.lead, count(*) as n from cat where cat.lead is not null group by cat.lead),
      ot as (
        select t.agent, count(*) as n from brain.agent_tasks t
        where t.tenant_id = p_tenant and t.status in ('open', 'submitted', 'rejected') group by t.agent
      )
      select json_agg(json_build_object(
          'agent', cat.agent, 'family', cat.family, 'name', cat.name,
          'lead_agent', cat.lead,
          'is_default', r.agent is null,
          'reports', coalesce(rep.n, 0),
          'owner_user', case when m.user_id is null then null else pr.owner_user end,
          'owner_email', case when m.user_id is null then null else u.email end,
          'open_tasks', coalesce(ot.n, 0))
          order by cat.family desc, cat.name)
      from cat
      left join rep on rep.lead = cat.agent
      left join ot on ot.agent = cat.agent
      left join brain.agent_reporting r on r.tenant_id = p_tenant and r.agent = cat.agent
      left join brain.agent_profiles pr on pr.tenant_id = p_tenant and pr.agent = cat.agent
      left join public.tenant_members m on m.tenant_id = p_tenant and m.user_id = pr.owner_user
      left join auth.users u on u.id = m.user_id), '[]'::json));
end $function$;
