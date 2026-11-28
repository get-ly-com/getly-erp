-- 1672: the open gaps from the UAE cleaning flow test (2026-11-28)
-- 1. Crews and workers without a Get-ly login can be field technicians (cleaners rarely have email).
-- 2. Printed documents fall back to the company tax number saved in accounting settings (signup now asks
--    for the TRN), labelled TRN for UAE companies.
-- 3. einvoice.tax_checks reads the number documents actually print (document_branding_core).
-- Plan VAT default and UAE WPS checks are frontend-only.
-- Additive. Undo: supabase/rollback/1672_crews_without_login_and_trn_down.sql

ALTER TABLE field.technicians ALTER COLUMN user_id DROP NOT NULL;
COMMENT ON COLUMN field.technicians.user_id IS 'Null for a crew or worker without a Get-ly login.';

CREATE OR REPLACE FUNCTION field.save_technician(p_tenant uuid, p_tech uuid, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := nullif(p_data->>'user_id', '')::uuid;
  v_name TEXT := btrim(coalesce(p_data->>'display_name', ''));
  v_van UUID := nullif(p_data->>'van_location_id', '')::uuid;
  v_days SMALLINT[] := ARRAY(SELECT DISTINCT x::smallint FROM jsonb_array_elements_text(coalesce(p_data->'work_days', '[1,2,3,4,5]')) x ORDER BY 1);
  v_start TIME := coalesce(nullif(p_data->>'work_start', '')::time, '08:00');
  v_end TIME := coalesce(nullif(p_data->>'work_end', '')::time, '17:00');
  van_name TEXT;
  saved UUID;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF v_name = '' THEN
    RAISE EXCEPTION 'Enter the technician''s name';
  END IF;
  IF v_end <= v_start THEN
    RAISE EXCEPTION 'The working day must end after it starts';
  END IF;
  IF v_van IS NOT NULL AND NOT EXISTS (SELECT 1 FROM inventory.locations WHERE id = v_van AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Stock location not found';
  END IF;
  IF v_van IS NULL AND coalesce((p_data->>'create_van')::boolean, false) THEN
    van_name := left('Van: ' || v_name, 76);
    IF EXISTS (SELECT 1 FROM inventory.locations WHERE tenant_id = p_tenant AND lower(name) = lower(van_name)) THEN
      van_name := van_name || ' ' || substr(gen_random_uuid()::text, 1, 3);
    END IF;
    v_van := inventory.save_location(p_tenant, NULL, van_name, true, false);
  END IF;

  IF p_tech IS NULL THEN
    -- No user = a crew or worker without a Get-ly login; managers dispatch and update their jobs
    IF v_user IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_user) THEN
      RAISE EXCEPTION 'Choose a team member';
    END IF;
    IF v_user IS NOT NULL AND EXISTS (SELECT 1 FROM field.technicians WHERE tenant_id = p_tenant AND user_id = v_user) THEN
      RAISE EXCEPTION 'That person is already a technician';
    END IF;
    INSERT INTO field.technicians (tenant_id, user_id, display_name, phone, skills, home_base, home_lat, home_lng,
      work_start, work_end, work_days, van_location_id, active)
    VALUES (p_tenant, v_user, v_name, nullif(btrim(coalesce(p_data->>'phone', '')), ''),
      field.clean_skills(ARRAY(SELECT jsonb_array_elements_text(coalesce(p_data->'skills', '[]')))),
      nullif(btrim(coalesce(p_data->>'home_base', '')), ''), nullif(p_data->>'home_lat', '')::numeric, nullif(p_data->>'home_lng', '')::numeric,
      v_start, v_end, v_days, v_van, coalesce((p_data->>'active')::boolean, true))
    RETURNING id INTO saved;
  ELSE
    UPDATE field.technicians SET display_name = v_name, phone = nullif(btrim(coalesce(p_data->>'phone', '')), ''),
      skills = field.clean_skills(ARRAY(SELECT jsonb_array_elements_text(coalesce(p_data->'skills', '[]')))),
      home_base = nullif(btrim(coalesce(p_data->>'home_base', '')), ''),
      home_lat = nullif(p_data->>'home_lat', '')::numeric, home_lng = nullif(p_data->>'home_lng', '')::numeric,
      work_start = v_start, work_end = v_end, work_days = v_days, van_location_id = v_van,
      active = coalesce((p_data->>'active')::boolean, true)
    WHERE id = p_tech AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN
      RAISE EXCEPTION 'Technician not found';
    END IF;
  END IF;
  RETURN saved;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.document_branding_core(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE b accounting.document_branding; ep record; v_defaults jsonb := accounting.document_option_defaults();
  v_opts jsonb := '{}'::jsonb; k text; v_addr text;
  v_settings_tax text := (SELECT nullif(btrim(s.tax_number), '') FROM accounting.settings s WHERE s.tenant_id = p_tenant);
  v_country text := (SELECT tp.code FROM accounting.tenant_packs tp WHERE tp.tenant_id = p_tenant AND tp.kind = 'country' ORDER BY tp.installed_at DESC LIMIT 1);
BEGIN
  SELECT * INTO b FROM accounting.document_branding WHERE tenant_id = p_tenant;
  SELECT p.seller_name, p.vat_number, p.seller_id, p.street, p.building, p.district, p.city, p.postal_code
    INTO ep FROM einvoice.profiles p WHERE p.tenant_id = p_tenant ORDER BY p.updated_at DESC NULLS LAST LIMIT 1;
  v_addr := nullif(concat_ws(', ', nullif(btrim(concat_ws(' ', ep.building, ep.street)), ''), ep.district,
    nullif(btrim(concat_ws(' ', ep.city, ep.postal_code)), '')), '');

  FOR k IN SELECT jsonb_object_keys(v_defaults) LOOP
    v_opts := v_opts || jsonb_build_object(k, (v_defaults->k) || coalesce(b.options->k, '{}'::jsonb));
  END LOOP;

  RETURN jsonb_build_object(
    'saved', b.tenant_id IS NOT NULL,
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'legal_name', coalesce(nullif(b.legal_name, ''), nullif(ep.seller_name, ''), (SELECT name FROM public.tenants WHERE id = p_tenant)),
    'address', coalesce(nullif(b.address, ''), v_addr),
    'tax_label', coalesce(b.tax_label, CASE WHEN v_country = 'AE' AND coalesce(nullif(ep.vat_number, ''), v_settings_tax) IS NOT NULL THEN 'TRN'
      WHEN ep.vat_number IS NOT NULL OR v_settings_tax IS NOT NULL THEN 'VAT number' ELSE 'Tax number' END),
    'tax_number', coalesce(nullif(b.tax_number, ''), nullif(ep.vat_number, ''), v_settings_tax),
    'registration_number', coalesce(nullif(b.registration_number, ''), nullif(ep.seller_id, '')),
    'phone', b.phone, 'email', b.email, 'website', b.website,
    'bank_details', b.bank_details, 'payment_terms', b.payment_terms, 'footer_note', b.footer_note,
    'accent_color', coalesce(b.accent_color, '#1f2937'),
    'logo_path', b.logo_path,
    'paper', coalesce(b.paper, 'A4'),
    'options', v_opts,
    'updated_at', b.updated_at);
END $function$;

CREATE OR REPLACE FUNCTION einvoice.tax_checks(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  checks jsonb := '[]'::jsonb;
  base text;
  n int;
  amt numeric;
  ex jsonb;
  v_country text;
  v_country_name text;
  v_verified boolean := false;
  v_due_days int;
  v_every text;
  v_months int;
  v_cycle_source text;
  v_latest einvoice.tax_returns;
  v_last_filed date;
  v_first_doc date;
  v_first_draft date;
  v_start date;
  v_anchor date;
  p_start date;
  p_end date;
  v_due date;
  guard int := 0;
  periods jsonb := '[]'::jsonb;
  overdue int := 0;
  ended int := 0;
  v_draft uuid;
  v_taxno text;
  v_printed text;
begin
  perform einvoice.require_viewer(p_tenant);
  base := accounting.base_currency(p_tenant);

  -- First taxed sale or purchase in the last two years (posted documents only)
  select least(
    (select min(coalesce(i.invoice_date, i.created_at::date)) from accounting.invoices i
      where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.tax_amount, 0) <> 0
        and coalesce(i.invoice_date, i.created_at::date) >= current_date - 730),
    (select min(b.bill_date) from accounting.bills b
      where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and coalesce(b.tax_amount, 0) <> 0
        and b.bill_date >= current_date - 730))
  into v_first_doc;

  -- Country: the home country, else the first one added. Due days only from a verified pack.
  select tc.country into v_country from core.tenant_countries tc
    where tc.tenant_id = p_tenant order by tc.is_home desc, tc.added_at limit 1;
  if v_country is not null then
    select cp.name, cp.tax_return_every, cp.tax_return_due_days,
           exists (select 1 from accounting.country_packs ap where ap.country = cp.code and ap.status = 'verified')
      into v_country_name, v_every, v_due_days, v_verified
    from core.country_packs cp where cp.code = v_country;
    if not coalesce(v_verified, false) then
      v_every := null;
      v_due_days := null;
    end if;
  end if;

  ---------------------------------------------------------------- 1. Return periods with no filed return
  select * into v_latest from einvoice.tax_returns t where t.tenant_id = p_tenant order by t.period_to desc limit 1;
  select max(t.period_to) into v_last_filed from einvoice.tax_returns t where t.tenant_id = p_tenant and t.status = 'filed';
  select min(t.period_from) into v_first_draft from einvoice.tax_returns t where t.tenant_id = p_tenant and t.status <> 'filed';

  if v_latest.id is not null then
    v_months := (extract(year from age(v_latest.period_to + 1, v_latest.period_from)) * 12
                 + extract(month from age(v_latest.period_to + 1, v_latest.period_from)))::int;
    if v_months in (1, 2, 3, 6, 12) and (v_latest.period_from + make_interval(months => v_months))::date = v_latest.period_to + 1 then
      v_cycle_source := 'last_return';
      v_anchor := v_latest.period_to + 1;
    else
      v_months := null;
    end if;
  end if;
  if v_months is null and v_every is not null then
    v_months := case v_every when 'month' then 1 when 'two_months' then 2 when 'quarter' then 3 else 12 end;
    v_cycle_source := 'country_pack';
    v_anchor := date_trunc('year', current_date)::date;
  end if;

  if v_months is null then
    checks := checks || jsonb_build_object('key', 'returns_due', 'title', 'Every ended period has a filed return',
      'status', 'info', 'count', 0,
      'finding', case when v_first_doc is null then 'No taxed sales or purchases in the last two years, so there is nothing to check yet.'
        when v_country is not null then 'The ' || coalesce(v_country_name, v_country) || ' country pack is not verified yet, so no return cycle or due date is assumed. Start your first return and the next periods will follow it.'
        else 'Start your first return, or add your country, so the return cycle is known.' end,
      'examples', '[]'::jsonb, 'link', '/dashboard/countries');
  else
    v_start := greatest(coalesce(v_last_filed + 1, least(v_first_doc, v_first_draft)), current_date - 730);
    if v_start is null then
      checks := checks || jsonb_build_object('key', 'returns_due', 'title', 'Every ended period has a filed return',
        'status', 'ok', 'count', 0, 'finding', 'No taxed sales or purchases since your last filed return.',
        'examples', '[]'::jsonb, 'link', null);
    else
      -- Line the periods up on the anchor, then walk to the one holding the start date
      p_start := v_anchor;
      while p_start > v_start and guard < 400 loop
        p_start := (p_start - make_interval(months => v_months))::date; guard := guard + 1;
      end loop;
      while (p_start + make_interval(months => v_months))::date <= v_start and guard < 400 loop
        p_start := (p_start + make_interval(months => v_months))::date; guard := guard + 1;
      end loop;
      guard := 0;
      loop
        p_end := (p_start + make_interval(months => v_months))::date - 1;
        exit when p_end >= current_date or guard >= 24;
        guard := guard + 1;
        if not exists (select 1 from einvoice.tax_returns t where t.tenant_id = p_tenant and t.status = 'filed'
                         and t.period_from <= p_end and t.period_to >= p_start) then
          v_due := case when v_due_days is not null then p_end + v_due_days end;
          select t.id into v_draft from einvoice.tax_returns t where t.tenant_id = p_tenant and t.status <> 'filed'
            and t.period_from <= p_end and t.period_to >= p_start order by t.period_from limit 1;
          ended := ended + 1;
          if v_due is not null and v_due < current_date then overdue := overdue + 1; end if;
          periods := periods || jsonb_build_object('from', p_start, 'to', p_end, 'due', v_due,
            'overdue', v_due is not null and v_due < current_date, 'draft_id', v_draft);
          v_draft := null;
        end if;
        p_start := p_end + 1;
      end loop;
      checks := checks || jsonb_build_object('key', 'returns_due', 'title', 'Every ended period has a filed return',
        'status', case when overdue > 0 then 'fail' when ended > 0 then 'review' else 'ok' end,
        'count', ended,
        'finding', case
          when ended = 0 then 'No period with taxed sales or purchases has ended without a filed return.'
          when overdue > 0 then overdue || ' ' || case when overdue = 1 then 'period is' else 'periods are' end
            || ' past the usual due date with no filed return.'
          else ended || ' ' || case when ended = 1 then 'period has' else 'periods have' end
            || ' ended with no filed return' || case when v_due_days is null then '.' else ', not yet due.' end end
          || case v_cycle_source when 'last_return' then ' Periods follow the length of your last return'
               else ' Periods follow the usual cycle for ' || v_country_name end
          || case when v_due_days is not null then ', due ' || v_due_days || ' days after the period ends (from the ' || v_country_name || ' country pack).'
               else '. Add your country to see due dates.' end
          || ' Check your own filing frequency with the tax office.',
        'examples', periods, 'link', null);
    end if;
  end if;

  ---------------------------------------------------------------- 2. Filed returns changed since filing
  select count(*), coalesce(jsonb_agg(jsonb_build_object('id', id, 'from', period_from, 'to', period_to, 'filed_on', filed_on,
           'difference', diff) order by period_to desc) filter (where true), '[]'::jsonb)
    into n, ex
  from (
    select t.id, t.period_from, t.period_to, t.filed_on,
      round(
        (select (x->>'vat')::numeric from jsonb_array_elements(
           accounting.vat_return(p_tenant, t.period_from, t.period_to, t.layout, t.corrections, t.credit_carried)->'boxes') x
          where x->>'box' = case t.layout when 'ksa_vat' then '13' else '9' end)
        - (select (x->>'vat')::numeric from jsonb_array_elements(t.filed_snapshot->'boxes') x
          where x->>'box' = case t.layout when 'ksa_vat' then '13' else '9' end), 2) as diff
    from (select * from einvoice.tax_returns t0 where t0.tenant_id = p_tenant and t0.status = 'filed'
          order by t0.period_to desc limit 12) t
  ) q where coalesce(abs(diff), 0) >= 0.01;
  checks := checks || jsonb_build_object('key', 'changed_after_filing', 'title', 'Filed returns still match the books',
    'status', case when n > 0 then 'fail' else 'ok' end, 'count', n,
    'finding', case when n > 0 then n || ' filed ' || case when n = 1 then 'return no longer matches' else 'returns no longer match' end
      || ' the ledger: entries in those periods were added or changed after filing. Put the difference in the corrections box of your next return, or file a correction if it is above your tax office''s limit.'
      else 'The last filed returns still match the ledger.' end,
    'examples', ex, 'link', null);

  ---------------------------------------------------------------- 3. Company tax number
  -- Printed documents (BrandedDocument) read accounting.document_branding_core, so check the same number they print.
  v_printed := nullif(btrim(accounting.document_branding_core(p_tenant)->>'tax_number'), '');
  select coalesce(nullif(btrim(s.tax_number), ''),
                  (select nullif(btrim(p.vat_number), '') from einvoice.profiles p where p.tenant_id = p_tenant
                     order by p.updated_at desc nulls last limit 1))
    into v_taxno
  from (select 1) one left join accounting.settings s on s.tenant_id = p_tenant;
  checks := checks || jsonb_build_object('key', 'own_tax_number', 'title', 'Your company tax number prints on your documents',
    'status', case when v_printed is not null then 'ok' when v_first_doc is not null then 'fail' when v_taxno is not null then 'review' else 'info' end,
    'count', case when v_printed is null then 1 else 0 end,
    'finding', case when v_printed is not null then 'Your tax number prints on your documents.'
      when v_taxno is not null then 'Your tax number is saved (in settings or for e-invoicing), but it is not in your document settings, so it does not print on your invoices.'
      when v_first_doc is not null then 'You charge or reclaim tax but no company tax number is saved, so it can''t print on your invoices.'
      else 'No company tax number saved. Add it once you are registered.' end,
    'examples', '[]'::jsonb, 'link', '/dashboard/setup/documents');

  ---------------------------------------------------------------- 4. Customers with no tax number on taxed invoices
  select count(*), coalesce(sum(tax), 0),
         coalesce(jsonb_agg(jsonb_build_object('name', name, 'documents', docs, 'tax', round(tax, 2)) order by tax desc) filter (where true), '[]'::jsonb)
    into n, amt, ex
  from (
    select coalesce(c.name, i.customer_name, 'No name') as name, count(*) as docs,
           sum(coalesce(i.tax_amount, 0) * coalesce(nullif(i.exchange_rate, 0), 1)) as tax
    from accounting.invoices i left join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.tax_amount, 0) <> 0
      and coalesce(i.invoice_date, i.created_at::date) >= current_date - 365
      and nullif(btrim(coalesce(c.tax_number, '')), '') is null
    group by 1
  ) q;
  checks := checks || jsonb_build_object('key', 'customer_tax_numbers', 'title', 'Business customers have a tax number',
    'status', case when n > 0 then 'review' else 'ok' end, 'count', n, 'impact', round(amt, 2),
    'finding', case when n > 0 then n || ' ' || case when n = 1 then 'customer' else 'customers' end
      || ' billed with tax in the last 12 months ' || case when n = 1 then 'has' else 'have' end
      || ' no tax number saved. If they are businesses, many tax offices expect their number on a full tax invoice. Ignore this for consumers.'
      else 'Every customer billed with tax in the last 12 months has a tax number.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/dashboard/accounting/customers');

  ---------------------------------------------------------------- 5. Suppliers with no tax number on taxed bills
  select count(*), coalesce(sum(tax), 0),
         coalesce(jsonb_agg(jsonb_build_object('name', name, 'documents', docs, 'tax', round(tax, 2)) order by tax desc) filter (where true), '[]'::jsonb)
    into n, amt, ex
  from (
    select coalesce(v.name, 'No supplier') as name, count(*) as docs,
           sum(coalesce(b.tax_amount, 0) * coalesce(nullif(b.exchange_rate, 0), 1)) as tax
    from accounting.bills b left join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant
    where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and coalesce(b.tax_amount, 0) <> 0
      and b.bill_date >= current_date - 365
      and nullif(btrim(coalesce(v.tax_number, '')), '') is null
    group by 1
  ) q;
  checks := checks || jsonb_build_object('key', 'supplier_tax_numbers', 'title', 'Suppliers you reclaim tax from have a tax number',
    'status', case when n > 0 then 'review' else 'ok' end, 'count', n, 'impact', round(amt, 2),
    'finding', case when n > 0 then n || ' ' || case when n = 1 then 'supplier' else 'suppliers' end
      || ' on bills with tax in the last 12 months ' || case when n = 1 then 'has' else 'have' end
      || ' no tax number saved. A reclaim is usually backed by a tax invoice showing the supplier''s number, so keep it on file.'
      else 'Every supplier on a taxed bill in the last 12 months has a tax number.' end,
    'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 5) z), 'link', '/dashboard/accounting/vendors');

  return jsonb_build_object(
    'base_currency', base,
    'country', v_country, 'country_name', v_country_name, 'country_verified', coalesce(v_verified, false),
    'cycle_months', v_months, 'cycle_source', v_cycle_source, 'due_days', v_due_days,
    'checks', checks);
end;
$function$;
