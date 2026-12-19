-- 6820: close two real bypasses of the 6800 free-tier caps found while auditing every write
-- path into tenant_members / tenant_modules / tenant_classification / tenant_industry / tenant_countries.
--
-- 1. integrations.sso_join(): SSO auto-provisioning added a member with no seat-cap check at all
--    (invite_member/accept_invite already check it; this third way in didn't).
-- 2. accounting.install_industry_pack(): picking a trade turns on that trade's whole module list
--    (8-9 modules for most packs) directly in accounting.tenant_modules, bypassing the 3-module
--    free cap entirely -- the actual onboarding path every new free signup uses. Fixed by capping
--    how many of the pack's modules get enabled at the plan's remaining room, same as core.set_modules,
--    rather than blocking the trade install itself (the free plan is explicitly meant to allow 1 trade).
--    The pack still runs fully for a paid company; a free one gets its accounts/items/industry as
--    before plus as many of the pack's modules as its 3-module cap allows, and the skipped count comes
--    back in the result so the UI can say so.
--
-- (accounting.pack_plan_industry has the same modules-insert shape but is not grantable to
-- authenticated/anon -- it's internal batch tooling no signed-in user can reach -- so it is left as is.)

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
  v_limit integer;
begin
  if me is null then return null; end if;
  select lower(email) into mail from auth.users where id = me;
  select s.tenant_id, s.default_role into cfg from integrations.sso_configs s
    where s.status = 'registered' and s.provider_id is not null and split_part(mail, '@', 2) = any (s.domains)
      and integrations.sso_domain_verified(s.tenant_id, split_part(mail, '@', 2))
      and exists (select 1 from auth.identities i where i.user_id = me and i.provider = 'sso:' || s.provider_id)
    limit 1;
  if not found then return null; end if;

  if exists (select 1 from public.tenant_members m where m.tenant_id = cfg.tenant_id and m.user_id = me) then
    return json_build_object('company_id', cfg.tenant_id);
  end if;

  v_limit := sysadmin.plan_limit(cfg.tenant_id, 'users');
  if v_limit is not null and (select count(*) from public.tenant_members where tenant_id = cfg.tenant_id) >= v_limit then
    raise exception 'This company has reached its free-plan user limit. Ask an owner to upgrade.';
  end if;

  -- 'member' is not a company role (owner, admin, accountant, viewer): new SSO people start as viewers
  insert into public.tenant_members (tenant_id, user_id, role)
    values (cfg.tenant_id, me, case when cfg.default_role = 'admin' then 'admin' else 'viewer' end);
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
  v_mod INTEGER := 0; v_acc INTEGER; v_items INTEGER;
  v_res JSONB;
  v_mod_limit INTEGER; v_already INTEGER; v_room INTEGER; v_skipped INTEGER := 0;
  m TEXT; v_locked BOOLEAN; v_already_on BOOLEAN;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO ip FROM accounting.industry_packs WHERE code = lower(coalesce(p_code, ''));
  IF ip.code IS NULL THEN RAISE EXCEPTION 'That industry was not found'; END IF;

  v_mod_limit := sysadmin.plan_limit(p_tenant, 'modules');
  IF v_mod_limit IS NOT NULL THEN
    SELECT count(*) INTO v_already FROM accounting.tenant_modules
     WHERE tenant_id = p_tenant AND enabled AND module_key <> ALL (core.locked_modules());
    v_room := greatest(v_mod_limit - v_already, 0);
  END IF;

  FOR m IN SELECT DISTINCT x FROM jsonb_array_elements_text(coalesce(ip.pack->'modules', '[]')) x LOOP
    v_locked := m = ANY (core.locked_modules());
    v_already_on := EXISTS (SELECT 1 FROM accounting.tenant_modules t WHERE t.tenant_id = p_tenant AND t.module_key = m AND t.enabled);
    IF NOT v_locked AND NOT v_already_on AND v_room IS NOT NULL AND v_room <= 0 THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    INSERT INTO accounting.tenant_modules (tenant_id, module_key, enabled, source) VALUES (p_tenant, m, true, 'industry:' || ip.code)
    ON CONFLICT (tenant_id, module_key) DO NOTHING;
    IF FOUND THEN
      v_mod := v_mod + 1;
      IF NOT v_locked AND NOT v_already_on AND v_room IS NOT NULL THEN v_room := v_room - 1; END IF;
    END IF;
  END LOOP;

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

  v_res := jsonb_build_object('modules_enabled', v_mod, 'accounts_added', v_acc, 'items_added', v_items, 'industry', ip.name,
    'modules_capped', v_skipped > 0, 'modules_skipped', v_skipped);
  INSERT INTO accounting.tenant_packs (tenant_id, kind, code, version, installed_by, result)
  VALUES (p_tenant, 'industry', ip.code, ip.version, auth.uid(), v_res)
  ON CONFLICT (tenant_id, kind, code) DO UPDATE SET version = excluded.version, installed_at = now(),
    installed_by = excluded.installed_by, result = excluded.result;
  RETURN v_res;
END;
$function$;
