-- rollback for 6820_plan_limit_bypasses

create or replace function integrations.sso_join()
 returns json
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  me uuid := auth.uid();
  mail text;
  cfg record;
begin
  if me is null then return null; end if;
  select lower(email) into mail from auth.users where id = me;
  select s.tenant_id, s.default_role into cfg from integrations.sso_configs s
    where s.status = 'registered' and s.provider_id is not null and split_part(mail, '@', 2) = any (s.domains)
      and integrations.sso_domain_verified(s.tenant_id, split_part(mail, '@', 2))
      and exists (select 1 from auth.identities i where i.user_id = me and i.provider = 'sso:' || s.provider_id)
    limit 1;
  if not found then return null; end if;
  insert into public.tenant_members (tenant_id, user_id, role)
    select cfg.tenant_id, me, case when cfg.default_role = 'admin' then 'admin' else 'viewer' end
    where not exists (select 1 from public.tenant_members m where m.tenant_id = cfg.tenant_id and m.user_id = me);
  return json_build_object('company_id', cfg.tenant_id);
end;
$function$;

create or replace function accounting.install_industry_pack(p_tenant uuid, p_code text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
DECLARE
  ip accounting.industry_packs;
  v_mod INTEGER; v_acc INTEGER; v_items INTEGER;
  v_res JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO ip FROM accounting.industry_packs WHERE code = lower(coalesce(p_code, ''));
  IF ip.code IS NULL THEN RAISE EXCEPTION 'That industry was not found'; END IF;

  INSERT INTO accounting.tenant_modules (tenant_id, module_key, enabled, source)
  SELECT p_tenant, m, true, 'industry:' || ip.code FROM jsonb_array_elements_text(coalesce(ip.pack->'modules', '[]')) m
  ON CONFLICT (tenant_id, module_key) DO NOTHING;
  GET DIAGNOSTICS v_mod = ROW_COUNT;

  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a->>'code', a->>'name', a->>'type', false, false
  FROM jsonb_array_elements(coalesce(ip.pack->'accounts', '[]')) a
  WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.tenant_id = p_tenant AND lower(x.name) = lower(a->>'name'))
  ON CONFLICT (tenant_id, code) DO NOTHING;
  GET DIAGNOSTICS v_acc = ROW_COUNT;

  INSERT INTO inventory.items (tenant_id, sku, name, price, unit)
  SELECT p_tenant, i->>'sku', i->>'name', coalesce(nullif(i->>'price', '')::numeric, 0), nullif(i->>'unit', '')
  FROM jsonb_array_elements(coalesce(ip.pack->'items', '[]')) i
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_items = ROW_COUNT;

  INSERT INTO core.tenant_industry (tenant_id, code, set_by) VALUES (p_tenant, ip.code, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET code = excluded.code, set_by = excluded.set_by, set_at = now(),
    done = CASE WHEN core.tenant_industry.code = excluded.code THEN core.tenant_industry.done ELSE '{}' END,
    hidden = CASE WHEN core.tenant_industry.code = excluded.code THEN core.tenant_industry.hidden ELSE false END;

  v_res := jsonb_build_object('modules_enabled', v_mod, 'accounts_added', v_acc, 'items_added', v_items, 'industry', ip.name);
  INSERT INTO accounting.tenant_packs (tenant_id, kind, code, version, installed_by, result)
  VALUES (p_tenant, 'industry', ip.code, ip.version, auth.uid(), v_res)
  ON CONFLICT (tenant_id, kind, code) DO UPDATE SET version = excluded.version, installed_at = now(),
    installed_by = excluded.installed_by, result = excluded.result;
  RETURN v_res;
END;
$function$;
