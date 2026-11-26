-- 940: Rule-based explanations for every module, industry and country (no AI)
--
-- Schema `explain` holds the rules; functions are in 941. Nothing here calls an AI model.
--   explain.modules         every ERP module (lib/nav.ts) with the DB schemas it owns and the words that pick its measures
--   explain.measure_modules which of the 302 measured KPIs (core.kpi_measures) belong to which module
--   explain.thresholds      target and warning lines per measure pattern, with sector overrides (industry layer)
--   explain.actions         what to do next, by measure pattern and status
--   explain.kpi_history     daily values so explanations can say what changed (cron explain-daily-snapshot)
--   explain.due_sources     tables with a due date and a status, so any module can report items past their date

create schema if not exists explain;
revoke all on schema explain from public, anon, authenticated;

create table if not exists explain.modules (
  key text primary key,
  name text not null,
  path text not null,
  schemas text[] not null default '{}',
  words text,                -- regex over measure key/label/description; null = no measures of its own
  scope text not null default 'module'  -- module | pack (all of the company's industry KPIs) | country | industry | setup
);

insert into explain.modules (key, name, path, schemas, words, scope) values
 ('assistant','Assistant','/saas/assistant','{}',null,'module'),
 ('brain','Brain','/saas/brain','{brain}',null,'pack'),
 ('crm','CRM','/saas/crm','{crm}','customer|client|lead|deal|quote|repeat|churn|member|patient|guest|renewal|retention|enquir','module'),
 ('discovery','Discovery','/saas/discovery','{discovery}','lead|prospect|enquir','module'),
 ('chat','Chat','/saas/chat','{chat}','ticket|reply|response time|resolution|complaint|satisfaction','module'),
 ('social','Social','/saas/social','{social}','post|follower|engagement|review','module'),
 ('accounting','Accounting','/saas/accounting','{accounting}','invoice|receivabl|payabl|bill|ledger|journal|vat|tax|write.?off|collection|overdue|dso|margin|unbilled|fee','module'),
 ('finance','Finance','/saas/finance','{finance,treasury}','cash|runway|deposit|loan|budget|treasury|bank|collection|receivabl|portfolio|arrears','module'),
 ('inventory','Inventory','/saas/inventory','{inventory,wms}','stock|item|sku|warehouse|reorder|slow|below|crate|shrink|sell.?through|markdown|expir|spoil|waste','module'),
 ('projects','Projects','/saas/projects','{projects}','project|task|billable|unbilled|hours|milestone|utili[sz]ation|budget','module'),
 ('docs','Documents','/saas/docs','{docs}','document|contract|signature|licen[cs]e|expir','module'),
 ('field','Field service','/saas/field','{field}','job|visit|repair|technician|dispatch|first.?time|warranty|call.?out|service','module'),
 ('school','School','/saas/school','{learning}','student|pupil|child|enrol|attendance|fee|class|parent|grade|exam','module'),
 ('subscriptions','Subscriptions','/saas/subscriptions','{billing}','mrr|subscri|recurring|churn|renewal|member|rental|lease','module'),
 ('discuss','Team chat','/saas/discuss','{discuss}',null,'module'),
 ('workforce','Hiring','/saas/workforce','{workforce,talent}','hire|hiring|candidate|vacanc|contractor|time to fill|offer','module'),
 ('iot','Devices','/saas/iot','{iot}','sensor|device|temperature|meter|energy|reading|downtime','module'),
 ('manufacturing','Manufacturing','/saas/manufacturing','{mfg,qa}','mfg|production|work order|yield|scrap|qc|gmp|batch|downtime|oee|steel|output|defect|rework|bom','module'),
 ('hr','HR','/saas/hr','{hr}','staff|employee|shift|absen|attendance|leave|overtime|headcount|payroll|wage|turnover|training','module'),
 ('scheduler','Scheduler','/saas/scheduler','{scheduler}','booking|appointment|no.?show|slot|occupan|booked|reservation|utili[sz]ation','module'),
 ('meetings','Meetings','/saas/video','{scheduler}','meeting|appointment|no.?show','module'),
 ('analytics','Analytics','/saas/analytics','{analytics}',null,'pack'),
 ('integrations','Integrations','/saas/integrations','{integrations}',null,'module'),
 ('developer_api','Developer API','/saas/api','{}',null,'module'),
 ('import','Import','/saas/import','{}',null,'module'),
 ('shop','Shop','/saas/shop','{commerce,pos}','sale|order|basket|return|covers|ticket|shop|till|average|sell|channel','module'),
 ('marketing','Marketing','/saas/marketing','{marketing}','campaign|lead|channel|conversion|source|enquir|booking','module'),
 ('partners','Partners','/saas/partners','{market}','partner|franchise|seller|commission|royalt','module'),
 ('revenue','Revenue','/saas/revenue','{revenue}','revenue|sales|price|discount|margin|mrr|average','module'),
 ('spend','Spend','/saas/spend','{spend}','spend|expense|budget|cost|purchase','module'),
 ('compensation','Compensation','/saas/compensation','{comp}','pay|wage|salary|bonus|commission|overtime','module'),
 ('travel','Travel','/saas/travel','{spend}','travel|trip|mileage|expense','module'),
 ('governance','Governance','/saas/governance','{grc}','inspection|incident|compliance|audit|gmp|safety|licen[cs]e|expir|risk|complaint','module'),
 ('mobile','Mobile app','/saas/mobile','{}',null,'module'),
 ('countries','Countries','/saas/countries','{}',null,'country'),
 ('industries','Industries','/saas/industries','{}',null,'industry'),
 ('setup','Setup','/saas/setup','{setup}',null,'setup'),
 ('access','Access','/saas/access','{access}',null,'module'),
 ('security','Security','/saas/security','{}',null,'module'),
 ('morning','Morning summary','/saas/morning','{}',null,'pack'),
 ('team','Team and settings','/saas/team','{}',null,'module'),
 ('procurement','Procurement','/saas/inventory/requests','{procure}','purchase|supplier|vendor|order lead|lead time|rfq','module'),
 ('supply_chain','Supply Chain','/saas/inventory/replenishment','{inventory,wms}','stock|delivery|deliveries|courier|lead time|warehouse|replenish|on.?time','module'),
 ('ceo','CEO view','/saas/analytics/ceo','{}',null,'pack'),
 ('forecasting','Forecasting','/saas/analytics/forecast','{planning}','sales|forecast|revenue|budget|cash','module'),
 ('contracts','Contracts','/saas/docs/contracts','{docs}','contract|renewal|lease|expir|signature','module'),
 ('tax','Tax','/saas/accounting/taxes','{einvoice}','vat|tax|zakat|duty|withholding','module'),
 ('partners_portal','Partner Portal','/saas/partners','{market}','partner|franchise|seller|commission','module'),
 ('learning','Learning','/saas/hr/learning','{learning}','training|course|certif|learning|lesson','module'),
 ('ecommerce','E-commerce','/saas/shop/products','{commerce}','order|basket|return|online|courier|delivery|channel|sell','module'),
 ('pos','POS','/saas/shop/register','{pos}','sale|till|ticket|covers|average|today|cash','module'),
 ('marketplace','Marketplace','/saas/partners/sellers','{market}','seller|marketplace|commission|listing','module'),
 ('sustainability','Sustainability','/saas/governance/carbon','{grc}','energy|carbon|emission|fuel|waste|water','module'),
 ('audit','Audit','/saas/governance/audits','{grc}','audit|inspection|finding|gmp','module'),
 ('planning','Planning','/saas/accounting/planning','{planning}','budget|forecast|plan','module'),
 ('compliance','Compliance','/saas/governance/compliance','{grc}','compliance|licen[cs]e|expir|inspection|certif|gmp|safety','module'),
 ('scenarios','Scenario Planning','/saas/analytics/plans','{planning}','sales|margin|cash|budget','module')
on conflict (key) do update set name = excluded.name, path = excluded.path, schemas = excluded.schemas, words = excluded.words, scope = excluded.scope;

create table if not exists explain.measure_modules (
  measure text not null,
  module text not null references explain.modules(key) on delete cascade,
  primary key (measure, module)
);

-- Refill from the words above; any measure no module claims goes to Analytics
create or replace function explain.map_measures() returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from explain.measure_modules where true;
  insert into explain.measure_modules (measure, module)
  select k.key, m.key from core.kpi_measures k join explain.modules m on m.words is not null
   where (k.key||' '||coalesce(k.label,'')||' '||coalesce(k.description,'')) ~* m.words
  on conflict do nothing;
  insert into explain.measure_modules (measure, module)
  select k.key, 'analytics' from core.kpi_measures k
   where not exists (select 1 from explain.measure_modules mm where mm.measure = k.key)
  on conflict do nothing;
  select count(*) into n from explain.measure_modules;
  return n;
end $$;
select explain.map_measures();

-- Target (good) and warning (act) lines. Direction comes from core.kpi_measures.higher_is_better.
-- sector null = every industry; a sector row wins over the general one (higher priority).
create table if not exists explain.thresholds (
  id serial primary key,
  pattern text not null,      -- regex over measure key + label
  unit text,                  -- null = any unit
  sector text,                -- accounting.industry_packs.pack->>'sector'; null = all
  good numeric not null,
  act numeric not null,
  priority int not null default 10,
  basis text                  -- where the line comes from, shown to the user
);
truncate explain.thresholds restart identity;
insert into explain.thresholds (pattern, unit, sector, good, act, priority, basis) values
 -- money owed and collection
 ('overdue|arrears|past due','percent',null,5,20,10,'common credit-control practice'),
 ('dso|days to get paid|debtor days','days',null,30,60,10,'standard 30-day terms'),
 ('collection rate|collected','percent',null,95,85,10,'common credit-control practice'),
 ('write.?off|bad debt','percent',null,1,3,10,'common credit-control practice'),
 -- margins (general, then by sector)
 ('gross.?margin','percent',null,40,20,10,'typical small-business gross margin'),
 ('gross.?margin','percent','Food and hospitality',65,55,20,'restaurant and food-service norms'),
 ('gross.?margin','percent','Hospitality',65,55,20,'hospitality norms'),
 ('gross.?margin','percent','Retail and commerce',35,20,20,'retail norms'),
 ('gross.?margin','percent','Retail and trade',30,15,20,'trading and wholesale norms'),
 ('gross.?margin','percent','Manufacturing',30,15,20,'manufacturing norms'),
 ('gross.?margin','percent','Construction and property',20,10,20,'construction norms'),
 ('gross.?margin','percent','Professional services',50,30,20,'professional-services norms'),
 ('gross.?margin','percent','Distribution and logistics',20,10,20,'logistics norms'),
 ('food cost','percent',null,30,38,10,'restaurant food-cost norms'),
 ('net.?margin','percent',null,10,0,10,'break-even line'),
 -- people and time
 ('billable|utili[sz]ation','percent',null,75,55,10,'professional-services norms'),
 ('billable|utili[sz]ation','percent','Professional services',75,60,20,'professional-services norms'),
 ('attendance','percent',null,95,85,10,'common attendance targets'),
 ('absen','percent',null,3,6,10,'common absence targets'),
 ('turnover|attrition','percent',null,10,25,10,'annual staff turnover norms'),
 ('overtime','percent',null,5,15,10,'common overtime limits'),
 -- customers
 ('churn','percent',null,2,8,10,'monthly churn norms'),
 ('repeat|retention|return.*customer','percent',null,40,20,10,'repeat-customer norms'),
 ('acceptance|conversion|win rate|quote','percent',null,50,25,10,'common conversion lines'),
 ('no.?show','percent',null,5,12,10,'appointment no-show norms'),
 ('satisfaction|csat','percent',null,85,70,10,'customer-satisfaction norms'),
 ('occupan|booked|fill','percent',null,80,55,10,'occupancy norms'),
 ('occupan|booked|fill','percent','Hospitality',75,55,20,'hotel occupancy norms'),
 ('occupan|booked|fill','percent','Health',85,70,20,'clinic chair and room utilisation norms'),
 -- operations
 ('on.?time','percent',null,95,85,10,'delivery and service norms'),
 ('first.?time|first visit','percent',null,85,70,10,'field-service first-time-fix norms'),
 ('yield|oee|efficien','percent',null,85,65,10,'manufacturing norms'),
 ('scrap|defect|reject|rework|spoil|waste|shrink','percent',null,2,5,10,'quality norms'),
 ('return','percent',null,5,12,10,'returns norms'),
 ('markdown','percent',null,10,25,10,'retail markdown norms'),
 ('sell.?through','percent',null,70,45,10,'retail sell-through norms'),
 ('mortality','percent',null,3,8,10,'livestock and aquaculture norms'),
 ('budget used|budget_used','percent',null,90,105,10,'stay within budget'),
 ('reply|response','minutes',null,60,240,10,'customer-service response norms'),
 ('resolution','hours',null,24,72,10,'support resolution norms'),
 ('repair|turnaround|lead time|order to|days to','days',null,3,7,10,'service turnaround norms'),
 ('kitchen|ticket time','minutes',null,15,25,10,'kitchen ticket-time norms');

create table if not exists explain.actions (
  id serial primary key,
  pattern text not null,
  status text not null default 'act',   -- act | watch | good | any
  text text not null
);
truncate explain.actions restart identity;
insert into explain.actions (pattern, status, text) values
 ('overdue|arrears|past due|receivabl|dso|collection','act','Start with the oldest and largest amounts: call them this week rather than emailing.'),
 ('overdue|arrears|past due|receivabl|dso|collection','act','Turn on automatic reminders in Accounting and add a late-payment line to your invoice terms.'),
 ('overdue|arrears|past due|receivabl|dso|collection','watch','Send reminders 3 days before the due date, not after it.'),
 ('gross.?margin|food cost|margin','act','Check your three biggest-selling items: a price rise or a cheaper supplier on those moves margin most.'),
 ('gross.?margin|food cost|margin','act','Look for discounts and free items given away in the period; they come straight off margin.'),
 ('gross.?margin|food cost|margin','watch','Compare this month''s purchase prices with last quarter''s for your top suppliers.'),
 ('stock|below|reorder|slow|sell.?through|markdown|shrink|expir|spoil|waste','act','Set reorder points on the items involved so the system raises a purchase request before they run out.'),
 ('slow|sell.?through|markdown|expir|spoil','act','Bundle or discount slow items before they expire, and stop reordering them.'),
 ('billable|utili[sz]ation|unbilled','act','Make sure everyone logs time daily; unlogged hours are the most common cause of low billable time.'),
 ('unbilled','act','Invoice the unbilled hours now: work billed late is paid late.'),
 ('churn|retention|repeat|renewal','act','Call the customers who left or did not come back this month and ask why; fix the most common answer first.'),
 ('churn|retention|repeat|renewal','watch','Set a renewal reminder 30 days before each contract or membership ends.'),
 ('no.?show','act','Send a reminder the day before and take a deposit for first-time bookings.'),
 ('occupan|booked|fill|utili[sz]ation','act','Open your quietest days to offers or online booking; empty slots cost the same as full ones.'),
 ('acceptance|conversion|win rate|quote','act','Follow up every open quote within 48 hours and give a clear expiry date.'),
 ('attendance|absen','act','Contact the people with the most missed days and record the reason; patterns show up fast.'),
 ('overtime','act','Check the rota for shifts that are always short and hire or move cover there.'),
 ('on.?time|delivery|deliveries|courier|lead time','act','List the late orders by supplier or driver; one source usually causes most delays.'),
 ('first.?time|repair|warranty','act','Check which parts were missing on repeat visits and stock them in the vans.'),
 ('scrap|defect|reject|rework|yield|oee|qc|gmp','act','Find the line or batch with the most rejects and run a quality check there first.'),
 ('reply|response|resolution|ticket','act','Set up canned replies for the five most common questions and route new tickets automatically.'),
 ('budget','act','Freeze non-essential spend on the lines that are over and review them with the budget owner.'),
 ('inspection|incident|compliance|audit|licen[cs]e|expir|safety','act','Assign an owner and a date to every open item; nothing closes without one.'),
 ('mortality','act','Check water, feed and temperature records for the affected batches and call your vet or specialist.'),
 ('cash|runway|deposit','act','Collect what is overdue and delay non-essential payments until cash recovers.'),
 ('.','good','Keep doing what you are doing; check again next month.'),
 ('.','watch','Keep an eye on it this month; it is not yet a problem.'),
 ('.','act','Look at the records behind this number in this module and fix the biggest single cause first.');

create table if not exists explain.kpi_history (
  tenant_id uuid not null,
  measure text not null,
  day date not null,
  value numeric,
  primary key (tenant_id, measure, day)
);
create index if not exists kpi_history_lookup on explain.kpi_history (tenant_id, measure, day desc);

-- Tables with a due date and a status: any module can say how many of its items are past their date
create table if not exists explain.due_sources (
  schema_name text not null,
  table_name text not null,
  due_col text not null,
  status_col text not null,
  label text not null,
  primary key (schema_name, table_name)
);
create or replace function explain.map_due_sources() returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from explain.due_sources where true;
  insert into explain.due_sources (schema_name, table_name, due_col, status_col, label)
  select t.table_schema, t.table_name,
         (select c.column_name from information_schema.columns c where c.table_schema = t.table_schema and c.table_name = t.table_name
            and c.column_name in ('due_date','due_on','due_at','expires_at','expiry_date','expires_on','valid_until','end_date','next_due','deadline')
            and c.data_type in ('date','timestamp with time zone','timestamp without time zone')
          order by array_position(array['due_date','due_on','due_at','deadline','next_due','expiry_date','expires_on','expires_at','valid_until','end_date'], c.column_name::text) limit 1),
         (select c.column_name from information_schema.columns c where c.table_schema = t.table_schema and c.table_name = t.table_name
            and c.column_name in ('status','state') order by c.column_name limit 1),
         initcap(replace(regexp_replace(t.table_name, '^[a-z]{2,4}_(?=[a-z]{4,})', ''), '_', ' '))
    from information_schema.tables t
   where t.table_type = 'BASE TABLE'
     and t.table_schema in (select distinct unnest(schemas) from explain.modules)
     and exists (select 1 from information_schema.columns c where c.table_schema = t.table_schema and c.table_name = t.table_name and c.column_name = 'tenant_id')
     and exists (select 1 from information_schema.columns c where c.table_schema = t.table_schema and c.table_name = t.table_name and c.column_name in ('status','state'))
     and exists (select 1 from information_schema.columns c where c.table_schema = t.table_schema and c.table_name = t.table_name
                  and c.column_name in ('due_date','due_on','due_at','expires_at','expiry_date','expires_on','valid_until','end_date','next_due','deadline')
                  and c.data_type in ('date','timestamp with time zone','timestamp without time zone'))
     and t.table_name !~ '(log|history|audit|event|snapshot|_old|backup|settings)';
  select count(*) into n from explain.due_sources;
  return n;
end $$;
select explain.map_due_sources();
