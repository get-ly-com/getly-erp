-- 8232 Account-based marketing lists (CRM gap register #25).
--
-- A target list is a named set of companies you want to win or grow (e.g. "Top 20 hotels in Dubai"). For each
-- account on a list the screen shows how warm it is, from plain rules:
--   engaged   any activity logged in the last 30 days, or an open deal
--   warming   activity in the last 90 days
--   cold      nothing in 90 days
-- plus people known there, open pipeline and won value. Lists and their accounts are tenant-scoped with RLS through
-- public.tenant_members; changes go through the RPCs below. Depends on crm.g8230_member from 8230.
-- Undo: supabase/rollback/8232_crm_abm_lists_down.sql

create table if not exists crm.abm_lists (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  goal text check (goal is null or length(goal) <= 1000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create unique index if not exists uq_crm_abm_lists_name on crm.abm_lists (tenant_id, lower(name));

create table if not exists crm.abm_list_accounts (
  list_id uuid not null references crm.abm_lists(id) on delete cascade,
  company_id uuid not null references crm.companies(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  tier text not null default 'tier_2' check (tier in ('tier_1', 'tier_2', 'tier_3')),
  added_at timestamptz not null default now(),
  primary key (list_id, company_id)
);
create index if not exists idx_crm_abm_accounts_tenant on crm.abm_list_accounts (tenant_id, company_id);

alter table crm.abm_lists enable row level security;
alter table crm.abm_list_accounts enable row level security;
drop policy if exists abm_lists_read on crm.abm_lists;
create policy abm_lists_read on crm.abm_lists for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = abm_lists.tenant_id and m.user_id = auth.uid()));
drop policy if exists abm_accounts_read on crm.abm_list_accounts;
create policy abm_accounts_read on crm.abm_list_accounts for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = abm_list_accounts.tenant_id and m.user_id = auth.uid()));
revoke all on crm.abm_lists, crm.abm_list_accounts from anon;
grant select on crm.abm_lists, crm.abm_list_accounts to authenticated;

create or replace function crm.g8232_save_list(p_tenant uuid, p_id uuid, p_name text, p_goal text default null)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform crm.g8230_member(p_tenant, true);
  if coalesce(btrim(p_name), '') = '' then raise exception 'Give the list a name'; end if;
  if p_id is null then
    insert into crm.abm_lists (tenant_id, name, goal, created_by)
    values (p_tenant, left(btrim(p_name), 120), nullif(left(btrim(coalesce(p_goal, '')), 1000), ''), auth.uid())
    returning id into v_id;
  else
    update crm.abm_lists set name = left(btrim(p_name), 120), goal = nullif(left(btrim(coalesce(p_goal, '')), 1000), '')
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'List not found'; end if;
  end if;
  return v_id;
exception when unique_violation then raise exception 'You already have a list with that name';
end $$;

create or replace function crm.g8232_delete_list(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.g8230_member(p_tenant, true);
  delete from crm.abm_lists where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'List not found'; end if;
end $$;

create or replace function crm.g8232_set_account(p_tenant uuid, p_list uuid, p_company uuid, p_tier text default 'tier_2', p_remove boolean default false)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.g8230_member(p_tenant, true);
  if not exists (select 1 from crm.abm_lists l where l.id = p_list and l.tenant_id = p_tenant) then raise exception 'List not found'; end if;
  if p_remove then
    delete from crm.abm_list_accounts where list_id = p_list and company_id = p_company and tenant_id = p_tenant;
    return;
  end if;
  if not exists (select 1 from crm.companies c where c.id = p_company and c.tenant_id = p_tenant) then raise exception 'Company not found'; end if;
  if p_tier not in ('tier_1', 'tier_2', 'tier_3') then raise exception 'Unknown tier'; end if;
  insert into crm.abm_list_accounts (list_id, company_id, tenant_id, tier) values (p_list, p_company, p_tenant, p_tier)
  on conflict (list_id, company_id) do update set tier = excluded.tier;
end $$;

-- All lists with counts, or (p_list given) one list's accounts with warmth.
create or replace function crm.g8232_lists(p_tenant uuid, p_list uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform crm.g8230_member(p_tenant, false);
  with acc as (
    select la.list_id, la.company_id, la.tier, c.name,
      (select max(coalesce(a.done_at, a.created_at)) from crm.activities a where a.tenant_id = p_tenant and a.company_id = c.id) last_touch,
      (select count(*) from crm.contacts k where k.tenant_id = p_tenant and k.company_id = c.id) people,
      coalesce((select sum(x.value) from crm.deals x join crm.stages s on s.id = x.stage_id
        where x.tenant_id = p_tenant and x.company_id = c.id and s.kind = 'open'), 0) open_value,
      (select count(*) from crm.deals x join crm.stages s on s.id = x.stage_id
        where x.tenant_id = p_tenant and x.company_id = c.id and s.kind = 'open') open_deals,
      coalesce((select sum(x.value) from crm.deals x join crm.stages s on s.id = x.stage_id
        where x.tenant_id = p_tenant and x.company_id = c.id and s.kind = 'won'), 0) won_value
    from crm.abm_list_accounts la join crm.companies c on c.id = la.company_id
    where la.tenant_id = p_tenant),
  w as (
    select acc.*, case when acc.open_deals > 0 or acc.last_touch > now() - interval '30 days' then 'engaged'
                       when acc.last_touch > now() - interval '90 days' then 'warming' else 'cold' end warmth
      from acc)
  select jsonb_build_object(
    'lists', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'goal', l.goal,
        'accounts', (select count(*) from w where w.list_id = l.id),
        'engaged', (select count(*) from w where w.list_id = l.id and w.warmth = 'engaged'),
        'cold', (select count(*) from w where w.list_id = l.id and w.warmth = 'cold'),
        'open_value', (select coalesce(sum(w.open_value), 0) from w where w.list_id = l.id)) order by lower(l.name))
      from crm.abm_lists l where l.tenant_id = p_tenant), '[]'::jsonb),
    'accounts', case when p_list is null then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object(
        'company_id', w.company_id, 'name', w.name, 'tier', w.tier, 'warmth', w.warmth, 'last_touch', w.last_touch,
        'people', w.people, 'open_value', w.open_value, 'open_deals', w.open_deals, 'won_value', w.won_value)
        order by w.tier, w.name) from w where w.list_id = p_list), '[]'::jsonb) end)
  into v_out;
  return v_out;
end $$;

revoke all on function crm.g8232_save_list(uuid, uuid, text, text), crm.g8232_delete_list(uuid, uuid),
  crm.g8232_set_account(uuid, uuid, uuid, text, boolean), crm.g8232_lists(uuid, uuid) from public, anon;
grant execute on function crm.g8232_save_list(uuid, uuid, text, text), crm.g8232_delete_list(uuid, uuid),
  crm.g8232_set_account(uuid, uuid, uuid, text, boolean), crm.g8232_lists(uuid, uuid) to authenticated;
