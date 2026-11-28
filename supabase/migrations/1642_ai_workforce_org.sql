-- 1642: AI Digital Workforce Organization Structure
-- Core AI executive roles, departments, reporting hierarchy, authorized tools, capability profiles
-- 8 executives: CEO Assistant (orchestrator), COO, CFO, CMO, CTO, HR Director, Procurement Manager, Ops Manager
-- Each role: identity, job description, department, reporting, authorized tools, permission levels
-- No AI role can approve its own work. All decisions logged.
-- Additive: creates new schema + 4 tables. Rollback: drop schema.

create schema if not exists ai_workforce;
alter schema ai_workforce owner to postgres;

-- AI Departments (org structure)
create table ai_workforce.ai_departments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  name text not null,
  description text,
  parent_department_id uuid references ai_workforce.ai_departments(id),
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(tenant_id, name)
);

-- AI Executive Roles (8 core roles + extensible)
create table ai_workforce.ai_roles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  role_name text not null,
  department_id uuid not null references ai_workforce.ai_departments(id),
  job_description text,
  reporting_to_role_id uuid references ai_workforce.ai_roles(id),
  authorized_tools text[] default '{}',
  permission_level text check (permission_level in ('observer', 'preparer', 'executor', 'approver')),
  can_prepare boolean default true,
  can_execute boolean default true,
  can_approve_others boolean default false,
  can_approve_self boolean default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(tenant_id, role_name),
  constraint no_self_approval check (can_approve_self = false)
);

-- AI Role Instances (actual AI agents in this company)
create table ai_workforce.ai_executives (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  role_id uuid not null references ai_workforce.ai_roles(id) on delete cascade,
  ai_name text not null,
  ai_identity text,
  current_status text default 'active' check (current_status in ('active', 'training', 'suspended', 'retired')),
  capability_level text default 'intermediate' check (capability_level in ('beginner', 'intermediate', 'expert', 'pro', 'ultra_pro')),
  performance_score numeric default 0,
  proposals_made int default 0,
  proposals_approved int default 0,
  proposals_edited int default 0,
  proposals_rejected int default 0,
  auto_executed int default 0,
  decisions_logged int default 0,
  last_activity timestamptz,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(tenant_id, ai_name)
);

-- Reporting Lines (org chart)
create table ai_workforce.ai_reporting_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  executive_id uuid not null references ai_workforce.ai_executives(id) on delete cascade,
  reports_to_executive_id uuid references ai_workforce.ai_executives(id) on delete set null,
  created_at timestamptz default now(),
  unique(tenant_id, executive_id)
);

-- Permissions and Access Control
revoke all on schema ai_workforce from public, anon;
grant usage on schema ai_workforce to authenticated;

revoke all on table ai_workforce.ai_departments from public, anon;
revoke all on table ai_workforce.ai_roles from public, anon;
revoke all on table ai_workforce.ai_executives from public, anon;
revoke all on table ai_workforce.ai_reporting_lines from public, anon;

grant select on ai_workforce.ai_departments to authenticated;
grant select on ai_workforce.ai_roles to authenticated;
grant select on ai_workforce.ai_executives to authenticated;
grant select on ai_workforce.ai_reporting_lines to authenticated;

-- Function: Get org chart for a company (read-only)
create or replace function ai_workforce.get_org_chart(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  org_data jsonb;
begin
  perform core.require_member(p_tenant);

  select jsonb_agg(
    jsonb_build_object(
      'role_id', e.id,
      'role_name', r.role_name,
      'ai_name', e.ai_name,
      'department', d.name,
      'reports_to', (select r2.role_name from ai_workforce.ai_roles r2 where r2.id = r.reporting_to_role_id),
      'capability_level', e.capability_level,
      'status', e.current_status,
      'performance_score', e.performance_score,
      'authorized_tools', r.authorized_tools,
      'proposals_made', e.proposals_made,
      'proposals_approved', e.proposals_approved,
      'decisions_logged', e.decisions_logged
    ) order by d.name, r.role_name
  )
  into org_data
  from ai_workforce.ai_executives e
  join ai_workforce.ai_roles r on r.id = e.role_id
  join ai_workforce.ai_departments d on d.id = r.department_id
  where e.tenant_id = p_tenant and e.current_status = 'active';

  return coalesce(org_data, '[]'::jsonb);
end;
$function$;

revoke all on function ai_workforce.get_org_chart(uuid) from public, anon;
grant execute on function ai_workforce.get_org_chart(uuid) to authenticated;

-- Function: Get role details with authorization
create or replace function ai_workforce.get_role_profile(p_tenant uuid, p_role_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  role_data jsonb;
begin
  perform core.require_member(p_tenant);

  select jsonb_build_object(
    'ai_name', e.ai_name,
    'role_name', r.role_name,
    'job_description', r.job_description,
    'department', d.name,
    'capability_level', e.capability_level,
    'authorized_tools', r.authorized_tools,
    'permission_level', r.permission_level,
    'can_prepare', r.can_prepare,
    'can_execute', r.can_execute,
    'can_approve_others', r.can_approve_others,
    'performance', jsonb_build_object(
      'proposals_made', e.proposals_made,
      'proposals_approved', e.proposals_approved,
      'proposals_edited', e.proposals_edited,
      'proposals_rejected', e.proposals_rejected,
      'auto_executed', e.auto_executed,
      'decisions_logged', e.decisions_logged,
      'score', e.performance_score
    ),
    'status', e.current_status
  )
  into role_data
  from ai_workforce.ai_executives e
  join ai_workforce.ai_roles r on r.id = e.role_id
  join ai_workforce.ai_departments d on d.id = r.department_id
  where e.tenant_id = p_tenant and e.id = p_role_id;

  return role_data;
end;
$function$;

revoke all on function ai_workforce.get_role_profile(uuid, uuid) from public, anon;
grant execute on function ai_workforce.get_role_profile(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
