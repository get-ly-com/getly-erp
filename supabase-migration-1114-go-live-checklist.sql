-- 1114: Go-live checklist. One list, per company, of what still stands between Get-ly being built and Get-ly being
-- used for real: taking payments with live keys, a bank feed, the e-invoicing connection the company's country needs
-- (in production, not test), staff pay details and a first approved pay run, and a first real invoice. Each line says
-- done / test / to do / not needed, and links to the page that fixes it. Read from existing settings tables; no AI.
-- The country comes from intelligence.company_country (company countries, else the base currency's country pack).
--
-- API: analytics.go_live_checklist(p_tenant) -> jsonb (owner, admin, accountant; CEO view gate)

create or replace function intelligence.go_live_core(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  ctry text := intelligence.company_country(p_tenant);
  items jsonb := '[]'::jsonb;
  st text; det text; v_link text; s record; n int; m int; prof boolean; prod boolean;
  heads int; no_bank int; runs int;
begin
  -- 1. Getting paid
  select * into s from commerce.card_connectors where tenant_id = p_tenant and is_active order by updated_at desc limit 1;
  if s is null then st := 'todo'; det := 'No payment gateway is connected, so invoices have no Pay now button.';
  elsif s.provider = 'test' or s.mode = 'test' then st := 'test'; det := format('%s is connected in test mode. Paste your live keys to take real payments.', initcap(s.provider));
  else st := 'done'; det := format('%s is live: customers can pay invoices online.', initcap(s.provider)); end if;
  items := items || jsonb_build_object('area', 'Getting paid', 'key', 'payments', 'title', 'Take payments online', 'status', st, 'detail', det, 'link', '/saas/shop/settings');

  -- 2. Bank
  select count(*) into n from accounting.feed_connections where tenant_id = p_tenant and status = 'connected';
  select n + count(*) into n from accounting.bank_feeds where tenant_id = p_tenant and status in ('active', 'connected', 'linked');
  items := items || jsonb_build_object('area', 'Cash', 'key', 'bank_feed', 'title', 'Connect your bank',
    'status', case when n > 0 then 'done' else 'todo' end,
    'detail', case when n > 0 then format('%s bank feed%s connected.', n, case when n = 1 then '' else 's' end)
                   else 'No bank feed yet. Connect your bank, or import a statement file each month, so cash in the books matches the bank.' end,
    'link', '/saas/accounting/bank-feeds');

  -- 3. E-invoicing for the company's country
  prof := false; prod := false; st := null;
  if ctry = 'SA' then
    select count(*) > 0, bool_or(environment = 'production' and status = 'active') into prof, prod from einvoice.profiles where tenant_id = p_tenant and scheme = 'zatca';
    v_link := '/saas/accounting/e-invoicing';
  elsif ctry = 'AE' then
    select count(*) > 0, bool_or(asp is not null and asp_environment = 'production') into prof, prod from einvoice.uae_profiles where tenant_id = p_tenant;
    v_link := '/saas/accounting/e-invoicing';
  elsif ctry = 'PL' then
    select count(*) > 0, bool_or(environment = 'production') into prof, prod from einvoice.ksef_settings where tenant_id = p_tenant;
    v_link := '/saas/accounting/ksef';
  elsif ctry = 'PK' then
    select count(*) > 0, bool_or(environment = 'production' and (di_enabled or pos_enabled)) into prof, prod from einvoice.fbr_settings where tenant_id = p_tenant;
    v_link := '/saas/accounting/fbr';
  elsif ctry = 'MY' then
    select count(*) > 0, bool_or(environment = 'production' and enabled) into prof, prod from einvoice.my_settings where tenant_id = p_tenant;
    v_link := '/saas/accounting/myinvois';
  elsif ctry = 'IN' then
    select count(*) > 0, bool_or(environment = 'production' and enabled) into prof, prod from einvoice.gst_settings where tenant_id = p_tenant;
    v_link := '/saas/accounting/gst-einvoice';
  elsif ctry in ('EG', 'KE') then
    select count(*) > 0, bool_or(environment = 'production' and status = 'active') into prof, prod from einvoice.direct_profiles
      where tenant_id = p_tenant and scheme = case ctry when 'EG' then 'eta' else 'etims' end;
    v_link := '/saas/accounting/einvoice-eg-ke';
  elsif exists (select 1 from einvoice.schemes where country = ctry) then
    select count(*) > 0, bool_or(enabled and environment = 'production') into prof, prod from einvoice.gateway_settings where tenant_id = p_tenant;
    v_link := '/saas/accounting/einvoice-gateway';
  else
    st := 'na';
  end if;
  if st is null then
    st := case when coalesce(prod, false) then 'done' when coalesce(prof, false) then 'test' else 'todo' end;
  end if;
  items := items || jsonb_build_object('area', 'Tax', 'key', 'einvoice', 'title',
    coalesce('E-invoicing: ' || (select string_agg(name, ' / ' order by sort) from einvoice.schemes where country = ctry), 'E-invoicing'),
    'status', st,
    'detail', case st when 'done' then 'Connected in production: invoices go to the tax authority.'
                      when 'test' then 'Set up, but still in the test environment. Switch to production before sending real invoices.'
                      when 'todo' then 'Not set up. Your country requires or plans e-invoicing; set it up before the deadline.'
                      else format('Get-ly has no e-invoicing connection to set up for %s.', coalesce(ctry, 'your country')) end,
    'link', case when st = 'na' then null else v_link end, 'country', ctry);

  -- 4. Payroll (only if there are staff)
  select count(*), count(*) filter (where coalesce(p.iban, '') = '' or p.employee_id is null) into heads, no_bank
  from hr.employees e left join hr.payroll_profiles p on p.employee_id = e.id
  where e.tenant_id = p_tenant and (e.end_date is null or e.end_date > current_date);
  if heads > 0 then
    items := items || jsonb_build_object('area', 'Payroll', 'key', 'pay_details', 'title', 'Staff pay and bank details',
      'status', case when no_bank = 0 then 'done' else 'todo' end,
      'detail', case when no_bank = 0 then format('All %s people have pay and bank details.', heads)
                     else format('%s of %s people have no pay profile or bank account (IBAN), so salary files will leave them out.', no_bank, heads) end,
      'link', '/saas/hr/payroll');
    select count(*) into runs from hr.pay_runs where tenant_id = p_tenant and status in ('approved', 'paid');
    items := items || jsonb_build_object('area', 'Payroll', 'key', 'pay_run', 'title', 'Run payroll in Get-ly',
      'status', case when runs > 0 then 'done' else 'todo' end,
      'detail', case when runs > 0 then format('%s approved pay run%s.', runs, case when runs = 1 then '' else 's' end) else 'No approved pay run yet.' end,
      'link', '/saas/hr/payroll');
  end if;

  -- 5. First real invoice
  select count(*) into m from accounting.invoices where tenant_id = p_tenant and status in ('sent', 'partial', 'paid');
  items := items || jsonb_build_object('area', 'Getting paid', 'key', 'first_invoice', 'title', 'Send real invoices from Get-ly',
    'status', case when m > 0 then 'done' else 'todo' end,
    'detail', case when m > 0 then format('%s invoice%s sent.', m, case when m = 1 then '' else 's' end) else 'No invoice sent yet.' end,
    'link', '/saas/accounting');

  return jsonb_build_object('country', ctry, 'items', items,
    'done', (select count(*) from jsonb_array_elements(items) i where i->>'status' = 'done'),
    'applicable', (select count(*) from jsonb_array_elements(items) i where i->>'status' <> 'na'));
end $$;
revoke all on function intelligence.go_live_core(uuid) from public, anon, authenticated;

create or replace function analytics.go_live_checklist(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return intelligence.go_live_core(p_tenant);
end $$;
revoke all on function analytics.go_live_checklist(uuid) from public, anon;
grant execute on function analytics.go_live_checklist(uuid) to authenticated;

notify pgrst, 'reload schema';
