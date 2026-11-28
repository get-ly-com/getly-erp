-- 1587: Tax checks on the Tax returns page.
-- One read-only function that looks across the company's own tax data and lists what needs fixing
-- before or after filing: return periods that ended without a filed return, filed returns whose
-- figures have changed since, a missing company tax number, and customers or suppliers on taxed
-- documents with no tax number. Rules only. No tax rate or amount is assumed anywhere: due dates
-- come from the company's country pack only when that pack is verified, and the return cycle comes
-- from the company's own last return first. Additive: no table, no change to existing objects.

create function einvoice.tax_checks(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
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
  -- Printed documents take the number from document branding only; settings and the e-invoicing
  -- profile hold copies that do not print.
  select nullif(btrim(b.tax_number), '') into v_printed from accounting.document_branding b where b.tenant_id = p_tenant;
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

revoke all on function einvoice.tax_checks(uuid) from public, anon;
grant execute on function einvoice.tax_checks(uuid) to authenticated;

notify pgrst, 'reload schema';
