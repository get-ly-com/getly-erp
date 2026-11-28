-- 1653: Data quality per record type, where headline figures come from, and data governance.
-- Extends migration 932 (intelligence.book_checks = checks on the books) with checks on the records
-- themselves. Adds no tables and changes no data: everything is read from what already exists.
--   analytics.data_quality(p_tenant)          any member; money only for owner/admin/accountant (analytics.ceo_role)
--   analytics.figure_lineage(p_tenant, key)   owner/admin/accountant (CEO view audience)
--   analytics.data_governance(p_tenant)       owner/admin/accountant
-- Origin labels (sample / imported) read the same logs as 1634 core.record_origin:
--   accounting.sample_rows, demo_seed.rows, demo_seed.changes, public.switch_import_rows, accounting.migration_rows.
-- "Estimate" = a foreign-currency invoice or bill with no exchange rate (its value in base currency is guessed).

-- Internal helper: where a record came from. Not callable by users.
create or replace function analytics.dq_origin(p_tenant uuid, p_tbl regclass, p_kind text, p_id uuid)
returns text
language sql
stable
security definer
set search_path to ''
as $function$
  select case
    when exists (select 1 from accounting.sample_rows s where s.tenant_id = p_tenant and s.kind = p_kind and s.ref_id = p_id)
      or exists (select 1 from demo_seed.rows d where d.tenant_id = p_tenant and d.tbl = p_tbl and d.row_id = p_id::text)
      or exists (select 1 from demo_seed.changes d where d.tenant_id = p_tenant and d.tbl = p_tbl and d.row_id = p_id::text)
      then 'sample'
    when exists (select 1 from public.switch_import_rows ir join public.switch_imports si on si.id = ir.import_id
                  where si.tenant_id = p_tenant and si.undone_at is null and ir.row_id = p_id and ir.kind = p_kind)
      or exists (select 1 from accounting.migration_rows mr join accounting.migration_batches mb on mb.id = mr.batch_id
                  where mb.tenant_id = p_tenant and mr.record_id = p_id and mb.rolled_back_at is null)
      then 'imported'
  end
$function$;

-- 1. Data quality per key record type. Every check is a rule on real columns; score = share of records with no issue.
create or replace function analytics.data_quality(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text := access.base_role(p_tenant, (select auth.uid()));
  v_fin boolean;
  v_email text := '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]{2,}$';
  v_country text;
  v_out jsonb;
begin
  if (select auth.uid()) is null or v_role is null then
    raise exception 'Not found' using errcode = '42501';
  end if;
  v_fin := v_role in ('owner','admin','accountant') and access.gate(p_tenant, 'accounting.view') <> 'deny';
  v_country := intelligence.company_country(p_tenant);

  with rows_ as (
    -- customers
    select 'customers' ent, c.id, coalesce(nullif(trim(c.name), ''), '(no name)') label, '/dashboard/accounting/customers' link,
           'accounting.customers'::regclass tbl, 'customer' kind, null::numeric amt,
           array_remove(array[
             case when coalesce(trim(c.name), '') = '' then 'Name is missing' end,
             case when coalesce(trim(c.email), '') = '' and coalesce(trim(c.phone), '') = '' then 'No email or phone' end,
             case when coalesce(trim(c.email), '') <> '' and trim(c.email) !~* v_email then 'Email is not valid' end,
             case when coalesce(trim(c.name), '') <> '' and exists (select 1 from accounting.customers x where x.tenant_id = p_tenant and x.id <> c.id and lower(trim(x.name)) = lower(trim(c.name))) then 'Same name as another customer' end,
             case when coalesce(trim(c.email), '') <> '' and exists (select 1 from accounting.customers x where x.tenant_id = p_tenant and x.id <> c.id and lower(trim(x.email)) = lower(trim(c.email))) then 'Same email as another customer' end,
             case when coalesce(trim(c.tax_number), '') <> '' and exists (select 1 from accounting.customers x where x.tenant_id = p_tenant and x.id <> c.id and upper(regexp_replace(x.tax_number, '[^0-9A-Za-z]', '', 'g')) = upper(regexp_replace(c.tax_number, '[^0-9A-Za-z]', '', 'g'))) then 'Same tax number as another customer' end,
             case when coalesce(c.is_active, true) and c.created_at < now() - interval '365 days'
                   and not exists (select 1 from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = c.id and coalesce(i.invoice_date, i.created_at::date) > current_date - 365) then 'Active but no invoice in 12 months' end
           ], null) issues
      from accounting.customers c where c.tenant_id = p_tenant
    union all
    -- suppliers
    select 'suppliers', v.id, coalesce(nullif(trim(v.name), ''), '(no name)'), '/dashboard/accounting/vendors', 'accounting.vendors'::regclass, 'vendor', null,
           array_remove(array[
             case when coalesce(trim(v.name), '') = '' then 'Name is missing' end,
             case when coalesce(trim(v.email), '') = '' and coalesce(trim(v.phone), '') = '' then 'No email or phone' end,
             case when coalesce(trim(v.email), '') <> '' and trim(v.email) !~* v_email then 'Email is not valid' end,
             case when coalesce(trim(v.name), '') <> '' and exists (select 1 from accounting.vendors x where x.tenant_id = p_tenant and x.id <> v.id and lower(trim(x.name)) = lower(trim(v.name))) then 'Same name as another supplier' end,
             case when coalesce(trim(v.email), '') <> '' and exists (select 1 from accounting.vendors x where x.tenant_id = p_tenant and x.id <> v.id and lower(trim(x.email)) = lower(trim(v.email))) then 'Same email as another supplier' end,
             case when coalesce(trim(v.tax_number), '') <> '' and exists (select 1 from accounting.vendors x where x.tenant_id = p_tenant and x.id <> v.id and upper(regexp_replace(x.tax_number, '[^0-9A-Za-z]', '', 'g')) = upper(regexp_replace(v.tax_number, '[^0-9A-Za-z]', '', 'g'))) then 'Same tax number as another supplier' end,
             case when coalesce(v.is_active, true) and v.created_at < now() - interval '365 days'
                   and not exists (select 1 from accounting.bills b where b.tenant_id = p_tenant and b.vendor_id = v.id and b.bill_date > current_date - 365) then 'Active but no bill in 12 months' end
           ], null)
      from accounting.vendors v where v.tenant_id = p_tenant
    union all
    -- stock items
    select 'items', it.id, coalesce(nullif(trim(it.name), ''), coalesce(it.sku, '(no name)')), '/dashboard/inventory', 'inventory.items'::regclass, 'item', null,
           array_remove(array[
             case when coalesce(trim(it.name), '') = '' then 'Name is missing' end,
             case when coalesce(trim(it.sku), '') = '' then 'SKU is missing' end,
             case when coalesce(trim(it.sku), '') <> '' and exists (select 1 from inventory.items x where x.tenant_id = p_tenant and x.id <> it.id and lower(trim(x.sku)) = lower(trim(it.sku))) then 'Same SKU as another item' end,
             case when coalesce(trim(it.barcode), '') <> '' and exists (select 1 from inventory.items x where x.tenant_id = p_tenant and x.id <> it.id and trim(x.barcode) = trim(it.barcode)) then 'Same barcode as another item' end,
             case when it.vendor_id is not null and not exists (select 1 from accounting.vendors x where x.id = it.vendor_id and x.tenant_id = p_tenant) then 'Supplier record no longer exists' end,
             case when it.category_id is not null and not exists (select 1 from inventory.categories x where x.id = it.category_id and x.tenant_id = p_tenant) then 'Category no longer exists' end,
             case when coalesce(it.updated_at, it.created_at) < now() - interval '365 days' then 'Not updated in 12 months' end
           ], null)
      from inventory.items it where it.tenant_id = p_tenant
    union all
    -- current employees
    select 'employees', e.id, coalesce(nullif(trim(concat_ws(' ', e.first_name, e.last_name)), ''), '(no name)'), '/dashboard/hr/employee/' || e.id, 'hr.employees'::regclass, 'employee', null,
           array_remove(array[
             case when coalesce(trim(e.first_name), '') = '' or coalesce(trim(e.last_name), '') = '' then 'First or last name is missing' end,
             case when e.start_date is null then 'Start date is missing' end,
             case when coalesce(trim(e.email), '') = '' then 'Email is missing' end,
             case when coalesce(trim(e.email), '') <> '' and trim(e.email) !~* v_email then 'Email is not valid' end,
             case when coalesce(trim(e.email), '') <> '' and exists (select 1 from hr.employees x where x.tenant_id = p_tenant and x.id <> e.id and lower(trim(x.email)) = lower(trim(e.email))) then 'Same email as another employee' end,
             case when e.department_id is not null and not exists (select 1 from hr.departments x where x.id = e.department_id and x.tenant_id = p_tenant) then 'Department no longer exists' end,
             case when e.manager_id is not null and not exists (select 1 from hr.employees x where x.id = e.manager_id and x.tenant_id = p_tenant and (x.end_date is null or x.end_date > current_date)) then 'Manager has left or no longer exists' end
           ], null)
      from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date > current_date)
    union all
    -- chart of accounts
    select 'accounts', a.id, coalesce(nullif(trim(concat_ws(' ', a.code, a.name)), ''), '(no name)'), '/dashboard/accounting/accounts', 'accounting.accounts'::regclass, 'account', null,
           array_remove(array[
             case when coalesce(trim(a.code), '') = '' then 'Code is missing' end,
             case when coalesce(trim(a.name), '') = '' then 'Name is missing' end,
             case when a.type is null or a.type not in ('asset','liability','equity','revenue','expense') then 'Account type is not valid' end,
             case when coalesce(trim(a.code), '') <> '' and exists (select 1 from accounting.accounts x where x.tenant_id = p_tenant and x.id <> a.id and trim(x.code) = trim(a.code)) then 'Same code as another account' end,
             case when not coalesce(a.is_active, true) and exists (select 1 from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
                                                                 where l.tenant_id = p_tenant and l.account_id = a.id and je.entry_date > current_date - 90) then 'Inactive but used in the last 90 days' end
           ], null)
      from accounting.accounts a where a.tenant_id = p_tenant
    union all
    -- invoices (not void)
    select 'invoices', i.id, coalesce(i.invoice_number, '(no number)') || coalesce(' · ' || i.customer_name, ''), '/dashboard/accounting/invoice/' || i.id, 'accounting.invoices'::regclass, 'invoice',
           greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0),
           array_remove(array[
             case when i.customer_id is null then 'Not linked to a customer record' end,
             case when i.customer_id is not null and not exists (select 1 from accounting.customers x where x.id = i.customer_id and x.tenant_id = p_tenant) then 'Customer record no longer exists' end,
             case when coalesce(trim(i.customer_email), '') <> '' and trim(i.customer_email) !~* v_email then 'Customer email is not valid' end,
             case when i.due_date is null and i.status not in ('draft') then 'No due date' end,
             case when coalesce(trim(i.invoice_number), '') <> '' and exists (select 1 from accounting.invoices x where x.tenant_id = p_tenant and x.id <> i.id and x.status <> 'void' and x.invoice_number = i.invoice_number) then 'Same number as another invoice' end,
             case when i.status = 'draft' and i.created_at < now() - interval '30 days' then 'Draft for over 30 days' end
           ], null)
      from accounting.invoices i where i.tenant_id = p_tenant and i.status <> 'void'
    union all
    -- bills (not void)
    select 'bills', b.id, coalesce(b.bill_number, b.vendor_ref, '(no number)'), '/dashboard/accounting/bills', 'accounting.bills'::regclass, 'bill',
           greatest(b.amount - coalesce(b.amount_paid, 0), 0),
           array_remove(array[
             case when b.vendor_id is null then 'Not linked to a supplier' end,
             case when b.vendor_id is not null and not exists (select 1 from accounting.vendors x where x.id = b.vendor_id and x.tenant_id = p_tenant) then 'Supplier record no longer exists' end,
             case when coalesce(trim(b.bill_number), '') = '' and coalesce(trim(b.vendor_ref), '') = '' then 'No bill number or supplier reference' end,
             case when b.due_date is null and b.status not in ('draft') then 'No due date' end,
             case when coalesce(trim(b.vendor_ref), '') <> '' and exists (select 1 from accounting.bills x where x.tenant_id = p_tenant and x.id <> b.id and x.status <> 'void' and x.vendor_id is not distinct from b.vendor_id and x.vendor_ref = b.vendor_ref) then 'Same supplier reference as another bill' end,
             case when b.status = 'draft' and b.created_at < now() - interval '30 days' then 'Draft for over 30 days' end
           ], null)
      from accounting.bills b where b.tenant_id = p_tenant and b.status <> 'void'
  ), rows2 as (
    select r.*, analytics.dq_origin(p_tenant, r.tbl, r.kind, r.id) origin from rows_ r
  ), ents(ent, label, ord) as (
    values ('customers','Customers',1), ('suppliers','Suppliers',2), ('items','Stock items',3), ('employees','Current employees',4),
           ('accounts','Chart of accounts',5), ('invoices','Invoices',6), ('bills','Bills',7)
  ), per as (
    select e.ent, e.label, e.ord,
           count(r.id) total,
           count(r.id) filter (where cardinality(r.issues) = 0) passing,
           count(r.id) filter (where r.origin = 'sample') sample,
           count(r.id) filter (where r.origin = 'imported') imported,
           coalesce((select jsonb_object_agg(iss, n) from (select u.iss, count(*) n from rows2 r2, unnest(r2.issues) u(iss) where r2.ent = e.ent group by u.iss) z), '{}'::jsonb) checks,
           coalesce((select jsonb_agg(f) from (
              select jsonb_strip_nulls(jsonb_build_object('id', r3.id, 'label', r3.label, 'link', r3.link, 'issues', to_jsonb(r3.issues),
                       'origin', r3.origin,
                       'amount', case when v_fin then round(r3.amt, 2) end)) f
                from rows2 r3 where r3.ent = e.ent and cardinality(r3.issues) > 0
               order by cardinality(r3.issues) desc, r3.label limit 50) q), '[]'::jsonb) failing
      from ents e left join rows2 r on r.ent = e.ent
     group by e.ent, e.label, e.ord
  )
  select jsonb_build_object(
    'score', case when sum(total) > 0 then round(100.0 * sum(passing) / sum(total), 1) end,
    'records', sum(total), 'passing', sum(passing),
    'money_visible', v_fin,
    'base', case when v_fin then accounting.base_currency(p_tenant) end,
    'tax_check', 'Tax number format is not checked: the ' || coalesce(v_country, 'company') || ' country pack has no tax-number pattern. Duplicate tax numbers are checked.',
    'entities', jsonb_agg(jsonb_build_object('key', ent, 'label', label, 'total', total, 'passing', passing, 'sample', sample, 'imported', imported,
                  'score', case when total > 0 then round(100.0 * passing / total, 1) end,
                  'checks', checks, 'failing', failing) order by ord),
    'checked_at', now())
    into v_out
    from per;
  return v_out;
end;
$function$;

-- 2. Lineage: where a headline figure comes from, with the documents behind it and how much is sample, imported or estimated.
create or replace function analytics.figure_lineage(p_tenant uuid, p_metric text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text := analytics.ceo_role(p_tenant);
  v_base text := accounting.base_currency(p_tenant);
  v_asof date;
  v_snap jsonb;
  v_ceo numeric;
  v_val numeric;
  v_out jsonb;
  v_rev numeric; v_cogs numeric;
begin
  if p_metric not in ('revenue_30d','cash_balance','ar_outstanding','ap_outstanding','gross_margin_90d') then
    raise exception 'Unknown figure %', p_metric using errcode = '22023';
  end if;
  select s.snapshot_date, s.metrics into v_asof, v_snap
    from intelligence.company_snapshots s where s.company_id = p_tenant order by s.snapshot_date desc limit 1;
  v_asof := coalesce(v_asof, current_date);

  if p_metric in ('revenue_30d','cash_balance','gross_margin_90d') then
    with lines as (
      select l.entry_id, l.account_id, a.code, a.name, a.type,
             case when p_metric = 'cash_balance' then l.debit - l.credit
                  when a.type = 'revenue' then l.credit - l.debit
                  else -(l.debit - l.credit) end amt   -- gross margin: cost of goods counts against
        from accounting.journal_lines l
        join accounting.journal_entries je on je.id = l.entry_id
        join accounting.accounts a on a.id = l.account_id
       where l.tenant_id = p_tenant
         and case p_metric
               when 'revenue_30d' then a.type = 'revenue' and je.entry_date > v_asof - 30 and je.entry_date <= v_asof
               when 'cash_balance' then a.is_cash and je.entry_date <= v_asof
               else je.entry_date > current_date - 90
                    and (a.type = 'revenue' or (a.type = 'expense' and (a.name ilike '%cost of goods%' or a.name ilike '%cost of sales%')))
             end
    ), ent as (
      select je.id, je.entry_number, je.entry_date, je.source_type, je.source_id, je.memo, sum(x.amt) amt,
             coalesce(
               analytics.dq_origin(p_tenant, 'accounting.journal_entries'::regclass, 'journal', je.id),
               case when je.source_type in ('invoice','invoice_cost') then analytics.dq_origin(p_tenant, 'accounting.invoices'::regclass, 'invoice', je.source_id)
                    when je.source_type = 'bill' then analytics.dq_origin(p_tenant, 'accounting.bills'::regclass, 'bill', je.source_id) end,
               case when exists (select 1 from accounting.migration_batches mb where mb.tenant_id = p_tenant and mb.entry_id = je.id and mb.rolled_back_at is null)
                      or exists (select 1 from public.switch_imports si where si.tenant_id = p_tenant and si.opening_entry_id = je.id and si.undone_at is null) then 'imported' end,
               case when je.source_type in ('invoice','invoice_cost') and exists (select 1 from accounting.invoices i where i.id = je.source_id and i.tenant_id = p_tenant
                         and i.currency is not null and i.currency <> v_base and (i.exchange_rate is null or i.base_amount is null)) then 'estimate'
                    when je.source_type = 'bill' and exists (select 1 from accounting.bills b where b.id = je.source_id and b.tenant_id = p_tenant
                         and b.currency is not null and b.currency <> v_base and (b.exchange_rate is null or b.base_amount is null)) then 'estimate' end,
               'own') origin
        from lines x join accounting.journal_entries je on je.id = x.entry_id
       group by je.id, je.entry_number, je.entry_date, je.source_type, je.source_id, je.memo
    )
    select jsonb_build_object(
      'accounts', coalesce((select jsonb_agg(jsonb_build_object('code', code, 'name', name, 'type', type, 'amount', round(s, 2)) order by abs(s) desc)
                    from (select code, name, type, sum(amt) s from lines group by account_id, code, name, type) q), '[]'::jsonb),
      'documents', coalesce((select jsonb_agg(d) from (
                    select jsonb_strip_nulls(jsonb_build_object('entry', entry_number, 'date', entry_date, 'source', source_type,
                             'link', case when source_type in ('invoice','invoice_cost') then '/dashboard/accounting/invoice/' || source_id
                                          when source_type = 'bill' then '/dashboard/accounting/bills' else '/dashboard/accounting/ledger' end,
                             'memo', memo, 'amount', round(amt, 2), 'origin', origin)) d
                      from ent order by abs(amt) desc limit 100) q), '[]'::jsonb),
      'document_count', (select count(*) from ent),
      'origin_split', coalesce((select jsonb_object_agg(origin, round(s, 2)) from (select origin, sum(amt) s from ent group by origin) q), '{}'::jsonb),
      'total', (select round(coalesce(sum(amt), 0), 2) from lines),
      'rev', (select coalesce(sum(amt), 0) from lines where type = 'revenue'),
      'cogs', (select coalesce(-sum(amt), 0) from lines where type = 'expense'))
      into v_out;
    if p_metric = 'gross_margin_90d' then
      v_rev := (v_out->>'rev')::numeric; v_cogs := (v_out->>'cogs')::numeric;
      v_val := round((v_rev - v_cogs) / nullif(v_rev, 0) * 100, 1);
      v_ceo := (intelligence.fin_metrics(p_tenant)->>'gross_margin_90d')::numeric;
    else
      v_val := (v_out->>'total')::numeric;
      v_ceo := (v_snap->>p_metric)::numeric;
    end if;
  else
    -- receivables / payables: open documents now
    with docs as (
      select i.id, i.invoice_number ref, i.customer_name who, i.due_date,
             greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0) amt,
             coalesce(analytics.dq_origin(p_tenant, 'accounting.invoices'::regclass, 'invoice', i.id),
                      case when i.currency is not null and i.currency <> v_base and (i.exchange_rate is null or i.base_amount is null) then 'estimate' end, 'own') origin,
             '/dashboard/accounting/invoice/' || i.id link
        from accounting.invoices i where p_metric = 'ar_outstanding' and i.tenant_id = p_tenant and i.status in ('sent','partial')
      union all
      select b.id, coalesce(b.bill_number, b.vendor_ref), (select v.name from accounting.vendors v where v.id = b.vendor_id), b.due_date,
             greatest(b.amount - coalesce(b.amount_paid, 0), 0),
             coalesce(analytics.dq_origin(p_tenant, 'accounting.bills'::regclass, 'bill', b.id),
                      case when b.currency is not null and b.currency <> v_base and (b.exchange_rate is null or b.base_amount is null) then 'estimate' end, 'own'),
             '/dashboard/accounting/bills'
        from accounting.bills b where p_metric = 'ap_outstanding' and b.tenant_id = p_tenant and b.status in ('open','partial')
    )
    select jsonb_build_object(
      'accounts', '[]'::jsonb,
      'documents', coalesce((select jsonb_agg(d) from (
                    select jsonb_strip_nulls(jsonb_build_object('ref', ref, 'who', who, 'due', due_date, 'amount', round(amt, 2), 'origin', origin, 'link', link)) d
                      from docs where amt > 0 order by amt desc limit 100) q), '[]'::jsonb),
      'document_count', (select count(*) from docs where amt > 0),
      'origin_split', coalesce((select jsonb_object_agg(origin, round(s, 2)) from (select origin, sum(amt) s from docs group by origin having sum(amt) > 0) q), '{}'::jsonb),
      'total', (select round(coalesce(sum(amt), 0), 2) from docs))
      into v_out;
    v_val := (v_out->>'total')::numeric;
    v_ceo := (v_snap->>p_metric)::numeric;
  end if;

  return jsonb_strip_nulls(jsonb_build_object(
    'metric', p_metric,
    'label', case p_metric when 'revenue_30d' then 'Sales, last 30 days' when 'cash_balance' then 'Cash'
                           when 'ar_outstanding' then 'Customers owe you' when 'ap_outstanding' then 'You owe suppliers'
                           else 'Gross margin, last 90 days (%)' end,
    'base', v_base,
    'as_of', case when p_metric = 'gross_margin_90d' or p_metric like 'a%_outstanding' then current_date else v_asof end,
    'value', v_val,
    'ceo_figure', v_ceo,
    'matches', case when v_ceo is null then null else v_val = v_ceo end,
    'tables', case when p_metric in ('ar_outstanding') then '["accounting.invoices"]'::jsonb
                   when p_metric in ('ap_outstanding') then '["accounting.bills"]'::jsonb
                   else '["accounting.journal_lines","accounting.journal_entries","accounting.accounts"]'::jsonb end,
    'filters', case p_metric
       when 'revenue_30d' then 'Ledger lines on revenue accounts, credit minus debit, dated after ' || (v_asof - 30) || ' up to ' || v_asof
       when 'cash_balance' then 'Ledger lines on accounts marked as cash or bank, debit minus credit, dated up to ' || v_asof
       when 'gross_margin_90d' then '(Revenue minus cost of goods or cost of sales accounts) / revenue, ledger lines dated after ' || (current_date - 90)
       when 'ar_outstanding' then 'Invoices with status sent or partial: amount minus paid minus credited'
       else 'Bills with status open or partial: amount minus paid' end,
    'note', case when v_ceo is not null and v_val <> v_ceo and p_metric <> 'gross_margin_90d'
                 then 'The CEO view figure was saved on ' || v_asof || '; records have changed since. Refresh the CEO view to update it.' end,
    'accounts', v_out->'accounts', 'documents', v_out->'documents', 'document_count', v_out->'document_count',
    'origin_split', v_out->'origin_split'));
end;
$function$;

-- 3. Governance per record type: retention rules (grc), who may export (Access Brain), export and deletion logs.
create or replace function analytics.data_governance(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object(
    'entities', (select jsonb_agg(jsonb_build_object(
      'key', e.ent, 'label', e.label, 'export_permission', e.perm,
      'retention', coalesce((select jsonb_agg(jsonb_build_object('record_type', r.record_type, 'period', r.period_value || ' ' || r.period_unit,
                      'trigger', r.trigger_event, 'end_action', r.end_action, 'legal_hold', r.legal_hold, 'review_on', r.review_on))
                    from grc.retention_schedule r where r.tenant_id = p_tenant
                     and (r.record_type ~* e.rx or coalesce(r.category, '') ~* e.rx)), '[]'::jsonb),
      'can_export', coalesce((select jsonb_agg(jsonb_build_object('email', u.email, 'role', m.role, 'why', d->>'why') order by m.role, u.email)
                    from public.tenant_members m join auth.users u on u.id = m.user_id
                    cross join lateral (select access.decide(p_tenant, m.user_id, e.perm) d) z
                   where m.tenant_id = p_tenant and (d->>'allowed')::boolean), '[]'::jsonb),
      'exports', jsonb_build_object(
          'count', (select count(*) from accounting.data_exports x where x.tenant_id = p_tenant and e.tbl = any(x.tables)),
          'recent', coalesce((select jsonb_agg(jsonb_build_object('at', at, 'by', who, 'format', fmt, 'rows', n)) from (
                       select x.created_at at, x.user_email who, x.format fmt, x.row_count n from accounting.data_exports x
                        where x.tenant_id = p_tenant and e.tbl = any(x.tables) order by x.created_at desc limit 5) q), '[]'::jsonb)),
      'deletions', jsonb_build_object(
          'count', (select count(*) from accounting.audit_log a where a.tenant_id = p_tenant and a.action = 'delete' and coalesce(a.schema_name, split_part(e.tbl, '.', 1)) || '.' || a.table_name = e.tbl),
          'recent', coalesce((select jsonb_agg(jsonb_build_object('at', at, 'by', who, 'record', lbl)) from (
                       select a.created_at at, a.user_email who, a.label lbl from accounting.audit_log a
                        where a.tenant_id = p_tenant and a.action = 'delete' and coalesce(a.schema_name, split_part(e.tbl, '.', 1)) || '.' || a.table_name = e.tbl
                        order by a.created_at desc limit 5) q), '[]'::jsonb))
      ) order by e.ord)
      from (values
        ('customers','Customers','accounting.customers','accounting.export','customer|client',1),
        ('suppliers','Suppliers','accounting.vendors','accounting.export','supplier|vendor|purchas',2),
        ('items','Stock items','inventory.items','inventory.export','stock|inventor|item',3),
        ('employees','Employees','hr.employees','hr.export','employee|personnel|staff|payroll|hr',4),
        ('accounts','Chart of accounts','accounting.accounts','accounting.export','ledger|accounting|financial|book',5),
        ('invoices','Invoices','accounting.invoices','accounting.export','invoice|sales|financial|accounting',6),
        ('bills','Bills','accounting.bills','accounting.export','bill|purchase|payable|financial|accounting',7)
      ) e(ent, label, tbl, perm, rx, ord)),
    'disposals_logged', (select count(*) from grc.retention_disposals d where d.tenant_id = p_tenant),
    'log_sources', jsonb_build_object('exports', 'accounting.data_exports (full-company exports from Settings)',
                                      'deletions', 'accounting.audit_log (change log, delete rows)',
                                      'retention', 'grc.retention_schedule (Governance > Retention)'));
end;
$function$;

revoke all on function analytics.dq_origin(uuid, regclass, text, uuid) from public, anon, authenticated;
revoke all on function analytics.data_quality(uuid) from public, anon;
revoke all on function analytics.figure_lineage(uuid, text) from public, anon;
revoke all on function analytics.data_governance(uuid) from public, anon;
grant execute on function analytics.data_quality(uuid) to authenticated;
grant execute on function analytics.figure_lineage(uuid, text) to authenticated;
grant execute on function analytics.data_governance(uuid) to authenticated;

notify pgrst, 'reload schema';
