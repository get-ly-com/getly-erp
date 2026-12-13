-- 4502: Never hide a module a company has already used.
--   * core.used_modules(tenant) lists the modules where the company has its own records. Settings rows,
--     access logs and output written by background agents (Brain, planning.agent_audit) don't count as use.
--   * A one-time catch-up switches those modules on for every company whose tailored menu would hide them,
--     unless an owner or admin has already chosen the company's modules (their choice wins).
--     It saves through core.set_modules, so each change is audited and nothing is switched off.
-- Undo: supabase/rollback/4502_keep_used_modules_down.sql (drops the function; switch modules off on
--   Setup > Modules if needed: the catch-up only ever switched modules on).

create or replace function core.used_modules(p_tenant uuid)
returns text[] language plpgsql stable security definer set search_path to '' as $$
declare v_mod text; v_tb text; v_found boolean; v_out text[] := '{}';
begin
  for v_mod in select id from core.module_manifest where id <> 'brain' order by id loop
    for v_tb in
      select t from core.module_manifest mm, unnest(mm.tables) t
      where mm.id = v_mod
        and t !~ '(settings|_access_log|agent_audit|\.state)$'
        and exists (select 1 from information_schema.columns c
                    where c.table_schema = split_part(t, '.', 1) and c.table_name = split_part(t, '.', 2)
                      and c.column_name = 'tenant_id')
    loop
      execute format('select exists (select 1 from %s where tenant_id = $1)', v_tb) into v_found using p_tenant;
      if v_found then v_out := v_out || v_mod; exit; end if;
    end loop;
  end loop;
  return v_out;
end;
$$;

revoke all on function core.used_modules(uuid) from public, anon, authenticated;

-- One-time catch-up. Acts as each company's owner (or an admin) so set_modules' manager check and audit run.
do $$
declare t record; v_user uuid; v_state jsonb; v_extra text[];
begin
  for t in select x.id from public.tenants x
           where (exists (select 1 from accounting.tenant_modules where tenant_id = x.id)
                  or exists (select 1 from core.tenant_industry where tenant_id = x.id))
             -- an owner or admin already chose this company's modules on Setup > Modules: their choice wins
             and not exists (select 1 from accounting.tenant_modules where tenant_id = x.id and source = 'admin') loop
    select user_id into v_user from public.tenant_members
    where tenant_id = t.id and role in ('owner', 'admin') order by (role = 'owner') desc limit 1;
    if v_user is null then continue; end if;
    perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
    v_state := core.my_modules(t.id);
    if v_state->>'mode' <> 'tailored' then continue; end if;
    select coalesce(array_agg(u), '{}') into v_extra
    from unnest(core.used_modules(t.id)) u
    where u in (select jsonb_array_elements_text(v_state->'hidden'));
    if cardinality(v_extra) > 0 then
      perform core.set_modules(t.id, array(select jsonb_array_elements_text(v_state->'modules')) || v_extra);
    end if;
  end loop;
  perform set_config('request.jwt.claims', '', true);
end $$;
