-- 6930 Tax rate mismatch.
--
-- Invoice and bill lines that charge a tax rate different from what the item or the company's country says it should be.
-- Lines carry their rate as line_items->>'tax_rate_id' (accounting.tax_rates). Two rules, rules only, no AI, read only (no new tables):
--   item     invoice lines for an item that has its own shop tax setting (commerce.products.tax_rate_id, or no_tax = 0%):
--            the line rate must equal that item rate. Covers "15% on an item set to 5%" and "VAT on an item set to no tax".
--   country  every other line with a rate above 0: the rate must be one of the rates in the country packs (core.country_packs
--            tax_standard and tax_reduced) of any country the company works in (core.tenant_countries). A 10% line in a UAE
--            company (5%, 0%) is flagged; 5% in a UK company (20%, 5%, 0%) is not. 0% is never flagged by this rule (exports,
--            exempt and zero-rated supplies are normal). Countries with no standard rate in the pack (e.g. US sales tax) are skipped.
-- Not repeated here: lines with no tax rate at all (1657 "lines without a tax rate" agent check, 4903 default tax on service
-- drafts); VAT boxes against the ledger (5340 VAT proof); customer tax numbers (6730).
-- Window: last 90 days, invoices and bills that are not void (drafts included, so they can be fixed before sending).
-- Effect = net line value x (expected - charged) / 100 in the base currency; positive = tax under-charged.
-- Owners, admins and accountants (analytics.ceo_role). Daily job at 13:09 UTC tells owners once a month.

-- Text to uuid, or null when it is not one
create or replace function analytics.tr6930_uuid(p text)
returns uuid language sql immutable set search_path to '' as $$
  select case when p ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then p::uuid end
$$;

-- Rates allowed by the country packs of the company's countries, and the home standard rate
create or replace function analytics.tr6930_country(p_tenant uuid)
returns table (home text, standard numeric, allowed numeric[])
language sql stable security definer set search_path to '' as $$
  with c as (
    select tc.country, tc.is_home, cp.tax_standard, cp.tax_reduced
      from core.tenant_countries tc join core.country_packs cp on cp.code = tc.country
     where tc.tenant_id = p_tenant and cp.tax_standard is not null)
  select (select country from c order by is_home desc, country limit 1),
         (select tax_standard from c order by is_home desc, country limit 1),
         (select array_agg(distinct r) from (select tax_standard r from c
                                             union all select unnest(tax_reduced) from c) x where r is not null)
$$;

-- Every mismatched line in a date range
create or replace function analytics.tr6930_lines(p_tenant uuid, p_from date, p_to date)
returns table (doc_type text, doc_id uuid, doc_number text, party text, doc_date date, line_no int, description text,
               net numeric, charged numeric, expected numeric, basis text, rate_name text, effect numeric)
language sql stable security definer set search_path to '' as $$
  with cty as (select * from analytics.tr6930_country(p_tenant)),
  lines as (
    select 'invoice'::text dt, i.id, i.invoice_number num, i.customer_name party, coalesce(i.invoice_date, i.created_at::date) dd,
           n::int ln, l->>'description' descr,
           coalesce((l->>'quantity')::numeric, 1) * coalesce((l->>'unit_price')::numeric, 0)
             * case when i.amount <> 0 and i.base_amount is not null then i.base_amount / i.amount else coalesce(nullif(i.exchange_rate, 0), 1) end net,
           analytics.tr6930_uuid(l->>'tax_rate_id') rid, analytics.tr6930_uuid(l->>'item_id') item
      from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]' end) with ordinality e(l, n)
     where i.tenant_id = p_tenant and i.status <> 'void' and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
       and jsonb_typeof(l) = 'object'
    union all
    select 'bill', b.id, coalesce(b.bill_number, b.vendor_ref), v.name, b.bill_date, n::int, l->>'description',
           coalesce((l->>'amount')::numeric, 0)
             * case when b.amount <> 0 and b.base_amount is not null then b.base_amount / b.amount else coalesce(nullif(b.exchange_rate, 0), 1) end,
           analytics.tr6930_uuid(l->>'tax_rate_id'), null::uuid
      from accounting.bills b
      left join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant,
      jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]' end) with ordinality e(l, n)
     where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date between p_from and p_to
       and jsonb_typeof(l) = 'object'),
  rated as (
    select x.*, r.rate charged, r.name rname,
           case when p.item_id is null then null when p.no_tax then 0 else pr.rate end item_rate
      from lines x
      join accounting.tax_rates r on r.id = x.rid and r.tenant_id = p_tenant
      left join commerce.products p on x.dt = 'invoice' and p.tenant_id = p_tenant and p.item_id = x.item
                                   and (p.no_tax or p.tax_rate_id is not null)
      left join accounting.tax_rates pr on pr.id = p.tax_rate_id and pr.tenant_id = p_tenant)
  select q.dt, q.id, q.num, q.party, q.dd, q.ln, q.descr, round(q.net, 2), q.charged, q.exp, q.basis, q.rname,
         round(q.net * (q.exp - q.charged) / 100, 2)
    from (select r.*, case when r.item_rate is not null then r.item_rate else c.standard end exp,
                 case when r.item_rate is not null then 'item' else 'country' end basis,
                 case when r.item_rate is not null then abs(r.charged - r.item_rate) > 0.001
                      else c.standard is not null and r.charged > 0 and not (r.charged = any (c.allowed)) end bad
            from rated r cross join cty c) q
   where q.bad
$$;

-- The whole answer for one company. No role check: callers are tax_rate_check (checks) and the daily job.
create or replace function analytics.tr6930_build(p_tenant uuid, p_today date default current_date, p_limit int default 50)
returns jsonb language sql stable security definer set search_path to '' as $$
  with g as (select * from analytics.tr6930_lines(p_tenant, p_today - 90, p_today)),
       c as (select * from analytics.tr6930_country(p_tenant))
  select jsonb_build_object(
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'), 'as_of', p_today, 'from', p_today - 90,
    'country', (select home from c), 'standard', (select standard from c), 'allowed', (select to_jsonb(allowed) from c),
    'totals', jsonb_build_object(
      'lines', (select count(*) from g), 'documents', (select count(distinct doc_id) from g),
      'invoices', (select count(*) from g where doc_type = 'invoice'), 'bills', (select count(*) from g where doc_type = 'bill'),
      'item', (select count(*) from g where basis = 'item'), 'country', (select count(*) from g where basis = 'country'),
      'under', coalesce((select sum(effect) from g where effect > 0), 0), 'over', coalesce((select -sum(effect) from g where effect < 0), 0)),
    'lines', coalesce((select jsonb_agg(jsonb_build_object(
        'doc_type', doc_type, 'doc_id', doc_id, 'number', doc_number, 'party', party, 'date', doc_date, 'line', line_no,
        'description', description, 'net', net, 'charged', charged, 'expected', expected, 'basis', basis, 'rate_name', rate_name,
        'effect', effect) order by abs(effect) desc, doc_date desc)
      from (select * from g order by abs(effect) desc, doc_date desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) t), '[]'::jsonb))
$$;

-- What the card calls
create or replace function analytics.tax_rate_check(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.tr6930_build(p_tenant, current_date, p_limit);
end $$;

-- Daily: tell the owners once a month how many lines charge a rate that does not fit the item or the country
create or replace function analytics.tr6930_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; n int := 0; k int; v_cnt int; v_docs int; v_under numeric; v_cur text; v_key text := to_char(current_date, 'YYYY-MM'); failed int := 0;
begin
  for t in select distinct x.tenant_id from (
             select i.tenant_id from accounting.invoices i where i.status <> 'void' and i.invoice_date >= current_date - 90
             union select b.tenant_id from accounting.bills b where b.status <> 'void' and b.bill_date >= current_date - 90) x loop
    begin
      select count(*), count(distinct g.doc_id), coalesce(sum(g.effect) filter (where g.effect > 0), 0) into v_cnt, v_docs, v_under
        from analytics.tr6930_lines(t.tenant_id, current_date - 90, current_date) g;
      if v_cnt > 0 then
        v_cur := coalesce(accounting.base_currency(t.tenant_id), '');
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               v_cnt || case when v_cnt = 1 then ' line charges' else ' lines charge' end || ' an unexpected tax rate',
               left(v_cnt || case when v_cnt = 1 then ' invoice or bill line' else ' invoice and bill lines' end || ' on ' || v_docs
                    || case when v_docs = 1 then ' document' else ' documents' end || ' in the last 90 days use a tax rate that differs from the item''s rate or your country''s rates.'
                    || case when v_under > 0 then ' Tax possibly under-charged: ' || trim(v_cur || ' ' || to_char(round(v_under), 'FM999,999,999,999,990')) || '.' else '' end
                    || ' Check them before the next tax return.', 2000),
               '/dashboard/accounting/taxes#tax-rate-check', 'taxratecheck:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'tr6930_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'tr6930_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.tr6930_uuid(text), analytics.tr6930_country(uuid), analytics.tr6930_lines(uuid, date, date),
  analytics.tr6930_build(uuid, date, int), analytics.tr6930_notify_all() from public, anon, authenticated;
revoke all on function analytics.tax_rate_check(uuid, int) from public, anon;
grant execute on function analytics.tax_rate_check(uuid, int) to authenticated;

select cron.schedule('tax-rate-check-daily', '9 13 * * *', 'select analytics.tr6930_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'tax-rate-check-daily');
