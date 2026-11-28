-- 1606: "Who can do this?" for the Access Brain.
-- Owners and admins pick one permission and see every person in the company with the answer and the
-- reason (base role, custom role, exception, cover, break-glass, deny rule). Read-only: it only calls the
-- existing access.decide for each member, the same check access_explain already runs for one person.
-- Rebuilt from the Nov 26 "access graph" idea; the draft made a second schema under core with
-- cross-company tokens, made-up scores and a function that granted write access in bulk. None of that is kept.
-- Additive only: one new function. Undo: supabase/rollback/1606_access_who_can_down.sql

create or replace function public.access_who_can(p_tenant uuid, p_key text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_people jsonb;
begin
  -- Same gate as access_explain for other people: owners and admins of this company only.
  perform access.require_manager(p_tenant);
  if p_key is null or not exists (select 1 from access.permissions where key = p_key) then
    raise exception 'Unknown permission';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id', x.user_id,
           'email', x.email,
           'base_role', x.base_role,
           'allowed', coalesce((x.d->>'allowed')::boolean, false),
           'why', x.d->>'why',
           'sources', (select coalesce(jsonb_agg(distinct r->>'source'), '[]'::jsonb)
                         from jsonb_array_elements(coalesce(x.d->'rules', '[]'::jsonb)) r
                        where r->>'effect' = case when (x.d->>'allowed')::boolean then 'allow' else 'deny' end),
           'scopes', (select coalesce(jsonb_agg(distinct r->>'scope'), '[]'::jsonb)
                        from jsonb_array_elements(coalesce(x.d->'rules', '[]'::jsonb)) r
                       where r->>'effect' = 'allow' and (x.d->>'allowed')::boolean))
         order by coalesce((x.d->>'allowed')::boolean, false) desc, x.email), '[]'::jsonb)
    into v_people
    from (select m.user_id, u.email::text as email, m.role as base_role, access.decide(p_tenant, m.user_id, p_key) as d
            from public.tenant_members m
            left join auth.users u on u.id = m.user_id
           where m.tenant_id = p_tenant) x;

  return jsonb_build_object(
    'key', p_key,
    'label', (select label from access.permissions where key = p_key),
    'sensitive', (select sensitive from access.permissions where key = p_key),
    'allowed', (select count(*) from jsonb_array_elements(v_people) e where (e->>'allowed')::boolean),
    'total', jsonb_array_length(v_people),
    'people', v_people);
end;
$$;

revoke all on function public.access_who_can(uuid, text) from public, anon;
grant execute on function public.access_who_can(uuid, text) to authenticated;

notify pgrst, 'reload schema';
