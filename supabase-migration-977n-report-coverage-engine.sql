-- 977n: report coverage audit and report-spec engine
--  The plan file CEO-REPORTS-970-TITLES.md (21 Nov) lists 740 titles under 74 headings (not 970/97). Each title is
--  recorded in intelligence.report_plan with a status: 'live' (an existing report answers it, live_key), 'built'
--  (a new spec report, spec_key), 'not_possible' (the ERP does not hold the data; reason), or 'todo'.
--  New reports are rows in intelligence.report_specs: a tested read-only query over one company's data ($1 = tenant),
--  run by intelligence.run_report_spec and listed in the Reports library beside the 81 built-in reports.

create table if not exists intelligence.report_plan (
  id serial primary key,
  heading text not null,
  n int not null,
  title text not null,
  status text not null default 'todo' check (status in ('todo','live','built','not_possible')),
  live_key text, spec_key text, reason text,
  unique (heading, n));
alter table intelligence.report_plan enable row level security;

insert into intelligence.report_plan (heading, n, title) values
('ACCOUNTING',1,'Revenue vs Target'),
('ACCOUNTING',2,'Gross Margin Trend'),
('ACCOUNTING',3,'Cash Burn Rate'),
('ACCOUNTING',4,'Accounts Receivable Aging'),
('ACCOUNTING',5,'Top 20 Customers by Revenue'),
('ACCOUNTING',6,'Expense by Category Trending'),
('ACCOUNTING',7,'Days Sales Outstanding (DSO)'),
('ACCOUNTING',8,'Profitability by Department'),
('ACCOUNTING',9,'Debt Service Coverage Ratio'),
('ACCOUNTING',10,'Budget vs Actual Variance'),
('FINANCE',1,'Monthly Earnings Report (P&L)'),
('FINANCE',2,'Cash Position & Forecast'),
('FINANCE',3,'Budget vs Actual Full Year'),
('FINANCE',4,'Key Financial Ratios'),
('FINANCE',5,'Debt Maturity Schedule'),
('FINANCE',6,'Monthly Cash Flow Waterfall'),
('FINANCE',7,'Cost of Capital Trending'),
('FINANCE',8,'Accounts Receivable Aging'),
('FINANCE',9,'Tax Provision & Rate'),
('FINANCE',10,'Key Metrics Dashboard'),
('REVENUE',1,'Subscription Revenue Breakdown'),
('REVENUE',2,'Monthly Recurring Revenue (MRR) Trending'),
('REVENUE',3,'Customer Cohort Retention'),
('REVENUE',4,'Revenue Recognition Pipeline'),
('REVENUE',5,'Net Revenue Retention (NRR)'),
('REVENUE',6,'Contract Pipeline & Forecast'),
('REVENUE',7,'Customer Concentration Risk'),
('REVENUE',8,'Pricing & Plan Performance'),
('REVENUE',9,'Downgrade & Churn Drivers'),
('REVENUE',10,'Annual Contract Value (ACV) Trend'),
('HR',1,'Headcount & Hiring Plan'),
('HR',2,'Payroll Cost as % Revenue'),
('HR',3,'Turnover Rate & Risk'),
('HR',4,'High Performer Retention'),
('HR',5,'Compensation Benchmarking'),
('HR',6,'Productivity per Employee'),
('HR',7,'Promotion & Development Pipeline'),
('HR',8,'Hiring Cost per Hire'),
('HR',9,'Sick Leave & Absence Tracking'),
('HR',10,'Salary Budget Forecast'),
('INVENTORY',1,'Inventory Turnover Ratio'),
('INVENTORY',2,'Obsolete Stock Report'),
('INVENTORY',3,'Cost of Goods Sold Trend'),
('INVENTORY',4,'Supplier Concentration Risk'),
('INVENTORY',5,'Inventory Level vs Target'),
('INVENTORY',6,'SKU Rationalization'),
('INVENTORY',7,'Inventory Write-off Trend'),
('INVENTORY',8,'Just-in-Time Performance'),
('INVENTORY',9,'Carrying Cost Analysis'),
('INVENTORY',10,'Demand Forecast vs Actual'),
('CRM',1,'Sales Pipeline Value & Conversion'),
('CRM',2,'Win Rate by Product/Region'),
('CRM',3,'Sales Rep Performance Ranking'),
('CRM',4,'Deal Cycle Length by Stage'),
('CRM',5,'Customer Acquisition Cost (CAC)'),
('CRM',6,'Lost Deal Analysis'),
('CRM',7,'Account Penetration Opportunity'),
('CRM',8,'Forecast Accuracy'),
('CRM',9,'Churn & Renewal Risk'),
('CRM',10,'Customer Lifetime Value (LTV)'),
('SHOP',1,'Daily Sales & Trend'),
('SHOP',2,'Average Order Value (AOV) & Trend'),
('SHOP',3,'Product Mix & Profitability'),
('SHOP',4,'Customer Acquisition & Retention'),
('SHOP',5,'Return Rate & Impact'),
('SHOP',6,'Payment Methods & Conversion'),
('SHOP',7,'Promotional Effectiveness'),
('SHOP',8,'Inventory vs Sales Mismatch'),
('SHOP',9,'Cart Abandonment Rate'),
('SHOP',10,'Geographic Sales Performance'),
('MANUFACTURING',1,'Production Output vs Target'),
('MANUFACTURING',2,'Cost per Unit Trending'),
('MANUFACTURING',3,'Quality Rate & Rework Cost'),
('MANUFACTURING',4,'Equipment Utilization & Downtime'),
('MANUFACTURING',5,'On-Time Delivery Rate'),
('MANUFACTURING',6,'Supplier Performance Scorecard'),
('MANUFACTURING',7,'Work-in-Progress (WIP) Inventory'),
('MANUFACTURING',8,'Capacity Planning & Constraint'),
('MANUFACTURING',9,'Scrap & Waste Rate'),
('MANUFACTURING',10,'Labor Productivity Trend'),
('PROJECTS',1,'Project Portfolio Status'),
('PROJECTS',2,'Budget Variance Across Portfolio'),
('PROJECTS',3,'Project ROI Analysis'),
('PROJECTS',4,'Resource Utilization Across Projects'),
('PROJECTS',5,'Project Timeline vs Plan'),
('PROJECTS',6,'Risk & Issue Tracking'),
('PROJECTS',7,'Scope Change Impact'),
('PROJECTS',8,'Project Profitability'),
('PROJECTS',9,'Milestone Achievement Rate'),
('PROJECTS',10,'Project Portfolio Performance vs Forecast')
on conflict (heading, n) do update set title = excluded.title;
-- the other 65 headings all repeat the same 10 generic titles
insert into intelligence.report_plan (heading, n, title)
select h, g.n::int, g.t from unnest(array['SPEND','FIELD SERVICE','PAYROLL','COMPENSATION','RECRUITMENT','LEARNING','QUALITY','LOGISTICS','SUPPLY CHAIN','PROCUREMENT','PLANNING','ANALYTICS','BI','REPORTING','GOVERNANCE','COMPLIANCE','AUDIT','RISK','INSURANCE','CONTRACTS','LEGAL','MARKETING','ADVERTISING','PRICING','SALES','DISCOVERY','BILLING','SUBSCRIPTION','COLLECTIONS','GRANTS','NONPROFITS','HEALTHCARE','EDUCATION','REAL ESTATE','CONSTRUCTION','HOSPITALITY','RESTAURANTS','RETAIL','ECOMMERCE','VEHICLES','EQUIPMENT','ASSETS','MAINTENANCE','IOT','SCHEDULER','CHAT','DOCUMENTS','API','MOBILE','PARTNER','SECURITY','MORNING','NOTIFICATIONS','INTEGRATIONS','WEBHOOKS','CUSTOMIZATION','TEMPLATES','WORKFLOWS','AUTOMATION','RULES','AI_SETUP','EXPORTS','IMPORTS','MIGRATIONS','API_KEY']) h
cross join unnest(array['Business Overview Dashboard','Performance vs Target','Top Issues & Risks','Resource Utilization','Quality & Compliance','Cost Analysis','Growth & Trending','Forecast vs Actual','Profitability Analysis','Strategic KPIs']) with ordinality g(t, n)
on conflict (heading, n) do update set title = excluded.title;

create table if not exists intelligence.report_specs (
  key text primary key check (key ~ '^x:[a-z0-9_]{3,60}$'),
  module text not null,
  grp text not null,
  title text not null,
  question text not null,
  sql text not null check (position('$1' in sql) > 0),
  summary_sql text check (summary_sql is null or position('$1' in summary_sql) > 0),
  columns jsonb not null,
  requires text,          -- schema.table that must hold rows for this company before the report shows as available
  sort int not null default 0);
alter table intelligence.report_specs enable row level security;

-- runs one spec for one company; specs are written in migrations only, never from user input
create or replace function intelligence.run_report_spec(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s intelligence.report_specs; rows jsonb; summ text;
begin
  select * into s from intelligence.report_specs where key = p_key;
  if s.key is null then raise exception 'Unknown report' using errcode = 'P0002'; end if;
  execute format('select coalesce(jsonb_agg(to_jsonb(q)), ''[]''::jsonb) from (%s) q', s.sql) into rows using p_tenant;
  if s.summary_sql is not null then execute s.summary_sql into summ using p_tenant; end if;
  return jsonb_build_object('key', s.key, 'title', s.title, 'question', s.question, 'columns', s.columns, 'rows', rows,
    'summary', coalesce(summ, jsonb_array_length(rows) || ' row' || case when jsonb_array_length(rows) = 1 then '' else 's' end || '.'));
end $$;
revoke all on function intelligence.run_report_spec(uuid,text) from public, anon, authenticated;

-- is there data for this company in the table a spec needs?
create or replace function intelligence.spec_available(p_tenant uuid, p_requires text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare ok boolean;
begin
  if p_requires is null then return true; end if;
  execute format('select exists (select 1 from %s where tenant_id = $1)', p_requires) into ok using p_tenant;
  return ok;
exception when others then return false;
end $$;
revoke all on function intelligence.spec_available(uuid,text) from public, anon, authenticated;

-- plug specs into the Reports library list and the report runner
do $$
declare d text;
begin
  d := pg_get_functiondef('analytics.ceo_reports_base(uuid)'::regprocedure);
  if position('report_specs' in d) = 0 then
    d := replace(d, $q$        'question', 'Every record this department keeps: how much, how recent, rising or falling.', 'available', true) order by sort)
      from intelligence.departments), '[]'::jsonb));$q$,
                    $q$        'question', 'Every record this department keeps: how much, how recent, rising or falling.', 'available', true) order by sort)
      from intelligence.departments), '[]'::jsonb)
    || coalesce((select jsonb_agg(jsonb_build_object('key', s.key, 'group', s.grp, 'title', s.title, 'question', s.question, 'module', s.module,
        'available', intelligence.spec_available(p_tenant, s.requires)) order by s.grp, s.sort, s.title)
      from intelligence.report_specs s), '[]'::jsonb));$q$);
    if position('report_specs' in d) = 0 then raise exception 'ceo_reports_base patch did not apply'; end if;
    execute d;
  end if;
  d := pg_get_functiondef('analytics.ceo_reports(uuid)'::regprocedure);
  if position('coalesce(m.module, e->>''module'')' in d) = 0 then
    d := replace(d, $q$'module', m.module,$q$, $q$'module', coalesce(m.module, e->>'module'),$q$);
    d := replace(d, $q$coalesce(m.module = 'industry' or ((ctx->'modules') ? m.module and m.module not in ('accounting','crm','hr','analytics')), false)$q$,
                    $q$coalesce(coalesce(m.module, e->>'module') = 'industry' or ((ctx->'modules') ? coalesce(m.module, e->>'module') and coalesce(m.module, e->>'module') not in ('accounting','crm','hr','analytics')), false)$q$);
    execute d;
  end if;
  d := pg_get_functiondef('analytics.ceo_report_raw(uuid,text,text)'::regprocedure);
  if position('run_report_spec' in d) = 0 then
    d := replace(d, $q$  if p_key = 'ceo_brief' then return intelligence.ceo_brief(p_tenant, p_param); end if;$q$,
                    $q$  if p_key = 'ceo_brief' then return intelligence.ceo_brief(p_tenant, p_param); end if;
  if p_key like 'x:%' then return intelligence.run_report_spec(p_tenant, p_key); end if;$q$);
    if position('run_report_spec' in d) = 0 then raise exception 'ceo_report_raw patch did not apply'; end if;
    execute d;
  end if;
end $$;
revoke all on function analytics.ceo_reports_base(uuid) from public, anon;
revoke all on function analytics.ceo_reports(uuid) from public, anon;
revoke all on function analytics.ceo_report_raw(uuid,text,text) from public, anon;

-- the audit, for the coverage page (owner, admin, accountant)
create or replace function analytics.report_coverage(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return jsonb_build_object(
    'totals', (select jsonb_object_agg(status, n) from (select status, count(*) n from intelligence.report_plan group by status) z),
    'items', coalesce((select jsonb_agg(jsonb_build_object('heading', p.heading, 'n', p.n, 'title', p.title, 'status', p.status,
        'key', coalesce(p.spec_key, p.live_key), 'reason', p.reason) order by p.id) from intelligence.report_plan p), '[]'::jsonb));
end $$;
revoke all on function analytics.report_coverage(uuid) from public, anon;
grant execute on function analytics.report_coverage(uuid) to authenticated;

notify pgrst, 'reload schema';
