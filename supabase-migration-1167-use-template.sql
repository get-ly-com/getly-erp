-- 1167: "Use this" on the Templates page turns a template into real records.
--   revenue/document/price_list    -> inventory.items   (lines like "Sausages (per kg) 12.50"; price optional)
--   accounting/checklist/accounts  -> accounting.accounts (lines like "Dental lab fees (expense)")
-- Reads the company's saved version if it has one, else the ready-made one. Never duplicates by name.

create or replace function core.use_template(p_tenant uuid, p_module text, p_kind text, p_key text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_body jsonb; v_code text; line text; m text[]; v_name text; v_unit text; v_price numeric;
  added int := 0; skipped int := 0; v_type text; v_base int; v_acct int;
begin
  perform accounting.require_manager(p_tenant);
  select body into v_body from core.tenant_templates
   where tenant_id = p_tenant and module_key = p_module and kind = p_kind and key = p_key;
  if v_body is null then
    select t.body into v_body from core.my_templates(p_tenant, p_module) t where t.kind = p_kind and t.key = p_key;
  end if;
  if v_body is null then raise exception 'Template not found'; end if;

  if (p_module, p_kind, p_key) = ('revenue', 'document', 'price_list') then
    select coalesce(c.primary_code, '') into v_code from core.tenant_classification c where c.tenant_id = p_tenant;
    for line in select btrim(x) from jsonb_array_elements_text(coalesce(v_body->'sections', '[]')) x loop
      continue when line = '';
      m := regexp_match(line, '^(.*?)(?:\s*\((?:per\s+)?([^)]{1,30})\))?(?:\s*[-:=@]?\s*([0-9]+(?:[.,][0-9]{1,4})?))?$');
      v_name := left(btrim(coalesce(m[1], line)), 160);
      v_unit := nullif(btrim(coalesce(m[2], '')), '');
      v_price := coalesce(replace(m[3], ',', '.')::numeric, 0);
      continue when v_name = '';
      if exists (select 1 from inventory.items x where x.tenant_id = p_tenant and lower(x.name) = lower(v_name)) then
        skipped := skipped + 1; continue;
      end if;
      insert into inventory.items (tenant_id, sku, name, price, unit)
      values (p_tenant, 'T-' || upper(left(md5(coalesce(v_code, '') || lower(v_name)), 7)), v_name, v_price, v_unit)
      on conflict do nothing;
      if found then added := added + 1; else skipped := skipped + 1; end if;
    end loop;
    return jsonb_build_object('added', added, 'skipped', skipped, 'what', 'items', 'href', '/saas/inventory');

  elsif (p_module, p_kind, p_key) = ('accounting', 'checklist', 'accounts') then
    for line in select btrim(x) from jsonb_array_elements_text(coalesce(v_body->'items', '[]')) x loop
      continue when line = '';
      m := regexp_match(line, '^(.*?)\s*\((asset|liability|revenue|expense)\)\s*$');
      if m is null then skipped := skipped + 1; continue; end if;
      v_name := left(btrim(m[1]), 120); v_type := m[2];
      if v_name = '' or exists (select 1 from accounting.accounts x where x.tenant_id = p_tenant and lower(x.name) = lower(v_name)) then
        skipped := skipped + 1; continue;
      end if;
      v_base := case v_type when 'asset' then 1800 when 'liability' then 2800 when 'revenue' then 4800 else 6800 end;
      select min(c) into v_acct from generate_series(v_base, v_base + 199) c
       where not exists (select 1 from accounting.accounts x where x.tenant_id = p_tenant and x.code = c::text);
      if v_acct is null then skipped := skipped + 1; continue; end if;
      insert into accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
      values (p_tenant, v_acct::text, v_name, v_type, false, false) on conflict do nothing;
      if found then added := added + 1; else skipped := skipped + 1; end if;
    end loop;
    return jsonb_build_object('added', added, 'skipped', skipped, 'what', 'accounts', 'href', '/saas/accounting/accounts');
  end if;
  raise exception 'This template can only be copied';
end $$;
revoke all on function core.use_template(uuid, text, text, text) from public, anon;
grant execute on function core.use_template(uuid, text, text, text) to authenticated;
