-- 934: Every report personalised to the company's industry, trade and country
--
-- intelligence.company_context(p_tenant): industry pack (vocabulary, sector, key modules), trade, country, tax name, currency.
-- intelligence.personalise(text, ctx): the industry's words (Customers -> Patients / Guests, Items -> Services / Menu items,
--   Orders -> Stays) and the country's tax name (Sales tax -> VAT / GST) in titles, questions, summaries, insights and
--   column labels.
-- intelligence.report_modules: which ERP module each report belongs to. A report whose module is one of the industry
--   pack's key modules is flagged for_industry and listed first; the library shows "For your industry".
-- analytics.ceo_report and analytics.ceo_reports apply all of this on the way out (the bodies underneath are unchanged).

create or replace function intelligence.company_context(p_tenant uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with ind as (select i.code, i.pack from core.tenant_industry t join accounting.industry_packs i on i.code = t.code where t.tenant_id = p_tenant),
  cc as (select intelligence.company_country(p_tenant) c)
  select jsonb_build_object(
    'industry', (select code from ind),
    'industry_name', (select coalesce(pack->>'name', initcap(replace(code,'_',' '))) from ind),
    'sector', (select pack->>'sector' from ind),
    'vocabulary', coalesce((select pack->'vocabulary' from ind), '{}'::jsonb),
    'modules', coalesce((select pack->'modules' from ind), '[]'::jsonb),
    'trade', (select template from core.tenant_industry where tenant_id = p_tenant),
    'trade_name', (select initcap(replace(split_part(template,'.',3),'_',' ')) from core.tenant_industry where tenant_id = p_tenant),
    'country', (select c from cc),
    'country_name', (select name from accounting.country_packs where country = (select c from cc)),
    'tax_name', (select coalesce(nullif(t->>'code',''), t->>'name') from accounting.country_packs cp, jsonb_array_elements(coalesce(cp.pack->'taxes','[]')) t
                 where cp.country = (select c from cc) and t->>'kind' in ('vat','gst','sales_tax') limit 1),
    'currency', accounting.base_currency(p_tenant));
$$;

create or replace function intelligence.personalise(t text, ctx jsonb)
returns text language plpgsql immutable set search_path = '' as $$
declare r text := t; v jsonb := coalesce(ctx->'vocabulary', '{}'::jsonb); tax text := ctx->>'tax_name';
begin
  if r is null then return null; end if;
  -- plural before singular, capitalised before lower case
  if coalesce(v->>'customers','Customers') <> 'Customers' then
    r := regexp_replace(r, '\mCustomers\M', v->>'customers', 'g');
    r := regexp_replace(r, '\mcustomers\M', lower(v->>'customers'), 'g');
  end if;
  if coalesce(v->>'customer','Customer') <> 'Customer' then
    r := regexp_replace(r, '\mCustomer\M', v->>'customer', 'g');
    r := regexp_replace(r, '\mcustomer\M', lower(v->>'customer'), 'g');
  end if;
  if coalesce(v->>'items','Items') <> 'Items' then
    r := regexp_replace(r, '\mItems\M', v->>'items', 'g');
    r := regexp_replace(r, '\mitems\M', lower(v->>'items'), 'g');
  end if;
  if coalesce(v->>'item','Item') <> 'Item' then
    r := regexp_replace(r, '\mItem\M', v->>'item', 'g');
    r := regexp_replace(r, '\mitem\M', lower(v->>'item'), 'g');
  end if;
  if coalesce(v->>'order','Order') not in ('Order') and v ? 'order' then
    r := regexp_replace(r, '\mOrders\M', (v->>'order')||'s', 'g');
    r := regexp_replace(r, '\morders\M', lower(v->>'order')||'s', 'g');
    r := regexp_replace(r, '\mOrder\M', v->>'order', 'g');
    r := regexp_replace(r, '\morder\M', lower(v->>'order'), 'g');
  end if;
  if tax is not null and tax <> '' then
    r := regexp_replace(r, '\mSales tax\M', tax, 'g');
    r := regexp_replace(r, '\msales tax\M', tax, 'g');
  end if;
  return r;
end $$;

create table if not exists intelligence.report_modules (
  pattern text primary key,
  module text not null
);
alter table intelligence.report_modules enable row level security;
delete from intelligence.report_modules where true;
insert into intelligence.report_modules(pattern, module) values
  ('pnl_monthly','accounting'), ('gross_margin','accounting'), ('cash_monthly','accounting'), ('expense_trend','accounting'), ('ar_aging','accounting'),
  ('ap_aging','accounting'), ('top_suppliers','procurement'), ('cash_13w','accounting'), ('working_capital','accounting'), ('tax_by_month','accounting'),
  ('cost_centers','accounting'), ('collections','accounting'), ('book_quality','accounting'), ('country','accounting'),
  ('top_customers','crm'), ('new_customers','crm'), ('quiet_customers','crm'), ('pipeline','crm'),
  ('headcount','hr'), ('payroll_share','hr'), ('leave','hr'),
  ('stock_value','inventory'), ('reorder','inventory'), ('slow_stock','inventory'),
  ('fulfilment','shop'), ('production','manufacturing'), ('field_service','field'), ('support_sla','chat'), ('supplier_delivery','procurement'), ('bookings_use','scheduler'),
  ('trade','industry'), ('industry_kpis','industry'),
  ('module:finance','accounting'), ('module:sales','crm'), ('module:people','hr'), ('module:manufacturing','manufacturing'), ('module:inventory','inventory'),
  ('module:field','field'), ('module:bookings','scheduler'), ('module:commerce','shop'), ('module:projects','projects'), ('module:support','chat'),
  ('module:subscriptions','subscriptions'), ('module:property','accounting'), ('module:hospitality','pos'), ('module:health','scheduler'),
  ('module:learning','school'), ('module:agriculture','industry'), ('module:jewellery','inventory'), ('module:industry','industry'),
  ('dept:accounting','accounting'), ('dept:finance','finance'), ('dept:revenue','revenue'), ('dept:subscriptions','subscriptions'), ('dept:spend','spend'),
  ('dept:crm','crm'), ('dept:marketing','marketing'), ('dept:social','social'), ('dept:discovery','discovery'), ('dept:partners','partners'),
  ('dept:shop','shop'), ('dept:inventory','inventory'), ('dept:manufacturing','manufacturing'), ('dept:projects','projects'), ('dept:field','field'),
  ('dept:scheduler','scheduler'), ('dept:hr','hr'), ('dept:compensation','hr'), ('dept:workforce','workforce'), ('dept:school','school'),
  ('dept:chat','chat'), ('dept:docs','docs'), ('dept:discuss','discuss'), ('dept:governance','governance'), ('dept:access','access'),
  ('dept:planning','accounting'), ('dept:analytics','analytics'), ('dept:integrations','integrations'), ('dept:iot','iot'), ('dept:brain','analytics');

-- Report: personalise on the way out
alter function analytics.ceo_report(uuid, text, text) rename to ceo_report_raw;
create or replace function analytics.ceo_report(p_tenant uuid, p_key text, p_param text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb := analytics.ceo_report_raw(p_tenant, p_key, p_param); ctx jsonb := intelligence.company_context(p_tenant);
begin
  return r || jsonb_build_object(
    'title', intelligence.personalise(r->>'title', ctx),
    'summary', intelligence.personalise(r->>'summary', ctx),
    'insights', coalesce((select jsonb_agg(intelligence.personalise(x, ctx)) from jsonb_array_elements_text(coalesce(r->'insights','[]'::jsonb)) x), '[]'::jsonb),
    'columns', coalesce((select jsonb_agg(c || jsonb_build_object('label', intelligence.personalise(c->>'label', ctx))) from jsonb_array_elements(coalesce(r->'columns','[]'::jsonb)) c), '[]'::jsonb),
    'context', ctx - 'vocabulary');
end $$;

-- Catalogue: personalised wording, industry flag, industry reports first, context for the header
alter function analytics.ceo_reports(uuid) rename to ceo_reports_roles;
create or replace function analytics.ceo_reports(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb := analytics.ceo_reports_roles(p_tenant); ctx jsonb := intelligence.company_context(p_tenant); reps jsonb;
begin
  select jsonb_agg(x order by (x->>'for_industry')::boolean desc, ord) into reps from (
    select e || jsonb_build_object(
             'title', intelligence.personalise(e->>'title', ctx),
             'question', intelligence.personalise(e->>'question', ctx),
             'module', m.module,
             'for_industry', coalesce(m.module = 'industry' or (ctx->'modules') ? m.module, false)) x, ord
    from jsonb_array_elements(r->'reports') with ordinality q(e, ord)
    left join lateral (select module from intelligence.report_modules rm where e->>'key' like rm.pattern order by length(rm.pattern) desc limit 1) m on true) z;
  return r || jsonb_build_object('reports', reps, 'context', ctx - 'vocabulary',
    'industry_count', (select count(*) from jsonb_array_elements(reps) e where (e->>'for_industry')::boolean and (e->>'available')::boolean));
end $$;

revoke all on function intelligence.company_context(uuid), intelligence.personalise(text, jsonb), analytics.ceo_report_raw(uuid, text, text), analytics.ceo_reports_roles(uuid) from public, anon, authenticated;
revoke all on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) from public, anon;
grant execute on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) to authenticated;

-- 934b/934c (applied): tax name = the code only when it is an acronym (VAT, GST), else the tax's name when 30
-- characters or fewer, else none (stays "Sales tax"). personalise() swaps words for numbered tokens first and expands
-- them after, so a replacement is never replaced again ("Menu items", not "Menu menu items").

-- 934d (applied): "For your industry" only for the trade, the industry report and industry-specific modules of the
-- pack (accounting, crm, hr and analytics are in every pack, so they no longer count).
-- Data fix (applied): module scorecards for agriculture, jewellery, hospitality, health and other industry measures
-- get their own module tags, so they are only flagged for packs that list those modules.
update intelligence.report_modules set module = case pattern when 'module:agriculture' then 'agriculture' when 'module:jewellery' then 'jewellery'
  when 'module:industry' then 'industry_other' when 'module:hospitality' then 'hospitality' when 'module:health' then 'health' end
where pattern in ('module:agriculture','module:jewellery','module:industry','module:hospitality','module:health');
