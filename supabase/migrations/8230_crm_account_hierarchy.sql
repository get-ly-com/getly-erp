-- 8230 Account hierarchy (CRM gap register #25).
--
-- A company can sit under a parent company (head office -> regional offices -> branches). One new nullable column,
-- crm.companies.parent_company_id, plus two RPCs:
--   crm.g8230_set_parent    set or clear a company's parent; refuses loops (A under B under A) and other companies' rows.
--   crm.g8230_account_tree  the whole family a company belongs to, from its top parent down, with each account's own
--                           and rolled-up figures: open pipeline, won in the last 12 months, people, open activities.
-- Also the shared member check crm.g8230_member used by 8231 and 8232: the caller must be in public.tenant_members
-- for the tenant; writes need a role other than viewer. Rules only, no AI. Undo: supabase/rollback/8230_crm_account_hierarchy_down.sql

alter table crm.companies add column if not exists parent_company_id uuid references crm.companies(id) on delete set null;
do $$ begin
  alter table crm.companies add constraint companies_parent_not_self check (parent_company_id is null or parent_company_id <> id);
exception when duplicate_object then null; end $$;
create index if not exists idx_crm_companies_parent on crm.companies (tenant_id, parent_company_id) where parent_company_id is not null;

create or replace function crm.g8230_member(p_tenant uuid, p_write boolean default false)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  if auth.uid() is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() limit 1;
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  if p_write and v_role = 'viewer' then raise exception 'Your role can view CRM but not change it' using errcode = '42501'; end if;
  return v_role;
end $$;

create or replace function crm.g8230_set_parent(p_tenant uuid, p_company uuid, p_parent uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.g8230_member(p_tenant, true);
  if not exists (select 1 from crm.companies c where c.id = p_company and c.tenant_id = p_tenant) then
    raise exception 'Company not found';
  end if;
  if p_parent is not null then
    if p_parent = p_company then raise exception 'A company cannot be its own parent'; end if;
    if not exists (select 1 from crm.companies c where c.id = p_parent and c.tenant_id = p_tenant) then
      raise exception 'Parent company not found';
    end if;
    -- Loop check: walk up from the new parent; if we meet p_company the change would make a circle.
    if exists (
      with recursive up as (
        select c.id, c.parent_company_id, 1 depth from crm.companies c where c.id = p_parent and c.tenant_id = p_tenant
        union all
        select c.id, c.parent_company_id, up.depth + 1 from crm.companies c join up on c.id = up.parent_company_id
         where c.tenant_id = p_tenant and up.depth < 50)
      select 1 from up where up.id = p_company) then
      raise exception 'That would put the company under one of its own branches';
    end if;
  end if;
  update crm.companies set parent_company_id = p_parent, updated_at = now() where id = p_company and tenant_id = p_tenant;
  return jsonb_build_object('company', p_company, 'parent', p_parent);
end $$;

create or replace function crm.g8230_account_tree(p_tenant uuid, p_company uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_top uuid; v_out jsonb;
begin
  perform crm.g8230_member(p_tenant, false);
  if not exists (select 1 from crm.companies c where c.id = p_company and c.tenant_id = p_tenant) then
    raise exception 'Company not found';
  end if;
  -- Find the top of the family.
  with recursive up as (
    select c.id, c.parent_company_id, 1 depth from crm.companies c where c.id = p_company and c.tenant_id = p_tenant
    union all
    select c.id, c.parent_company_id, up.depth + 1 from crm.companies c join up on c.id = up.parent_company_id
     where c.tenant_id = p_tenant and up.depth < 50)
  select up.id into v_top from up order by up.depth desc limit 1;

  with recursive down as (
    select c.id, c.name, c.parent_company_id, 0 lvl, array[c.id] path
      from crm.companies c where c.id = v_top and c.tenant_id = p_tenant
    union all
    select c.id, c.name, c.parent_company_id, down.lvl + 1, down.path || c.id
      from crm.companies c join down on c.parent_company_id = down.id
     where c.tenant_id = p_tenant and down.lvl < 20 and not c.id = any (down.path)),
  own as (
    select d.id,
      coalesce((select sum(x.value) from crm.deals x join crm.stages s on s.id = x.stage_id
                 where x.tenant_id = p_tenant and x.company_id = d.id and s.kind = 'open'), 0) open_value,
      (select count(*) from crm.deals x join crm.stages s on s.id = x.stage_id
        where x.tenant_id = p_tenant and x.company_id = d.id and s.kind = 'open') open_deals,
      coalesce((select sum(x.value) from crm.deals x join crm.stages s on s.id = x.stage_id
                 where x.tenant_id = p_tenant and x.company_id = d.id and s.kind = 'won'
                   and coalesce(x.closed_at, x.stage_changed_at) > now() - interval '365 days'), 0) won_12m,
      (select count(*) from crm.contacts k where k.tenant_id = p_tenant and k.company_id = d.id) people,
      (select count(*) from crm.activities a where a.tenant_id = p_tenant and a.company_id = d.id and a.done_at is null) open_tasks
    from down d),
  rolled as (
    select d.id,
      sum(o.open_value) r_open, sum(o.won_12m) r_won, sum(o.people) r_people, sum(o.open_deals) r_deals
    from down d join down sub on d.id = any (sub.path) join own o on o.id = sub.id
    group by d.id)
  select jsonb_build_object('top', v_top, 'focus', p_company, 'accounts', coalesce(jsonb_agg(jsonb_build_object(
      'id', d.id, 'name', d.name, 'parent', d.parent_company_id, 'level', d.lvl,
      'open_value', o.open_value, 'open_deals', o.open_deals, 'won_12m', o.won_12m, 'people', o.people, 'open_tasks', o.open_tasks,
      'family_open_value', r.r_open, 'family_won_12m', r.r_won, 'family_people', r.r_people, 'family_open_deals', r.r_deals)
      order by d.path), '[]'::jsonb))
  into v_out
  from down d join own o on o.id = d.id join rolled r on r.id = d.id;
  return v_out;
end $$;

revoke all on function crm.g8230_member(uuid, boolean) from public, anon;
revoke all on function crm.g8230_set_parent(uuid, uuid, uuid), crm.g8230_account_tree(uuid, uuid) from public, anon;
grant execute on function crm.g8230_member(uuid, boolean) to authenticated;
grant execute on function crm.g8230_set_parent(uuid, uuid, uuid), crm.g8230_account_tree(uuid, uuid) to authenticated;
