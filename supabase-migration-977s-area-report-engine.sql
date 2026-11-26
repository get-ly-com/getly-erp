-- 977s: area reports. The report plan repeats 10 generic titles under 65 headings. For the 53 headings that are real
-- business areas, an area's own records (intelligence.department_tables, narrowed by table names) answer most of them:
--   2 Performance vs target   -> this quarter against the last one, per record type (no targets are set per area)
--   3 Top issues & risks       -> records past their due/end/expiry date, and those due in the next 30 days
--   4 Resource utilisation     -> workload by person (records each person owns, is assigned or created, 90 days)
--   5 Quality & compliance     -> record upkeep: untouched for 180 days, missing an owner
--   6 Cost analysis            -> expense accounts named for the area, month by month (where any exist)
--   8 Forecast vs actual       -> record volume by month and a 3-month projection from the trend
--   9 Profitability            -> revenue and expense accounts named for the area (only where revenue can be named)
-- Each report says exactly what it measures. Keys are g:<area>:<n>; run by intelligence.run_area_report.

create table if not exists intelligence.report_areas (
  slug text primary key,
  heading text not null unique,
  modules text[] not null,
  table_rx text,
  cost_rx text,
  revenue_rx text);
alter table intelligence.report_areas enable row level security;

insert into intelligence.report_areas (slug, heading, modules, table_rx, cost_rx, revenue_rx) values
('spend','SPEND','{spend}',null,'travel|meal|expense|card|mileage|per diem',null),
('field_service','FIELD SERVICE','{field}','^(jobs|job_|technicians|estimates|agreements|customer_alerts)','fuel|vehicle|repair|parts|tools','service|repair|call.?out'),
('payroll','PAYROLL','{hr,compensation}','^(pay_|overtime|gratuity|staff_loan|commission)','salar|wage|payroll|pension|gratuity|benefit|end of service',null),
('compensation','COMPENSATION','{compensation}',null,'salar|wage|bonus|benefit|pension|end of service',null),
('recruitment','RECRUITMENT','{hr}','^(applicant|job_requisitions|jobs$|offers|offer_|interviews|referrals)','recruit|hiring|agency|job board',null),
('learning','LEARNING','{school,hr}','^(courses|course_|lessons|enrol|certific|learning|training|classes|attendance)','training|course|education|learning',null),
('quality','QUALITY','{manufacturing}','^(qc_|coa_)','quality|testing|inspection|lab',null),
('logistics','LOGISTICS','{field,shop}','^(trips|trip_|freight|driver|trailers|fuel|shipments|couriers)','freight|shipping|delivery|courier|transport|fuel','freight|delivery|shipping'),
('supply_chain','SUPPLY CHAIN','{inventory}',null,'cost of|purchase|freight|warehouse|storage',null),
('procurement','PROCUREMENT','{inventory}','^(requests|rfqs|quotes|receipts|blanket|approval|putaway|pick)','purchase|cost of goods',null),
('planning','PLANNING','{planning}',null,null,null),
('analytics','ANALYTICS','{analytics}',null,null,null),
('governance','GOVERNANCE','{governance}',null,'legal|audit|compliance|professional fee',null),
('compliance','COMPLIANCE','{governance}','(compliance|control|polic|regulat|licen|screening|certif|consent)','compliance|licen|regulat|professional fee',null),
('audit','AUDIT','{governance}','(audit|control|test|finding|evidence)','audit',null),
('risk','RISK','{governance}','(risk|incident|continuity|insurance)','insurance',null),
('insurance','INSURANCE','{accounting}','^ins_','insurance|claim|premium','premium|insurance'),
('contracts','CONTRACTS','{revenue}','^(contract|clauses)','legal|professional fee',null),
('legal','LEGAL','{docs,projects,governance}','(legal|court|matter|conflict|signature|nda|contract)','legal',null),
('marketing','MARKETING','{marketing,social}',null,'market|advert|promot|social|seo|campaign',null),
('advertising','ADVERTISING','{marketing}','(ad_|ads|campaign|spend|creative|landing)','advert|promot|campaign|sponsor',null),
('pricing','PRICING','{revenue}','^(price|pricing|ssp|customer_groups)',null,null),
('sales','SALES','{crm}',null,'commission|sales|entertain','sales'),
('discovery','DISCOVERY','{discovery}',null,'lead|prospect|research|data',null),
('billing','BILLING','{subscriptions}','(invoice|coupon|plan|email_log)','bank charge|merchant|payment processing|card fee','subscription|recurring'),
('subscription','SUBSCRIPTION','{subscriptions}',null,'software|subscription|hosting','subscription|recurring'),
('collections','COLLECTIONS','{accounting}','^(followup|reminder|payment_promises|late_fee|invoice_dispute|statement)','bad debt|collection|write.?off|doubtful',null),
('grants','GRANTS','{accounting}','^(grants|funds|ps_award)','grant','grant'),
('nonprofits','NONPROFITS','{accounting}','^(donor|gift_aid|funds)','fundrais|event','donation|gift'),
('healthcare','HEALTHCARE','{scheduler}','^(clinic_|hosp_)','medical|clinic|health|pharma|lab','patient|consult|medical|clinic|treatment'),
('education','EDUCATION','{school}',null,'training|school|education|teaching','tuition|fee|course|school'),
('real_estate','REAL ESTATE','{accounting}','^rental_','rent|property|maintenance|repair','rent|lease income|property'),
('construction','CONSTRUCTION','{projects}','^(boq|change_orders|progress_claims|rfis|punch|submittal|drawing|site_diary|inspections|projects)','subcontract|material|site|plant hire','contract|construction|progress'),
('hospitality','HOSPITALITY','{scheduler}','^hotel_','food|beverage|hotel|cleaning|laundry','room|food|beverage|hotel|accommodation'),
('restaurants','RESTAURANTS','{shop}','^(dining|tab_|menu|recipe|tips)','food|beverage|kitchen','food|beverage|restaurant'),
('retail','RETAIL','{shop}','^(orders|order_|refunds|discount|gift|reviews)','cost of|stock|shop','sales|shop|retail'),
('ecommerce','ECOMMERCE','{shop}','^(abandoned|channel|shipments|shipping|reviews|wishlists|shop_|order_links)','shipping|platform|payment|advert','online|e-?commerce|shop'),
('vehicles','VEHICLES','{field}','^(vehicle|telematics|fuel|driver|tacho|trailers|dealer_vehicles)','fuel|vehicle|lease|motor','vehicle|rental'),
('equipment','EQUIPMENT','{field,manufacturing}','(equipment)','equipment|depreciation|repair|hire',null),
('assets','ASSETS','{accounting}','^(fixed_assets|intangible|asset_|book_asset)','depreciation|amortis',null),
('maintenance','MAINTENANCE','{field,manufacturing}','(maint|repairs|vehicle_services|workshop)','repair|maint','service|repair|maintenance'),
('iot','IOT','{iot}',null,'software|hosting|telecom|sim',null),
('scheduler','SCHEDULER','{scheduler}','^(bookings|booking_|services|staff|days_off|meetings|reminder)',null,'booking|appointment|session'),
('chat','CHAT','{chat}',null,'telephone|phone|software|call',null),
('documents','DOCUMENTS','{docs}',null,'printing|stationery|software|postage',null),
('partner','PARTNER','{partners}',null,'commission|referral','commission|referral'),
('security','SECURITY','{access}',null,'security|software',null),
('integrations','INTEGRATIONS','{integrations}',null,'software|hosting|subscription|api',null),
('api','API','{integrations}',null,'software|hosting|api',null),
('api_key','API_KEY','{integrations}',null,'software|hosting|api',null),
('webhooks','WEBHOOKS','{integrations}',null,'software|hosting',null),
('automation','AUTOMATION','{brain}',null,'software|subscription|automation',null),
('workflows','WORKFLOWS','{brain}',null,'software|subscription',null),
('rules','RULES','{brain}',null,'software|subscription',null),
('ai_setup','AI_SETUP','{brain}',null,'software|ai|subscription',null)
on conflict (slug) do update set heading = excluded.heading, modules = excluded.modules, table_rx = excluded.table_rx,
  cost_rx = excluded.cost_rx, revenue_rx = excluded.revenue_rx;

-- the area's tables that hold this company's records (tenant_id), narrowed by table names
create or replace function intelligence.area_tables(p_slug text)
returns table(schema_name text, table_name text) language sql stable security definer set search_path = '' as $$
  select distinct dt.schema_name, dt.table_name
  from intelligence.report_areas a
  join intelligence.department_tables dt on dt.module = any(a.modules)
  join information_schema.columns c on c.table_schema = dt.schema_name and c.table_name = dt.table_name and c.column_name = 'tenant_id'
  where a.slug = p_slug and (a.table_rx is null or dt.table_name ~ a.table_rx)
  order by 1, 2 limit 40 $$;
revoke all on function intelligence.area_tables(text) from public, anon, authenticated;

create or replace function intelligence.area_col(p_schema text, p_table text, p_cands text[])
returns text language sql stable security definer set search_path = '' as $$
  select c.column_name::text from information_schema.columns c, unnest(p_cands) with ordinality x(n, o)
  where c.table_schema = p_schema and c.table_name = p_table and c.column_name = x.n order by x.o limit 1 $$;
revoke all on function intelligence.area_col(text,text,text[]) from public, anon, authenticated;

create or replace function intelligence.run_area_report(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  slug text := split_part(p_key, ':', 2); n int := nullif(split_part(p_key, ':', 3), '')::int;
  a intelligence.report_areas; t record; rows jsonb := '[]'::jsonb; cols jsonb; summ text; title text; q text;
  c_created text; c_updated text; c_due text; c_status text; c_owner text; v1 bigint; v2 bigint; v3 bigint; rec text;
  done_rx text := '^(done|closed|complete|completed|paid|cancel|cancelled|canceled|resolved|won|lost|archived|void|inactive|expired|terminated|rejected|delivered|shipped|finished)$';
  base text := coalesce(accounting.base_currency(p_tenant), 'USD'); total numeric; m record; avg3 numeric; g numeric; acc jsonb; load jsonb := '[]'::jsonb;
begin
  select * into a from intelligence.report_areas where report_areas.slug = split_part(p_key, ':', 2);
  if a.slug is null or n is null then raise exception 'Unknown report' using errcode = 'P0002'; end if;
  select p.title into title from intelligence.report_plan p where p.heading = a.heading and p.n = run_area_report.n;
  rec := initcap(replace(a.slug, '_', ' '));

  if n = 2 then
    q := 'This quarter against the last one, per record type. No targets are set for this area, so the last quarter is the yardstick.';
    for t in select * from intelligence.area_tables(a.slug) loop
      c_created := intelligence.area_col(t.schema_name, t.table_name, array['created_at','date','entry_date','start_date']);
      continue when c_created is null;
      execute format('select count(*) filter (where %1$I >= current_date - 90), count(*) filter (where %1$I < current_date - 90 and %1$I >= current_date - 180) from %2$I.%3$I where tenant_id = $1',
        c_created, t.schema_name, t.table_name) into v1, v2 using p_tenant;
      continue when coalesce(v1, 0) + coalesce(v2, 0) = 0;
      rows := rows || jsonb_build_object('record', initcap(replace(t.table_name, '_', ' ')), 'this_quarter', v1, 'last_quarter', v2,
        'change_pct', case when v2 > 0 then round((v1 - v2)::numeric / v2 * 100, 1) end,
        'verdict', case when v2 = 0 then 'New' when v1 >= v2 then 'Ahead' else 'Behind' end);
    end loop;
    cols := '[{"key":"record","label":"Record","type":"text"},{"key":"this_quarter","label":"Last 90 days","type":"number"},{"key":"last_quarter","label":"90 days before","type":"number"},{"key":"change_pct","label":"Change","type":"pct"},{"key":"verdict","label":"Against last quarter","type":"text"}]';
    summ := (select count(*) filter (where x->>'verdict' = 'Ahead') || ' record types ahead of last quarter, ' || count(*) filter (where x->>'verdict' = 'Behind') || ' behind.' from jsonb_array_elements(rows) x);

  elsif n = 3 then
    q := 'Records past their due, end or expiry date that are not finished, and those falling due in the next 30 days.';
    for t in select * from intelligence.area_tables(a.slug) loop
      c_due := intelligence.area_col(t.schema_name, t.table_name, array['due_date','due_at','end_date','expiry_date','expires_at','expires_on','valid_until','deadline','renewal_date','next_due','next_service_date','close_date','target_date']);
      continue when c_due is null;
      c_status := intelligence.area_col(t.schema_name, t.table_name, array['status','stage','state']);
      execute format('select count(*) filter (where %1$I::date < current_date %4$s), count(*) filter (where %1$I::date between current_date and current_date + 30 %4$s) from %2$I.%3$I where tenant_id = $1',
        c_due, t.schema_name, t.table_name, case when c_status is not null then format('and coalesce(lower(%I::text), '''') !~ %L', c_status, done_rx) else '' end)
        into v1, v2 using p_tenant;
      continue when coalesce(v1, 0) + coalesce(v2, 0) = 0;
      rows := rows || jsonb_build_object('record', initcap(replace(t.table_name, '_', ' ')), 'overdue', v1, 'due_30d', v2, 'date_used', replace(c_due, '_', ' '));
    end loop;
    select coalesce(jsonb_agg(x order by (x->>'overdue')::int desc), '[]'::jsonb) into rows from jsonb_array_elements(rows) x;
    cols := '[{"key":"record","label":"Record","type":"text"},{"key":"overdue","label":"Past due, not finished","type":"number"},{"key":"due_30d","label":"Due in 30 days","type":"number"},{"key":"date_used","label":"Date checked","type":"text"}]';
    summ := (select coalesce(sum((x->>'overdue')::int), 0) || ' records past due and ' || coalesce(sum((x->>'due_30d')::int), 0) || ' due in the next 30 days.' from jsonb_array_elements(rows) x);

  elsif n = 4 then
    q := 'Workload by person: records each person owns, is assigned or created in the last 90 days, across this area. Capacity is not recorded, so this shows who carries the load.';
    for t in select * from intelligence.area_tables(a.slug) loop
      c_owner := intelligence.area_col(t.schema_name, t.table_name, array['assigned_to','owner_id','technician_id','employee_id','user_id','created_by']);
      c_created := intelligence.area_col(t.schema_name, t.table_name, array['created_at','date','start_date']);
      continue when c_owner is null or c_created is null;
      execute format('select coalesce(jsonb_agg(jsonb_build_object(''p'', p, ''c'', c)), ''[]''::jsonb) from (select %1$I::text p, count(*) c from %2$I.%3$I where tenant_id = $1 and %1$I is not null and %4$I >= current_date - 90 group by 1) z',
        c_owner, t.schema_name, t.table_name, c_created) into acc using p_tenant;
      load := load || acc;
    end loop;
    select coalesce(jsonb_agg(jsonb_build_object('person', coalesce(intelligence.member_name(case when person ~* '^[0-9a-f-]{36}$' then person::uuid end),
             (select e.first_name || ' ' || e.last_name from hr.employees e where e.id::text = person and e.tenant_id = p_tenant), 'Person ' || left(person, 8)),
             'records', recs, 'record_types', kinds) order by recs desc), '[]'::jsonb)
      into rows from (select x->>'p' person, sum((x->>'c')::bigint) recs, count(*)::int kinds from jsonb_array_elements(load) x group by 1 order by 2 desc limit 25) z;
    cols := '[{"key":"person","label":"Person","type":"text"},{"key":"records","label":"Records, 90 days","type":"number"},{"key":"record_types","label":"Kinds of record","type":"number"}]';
    summ := (select case when count(*) = 0 then 'No records with an owner in the last 90 days.'
                         else count(*) || ' people; the busiest carries ' || round(max((x->>'records')::numeric) / nullif(sum((x->>'records')::numeric), 0) * 100) || '% of the load.' end
             from jsonb_array_elements(rows) x);

  elsif n = 5 then
    q := 'Record upkeep in this area: how many records have not been touched for 180 days and how many have nobody responsible.';
    for t in select * from intelligence.area_tables(a.slug) loop
      c_updated := intelligence.area_col(t.schema_name, t.table_name, array['updated_at','modified_at','created_at']);
      c_owner := intelligence.area_col(t.schema_name, t.table_name, array['assigned_to','owner_id','technician_id','employee_id','user_id','created_by']);
      execute format('select count(*), %s, %s from %I.%I where tenant_id = $1',
        case when c_updated is not null then format('count(*) filter (where %I < now() - interval ''180 days'')', c_updated) else 'null::bigint' end,
        case when c_owner is not null then format('count(*) filter (where %I is null)', c_owner) else 'null::bigint' end,
        t.schema_name, t.table_name) into v1, v2, v3 using p_tenant;
      continue when coalesce(v1, 0) = 0;
      rows := rows || jsonb_build_object('record', initcap(replace(t.table_name, '_', ' ')), 'records', v1, 'untouched_180d', v2,
        'untouched_pct', case when v2 is not null then round(v2::numeric / v1 * 100, 1) end, 'no_owner', v3);
    end loop;
    cols := '[{"key":"record","label":"Record","type":"text"},{"key":"records","label":"Records","type":"number"},{"key":"untouched_180d","label":"Untouched 180 days","type":"number"},{"key":"untouched_pct","label":"Untouched","type":"pct"},{"key":"no_owner","label":"No one responsible","type":"number"}]';
    summ := (select coalesce(sum((x->>'records')::int), 0) || ' records; ' || coalesce(sum((x->>'untouched_180d')::int), 0) || ' untouched for 180 days, '
                    || coalesce(sum((x->>'no_owner')::int), 0) || ' with no one responsible.' from jsonb_array_elements(rows) x);

  elsif n in (6, 9) then
    if n = 9 and a.revenue_rx is null then raise exception 'Unknown report' using errcode = 'P0002'; end if;
    q := case when n = 6 then 'Expense accounts whose names belong to this area, month by month for 12 months.'
              else 'Revenue and expense accounts whose names belong to this area, month by month: what the area brings in and what it costs.' end;
    for m in
      select to_char(date_trunc('month', je.entry_date), 'YYYY-MM') mon,
             coalesce(sum(l.debit - l.credit) filter (where ac.type = 'expense' and a.cost_rx is not null and ac.name ~* a.cost_rx), 0) cost,
             coalesce(sum(l.credit - l.debit) filter (where ac.type = 'revenue' and a.revenue_rx is not null and ac.name ~* a.revenue_rx), 0) rev,
             string_agg(distinct ac.name, ', ') filter (where (ac.type = 'expense' and a.cost_rx is not null and ac.name ~* a.cost_rx) or (ac.type = 'revenue' and a.revenue_rx is not null and ac.name ~* a.revenue_rx)) accts
      from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts ac on ac.id = l.account_id
      where l.tenant_id = p_tenant and je.entry_date > current_date - 365
      group by 1 order by 1 loop
      continue when m.cost = 0 and m.rev = 0;
      rows := rows || case when n = 6 then jsonb_build_object('month', m.mon, 'cost', round(m.cost, 2), 'accounts', m.accts)
                           else jsonb_build_object('month', m.mon, 'revenue', round(m.rev, 2), 'cost', round(m.cost, 2), 'margin', round(m.rev - m.cost, 2),
                                  'margin_pct', case when m.rev > 0 then round((m.rev - m.cost) / m.rev * 100, 1) end) end;
    end loop;
    cols := case when n = 6 then '[{"key":"month","label":"Month","type":"month"},{"key":"cost","label":"Cost","type":"money"},{"key":"accounts","label":"Accounts counted","type":"text"}]'::jsonb
                 else '[{"key":"month","label":"Month","type":"month"},{"key":"revenue","label":"Revenue","type":"money"},{"key":"cost","label":"Cost","type":"money"},{"key":"margin","label":"Margin","type":"money"},{"key":"margin_pct","label":"Margin","type":"pct"}]'::jsonb end;
    summ := case when jsonb_array_length(rows) = 0
                 then 'No accounts in your chart are named for this area yet (looking for: ' || replace(coalesce(case when n = 6 then a.cost_rx else a.revenue_rx end, ''), '|', ', ') || ').'
                 when n = 6 then (select 'Costs of ' || base || ' ' || intelligence.fmt(sum((x->>'cost')::numeric)) || ' over 12 months.' from jsonb_array_elements(rows) x)
                 else (select 'Revenue ' || intelligence.fmt(sum((x->>'revenue')::numeric)) || ', cost ' || intelligence.fmt(sum((x->>'cost')::numeric)) || ' ' || base || ' over 12 months.' from jsonb_array_elements(rows) x) end;

  elsif n = 8 then
    q := 'Records created each month for 6 months, and the next 3 months projected from the trend. No forecast is stored for this area, so the projection is worked out here.';
    for t in select * from intelligence.area_tables(a.slug) loop
      c_created := intelligence.area_col(t.schema_name, t.table_name, array['created_at','date','entry_date','start_date']);
      continue when c_created is null;
      execute format('select coalesce(jsonb_agg(jsonb_build_object(''m'', m, ''k'', k)), ''[]''::jsonb) from (select date_trunc(''month'', %1$I)::date m, count(*) k from %2$I.%3$I where tenant_id = $1 and %1$I >= date_trunc(''month'', current_date) - interval ''5 months'' group by 1) z',
        c_created, t.schema_name, t.table_name) into acc using p_tenant;
      load := load || acc;
    end loop;
    for m in select gs::date mon, coalesce((select sum((x->>'k')::bigint) from jsonb_array_elements(load) x where (x->>'m')::date = gs::date), 0) k
             from generate_series(date_trunc('month', current_date) - interval '5 months', date_trunc('month', current_date), interval '1 month') gs loop
      rows := rows || jsonb_build_object('month', to_char(m.mon, 'YYYY-MM'), 'records', m.k, 'kind', 'Actual');
    end loop;
    select avg((x->>'records')::numeric) into avg3 from (select x from jsonb_array_elements(rows) x offset 3) z;
    select case when avg((x->>'records')::numeric) > 0 then avg3 / avg((x->>'records')::numeric) else 1 end into g from (select x from jsonb_array_elements(rows) x limit 3) z;
    g := least(greatest(coalesce(g, 1), 0.5), 2);
    for i in 1..3 loop
      rows := rows || jsonb_build_object('month', to_char(date_trunc('month', current_date) + make_interval(months => i), 'YYYY-MM'),
        'records', round(coalesce(avg3, 0) * power(g, i / 3.0)), 'kind', 'Projected');
    end loop;
    cols := '[{"key":"month","label":"Month","type":"month"},{"key":"records","label":"Records","type":"number"},{"key":"kind","label":"","type":"text"}]';
    summ := 'Averaging ' || round(coalesce(avg3, 0)) || ' records a month lately; trend ' || case when g > 1.05 then 'rising' when g < 0.95 then 'falling' else 'flat' end || '.';
  else
    raise exception 'Unknown report' using errcode = 'P0002';
  end if;

  return jsonb_build_object('key', p_key, 'title', initcap(lower(a.heading)) || ': ' || coalesce(title, 'report'), 'question', q, 'columns', cols, 'rows', rows, 'base', base,
    'summary', coalesce(summ, jsonb_array_length(rows) || ' rows.'));
end $$;
revoke all on function intelligence.run_area_report(uuid,text) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('analytics.ceo_report_raw(uuid,text,text)'::regprocedure);
begin
  if position('run_area_report' in d) = 0 then
    d := replace(d, $q$  if p_key like 'x:%' then return intelligence.run_report_spec(p_tenant, p_key); end if;$q$,
                    $q$  if p_key like 'x:%' then return intelligence.run_report_spec(p_tenant, p_key); end if;
  if p_key like 'g:%' then return intelligence.run_area_report(p_tenant, p_key); end if;$q$);
    if position('run_area_report' in d) = 0 then raise exception 'hook did not apply'; end if;
    execute d;
  end if;
end $$;
revoke all on function analytics.ceo_report_raw(uuid,text,text) from public, anon;

-- mark the generic titles the engine now answers (titles 2,3,4,5,6,8 always; 9 where the area's revenue can be named)
update intelligence.report_plan p set status = 'built', spec_key = 'g:' || a.slug || ':' || p.n, live_key = null, reason = null
from intelligence.report_areas a
where a.heading = p.heading and p.status = 'not_possible'
  and (p.n in (2, 3, 4, 5, 8) or (p.n = 6 and a.cost_rx is not null) or (p.n = 9 and a.revenue_rx is not null));

notify pgrst, 'reload schema';

-- ---------------------------------------------------------------- applied fixes and additions (977s2-977s6)
-- s2/s5: the plan-title lookup uses the key's number; the workload summary says "1 person carries"/"N people; the busiest carries".
do $$
declare d text := pg_get_functiondef('intelligence.run_area_report(uuid,text)'::regprocedure);
begin
  d := replace(d, 'p.n = run_area_report.n', 'p.n = nullif(split_part(p_key, '':'', 3), '''')::int');
  d := replace(d, $q$else count(*) || ' people; the busiest carries ' || round($q$,
                  $q$else count(*) || case when count(*) = 1 then ' person carries ' else ' people; the busiest carries ' end || round($q$);
  execute d;
end $$;
revoke all on function intelligence.run_area_report(uuid,text) from public, anon, authenticated;

-- s4: Get-ly's own tools keep records of their use; report their activity, backlog, workload, upkeep and trend.
insert into intelligence.report_areas (slug, heading, modules, table_rx, cost_rx, revenue_rx) values
('bi','BI','{analytics}',null,null,null),
('reporting','REPORTING','{analytics,accounting}','(report|board_packs|lender_packs|statement_links|saved)',null,null),
('mobile','MOBILE','{hr,field,shop,inventory}','(offline|^van_|vans$|driver_shifts)',null,null),
('notifications','NOTIFICATIONS','{crm,accounting,shop,subscriptions,scheduler}','(notifications|reminder_log|reminder_whatsapp_log|receipt_emails|order_emails|email_log|reminder_emails)',null,null),
('customization','CUSTOMIZATION','{crm,accounting,governance,hr}','(custom_fields|saved_views|^tags$|segments)',null,null),
('templates','TEMPLATES','{access,accounting,analytics,brain,chat,compensation,crm,discovery,discuss,docs,field,finance,governance,hr,integrations,inventory,iot,manufacturing,marketing,partners,planning,projects,revenue,scheduler,school,shop,social,spend,subscriptions,workforce}','templates?$',null,null),
('exports','EXPORTS','{accounting}','exports',null,null),
('imports','IMPORTS','{accounting,inventory,spend,projects}','(imports$|migration_batches)',null,null),
('migrations','MIGRATIONS','{accounting}','^migration_',null,null)
on conflict (slug) do update set heading = excluded.heading, modules = excluded.modules, table_rx = excluded.table_rx;

-- s6: mark the tool areas
update intelligence.report_plan p set status = 'built', live_key = null,
  reason = case when p.n = 1 then 'Answered by the record upkeep view (every record type and how many there are).'
                when p.n = 7 then 'Answered by the monthly trend view.' end,
  spec_key = 'g:' || a.slug || ':' || case p.n when 1 then 5 when 7 then 8 else p.n end
from intelligence.report_areas a
where a.heading = p.heading and a.slug in ('bi','reporting','mobile','notifications','customization','templates','exports','imports','migrations')
  and p.n in (1, 2, 3, 4, 5, 7, 8);
update intelligence.report_plan p set reason = 'This is a Get-ly tool, not an area of your business: it has no costs, profit or KPIs of its own to report.'
where p.heading in ('BI','REPORTING','MOBILE','NOTIFICATIONS','CUSTOMIZATION','TEMPLATES','EXPORTS','IMPORTS','MIGRATIONS') and p.n in (6, 9, 10);
