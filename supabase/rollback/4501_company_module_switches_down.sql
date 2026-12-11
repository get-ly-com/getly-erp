-- Puts core.my_modules back to its 4500 version and removes the switch function and audit trigger.
drop trigger if exists tenant_modules_audit on accounting.tenant_modules;
drop function if exists core.set_modules(uuid, text[]);

create or replace function core.my_modules(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_all text[]; v_mods text[]; v_mode text; v_source text; v_pack text; v_off text[];
begin
  perform accounting.require_member(p_tenant);
  select array_agg(id order by id) into v_all from core.module_manifest;

  if exists (select 1 from accounting.tenant_modules where tenant_id = p_tenant) then
    select coalesce(array_agg(distinct core.module_alias(module_key)), '{}') into v_off
    from accounting.tenant_modules where tenant_id = p_tenant and not enabled;
    select coalesce(array_agg(distinct m order by m), '{}') into v_mods
    from (
      select core.module_alias(module_key) m from accounting.tenant_modules where tenant_id = p_tenant and enabled
      union
      select b from unnest(core.base_modules()) b where not (b = any (v_off))
    ) s
    where s.m = any (v_all);
    v_mode := 'tailored'; v_source := 'company';
  else
    select code into v_pack from core.tenant_industry where tenant_id = p_tenant;
    if v_pack is not null then
      v_mods := core.pack_modules(v_pack); v_mode := 'tailored'; v_source := 'industry:' || v_pack;
    else
      v_mods := v_all; v_mode := 'all'; v_source := 'none';
    end if;
  end if;

  return jsonb_build_object('mode', v_mode, 'source', v_source, 'modules', to_jsonb(v_mods),
    'hidden', to_jsonb(coalesce((select array_agg(a order by a) from unnest(v_all) a where not (a = any (v_mods))), '{}')));
end;
$$;
revoke all on function core.my_modules(uuid) from public, anon, authenticated;
grant execute on function core.my_modules(uuid) to authenticated;

drop function if exists core.locked_modules();
