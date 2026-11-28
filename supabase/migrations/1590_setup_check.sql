-- 1590: Setup check. After the setup wizard installs a country and industry pack, this reads the company's own
-- settings against its country pack and says what is still missing or looks wrong before real invoices go out:
-- the country pack itself, the base currency against the country's currency, the standard VAT/GST rate, the tax
-- number and the name and address that the country's invoice rules require, the accounts every ledger needs, and
-- an industry pack. Each line is done / to do / check / not needed and links to the page that fixes it.
-- Read only, rules only (no AI, no scores). Reads existing tables; creates no table and changes no data.
-- Rebuilt from the Nov 26 "setup godmode" draft, whose "compliance bot flags risky config" idea had no real rules.
-- Additive only: one new function. Undo: supabase/rollback/1590_setup_check_down.sql
--
-- API: accounting.setup_check(p_tenant) -> jsonb { country, country_source, country_name, pack_status, items[], done, applicable }

create or replace function accounting.setup_check(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  ctry text;
  src text;
  cp record;
  installed boolean := false;
  base text;
  pack_cur text;
  std numeric;
  tax_name text;
  has_vat boolean := false;
  b record;
  tax_no text;
  req_tax text;
  req_addr text;
  n int;
  missing text[] := '{}';
  items jsonb := '[]'::jsonb;
begin
  perform accounting.require_member(p_tenant);

  -- The company's country: its home country, else the last country pack installed, else a guess from the base currency
  select tc.country into ctry from core.tenant_countries tc where tc.tenant_id = p_tenant order by tc.is_home desc nulls last, tc.added_at limit 1;
  src := case when ctry is not null then 'home' end;
  if ctry is null then
    select tp.code into ctry from accounting.tenant_packs tp
    where tp.tenant_id = p_tenant and tp.kind = 'country' order by tp.installed_at desc limit 1;
    src := case when ctry is not null then 'pack' end;
  end if;
  if ctry is null then
    ctry := intelligence.company_country(p_tenant);
    src := case when ctry is not null then 'currency' end;
  end if;
  -- No matching row (or no country) leaves every field of cp null
  select c.country, c.name, c.status, c.pack into cp from accounting.country_packs c where c.country = ctry;
  installed := ctry is not null and exists (select 1 from accounting.tenant_packs tp where tp.tenant_id = p_tenant and tp.kind = 'country' and tp.code = ctry);

  -- 1. Country pack
  items := items || jsonb_build_object('area', 'Country', 'key', 'country_pack', 'title', 'Country pack installed',
    'status', case when installed then 'done' else 'todo' end,
    'detail', case
      when ctry is null then 'No country chosen yet. Pick your country so its taxes, holidays and accounts are added.'
      when cp.country is null then format('There is no country pack for %s yet.', ctry)
      when installed then format('%s pack installed%s.', cp.name, case when cp.status = 'verified' then ' (checked against official sources)'
                                                                   else '. It is a starting point; ask your accountant to check the rates' end)
      when src = 'currency' then format('No country chosen yet. Your base currency suggests %s; pick your country so its taxes, holidays and accounts are added.', cp.name)
      else format('Your company is in %s, but the %s pack is not installed, so its taxes and accounts are missing.', cp.name, cp.name) end,
    'link', '/dashboard/setup');

  -- 2. Base currency against the country's currency
  select s.base_currency into base from accounting.settings s where s.tenant_id = p_tenant;
  pack_cur := cp.pack #>> '{locale,currency}';
  items := items || jsonb_build_object('area', 'Money', 'key', 'base_currency', 'title', 'Base currency',
    'status', case when base is null then 'todo' when pack_cur is null or upper(base) = upper(pack_cur) then 'done' else 'check' end,
    'detail', case
      when base is null then 'No base currency is set, so reports cannot add up amounts in one currency. It can only be changed before anything is recorded.'
      when pack_cur is null or upper(base) = upper(pack_cur) then format('Books are kept in %s.', base)
      else format('Books are kept in %s, but the currency of %s is %s. That is fine if you chose it on purpose; if not, change it before anything is recorded.', base, cp.name, pack_cur) end,
    'link', '/dashboard/accounting/currencies');

  -- 3. Standard VAT / GST rate from the pack, against the company's own tax rates
  select t->>'name', (r->>'rate')::numeric into tax_name, std
  from jsonb_array_elements(coalesce(cp.pack->'taxes', '[]'::jsonb)) t, jsonb_array_elements(coalesce(t->'rates', '[]'::jsonb)) r
  where t->>'kind' in ('vat', 'gst') and r->>'category' = 'standard' and jsonb_typeof(r->'rate') = 'number'
    and coalesce(nullif(r->>'from', '')::date, '-infinity'::date) <= current_date
  order by nullif(r->>'from', '')::date desc nulls last limit 1;
  has_vat := std is not null and std > 0;
  select count(*) into n from accounting.tax_rates tr where tr.tenant_id = p_tenant and tr.is_active;
  items := items || jsonb_build_object('area', 'Tax', 'key', 'tax_rates', 'title', 'Sales tax rates',
    'status', case when not has_vat then 'na'
                   when exists (select 1 from accounting.tax_rates tr where tr.tenant_id = p_tenant and tr.is_active and tr.rate = std) then 'done'
                   when n = 0 then 'todo' else 'check' end,
    'detail', case
      when not has_vat then format('The %s pack has no national VAT or GST rate to set up.', coalesce(cp.name, 'country'))
      when exists (select 1 from accounting.tax_rates tr where tr.tenant_id = p_tenant and tr.is_active and tr.rate = std)
        then format('The standard %s rate of %s%% is set up.', tax_name, std)
      when n = 0 then format('No tax rates are set up, so invoices cannot charge %s (standard rate %s%%).', tax_name, std)
      else format('You have %s tax rate%s, but none at the standard %s rate of %s%%. Check the rates match your country.', n, case when n = 1 then '' else 's' end, tax_name, std) end,
    'link', '/dashboard/accounting/taxes');

  -- 4. Tax number and 5. name and address, which the country's invoice rules ask for
  select db.legal_name, db.address, db.tax_number into b from accounting.document_branding db where db.tenant_id = p_tenant;
  tax_no := coalesce(nullif(btrim(b.tax_number), ''), (select nullif(btrim(s.tax_number), '') from accounting.settings s where s.tenant_id = p_tenant));
  select string_agg(x, '; ') into req_tax from jsonb_array_elements_text(case when jsonb_typeof(cp.pack->'invoice_requirements') = 'array' then cp.pack->'invoice_requirements' else '[]'::jsonb end) x
  where x ~* '(\mtin\M|\mntn\M|\mtrn\M|\mstrn\M|\mein\M|tax id|(vat|gst|tax)[^;]*(number|registration))' and x !~* '(buyer|customer)';
  select string_agg(x, '; ') into req_addr from jsonb_array_elements_text(case when jsonb_typeof(cp.pack->'invoice_requirements') = 'array' then cp.pack->'invoice_requirements' else '[]'::jsonb end) x
  where x ~* 'address' and x !~* '^(buyer|customer)';

  items := items || jsonb_build_object('area', 'Invoices', 'key', 'tax_number', 'title', 'Tax number on invoices',
    'status', case when tax_no is not null then 'done' when has_vat or req_tax is not null then 'todo' else 'na' end,
    'detail', case
      when tax_no is not null then format('Tax number %s is printed on your documents.', tax_no)
      when has_vat or req_tax is not null then
        format('No tax number is saved. If you are registered for %s, invoices must show it.', coalesce(tax_name, 'tax'))
        || case when req_tax is not null then format(' %s rules: %s.', cp.name, req_tax) else '' end
        || case when cp.pack->'taxes'->0->>'registration_threshold' ~ '^[0-9.]+$' and pack_cur is not null
                then format(' Registration is required above %s %s a year.', to_char((cp.pack->'taxes'->0->>'registration_threshold')::numeric, 'FM999,999,999,999'), pack_cur) else '' end
      else 'Your country pack lists no tax number for invoices.' end,
    'link', '/dashboard/setup/documents');

  items := items || jsonb_build_object('area', 'Invoices', 'key', 'name_address', 'title', 'Company name and address on invoices',
    'status', case when nullif(btrim(b.legal_name), '') is not null and nullif(btrim(b.address), '') is not null then 'done' else 'todo' end,
    'detail', case
      when nullif(btrim(b.legal_name), '') is not null and nullif(btrim(b.address), '') is not null then format('%s and its address are printed on your documents.', b.legal_name)
      else format('Your documents are missing your %s.', case
               when nullif(btrim(b.legal_name), '') is null and nullif(btrim(b.address), '') is null then 'legal name and address'
               when nullif(btrim(b.legal_name), '') is null then 'legal name' else 'address' end)
        || case when req_addr is not null then format(' %s rules: %s.', cp.name, req_addr) else ' Most countries require both on an invoice.' end end,
    'link', '/dashboard/setup/documents');

  -- 6. Accounts every ledger needs
  if not exists (select 1 from accounting.accounts a where a.tenant_id = p_tenant and a.is_active and a.type = 'asset' and a.name ilike '%receivable%') then missing := missing || 'money owed to you (receivable)'::text; end if;
  if not exists (select 1 from accounting.accounts a where a.tenant_id = p_tenant and a.is_active and a.type = 'liability' and a.name ilike '%payable%') then missing := missing || 'money you owe (payable)'::text; end if;
  if not exists (select 1 from accounting.accounts a where a.tenant_id = p_tenant and a.is_active and a.is_cash) then missing := missing || 'a cash or bank account'::text; end if;
  if not exists (select 1 from accounting.accounts a where a.tenant_id = p_tenant and a.is_active and a.type = 'revenue') then missing := missing || 'a sales (revenue) account'::text; end if;
  items := items || jsonb_build_object('area', 'Accounts', 'key', 'core_accounts', 'title', 'Core accounts in the chart',
    'status', case when cardinality(missing) = 0 then 'done' else 'todo' end,
    'detail', case when cardinality(missing) = 0 then 'Receivable, payable, cash and sales accounts are all there.'
                   else 'Your chart of accounts has no ' || array_to_string(missing, ', ') || '. Invoices, bills and payments need them to post.' end,
    'link', '/dashboard/accounting/accounts');

  -- 7. Industry pack
  select count(*) into n from accounting.tenant_packs tp where tp.tenant_id = p_tenant and tp.kind = 'industry';
  items := items || jsonb_build_object('area', 'Industry', 'key', 'industry_pack', 'title', 'Industry pack installed',
    'status', case when n > 0 then 'done' else 'todo' end,
    'detail', case when n > 0 then format('%s industry pack%s installed.', n, case when n = 1 then '' else 's' end)
                   else 'No industry pack yet. Pick what your company does to add the screens, items and accounts it needs.' end,
    'link', '/dashboard/setup');

  return jsonb_build_object('country', ctry, 'country_source', src, 'country_name', cp.name, 'pack_status', cp.status, 'items', items,
    'done', (select count(*) from jsonb_array_elements(items) i where i->>'status' = 'done'),
    'applicable', (select count(*) from jsonb_array_elements(items) i where i->>'status' <> 'na'));
end $$;
revoke all on function accounting.setup_check(uuid) from public, anon;
grant execute on function accounting.setup_check(uuid) to authenticated;

notify pgrst, 'reload schema';
