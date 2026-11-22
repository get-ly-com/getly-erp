-- 929: CEO view Reports for every module area, every trade and every country
--
-- Modules: the 302 existing measures (core.kpi_measures) are grouped into the ERP's module areas
--   (intelligence.module_measures, rebuilt by intelligence.rebuild_module_measures from key patterns).
--   Report key 'module:<area>' runs every measure of that area for the company. Offered when the company has data there.
-- Trades: all 1,350 trades in core.industry_screens. Report key 'trade' (param = trade code, default the company's
--   own trade from core.tenant_industry.template) shows, per trade screen: records in 30 / 90 days and all time,
--   open vs done, the running total of the screen's own balance field, the last entry.
-- Countries: all 214 countries in accounting.country_packs (164 verified). Report key 'country' (param = ISO code,
--   default the company's home country, else the country whose currency matches the books) shows from the books:
--   VAT collected and paid and the net due, sales against the VAT registration threshold, an estimate of corporate
--   tax on the last 12 months' profit, employer social security on payroll, e-invoicing rules, upcoming holidays and
--   invoice requirements. Each line says whether the country pack is verified or still a starter draft.
-- analytics.ceo_report(p_tenant, p_key, p_param) is the new entry point; the 2-argument form calls it.

create table if not exists intelligence.module_measures (
  measure text primary key,
  area text not null,
  area_name text not null,
  link text
);
alter table intelligence.module_measures enable row level security;

create or replace function intelligence.rebuild_module_measures()
returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from intelligence.module_measures where true;
  insert into intelligence.module_measures(measure, area, area_name, link)
  select m.key, a.area, a.area_name, a.link
  from core.kpi_measures m
  cross join lateral (
    select * from (values
      (1,  'finance',       'Money and collections', '/saas/accounting',     '^(dso_days|collection_rate_pct|collections_due_30|open_receivables|overdue_receivables|receivables_over_60|write_offs|budget_remaining|budget_used_pct|gross_margin_pct|deposits_held|unbilled_value|sv_invoice_collection_pct_12m|sv_invoiced_this_month|sv_payments_per_day_30d)$'),
      (2,  'sales',         'Sales and customers',   '/saas/crm',            '^(average_sale|sales_per_day|sales_today|quote_win_pct_90d|repeat_customers_pct|churn_pct|margin_per_unit_30d|average_job_value|average_booking_value|sv_lead_conversion_pct_90d)$'),
      (3,  'manufacturing', 'Manufacturing and quality', '/saas/manufacturing', '^(mfg_|qc_|gmp_)'),
      (4,  'inventory',     'Stock and warehouse',   '/saas/inventory',      '^(stock_|below_reorder|slow_movers|sell_through_pct_30d|items_in_stock_count|stock_outs|count_losses_90d|near_expiry_value|markdown_pct_30d|warehouse_receipt_tonnes|steel_tonnes_in_stock|crates_outstanding|sv_items_below_reorder|sv_units_on_hand)'),
      (5,  'projects',      'Projects and time',     '/saas/projects',       '^(active_projects|unbilled_hours|billable_utilisation_pct|booked_time_pct|sv_open_projects|sv_billable_hours_pct_30d|sv_billed_hours_this_month|sv_effective_hourly_rate_90d|sv_hours_logged_7d|sv_tasks_due_30d)$'),
      (6,  'people',        'People and workforce',  '/saas/hr',             '^(sv_staff_|sv_hires_this_month|sv_open_job_openings|sv_shift_fill_pct_30d|sv_hours_per_person_30d|sv_attendance_hours_this_week|sv_customers_per_employee|sv_revenue_per_bookable_staff_30d|sv_guard_hours_billed_month|sv_patrol_scans_per_shift_30d)'),
      (7,  'bookings',      'Bookings and scheduling', '/saas/scheduler',    '^(bookings_this_month|no_show_pct|upcoming_events|venue_use_pct_month|sv_bookings_|sv_rebooking_pct_60d|sv_appointments_per_day_30d|sv_class_fill_pct_30d|sv_plan_)'),
      (8,  'field',         'Field service and repairs', '/saas/field',      '^(jobs_late|jobs_on_time_pct|repair_turnaround_days_90d|warranty_repairs_30d|unpaid_jobs|sv_field_jobs_|sv_jobs_completed_per_day_30d|sv_parts_margin_pct_90d|sv_order_ready_hours_30d|sv_lens_orders_pending)'),
      (9,  'commerce',      'Shop, orders and delivery', '/saas/shop',       '^(shop_sales|orders_per_day|return_rate_pct|channel_commission_pct_30d|courier_cost_per_order_30d|delivery_orders_per_platform_30d|deliveries_open|deliveries_today|order_lead_days|sv_unclaimed_orders)'),
      (10, 'property',      'Property and rentals',  '/saas/accounting',     '^(rent_arrears|units_let_pct|leases_ending_60)$'),
      (11, 'subscriptions', 'Subscriptions and renewals', '/saas/subscriptions', '^(mrr|renewals_due_30|sv_active_subscribers|sv_subscription_renewals_30d|sv_recurring_monthly_value|sv_revenue_per_subscriber_30d)$'),
      (12, 'learning',      'Learning and schools',  '/saas/school',         '^(book_lists_365d|sv_course_|sv_students_enrolled|sv_exam_average_pct_365d|sv_school_attendance_pct_30d|sv_driving_tests_passed_90d|sv_revenue_per_course_90d|sv_transport_seats_pct)'),
      (13, 'support',       'Support and service desk', '/saas/chat',        '^(sv_first_reply_minutes_30d|sv_sla_breaches_30d|sv_tickets_per_client_30d|sv_open_incidents|sv_insurance_claims_open)$'),
      (14, 'hospitality',   'Hotels, food and franchise', '/saas/shop',      '^(sv_hotel_|guesthouse_|covers_per_day_7d|food_cost_pct_30d|kitchen_prep_minutes_7d|franchise_)'),
      (15, 'health',        'Health and care',       '/saas/accounting/records', '^(sv_bed_|sv_beds_cleaning|sv_lab_|sv_vaccines_due_30d|sv_avg_length_of_stay_90d|sv_revenue_per_bed_day_30d|sv_register_today)'),
      (16, 'agriculture',   'Farming, fishing and aquaculture', '/saas/accounting/records', '^(aqua_|crop_|fish_|flock_)'),
      (17, 'jewellery',     'Jewellery and gold',    '/saas/inventory',      '^jw_')
    ) v(n, area, area_name, link, pattern)
    where m.key ~ v.pattern
    order by v.n limit 1) a;
  -- Everything else is industry-specific
  insert into intelligence.module_measures(measure, area, area_name, link)
  select m.key, 'industry', 'Industry-specific measures', '/saas/accounting/records'
  from core.kpi_measures m where not exists (select 1 from intelligence.module_measures x where x.measure = m.key);
  select count(*) into n from intelligence.module_measures;
  return n;
end $$;
select intelligence.rebuild_module_measures();

-- Country for a company: home country if set, else the country pack whose currency is the books' currency
create or replace function intelligence.company_country(p_tenant uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select country from core.tenant_countries where tenant_id = p_tenant order by is_home desc nulls last, added_at limit 1),
    (select cp.country from accounting.country_packs cp
      where cp.pack->'locale'->>'currency' = (select base_currency from accounting.settings where tenant_id = p_tenant)
      order by (cp.status = 'verified') desc,
               case cp.country when 'US' then 0 when 'GB' then 0 when 'AE' then 0 when 'SA' then 0 when 'IN' then 0 when 'PK' then 0 when 'JP' then 0 else 1 end,
               cp.country limit 1));
$$;

create or replace function analytics.ceo_report(p_tenant uuid, p_key text, p_param text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  cols jsonb; rows jsonb; summary text; title text; opts jsonb; v numeric; w numeric; x numeric;
  v_trade text; v_screens jsonb; v_cc text; cp jsonb; v_status text; v_area text; base text;
begin
  base := accounting.base_currency(p_tenant);

  if p_key like 'module:%' then
    v_area := substr(p_key, 8);
    select max(area_name) into title from intelligence.module_measures where area = v_area;
    if title is null then raise exception 'Unknown module report'; end if;
    select jsonb_agg(jsonb_build_object('measure', m.label, 'value', core.kpi_run(p_tenant, m.fn), 'unit', coalesce(m.unit,''),
             'period', coalesce(m.period,''), 'better', case when m.higher_is_better then 'Higher' when m.higher_is_better = false then 'Lower' else '' end,
             'about', coalesce(m.description,'')) order by m.label)
      into rows from intelligence.module_measures mm join core.kpi_measures m on m.key = mm.measure where mm.area = v_area;
    select count(*) filter (where (r->>'value') is not null and (r->>'value')::numeric <> 0), count(*) into v, w from jsonb_array_elements(coalesce(rows,'[]')) r;
    cols := '[{"key":"measure","label":"Measure","type":"text"},{"key":"value","label":"Value","type":"num"},{"key":"unit","label":"Unit","type":"text"},{"key":"period","label":"Period","type":"text"},{"key":"better","label":"Better when","type":"text"},{"key":"about","label":"What it means","type":"text"}]';
    summary := intelligence.fmt(w)||' measures in '||title||'; '||intelligence.fmt(v)||' have activity in your records.';
    return jsonb_build_object('key', p_key, 'title', title, 'summary', summary, 'columns', cols, 'rows', coalesce(rows,'[]'::jsonb), 'base', base, 'generated_at', now());
  end if;

  if p_key = 'trade' then
    v_trade := coalesce(nullif(p_param,''), (select template from core.tenant_industry where tenant_id = p_tenant));
    select screens into v_screens from core.industry_screens where code = v_trade;
    if v_screens is null then raise exception 'Choose a trade'; end if;
    title := initcap(replace(split_part(v_trade, '.', 3), '_', ' '));
    select jsonb_agg(jsonb_build_object('screen', s->>'name',
             'd30', coalesce(st.d30,0), 'd90', coalesce(st.d90,0), 'total', coalesce(st.total,0),
             'open', coalesce(st.open_n,0), 'done', coalesce(st.done_n,0),
             'measure', coalesce(s->'balance'->>'label', ''),
             'running', case when (s->'balance'->>'count')::boolean then coalesce(st.total,0) else st.running end,
             'last', st.last_at) order by coalesce(st.total,0) desc, s->>'name')
      into rows
    from jsonb_array_elements(v_screens) s
    left join lateral (
      select count(*) filter (where r.created_at > now() - interval '30 days') d30,
             count(*) filter (where r.created_at > now() - interval '90 days') d90,
             count(*) total,
             count(*) filter (where r.status not in ('done','closed','cancelled')) open_n,
             count(*) filter (where r.status in ('done','closed')) done_n,
             round(sum(case when (r.data->>(s->'balance'->>'out')) ~ '^-?[0-9]+(\.[0-9]+)?$' then (r.data->>(s->'balance'->>'out'))::numeric end), 2) running,
             max(r.created_at)::date last_at
      from commerce.ir_records r where r.tenant_id = p_tenant and r.type_code = s->>'code') st on true;
    select count(*) filter (where (r->>'total')::int > 0), count(*), coalesce(sum((r->>'d30')::int),0) into v, w, x from jsonb_array_elements(coalesce(rows,'[]')) r;
    cols := '[{"key":"screen","label":"Record","type":"text"},{"key":"d30","label":"Last 30 days","type":"num"},{"key":"d90","label":"Last 90 days","type":"num"},{"key":"total","label":"All time","type":"num"},{"key":"open","label":"Open","type":"num"},{"key":"done","label":"Done","type":"num"},{"key":"measure","label":"Running total of","type":"text"},{"key":"running","label":"Total","type":"num"},{"key":"last","label":"Last entry","type":"date"}]';
    summary := title||': '||intelligence.fmt(v)||' of '||intelligence.fmt(w)||' record types in use, '||intelligence.fmt(x)||' records in the last 30 days.';
    select jsonb_agg(jsonb_build_object('value', code, 'label', initcap(replace(split_part(code,'.',3),'_',' '))||' ('||initcap(replace(split_part(code,'.',2),'_',' '))||')') order by split_part(code,'.',3))
      into opts from core.industry_screens;
    return jsonb_build_object('key', p_key, 'title', title, 'summary', summary, 'columns', cols, 'rows', coalesce(rows,'[]'::jsonb), 'base', base,
                              'param', v_trade, 'options', opts, 'option_label', 'Trade', 'generated_at', now());
  end if;

  if p_key = 'country' then
    v_cc := upper(coalesce(nullif(p_param,''), intelligence.company_country(p_tenant), 'AE'));
    select pack, status into cp, v_status from accounting.country_packs where country = v_cc;
    if cp is null then raise exception 'Choose a country'; end if;
    title := (cp->>'name')||': tax and compliance';
    declare
      vat_rate numeric := (select (r->>'rate')::numeric from jsonb_array_elements(coalesce(cp->'taxes','[]')) t, jsonb_array_elements(coalesce(t->'rates','[]')) r
                           where t->>'kind' in ('vat','gst','sales_tax') and r->>'category' = 'standard' order by r->>'from' desc limit 1);
      vat_name text := (select t->>'name' from jsonb_array_elements(coalesce(cp->'taxes','[]')) t where t->>'kind' in ('vat','gst','sales_tax') limit 1);
      vat_threshold numeric := (select (t->>'registration_threshold')::numeric from jsonb_array_elements(coalesce(cp->'taxes','[]')) t where t->>'kind' in ('vat','gst','sales_tax') limit 1);
      ct_rate numeric := (cp->'corporate_tax'->>'rate')::numeric;
      ct_threshold numeric := (cp->'corporate_tax'->>'threshold')::numeric;
      ss_pct numeric := (select max((s->>'employer_pct')::numeric) from jsonb_array_elements(coalesce(cp->'payroll'->'social_security','[]')) s);
      out_vat numeric; in_vat numeric; rev12 numeric; profit12 numeric; pay12 numeric; cur text := cp->'locale'->>'currency';
      st text := case when v_status = 'verified' then 'Verified' else 'Starter draft, check' end;
      every text := (select tax_return_every from core.country_packs where code = v_cc);
      due_days int := (select tax_return_due_days from core.country_packs where code = v_cc);
    begin
      select coalesce(sum(case when a.type = 'liability' and (a.name ilike '%output%vat%' or a.name ilike '%vat payable%' or a.name ilike '%output tax%' or a.name ilike '%gst payable%' or a.name ilike '%sales tax payable%') then l.credit - l.debit end),0),
             coalesce(sum(case when a.type = 'asset' and (a.name ilike '%input%vat%' or a.name ilike '%vat recoverable%' or a.name ilike '%input tax%' or a.name ilike '%gst receivable%') then l.debit - l.credit end),0)
        into out_vat, in_vat
      from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
      where l.tenant_id = p_tenant and je.entry_date > current_date - 90 and je.entry_date <= current_date;
      select coalesce(sum(case when a.type = 'revenue' then l.credit - l.debit end),0),
             coalesce(sum(case when a.type = 'revenue' then l.credit - l.debit when a.type = 'expense' then l.debit - l.credit end * case when a.type='expense' then -1 else 1 end),0),
             coalesce(sum(case when a.type = 'expense' and (a.name ilike '%salar%' or a.name ilike '%wage%' or a.name ilike '%payroll%') then l.debit - l.credit end),0)
        into rev12, profit12, pay12
      from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
      where l.tenant_id = p_tenant and je.entry_date > current_date - 365 and je.entry_date <= current_date;

      rows := jsonb_build_array(
        jsonb_build_object('area','Sales tax', 'item', coalesce(vat_name,'Sales tax')||' standard rate', 'value', case when vat_rate is not null then vat_rate||'%' else 'Not in the pack' end, 'note', '', 'status', st),
        jsonb_build_object('area','Sales tax', 'item', 'Collected on sales, last 90 days', 'value', intelligence.fmt(out_vat)||' '||base, 'note', 'From output tax accounts in your ledger', 'status', 'From your books'),
        jsonb_build_object('area','Sales tax', 'item', 'Paid on purchases, last 90 days', 'value', intelligence.fmt(in_vat)||' '||base, 'note', 'From input tax accounts in your ledger', 'status', 'From your books'),
        jsonb_build_object('area','Sales tax', 'item', 'Net to pay (or reclaim)', 'value', intelligence.fmt(out_vat - in_vat)||' '||base,
          'note', case when every is not null then 'Returns '||every||coalesce(', due '||due_days||' days after the period','') else 'Filing frequency not in the pack' end, 'status', 'From your books'),
        jsonb_build_object('area','Sales tax', 'item', 'Sales last 12 months against the registration threshold', 'value',
          intelligence.fmt(rev12)||' '||base||case when vat_threshold is not null then ' of '||intelligence.fmt(vat_threshold)||' '||coalesce(cur,'') else '' end,
          'note', case when vat_threshold is null then 'No threshold in the pack'
                       when base <> coalesce(cur, base) then 'Your books are in '||base||', the threshold is in '||cur||'; convert before comparing'
                       when rev12 >= vat_threshold then 'Above the threshold: registration is required'
                       when rev12 >= vat_threshold * 0.8 then 'Within 20% of the threshold: prepare to register'
                       else 'Below the threshold' end, 'status', st),
        jsonb_build_object('area','Corporate tax', 'item', 'Rate', 'value', coalesce(ct_rate||'%','Not in the pack'),
          'note', coalesce(left(cp->'corporate_tax'->>'note', 240), ''), 'status', st),
        jsonb_build_object('area','Corporate tax', 'item', 'Estimate on the last 12 months'' profit', 'value',
          case when ct_rate is null then '—' when profit12 <= coalesce(ct_threshold,0) then '0 '||base
               else intelligence.fmt((profit12 - coalesce(ct_threshold,0)) * ct_rate / 100)||' '||base end,
          'note', 'Profit '||intelligence.fmt(profit12)||' '||base||coalesce(', first '||intelligence.fmt(ct_threshold)||' '||coalesce(cur,'')||' at 0%','')||'. A rough guide, not a tax return.', 'status', st),
        jsonb_build_object('area','Payroll', 'item', 'Employer social security', 'value', coalesce(ss_pct||'% (highest scheme)','Not in the pack'),
          'note', case when ss_pct is not null and pay12 > 0 then 'About '||intelligence.fmt(pay12 * ss_pct / 100)||' '||base||' a year at most on '||intelligence.fmt(pay12)||' payroll; applies only to covered staff' else coalesce(cp->'payroll'->>'income_tax','') end, 'status', st),
        jsonb_build_object('area','Payroll', 'item', 'End of service', 'value', coalesce(left(cp->'payroll'->>'end_of_service',120),'Not in the pack'), 'note', '', 'status', st),
        jsonb_build_object('area','E-invoicing', 'item', coalesce(cp->'einvoicing'->>'system','E-invoicing'), 'value', coalesce(cp->'einvoicing'->>'mandate','Not in the pack'),
          'note', concat_ws(', ', 'format '||(cp->'einvoicing'->>'format'), 'from '||(cp->'einvoicing'->>'from')), 'status', st),
        jsonb_build_object('area','Invoices', 'item', 'What every invoice must show', 'value', coalesce((select string_agg(x2, ', ') from jsonb_array_elements_text(coalesce(cp->'invoice_requirements','[]')) x2), 'Not in the pack'), 'note', '', 'status', st),
        jsonb_build_object('area','Calendar', 'item', 'Public holidays, next 90 days', 'value',
          coalesce((select string_agg((h->>'date')||' '||(h->>'name'), '; ' order by h->>'date') from jsonb_array_elements(coalesce(cp->'holidays','[]')) h
                    where (h->>'date')::date between current_date and current_date + 90), 'None listed'), 'note', 'Lunar holidays may be missing from the pack', 'status', st)
      );
      summary := (cp->>'name')||': '||intelligence.fmt(out_vat - in_vat)||' '||base||' net sales tax for the last 90 days. Country pack: '||lower(st)||'.';
    end;
    cols := '[{"key":"area","label":"Area","type":"text"},{"key":"item","label":"Item","type":"text"},{"key":"value","label":"Value","type":"text"},{"key":"note","label":"Note","type":"text"},{"key":"status","label":"Source","type":"text"}]';
    select jsonb_agg(jsonb_build_object('value', country, 'label', name||case when status = 'verified' then '' else ' (draft)' end) order by name) into opts from accounting.country_packs;
    return jsonb_build_object('key', p_key, 'title', title, 'summary', summary, 'columns', cols, 'rows', rows, 'base', base,
                              'param', v_cc, 'options', opts, 'option_label', 'Country', 'generated_at', now());
  end if;

  return analytics.ceo_report(p_tenant, p_key);
end $$;

-- Catalogue: add module areas, the trade and the country, plus honest coverage numbers
do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.ceo_reports(uuid)'::regprocedure);
  src := replace(src, $a$  return jsonb_build_object('industry', v_ind, 'reports', jsonb_build_array($a$,
$a$  return jsonb_build_object('industry', v_ind,
    'coverage', jsonb_build_object(
      'module_areas', (select count(distinct area) from intelligence.module_measures),
      'measures', (select count(*) from intelligence.module_measures),
      'trades', (select count(*) from core.industry_screens),
      'countries', (select count(*) from accounting.country_packs),
      'countries_verified', (select count(*) from accounting.country_packs where status = 'verified'),
      'your_trade', (select template from core.tenant_industry where tenant_id = p_tenant),
      'your_country', intelligence.company_country(p_tenant)),
    'reports', jsonb_build_array(
    jsonb_build_object('key','trade','group','Your trade','title', coalesce(initcap(replace(split_part((select template from core.tenant_industry where tenant_id = p_tenant),'.',3),'_',' ')),'Trade')||' records',
      'question','Every record your trade keeps: how many, how recent, running totals. Switch to any of the 1,350 trades.','available', true),
    jsonb_build_object('key','country','group','Your country','title', coalesce((select name from accounting.country_packs where country = intelligence.company_country(p_tenant)),'Country')||': tax and compliance',
      'question','Sales tax owed, registration threshold, corporate tax, payroll, e-invoicing, holidays. Switch to any of 214 countries.','available', true),$a$);
  src := replace(src, $a$    jsonb_build_object('key','slow_stock','group','Stock','title','Slow-moving stock','question','What has not moved out in 90 days?','available', has_items)
  ));$a$,
$a$    jsonb_build_object('key','slow_stock','group','Stock','title','Slow-moving stock','question','What has not moved out in 90 days?','available', has_items)
  ) || coalesce((select jsonb_agg(jsonb_build_object('key', 'module:'||area, 'group', 'Every module', 'title', area_name,
        'question', n||' measures for '||lower(area_name)||'.', 'available', true) order by area_name)
      from (select area, area_name, count(*) n from intelligence.module_measures group by area, area_name) z), '[]'::jsonb));$a$);
  if position('module_areas' in src) = 0 or position('Every module' in src) = 0 then raise exception 'ceo_reports patch did not apply'; end if;
  execute src;
end $mig$;

revoke all on function intelligence.rebuild_module_measures(), intelligence.company_country(uuid) from public, anon, authenticated;
revoke all on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) from public, anon;
grant execute on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) to authenticated;
