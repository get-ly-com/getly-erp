-- 8360 Audit plan (Audit Management gap).
--
-- A yearly, risk-ranked list of the areas the business means to audit. Each area gets a score from plain rules so the
-- owner can see why it is high or low, and a suggested quarter. An area can be tied to an audit on the Audits screen
-- once fieldwork starts.
--
--   score     impact (1-5) x likelihood (1-5)                                      up to 25
--             + 5 never audited, or last audit 3+ years ago; + 3 last audit 2-3 years ago
--             + 3 a big change this year (new system, new team, new process)
--             + 2 per open issue from earlier audits (counted up to 3)             up to 6
--   priority  high 20+, medium 12-19, low under 12
--   quarter   suggested: high Q1, medium Q2-Q3 (by score), low Q4; the owner can set their own
--
-- Shared helper grc.am8360_access is used by 8361 and 8362 too. Members read; owners, admins, managers and accountants
-- change. Writes go through the functions only. Rules only, no AI.

create schema if not exists grc;

create or replace function grc.am8360_access(p_tenant uuid, p_edit boolean default false)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() limit 1;
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  if p_edit and v_role not in ('owner', 'admin', 'manager', 'accountant') then
    raise exception 'Only owners, admins, managers and accountants can change audit work' using errcode = '42501';
  end if;
  return v_role;
end $$;

create table if not exists grc.am8360_plan_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  plan_year int not null check (plan_year between 2000 and 2100),
  area text not null check (length(trim(area)) between 1 and 200),
  owner_name text not null default '',
  impact int not null default 3 check (impact between 1 and 5),
  likelihood int not null default 3 check (likelihood between 1 and 5),
  last_audited_on date,
  big_change boolean not null default false,
  open_issues int not null default 0 check (open_issues between 0 and 999),
  quarter int check (quarter between 1 and 4),
  status text not null default 'planned' check (status in ('planned', 'in_progress', 'done', 'dropped')),
  audit_id uuid,
  notes text not null default '',
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists am8360_plan_items_tenant_year on grc.am8360_plan_items (tenant_id, plan_year);

alter table grc.am8360_plan_items enable row level security;
drop policy if exists am8360_plan_items_read on grc.am8360_plan_items;
create policy am8360_plan_items_read on grc.am8360_plan_items for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = am8360_plan_items.tenant_id and m.user_id = auth.uid()));
revoke all on grc.am8360_plan_items from anon, public;
grant select on grc.am8360_plan_items to authenticated;

-- Score, priority, suggested quarter and the reasons, for one item. Pure rules.
create or replace function grc.am8360_score(p_impact int, p_likelihood int, p_last date, p_change boolean, p_issues int, p_year int)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare v_score int := p_impact * p_likelihood; v_why text[] := array[format('Impact %s x likelihood %s = %s', p_impact, p_likelihood, p_impact * p_likelihood)];
        v_age int; v_pri text; v_q int;
begin
  v_age := case when p_last is null then null else p_year - extract(year from p_last)::int end;
  if p_last is null or v_age >= 3 then
    v_score := v_score + 5;
    v_why := v_why || case when p_last is null then 'Never audited: +5' else format('Last audited %s years ago: +5', v_age) end;
  elsif v_age = 2 then
    v_score := v_score + 3; v_why := v_why || 'Last audited 2 years ago: +3'::text;
  end if;
  if p_change then v_score := v_score + 3; v_why := v_why || 'Big change this year: +3'::text; end if;
  if p_issues > 0 then
    v_score := v_score + 2 * least(p_issues, 3);
    v_why := v_why || format('%s open issue(s) from earlier audits: +%s', p_issues, 2 * least(p_issues, 3));
  end if;
  v_pri := case when v_score >= 20 then 'high' when v_score >= 12 then 'medium' else 'low' end;
  v_q := case when v_score >= 20 then 1 when v_score >= 16 then 2 when v_score >= 12 then 3 else 4 end;
  return jsonb_build_object('score', v_score, 'priority', v_pri, 'suggested_quarter', v_q, 'why', to_jsonb(v_why));
end $$;

create or replace function grc.am_plan(p_tenant uuid, p_year int default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_year int := coalesce(p_year, extract(year from current_date)::int); v_role text; v_items jsonb;
begin
  v_role := grc.am8360_access(p_tenant);
  select coalesce(jsonb_agg(x.j order by (x.j->>'score')::int desc, x.j->>'area'), '[]'::jsonb) into v_items
    from (select jsonb_build_object('id', i.id, 'area', i.area, 'owner_name', i.owner_name, 'impact', i.impact,
                   'likelihood', i.likelihood, 'last_audited_on', i.last_audited_on, 'big_change', i.big_change,
                   'open_issues', i.open_issues, 'quarter', i.quarter, 'status', i.status, 'audit_id', i.audit_id,
                   'notes', i.notes)
                 || grc.am8360_score(i.impact, i.likelihood, i.last_audited_on, i.big_change, i.open_issues, i.plan_year) j
            from grc.am8360_plan_items i where i.tenant_id = p_tenant and i.plan_year = v_year) x;
  return jsonb_build_object('year', v_year, 'can_edit', v_role in ('owner', 'admin', 'manager', 'accountant'), 'items', v_items,
    'years', coalesce((select jsonb_agg(distinct i.plan_year) from grc.am8360_plan_items i where i.tenant_id = p_tenant), '[]'::jsonb));
end $$;

create or replace function grc.am_plan_save(p_tenant uuid, p_id uuid, p_year int, p_area text, p_owner_name text, p_impact int,
  p_likelihood int, p_last_audited_on date, p_big_change boolean, p_open_issues int, p_quarter int, p_status text,
  p_audit_id uuid default null, p_notes text default '')
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform grc.am8360_access(p_tenant, true);
  if coalesce(trim(p_area), '') = '' then raise exception 'Give the area a name'; end if;
  if p_id is null then
    insert into grc.am8360_plan_items (tenant_id, plan_year, area, owner_name, impact, likelihood, last_audited_on, big_change,
                                       open_issues, quarter, status, audit_id, notes)
    values (p_tenant, p_year, trim(p_area), coalesce(trim(p_owner_name), ''), p_impact, p_likelihood, p_last_audited_on,
            coalesce(p_big_change, false), coalesce(p_open_issues, 0), p_quarter, coalesce(p_status, 'planned'), p_audit_id,
            coalesce(p_notes, ''))
    returning id into v_id;
  else
    update grc.am8360_plan_items set plan_year = p_year, area = trim(p_area), owner_name = coalesce(trim(p_owner_name), ''),
           impact = p_impact, likelihood = p_likelihood, last_audited_on = p_last_audited_on, big_change = coalesce(p_big_change, false),
           open_issues = coalesce(p_open_issues, 0), quarter = p_quarter, status = coalesce(p_status, 'planned'),
           audit_id = p_audit_id, notes = coalesce(p_notes, ''), updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function grc.am_plan_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.am8360_access(p_tenant, true);
  delete from grc.am8360_plan_items where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
end $$;

revoke all on function grc.am8360_access(uuid, boolean) from public, anon;
revoke all on function grc.am8360_score(int, int, date, boolean, int, int) from public, anon;
revoke all on function grc.am_plan(uuid, int) from public, anon;
revoke all on function grc.am_plan_save(uuid, uuid, int, text, text, int, int, date, boolean, int, int, text, uuid, text) from public, anon;
revoke all on function grc.am_plan_delete(uuid, uuid) from public, anon;
grant usage on schema grc to authenticated;
grant execute on function grc.am8360_access(uuid, boolean) to authenticated;
grant execute on function grc.am8360_score(int, int, date, boolean, int, int) to authenticated;
grant execute on function grc.am_plan(uuid, int) to authenticated;
grant execute on function grc.am_plan_save(uuid, uuid, int, text, text, int, int, date, boolean, int, int, text, uuid, text) to authenticated;
grant execute on function grc.am_plan_delete(uuid, uuid) to authenticated;
