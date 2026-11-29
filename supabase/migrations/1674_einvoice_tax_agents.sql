-- 1674: four Brain agents for e-invoicing and tax compliance. Rules only, no AI.
-- Registered in planning.agent_registry, so planning.run_agent calls planning.scan_<key>(p_tenant) and
-- planning.decide_agent (1655) calls planning.approve_<key>(p_tenant, p_proposal) after it has marked the proposal
-- approved. This migration does not touch decide_agent, run_agent or any existing agent.
--
--   einv_fix_resubmit  (owner) ZATCA e-invoices that were rejected or failed (the same documents the existing
--       'einvfail' agent lists; einvfail stays as the to-do agent). For each, it diagnoses the rejection against the
--       field rules Get-ly already uses in einvoice.save_buyer and einvoice.zatca_readiness: buyer VAT number
--       missing or not 15 digits starting and ending with 3, buyer address incomplete, building not 4 digits, postal
--       code not 5 digits, lines with a purchase-only or wrong tax category, zero/exempt lines with no exemption
--       reason, invoice totals that do not add up, and the error codes ZATCA returned. Each problem names the exact
--       field and, when the right value is already in Get-ly (customer tax number, a building/postal code with
--       stray spaces or dashes), the exact new value.
--       Approve = (1) apply those derivable buyer fixes with einvoice.save_buyer; (2) resubmit:
--         failed documents with a temporary sending error -> einvoice.retry_document (the existing resend: it puts
--           the signed document back in the queue; the queue worker sends it later);
--         rejected documents -> ZATCA needs a NEW signed document (new counter and hash), which is only made by the
--           app's issue endpoint (/api/einvoice/issue, signing with the company key outside the database). No
--           database function can do that, so none is added: approval adds a to-do "Issue again" (or a to-do per
--           field still needing a value). Nothing is ever marked cleared or reported by this agent.
--         certificate/onboarding errors (HTTP 401/403) -> a to-do to redo onboarding; no resend.
--   einv_mandate_check (normal) compares the company's e-invoicing setup with its home country's e-invoicing
--       mandate (accounting.country_packs.pack->'einvoicing': mandate live/phased/planned/none/unknown, from,
--       phase2_from, notice_months, waves for SA) - is anything set up for the country's scheme, required profile
--       fields, environment still not production while the mandate applies, and certificates expiring in 31-90 days
--       (einvfail already covers the last 30). Approve = a to-do per gap (planning.act_registry).
--   filing_calendar_watch (normal) filing deadlines in the next 14 days with nothing prepared: tax/zakat/annual
--       return/accounts key dates (grc.key_dates) with no draft return, no zakat calculation, payroll tax filings
--       (payroll.tax_filings) still draft/overdue, and simplified e-invoices queued to report by their 24-hour
--       deadline. 1657 tax_calendar_sync only ADDS the VAT dates to the calendar and vat_return_prep drafts returns
--       for ended periods; neither reminds about a deadline coming up with nothing ready, and 1638 incidents has no
--       tax rule. Approve = a to-do per item.
--   zakat_prep (owner) home country SA, or a home country pack whose corporate_tax note mentions zakat. After the
--       last fiscal year end (core.country_packs.fiscal_year_start) with no zakat calculation for that year, it
--       proposes a draft zakat base computation from the ledger with the existing zakat module
--       (accounting.zakat_calculate, method 'sa_zatca_company' for SA; accounting.zakat_methods holds the base
--       lines). Cites pack fields corporate_tax.note and corporate_tax.rate. Approve = a DRAFT accounting.zakat_calcs
--       row. Never finalised, filed or posted. No method for the country or pack not verified -> "prepare manually".
--
-- Money sits under 'amount' keys (1648 scrub). Additive only. Undo: supabase/rollback/1674_einvoice_tax_agents_down.sql

---------------------------------------------------------------- shared helpers
create or replace function planning.einv_home_country(p_tenant uuid)
returns table(country text, country_name text, verified boolean, pack jsonb)
language sql
stable
security definer
set search_path to ''
as $function$
  select tc.country, coalesce(cp.name, tc.country),
         coalesce(ap.status = 'verified', false), ap.pack
  from core.tenant_countries tc
  left join core.country_packs cp on cp.code = tc.country
  left join accounting.country_packs ap on ap.country = tc.country
  where tc.tenant_id = p_tenant
  order by tc.is_home desc, tc.added_at
  limit 1;
$function$;
revoke all on function planning.einv_home_country(uuid) from public, anon, authenticated;

-- Loads an approved proposal for an approve_ function. Owner-only agents refuse admins and managers.
create or replace function planning.einv_agent_proposal(p_tenant uuid, p_proposal uuid, p_agent text, p_owner_only boolean)
returns planning.agent_proposals
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
  v_role text;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  v_role := accounting.require_manager(p_tenant);
  if p_owner_only and v_role <> 'owner' then
    raise exception 'Only an owner can approve what this agent prepared' using errcode = '42501';
  end if;
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;
revoke all on function planning.einv_agent_proposal(uuid, uuid, text, boolean) from public, anon, authenticated;

---------------------------------------------------------------- 1. einv_fix_resubmit
-- Diagnosis of one e-invoice document against the current data. Returns {action, problems:[{field,problem,current,
-- fix,needs}], buyer_fix:{...derivable values...}}.
create or replace function planning.einv_diagnose(p_tenant uuid, p_doc uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  d einvoice.documents;
  inv accounting.invoices;
  cust accounting.customers;
  b einvoice.buyers;
  probs jsonb := '[]'::jsonb;
  bfix jsonb := '{}'::jsonb;
  v_country text;
  v_b2b boolean;
  v_digits text;
  v_tax text;
  e jsonb;
  v_codes text := '';
  v_gateway boolean := false;
  v_auth boolean := false;
  v_lines numeric;
  r record;
begin
  select * into d from einvoice.documents x where x.id = p_doc and x.tenant_id = p_tenant;
  if d.id is null then return null; end if;
  if d.source_type = 'credit_note' then
    select i.* into inv from accounting.credit_notes n join accounting.invoices i on i.id = n.invoice_id
      where n.id = d.source_id and n.tenant_id = p_tenant;
  else
    select * into inv from accounting.invoices i where i.id = d.source_id and i.tenant_id = p_tenant;
  end if;
  if inv.customer_id is not null then
    select * into cust from accounting.customers c where c.id = inv.customer_id and c.tenant_id = p_tenant;
    select * into b from einvoice.buyers x where x.customer_id = inv.customer_id;
  end if;

  -- errors ZATCA (or the sender) returned
  for e in select x from jsonb_array_elements(coalesce(d.errors, '[]'::jsonb)) x loop
    v_codes := v_codes || ' ' || coalesce(e->>'code', '');
    if e->>'code' in ('HTTP_401', 'HTTP_403') then v_auth := true;
    elsif e->>'category' = 'gateway' or e->>'code' ~ '^(HTTP_5|TIMEOUT|NETWORK)' then v_gateway := true; end if;
  end loop;

  v_country := upper(coalesce(b.country, 'SA'));
  v_b2b := d.flow = 'clearance' or b.vat_number is not null or b.other_id is not null;

  -- buyer tax number
  if v_b2b and b.vat_number is null and b.other_id is null then
    v_tax := upper(regexp_replace(coalesce(cust.tax_number, ''), '[^0-9A-Za-z]', '', 'g'));
    if v_tax <> '' and (v_country <> 'SA' or v_tax ~ '^3[0-9]{13}3$') then
      bfix := bfix || jsonb_build_object('vat_number', v_tax);
      probs := probs || jsonb_build_object('field', 'buyer.vat_number', 'problem', 'No buyer VAT number on the e-invoice details',
        'current', null, 'fix', v_tax, 'source', 'customer tax number');
    else
      probs := probs || jsonb_build_object('field', 'buyer.vat_number', 'problem', 'No buyer VAT number or other ID on the e-invoice details',
        'current', null, 'fix', null, 'needs', 'The customer''s VAT number (15 digits, starts and ends with 3 in Saudi Arabia)');
    end if;
  elsif b.vat_number is not null and v_country = 'SA' and b.vat_number !~ '^3[0-9]{13}3$' then
    v_digits := regexp_replace(b.vat_number, '[^0-9]', '', 'g');
    if v_digits ~ '^3[0-9]{13}3$' then
      bfix := bfix || jsonb_build_object('vat_number', v_digits);
      probs := probs || jsonb_build_object('field', 'buyer.vat_number', 'problem', 'VAT number has spaces or symbols', 'current', b.vat_number, 'fix', v_digits);
    else
      probs := probs || jsonb_build_object('field', 'buyer.vat_number', 'problem', 'VAT number is not 15 digits starting and ending with 3',
        'current', b.vat_number, 'fix', null, 'needs', 'The correct VAT number from the customer''s VAT certificate');
    end if;
  end if;

  -- buyer address (standard invoices)
  if v_b2b then
    for r in select * from (values ('street', b.street), ('city', b.city), ('postal_code', b.postal_code),
                                   ('building', case when v_country = 'SA' then coalesce(b.building, '') end),
                                   ('district', case when v_country = 'SA' then coalesce(b.district, '') end)) v(f, val)
             where v.val is not null or v.f in ('street', 'city', 'postal_code') loop
      if nullif(btrim(coalesce(r.val, '')), '') is null then
        probs := probs || jsonb_build_object('field', 'buyer.' || r.f, 'problem', 'Missing from the buyer address', 'current', null, 'fix', null,
          'needs', 'The buyer''s ' || replace(r.f, '_', ' ') || ' from their national address');
      end if;
    end loop;
    if v_country = 'SA' and nullif(btrim(coalesce(b.building, '')), '') is not null and b.building !~ '^[0-9]{4}$' then
      v_digits := regexp_replace(b.building, '[^0-9]', '', 'g');
      if v_digits ~ '^[0-9]{4}$' then
        bfix := bfix || jsonb_build_object('building', v_digits);
        probs := probs || jsonb_build_object('field', 'buyer.building', 'problem', 'Building number has spaces or symbols', 'current', b.building, 'fix', v_digits);
      else
        probs := probs || jsonb_build_object('field', 'buyer.building', 'problem', 'Building number is not 4 digits', 'current', b.building, 'fix', null,
          'needs', 'The 4-digit building number from the buyer''s national address');
      end if;
    end if;
    if v_country = 'SA' and nullif(btrim(coalesce(b.postal_code, '')), '') is not null and b.postal_code !~ '^[0-9]{5}$' then
      v_digits := regexp_replace(b.postal_code, '[^0-9]', '', 'g');
      if v_digits ~ '^[0-9]{5}$' then
        bfix := bfix || jsonb_build_object('postal_code', v_digits);
        probs := probs || jsonb_build_object('field', 'buyer.postal_code', 'problem', 'Postal code has spaces or symbols', 'current', b.postal_code, 'fix', v_digits);
      else
        probs := probs || jsonb_build_object('field', 'buyer.postal_code', 'problem', 'Postal code is not 5 digits', 'current', b.postal_code, 'fix', null,
          'needs', 'The 5-digit postal code from the buyer''s national address');
      end if;
    end if;
  end if;

  -- tax categories on the lines
  if inv.id is not null and jsonb_typeof(inv.line_items) = 'array' then
    if jsonb_array_length(inv.line_items) = 0 then
      probs := probs || jsonb_build_object('field', 'invoice.line_items', 'problem', 'No lines on the invoice', 'fix', null, 'needs', 'At least one line');
    end if;
    for r in select ord, coalesce(nullif(btrim(l->>'description'), ''), 'Line ' || ord) as name, k.category, k.rate, k.exemption_code
             from jsonb_array_elements(inv.line_items) with ordinality x(l, ord)
             cross join lateral einvoice.category_of(p_tenant, nullif(l->>'tax_rate_id', '')::uuid, 'sales') k loop
      if r.category in ('IMP', 'RCM') then
        probs := probs || jsonb_build_object('field', 'line ' || r.ord || '.tax_category', 'problem', r.name || ': uses a purchase-only tax category (' || r.category || ')',
          'current', r.category, 'fix', null, 'needs', 'A sales tax rate (standard, zero-rated or exempt)');
      elsif r.category = 'S' and r.rate not in (15, 5) then
        probs := probs || jsonb_build_object('field', 'line ' || r.ord || '.tax_category', 'problem', r.name || ': standard-rated line is not at 15%',
          'current', r.rate, 'fix', null, 'needs', 'The 15% standard rate, or the right category for this item');
      elsif r.category in ('Z', 'E') and r.exemption_code is null then
        probs := probs || jsonb_build_object('field', 'line ' || r.ord || '.exemption_reason', 'problem', r.name || ': zero-rated or exempt line has no exemption reason',
          'current', null, 'fix', null, 'needs', 'An exemption reason code on the tax rate (E-invoicing > tax categories)');
      end if;
    end loop;
    -- totals
    select round(coalesce(sum(coalesce((l->>'quantity')::numeric, 1) * coalesce((l->>'unit_price')::numeric, 0)), 0), 2) into v_lines
      from jsonb_array_elements(inv.line_items) l;
    if inv.subtotal is not null and abs(coalesce(inv.subtotal, 0) + coalesce(inv.tax_amount, 0) - coalesce(inv.amount, 0)) > 0.01 then
      probs := probs || jsonb_build_object('field', 'invoice.amount', 'problem', 'Total does not equal subtotal plus tax',
        'amount', inv.amount, 'fix', null, 'needs', 'Re-save the invoice so the totals are recalculated');
    end if;
    if inv.subtotal is not null and v_lines > 0 and abs(v_lines - inv.subtotal) > 0.05 then
      probs := probs || jsonb_build_object('field', 'invoice.subtotal', 'problem', 'Subtotal does not equal the sum of the lines',
        'amount', inv.subtotal, 'fix', null, 'needs', 'Re-save the invoice so the totals are recalculated');
    end if;
  end if;

  if v_auth then
    probs := probs || jsonb_build_object('field', 'profile.certificate', 'problem', 'ZATCA did not accept the certificate', 'fix', null,
      'needs', 'Redo onboarding for the ' || d.environment || ' environment');
  end if;

  return jsonb_build_object(
    'action', case when v_auth then 'setup'
                   when d.status = 'failed' and v_gateway and not exists (select 1 from jsonb_array_elements(probs) p where p->>'fix' is null) then 'retry'
                   when d.status = 'failed' and v_gateway then 'fix_then_retry'
                   else 'fix_and_reissue' end,
    'codes', btrim(v_codes), 'problems', probs, 'buyer_fix', bfix, 'customer_id', inv.customer_id,
    'invoice_id', inv.id, 'invoice_number', inv.invoice_number);
end;
$function$;
revoke all on function planning.einv_diagnose(uuid, uuid) from public, anon, authenticated;

-- Rejected or failed ZATCA documents that are the latest for their source and environment.
create or replace function planning.einv_fix_targets(p_tenant uuid)
returns setof einvoice.documents
language sql
stable
security definer
set search_path to ''
as $function$
  select d.* from einvoice.documents d
  where d.tenant_id = p_tenant and d.scheme = 'zatca' and d.status in ('rejected', 'failed') and d.source_type in ('invoice', 'credit_note')
    and not exists (select 1 from einvoice.documents o where o.tenant_id = p_tenant and o.environment = d.environment
                    and o.source_type = d.source_type and o.source_id = d.source_id and o.id <> d.id
                    and (o.status not in ('rejected', 'failed') or o.created_at > d.created_at))
  order by d.created_at;
$function$;
revoke all on function planning.einv_fix_targets(uuid) from public, anon, authenticated;

create or replace function planning.scan_einv_fix_resubmit(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  d einvoice.documents;
  dg jsonb;
  n_fix int; n_need int;
begin
  items := '[]'::jsonb;
  for d in select * from planning.einv_fix_targets(p_tenant) loop
    dg := planning.einv_diagnose(p_tenant, d.id);
    select count(*) filter (where p->>'fix' is not null), count(*) filter (where p->>'fix' is null) into n_fix, n_need
      from jsonb_array_elements(dg->'problems') p;
    items := items || jsonb_build_object(
      'key', 'einvfix:' || d.id, 'doc_id', d.id, 'status', d.status, 'environment', d.environment, 'flow', d.flow,
      'number', d.number, 'customer', d.customer_name, 'amount', d.total_incl, 'codes', dg->>'codes',
      'errors', (select coalesce(jsonb_agg(jsonb_build_object('code', x->>'code', 'plain', coalesce(x->>'plain', x->>'message'))), '[]'::jsonb)
                 from jsonb_array_elements(coalesce(d.errors, '[]'::jsonb)) x),
      'action', dg->>'action', 'problems', dg->'problems', 'buyer_fix', dg->'buyer_fix', 'customer_id', dg->>'customer_id',
      'invoice_id', dg->>'invoice_id',
      'title', 'E-invoice ' || coalesce(d.number, '') || ' ' || d.status || coalesce(' (' || nullif(dg->>'codes', '') || ')', ''),
      'why', case dg->>'action'
               when 'setup' then 'ZATCA did not accept the certificate. Onboarding has to be redone before anything can be resent.'
               when 'retry' then 'It failed to send for a temporary reason and the data checks pass. Approving puts it back in the send queue.'
               when 'fix_then_retry' then 'It failed to send and ' || n_need || ' field(s) still need a value.'
               else n_fix || ' field fix(es) can be applied from data already in Get-ly; ' || n_need
                    || ' need a value from you. ZATCA needs a new signed document, so it is issued again after the fixes.' end,
      'task', left(case dg->>'action' when 'setup' then 'Redo ZATCA onboarding (' || d.environment || ')'
                     else 'Fix and issue e-invoice ' || coalesce(d.number, '') || ' again' end, 200),
      'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 1);
  end loop;
  total := jsonb_array_length(items);
  title := case when total = 0 then 'No rejected or failed e-invoices' when total = 1 then '1 e-invoice to fix and resubmit'
                else total || ' e-invoices to fix and resubmit' end;
  summary := 'Rejected or failed e-invoices checked against the ZATCA field rules (buyer VAT number and national address, tax '
    || 'categories, exemption reasons, totals) and the errors returned. Approving applies the fixes Get-ly can make from your own '
    || 'data, resends failed ones through the send queue, and adds a to-do to issue rejected ones again. Nothing is marked accepted.';
  return next;
end;
$function$;
revoke all on function planning.scan_einv_fix_resubmit(uuid) from public, anon, authenticated;

create or replace function planning.approve_einv_fix_resubmit(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v planning.agent_proposals := planning.einv_agent_proposal(p_tenant, p_proposal, 'einv_fix_resubmit', true);
  it jsonb;
  d einvoice.documents;
  dg jsonb;
  b einvoice.buyers;
  fixed jsonb := '[]'::jsonb;
  requeued jsonb := '[]'::jsonb;
  skipped jsonb := '[]'::jsonb;
  todo jsonb := '[]'::jsonb;
  need text;
  tasks jsonb;
begin
  for it in select x from jsonb_array_elements(v.items) x where not (x->>'key' = any(coalesce(v.skipped, '{}'))) loop
    select * into d from planning.einv_fix_targets(p_tenant) t where t.id = (it->>'doc_id')::uuid;
    if d.id is null then
      skipped := skipped || jsonb_build_object('number', it->>'number', 'reason', 'No longer rejected or failed, or a newer document exists');
      continue;
    end if;
    dg := planning.einv_diagnose(p_tenant, d.id);   -- re-check now, never trust the stored proposal
    -- 1. derivable buyer fixes through the normal buyer save (same validation as the screen)
    if dg->'buyer_fix' <> '{}'::jsonb and dg->>'customer_id' is not null then
      select * into b from einvoice.buyers x where x.customer_id = (dg->>'customer_id')::uuid;
      begin
        perform einvoice.save_buyer(p_tenant, (dg->>'customer_id')::uuid,
          jsonb_strip_nulls(jsonb_build_object('country', coalesce(b.country, 'SA'), 'vat_number', b.vat_number, 'other_id', b.other_id,
            'other_id_scheme', b.other_id_scheme, 'name_ar', b.name_ar, 'street', b.street, 'building', b.building,
            'district', b.district, 'city', b.city, 'postal_code', b.postal_code)) || (dg->'buyer_fix'));
        fixed := fixed || jsonb_build_object('number', d.number, 'fields', dg->'buyer_fix');
      exception when others then
        skipped := skipped || jsonb_build_object('number', d.number, 'reason', 'Buyer fix not saved: ' || sqlerrm);
      end;
      dg := planning.einv_diagnose(p_tenant, d.id);
    end if;
    select string_agg((p->>'field') || ': ' || coalesce(p->>'needs', p->>'problem'), '; ') into need
      from jsonb_array_elements(dg->'problems') p where p->>'fix' is null;
    -- 2. resubmit
    if dg->>'action' = 'setup' then
      todo := todo || jsonb_build_object('key', it->>'key', 'task', left('Redo ZATCA onboarding (' || d.environment || ')', 200),
        'why', 'E-invoice ' || coalesce(d.number, '') || ' failed because ZATCA did not accept the certificate. Resend it after onboarding.',
        'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 1);
    elsif d.status = 'failed' and need is null and d.next_attempt_at <= now() then
      skipped := skipped || jsonb_build_object('number', d.number, 'reason', 'Already waiting in the send queue');
    elsif d.status = 'failed' and need is null then
      perform einvoice.retry_document(p_tenant, d.id);
      requeued := requeued || jsonb_build_object('number', d.number, 'doc_id', d.id, 'status', 'queued');
    elsif need is not null then
      todo := todo || jsonb_build_object('key', it->>'key', 'task', left('Fix e-invoice ' || coalesce(d.number, '') || ' then issue it again', 200),
        'why', left('Still needed: ' || need, 900), 'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 1);
    else
      todo := todo || jsonb_build_object('key', it->>'key', 'task', left('Issue e-invoice ' || coalesce(d.number, '') || ' again', 200),
        'why', 'All field checks now pass. ZATCA needs a new signed document: open the invoice and issue the e-invoice again.',
        'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 1);
    end if;
  end loop;
  tasks := planning.act_registry(p_tenant, todo, '{}', 'e-invoice fix');
  return jsonb_build_object('fixed', fixed, 'requeued', requeued, 'skipped', skipped, 'tasks', tasks->'tasks',
    'message', jsonb_array_length(fixed) || ' e-invoice(s) had buyer fields fixed, ' || jsonb_array_length(requeued)
      || ' put back in the send queue (not yet accepted). ' || (tasks->>'message')
      || case when jsonb_array_length(skipped) > 0 then ' ' || jsonb_array_length(skipped) || ' skipped.' else '' end);
end;
$function$;
revoke all on function planning.approve_einv_fix_resubmit(uuid, uuid) from public, anon;
grant execute on function planning.approve_einv_fix_resubmit(uuid, uuid) to authenticated;

---------------------------------------------------------------- 2. einv_mandate_check
-- What is set up for a country's e-invoicing (one row per setup found).
create or replace function planning.einv_setup(p_tenant uuid, p_country text)
returns table(scheme text, environment text, active boolean, cert_expires_at timestamptz, missing text[])
language sql
stable
security definer
set search_path to ''
as $function$
  select 'zatca', p.environment, p.status = 'active', p.cert_expires_at, array_remove(array[
      case when coalesce(p.vat_number, '') !~ '^3[0-9]{13}3$' then 'seller VAT number (15 digits, starts and ends with 3)' end,
      case when p.seller_id_scheme = 'CRN' and coalesce(p.seller_id, '') !~ '^[0-9]{10}$' then 'commercial registration number (10 digits)' end,
      case when coalesce(p.building, '') !~ '^[0-9]{4}$' then 'building number (4 digits)' end,
      case when coalesce(p.postal_code, '') !~ '^[0-9]{5}$' then 'postal code (5 digits)' end,
      case when nullif(btrim(coalesce(p.street, '')), '') is null or nullif(btrim(coalesce(p.district, '')), '') is null
             or nullif(btrim(coalesce(p.city, '')), '') is null then 'street, district and city' end,
      case when coalesce(p.seller_name_ar, '') !~ '[؀-ۿ]' then 'company name in Arabic' end], null)
  from einvoice.profiles p where p.tenant_id = p_tenant and p.scheme = 'zatca' and p_country = 'SA'
  union all
  select 'uae', coalesce(u.asp_environment, 'unknown'), u.trn is not null, null,
    array_remove(array[case when u.trn is null then 'TRN' end, case when u.asp is null then 'accredited service provider' end], null)
  from einvoice.uae_profiles u where u.tenant_id = p_tenant and p_country = 'AE'
  union all
  select 'ksef', k.environment, k.nip is not null, null, array_remove(array[case when k.nip is null then 'NIP' end], null)
  from einvoice.ksef_settings k where k.tenant_id = p_tenant and p_country = 'PL'
  union all
  select 'gst_irp', g.environment, g.enabled, null, array_remove(array[case when g.gstin is null then 'GSTIN' end], null)
  from einvoice.gst_settings g where g.tenant_id = p_tenant and p_country = 'IN'
  union all
  select 'myinvois', m.environment, m.enabled, null, array_remove(array[case when m.tin is null then 'TIN' end], null)
  from einvoice.my_settings m where m.tenant_id = p_tenant and p_country = 'MY'
  union all
  select 'fbr_di', f.environment, f.di_enabled, null, array_remove(array[case when f.seller_ntn is null then 'NTN' end], null)
  from einvoice.fbr_settings f where f.tenant_id = p_tenant and p_country = 'PK'
  union all
  select 'ppf', f.environment, f.siren is not null, null, array_remove(array[case when f.siren is null then 'SIREN' end], null)
  from einvoice.fr_profiles f where f.tenant_id = p_tenant and p_country = 'FR'
  union all
  select 'sdi', i.environment, i.vat_id is not null, null, array_remove(array[case when i.vat_id is null then 'Partita IVA' end], null)
  from einvoice.it_profiles i where i.tenant_id = p_tenant and p_country = 'IT'
  union all
  select dp.scheme, dp.environment, dp.status = 'active', null, '{}'::text[]
  from einvoice.direct_profiles dp join einvoice.schemes s on s.code = dp.scheme and s.country = p_country where dp.tenant_id = p_tenant
  union all
  select 'gateway:' || gs.provider, gs.environment, gs.enabled, null, '{}'::text[]
  from einvoice.gateway_settings gs where gs.tenant_id = p_tenant and upper(coalesce(gs.seller_country, '')) = p_country;
$function$;
revoke all on function planning.einv_setup(uuid, text) from public, anon, authenticated;

create or replace function planning.scan_einv_mandate_check(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c record;
  m jsonb;
  v_mandate text;
  v_from date;
  v_notice int;
  v_wave jsonb;
  v_due date;
  s record;
  n_setup int := 0;
  n_active int := 0;
begin
  items := '[]'::jsonb;
  select * into c from planning.einv_home_country(p_tenant);
  if c.country is null then
    items := jsonb_build_array(jsonb_build_object('key', 'mandate:no_country', 'kind', 'no_country',
      'title', 'No home country set, so the e-invoicing mandate cannot be checked',
      'why', 'Add your country so its e-invoicing rules are known.', 'task', 'Add your company''s country',
      'link', '/dashboard/countries', 'due_in_days', 7));
    total := 1; title := 'E-invoicing mandate: add your country first';
    summary := 'The e-invoicing mandate comes from the country pack of your home country.';
    return next; return;
  end if;
  m := c.pack->'einvoicing';
  v_mandate := coalesce(m->>'mandate', 'unknown');
  v_from := case when m->>'from' ~ '^\d{4}-\d{2}-\d{2}$' then (m->>'from')::date end;
  v_notice := coalesce(nullif(m->>'notice_months', '')::int, 6);

  if not c.verified then
    items := items || jsonb_build_object('key', 'mandate:not_verified:' || c.country, 'kind', 'not_verified',
      'title', 'Country pack not verified - check the ' || c.country_name || ' e-invoicing rules manually',
      'why', 'The ' || c.country_name || ' country pack is not verified, so Get-ly does not rely on its e-invoicing dates.',
      'task', 'Check the ' || c.country_name || ' e-invoicing mandate manually', 'link', '/dashboard/countries', 'due_in_days', 14);
  elsif v_mandate in ('live', 'phased', 'planned') then
    for s in select * from planning.einv_setup(p_tenant, c.country) loop
      n_setup := n_setup + 1;
      if s.active then n_active := n_active + 1; end if;
      if cardinality(s.missing) > 0 then
        items := items || jsonb_build_object('key', 'mandate:fields:' || s.scheme, 'kind', 'profile_fields', 'scheme', s.scheme,
          'missing', to_jsonb(s.missing),
          'title', upper(s.scheme) || ' profile is missing ' || cardinality(s.missing) || ' required field(s)',
          'why', 'Missing: ' || array_to_string(s.missing, ', ') || '. E-invoices are rejected without them.',
          'task', left('Complete the ' || upper(s.scheme) || ' e-invoicing profile: ' || array_to_string(s.missing, ', '), 200),
          'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 7);
      end if;
      if s.cert_expires_at is not null and s.cert_expires_at >= now() + interval '30 days' and s.cert_expires_at < now() + interval '90 days' then
        items := items || jsonb_build_object('key', 'mandate:cert:' || s.scheme || ':' || s.cert_expires_at::date, 'kind', 'certificate',
          'scheme', s.scheme, 'expires', s.cert_expires_at::date,
          'title', upper(s.scheme) || ' signing certificate expires ' || to_char(s.cert_expires_at, 'FMDD Mon YYYY'),
          'why', 'Invoices stop clearing after the certificate expires. Renewing early avoids a gap.',
          'task', 'Renew the ' || upper(s.scheme) || ' certificate before ' || to_char(s.cert_expires_at, 'FMDD Mon YYYY'),
          'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 14);
      end if;
    end loop;

    if c.country = 'SA' then
      -- the wave the company's own turnover falls in (same rule as the ZATCA readiness page)
      v_wave := (einvoice.zatca_readiness(p_tenant))::jsonb->'wave';
      v_due := coalesce(nullif(v_wave->>'deadline', ''), nullif(v_wave->>'start', ''))::date;
    end if;

    if v_mandate in ('live', 'phased') and (v_from is null or v_from <= current_date) and n_active = 0 then
      items := items || jsonb_build_object('key', 'mandate:not_set_up:' || c.country, 'kind', 'not_set_up', 'mandate', v_mandate,
        'from', v_from, 'wave', v_wave->'wave', 'deadline', v_due,
        'title', c.country_name || ' e-invoicing is ' || v_mandate || ' and nothing is set up',
        'why', coalesce(m->>'system', c.country_name || ' e-invoicing') || '. In force since '
               || coalesce(to_char(v_from, 'FMDD Mon YYYY'), 'an unknown date')
               || case when v_wave is not null then '; your turnover falls in wave ' || (v_wave->>'wave')
                      || coalesce(', deadline ' || to_char(v_due, 'FMDD Mon YYYY'), '') else '' end
               || case when v_mandate = 'phased' then '. It is phased in, so check whether it already applies to you.' else '.' end,
        'task', left('Set up ' || c.country_name || ' e-invoicing', 200), 'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 7);
    elsif v_mandate in ('live', 'phased') and n_active > 0
          and not exists (select 1 from planning.einv_setup(p_tenant, c.country) x where x.active and x.environment = 'production')
          and (c.country <> 'SA' or v_wave is not null) then
      items := items || jsonb_build_object('key', 'mandate:not_production:' || c.country, 'kind', 'not_production',
        'deadline', v_due,
        'title', c.country_name || ' e-invoicing is set up but not in production',
        'why', 'The mandate is ' || v_mandate || case when v_due is not null then ' and your deadline is ' || to_char(v_due, 'FMDD Mon YYYY') else '' end
               || '. Only production submissions count.',
        'task', left('Move ' || c.country_name || ' e-invoicing to production', 200), 'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 7);
    elsif v_mandate = 'planned' and v_from is not null and v_from <= current_date + make_interval(months => greatest(v_notice, 6) * 2) and n_active = 0 then
      items := items || jsonb_build_object('key', 'mandate:planned:' || c.country || ':' || v_from, 'kind', 'planned', 'from', v_from,
        'title', c.country_name || ' e-invoicing starts ' || to_char(v_from, 'FMDD Mon YYYY'),
        'why', coalesce(m->>'system', c.country_name || ' e-invoicing') || ' is planned from ' || to_char(v_from, 'FMDD Mon YYYY')
               || coalesce(' in ' || nullif(m->>'format', ''), '') || '. Nothing is set up yet.',
        'task', left('Plan ' || c.country_name || ' e-invoicing set-up before ' || to_char(v_from, 'FMDD Mon YYYY'), 200),
        'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 30);
    end if;
  end if;

  total := jsonb_array_length(items);
  title := case when total = 0 then 'E-invoicing set-up matches the ' || c.country_name || ' mandate'
                else total || ' e-invoicing gap(s) against the ' || c.country_name || ' mandate' end;
  summary := 'Your e-invoicing set-up compared with the ' || c.country_name || ' country pack (mandate: ' || v_mandate
    || coalesce(', from ' || to_char(v_from, 'FMDD Mon YYYY'), '') || '): scheme set up, required profile fields, production, '
    || 'and certificates expiring in the next 90 days. Approving adds a to-do per gap.';
  return next;
end;
$function$;
revoke all on function planning.scan_einv_mandate_check(uuid) from public, anon, authenticated;

create or replace function planning.approve_einv_mandate_check(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare v planning.agent_proposals := planning.einv_agent_proposal(p_tenant, p_proposal, 'einv_mandate_check', false);
begin
  return planning.act_registry(p_tenant, v.items, v.skipped, 'e-invoicing mandate');
end;
$function$;
revoke all on function planning.approve_einv_mandate_check(uuid, uuid) from public, anon;
grant execute on function planning.approve_einv_mandate_check(uuid, uuid) to authenticated;

---------------------------------------------------------------- 3. filing_calendar_watch
create or replace function planning.scan_filing_calendar_watch(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
begin
  select coalesce(jsonb_agg(x order by x->>'due', x->>'title'), '[]'::jsonb) into items from (
    -- key dates: tax, zakat, annual returns, accounts
    select jsonb_build_object('key', 'filewatch:kd:' || k.id || ':' || k.due_on, 'kind', 'key_date', 'key_date_id', k.id, 'due', k.due_on,
      'title', k.title || ' due ' || to_char(k.due_on, 'FMDD Mon'),
      'why', 'Due in ' || (k.due_on - current_date) || ' day(s) and nothing is prepared yet ('
             || case when k.title ~* 'zakat' then 'no zakat calculation for the year'
                     when k.kind = 'tax' then 'no draft tax return for the period'
                     else 'not marked done' end || ').',
      'task', left('Prepare: ' || k.title, 200),
      'link', case when k.title ~* 'zakat' then '/dashboard/accounting/zakat' when k.kind = 'tax' then '/dashboard/accounting/tax-returns'
                   else '/dashboard/grc' end,
      'due_in_days', greatest(k.due_on - current_date - 2, 0)) as x
    from grc.key_dates k
    where k.tenant_id = p_tenant and k.done_on is null and k.due_on between current_date and current_date + 14
      and (k.kind in ('tax', 'annual_return', 'accounts') or k.title ~* '(zakat|tax|vat|gst|return|filing)')
      and not (k.title ~* 'zakat' and exists (select 1 from accounting.zakat_calcs z where z.tenant_id = p_tenant
                 and z.period_end between k.due_on - 400 and k.due_on))
      and not (k.title !~* 'zakat' and k.kind = 'tax' and exists (select 1 from einvoice.tax_returns t where t.tenant_id = p_tenant
                 and t.period_to between k.due_on - 70 and k.due_on))
    union all
    -- payroll tax filings not ready
    select jsonb_build_object('key', 'filewatch:payroll:' || f.id || ':' || f.status, 'kind', 'payroll_filing', 'filing_id', f.id, 'due', f.due_date,
      'amount', f.amount_due,
      'title', coalesce(f.tax_type, 'Payroll filing') || ' ' || coalesce(f.jurisdiction, '') || ' ' || coalesce(f.period, '') || ' due ' || to_char(f.due_date, 'FMDD Mon'),
      'why', 'Payroll filing is still ' || f.status || ' and due in ' || (f.due_date - current_date) || ' day(s).',
      'task', left('Get payroll filing ready: ' || coalesce(f.tax_type, '') || ' ' || coalesce(f.period, ''), 200),
      'link', '/dashboard/hr/payroll', 'due_in_days', greatest(f.due_date - current_date - 2, 0))
    from payroll.tax_filings f
    where f.tenant_id = p_tenant and f.status in ('draft', 'overdue') and f.due_date <= current_date + 14
      and f.due_date >= current_date - 30
    union all
    -- simplified e-invoices waiting to be reported (24-hour rule); failed ones are in einvfail
    select jsonb_build_object('key', 'filewatch:einvreport:' || d.id, 'kind', 'einvoice_report', 'doc_id', d.id, 'due', d.report_by::date,
      'title', 'E-invoice ' || coalesce(d.number, '') || ' must be reported by ' || to_char(d.report_by, 'FMDD Mon HH24:MI'),
      'why', 'Simplified invoices must reach the tax authority within 24 hours. It is still ' || d.status || '.',
      'task', left('Check e-invoice ' || coalesce(d.number, '') || ' is reported', 200),
      'link', '/dashboard/accounting/e-invoicing', 'due_in_days', 0)
    from einvoice.documents d
    where d.tenant_id = p_tenant and d.flow = 'reporting' and d.status in ('queued', 'signing', 'submitting')
      and d.report_by <= now() + interval '14 days'
  ) q;
  total := jsonb_array_length(items);
  title := case when total = 0 then 'No filing deadline in the next 14 days without preparation'
                when total = 1 then '1 filing due soon with nothing prepared' else total || ' filings due soon with nothing prepared' end;
  summary := 'Tax, zakat, annual return and accounts dates on your key dates, payroll tax filings, and e-invoices waiting to be '
    || 'reported, due in the next 14 days with no draft or calculation ready. Approving adds a to-do for each. Nothing is filed.';
  return next;
end;
$function$;
revoke all on function planning.scan_filing_calendar_watch(uuid) from public, anon, authenticated;

create or replace function planning.approve_filing_calendar_watch(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare v planning.agent_proposals := planning.einv_agent_proposal(p_tenant, p_proposal, 'filing_calendar_watch', false);
begin
  return planning.act_registry(p_tenant, v.items, v.skipped, 'filing calendar');
end;
$function$;
revoke all on function planning.approve_filing_calendar_watch(uuid, uuid) from public, anon;
grant execute on function planning.approve_filing_calendar_watch(uuid, uuid) to authenticated;

---------------------------------------------------------------- 4. zakat_prep
-- Last completed fiscal year from the home country pack's fiscal_year_start ('MM-DD').
create or replace function planning.zakat_prep_year(p_tenant uuid)
returns table(period_start date, period_end date)
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_fys text;
  v_start date;
begin
  select cp.fiscal_year_start into v_fys from core.tenant_countries tc join core.country_packs cp on cp.code = tc.country
    where tc.tenant_id = p_tenant order by tc.is_home desc, tc.added_at limit 1;
  if coalesce(v_fys, '') !~ '^\d{2}-\d{2}$' then v_fys := '01-01'; end if;
  v_start := to_date(extract(year from current_date)::int || '-' || v_fys, 'YYYY-MM-DD');
  if v_start > current_date then v_start := (v_start - interval '1 year')::date; end if;
  -- v_start is the current year's start, so the last completed year ends the day before
  period_start := (v_start - interval '1 year')::date;
  period_end := v_start - 1;
  return next;
end;
$function$;
revoke all on function planning.zakat_prep_year(uuid) from public, anon, authenticated;

create or replace function planning.scan_zakat_prep(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c record;
  y record;
  v_note text;
  v_method text;
  v_applies boolean;
begin
  items := '[]'::jsonb;
  select * into c from planning.einv_home_country(p_tenant);
  v_note := c.pack->'corporate_tax'->>'note';
  v_applies := c.country = 'SA' or coalesce(v_note, '') ~* 'zakat';
  if c.country is not null and v_applies then
    select * into y from planning.zakat_prep_year(p_tenant);
    v_method := case when c.country = 'SA' and exists (select 1 from accounting.zakat_methods m where m.code = 'sa_zatca_company')
                     then 'sa_zatca_company' end;
    if not exists (select 1 from accounting.zakat_calcs z where z.tenant_id = p_tenant
                   and z.period_start <= y.period_end and z.period_end >= y.period_start and z.period_end >= y.period_end - 31) then
      if not c.verified or v_method is null then
        items := jsonb_build_array(jsonb_build_object('key', 'zakat:manual:' || y.period_end, 'kind', 'manual',
          'period_start', y.period_start, 'period_end', y.period_end, 'country', c.country,
          'pack_fields', jsonb_build_object('corporate_tax.note', v_note, 'corporate_tax.rate', c.pack->'corporate_tax'->'rate'),
          'title', 'Zakat for the year to ' || to_char(y.period_end, 'FMDD Mon YYYY') || ': prepare manually',
          'why', case when not c.verified then 'The ' || c.country_name || ' country pack is not verified'
                      else 'The ' || c.country_name || ' country pack mentions zakat (corporate_tax.note) but Get-ly has no zakat base method for it' end
                 || ', so no draft computation is prepared. Prepare it manually.',
          'task', left('Prepare zakat manually for the year to ' || to_char(y.period_end, 'FMDD Mon YYYY'), 200),
          'link', '/dashboard/accounting/zakat', 'due_in_days', 14));
      else
        items := jsonb_build_array(jsonb_build_object('key', 'zakat:draft:' || y.period_end, 'kind', 'draft_calc', 'method', v_method,
          'period_start', y.period_start, 'period_end', y.period_end, 'country', c.country,
          'pack_fields', jsonb_build_object('corporate_tax.note', v_note, 'corporate_tax.rate', c.pack->'corporate_tax'->'rate',
                                            'fiscal_year_start', (select cp.fiscal_year_start from core.country_packs cp where cp.code = c.country)),
          'base_lines', (select jsonb_path_query_array(m.config, '$.lines[*].key') from accounting.zakat_methods m where m.code = v_method),
          'title', 'Draft zakat base for the year to ' || to_char(y.period_end, 'FMDD Mon YYYY'),
          'why', 'The year has ended and there is no zakat calculation for it. The ' || c.country_name
                 || ' pack says: ' || coalesce(v_note, 'zakat applies') || ' Approving builds a draft from the ledger with the '
                 || (select m.name from accounting.zakat_methods m where m.code = v_method) || '. It is not filed or posted.',
          'task', left('Review draft zakat for the year to ' || to_char(y.period_end, 'FMDD Mon YYYY'), 200),
          'link', '/dashboard/accounting/zakat', 'due_in_days', 7));
      end if;
    end if;
  end if;
  total := jsonb_array_length(items);
  title := case when c.country is null then 'Zakat: no home country set'
                when not v_applies then 'Zakat does not apply to the ' || c.country_name || ' pack'
                when total = 0 then 'Zakat for the last year is already prepared'
                else items->0->>'title' end;
  summary := 'For companies in Saudi Arabia, or whose country pack mentions zakat: after the fiscal year ends, a draft zakat base '
    || 'computation from the ledger. Approving creates the draft only; finalising and filing stay with the owner.';
  return next;
end;
$function$;
revoke all on function planning.scan_zakat_prep(uuid) from public, anon, authenticated;

create or replace function planning.approve_zakat_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v planning.agent_proposals := planning.einv_agent_proposal(p_tenant, p_proposal, 'zakat_prep', true);
  it jsonb;
  made jsonb := '[]'::jsonb;
  todo jsonb := '[]'::jsonb;
  new_id uuid;
  z accounting.zakat_calcs;
  tasks jsonb;
begin
  for it in select x from jsonb_array_elements(v.items) x where not (x->>'key' = any(coalesce(v.skipped, '{}'))) loop
    if it->>'kind' = 'draft_calc' then
      if exists (select 1 from accounting.zakat_calcs c where c.tenant_id = p_tenant
                 and c.period_start = (it->>'period_start')::date and c.period_end = (it->>'period_end')::date) then
        continue;  -- already prepared since the proposal
      end if;
      new_id := accounting.zakat_calculate(p_tenant, null, jsonb_build_object('start', it->>'period_start', 'end', it->>'period_end',
        'method', it->>'method', 'note', 'Draft prepared by the zakat agent from the ledger. Review before finalising.'));
      select * into z from accounting.zakat_calcs c where c.id = new_id;
      made := made || jsonb_build_object('id', new_id, 'status', z.status, 'period_end', z.period_end, 'amount', z.zakat_due);
      todo := todo || jsonb_build_object('key', it->>'key', 'task', it->>'task',
        'why', 'Draft zakat calculation created. Check the base lines and adjustments, then finalise and file yourself.',
        'link', '/dashboard/accounting/zakat', 'due_in_days', 7);
    else
      todo := todo || it;
    end if;
  end loop;
  tasks := planning.act_registry(p_tenant, todo, '{}', 'zakat');
  return jsonb_build_object('created', made, 'tasks', tasks->'tasks',
    'message', jsonb_array_length(made) || ' draft zakat calculation(s) created. Nothing was finalised, filed or posted. ' || (tasks->>'message'));
end;
$function$;
revoke all on function planning.approve_zakat_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_zakat_prep(uuid, uuid) to authenticated;

---------------------------------------------------------------- registry
insert into planning.agent_registry (key, module, name, sensitivity) values
  ('einv_fix_resubmit', 'E-invoicing', 'Fix and resubmit e-invoices', 'owner'),
  ('einv_mandate_check', 'E-invoicing', 'E-invoicing mandate check', 'normal'),
  ('filing_calendar_watch', 'Tax', 'Filing deadlines watch', 'normal'),
  ('zakat_prep', 'Tax', 'Zakat preparation', 'owner')
on conflict do nothing;

notify pgrst, 'reload schema';
