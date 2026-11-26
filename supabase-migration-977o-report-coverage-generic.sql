-- 977o: the 650 generic plan rows (65 headings x the same 10 titles) mapped to what the ERP really answers.
-- Each heading is mapped to its area in the ERP (a department or module report). Each generic title is then marked:
--   live         where an existing report genuinely answers it for that area (key given),
--   not_possible where the area does not record the data (reason given, in words an owner understands).
-- Headings that are Get-ly's own settings or tools (webhooks, exports, templates...) are not business areas.

create temp table h(heading text primary key, area text, kind text) on commit drop;
insert into h values
('SPEND','dept:spend','area'),('FIELD SERVICE','dept:field','area'),('PAYROLL','dept:compensation','area'),('COMPENSATION','dept:compensation','area'),
('RECRUITMENT','dept:hr','area'),('LEARNING','dept:school','area'),('QUALITY','module:manufacturing','quality'),('LOGISTICS','dept:field','area'),
('SUPPLY CHAIN','dept:inventory','area'),('PROCUREMENT','dept:inventory','area'),('PLANNING','dept:planning','planning'),('ANALYTICS','dept:analytics','planning'),
('GOVERNANCE','dept:governance','governance'),('COMPLIANCE','dept:governance','governance'),('AUDIT','dept:governance','governance'),('RISK','dept:governance','governance'),
('INSURANCE','dept:accounting','area'),('CONTRACTS','dept:revenue','area'),('LEGAL','dept:docs','area'),('MARKETING','dept:marketing','area'),
('ADVERTISING','dept:marketing','area'),('PRICING','page:/dashboard/analytics/pricing','pricing'),('SALES','dept:crm','sales'),('DISCOVERY','dept:discovery','area'),
('BILLING','dept:subscriptions','area'),('SUBSCRIPTION','dept:subscriptions','area'),('COLLECTIONS','collections','collections'),('GRANTS','dept:accounting','area'),
('NONPROFITS','dept:accounting','area'),('HEALTHCARE','module:health','area'),('EDUCATION','module:learning','area'),('REAL ESTATE','module:property','area'),
('CONSTRUCTION','dept:projects','area'),('HOSPITALITY','module:hospitality','area'),('RESTAURANTS','module:hospitality','area'),('RETAIL','dept:shop','sales'),
('ECOMMERCE','dept:shop','sales'),('VEHICLES','dept:field','area'),('EQUIPMENT','dept:field','area'),('ASSETS','dept:accounting','area'),
('MAINTENANCE','dept:field','area'),('IOT','dept:iot','area'),('SCHEDULER','dept:scheduler','area'),('CHAT','dept:chat','area'),
('DOCUMENTS','dept:docs','area'),('PARTNER','dept:partners','area'),('SECURITY','dept:access','area'),('INTEGRATIONS','dept:integrations','area'),
('API','dept:integrations','area'),('API_KEY','dept:integrations','area'),('WEBHOOKS','dept:integrations','area'),
('AUTOMATION','dept:brain','area'),('WORKFLOWS','dept:brain','area'),('RULES','dept:brain','area'),('AI_SETUP','dept:brain','area'),
('BI','','system'),('REPORTING','','system'),('MOBILE','','system'),('MORNING','','system'),('NOTIFICATIONS','','system'),
('CUSTOMIZATION','','system'),('TEMPLATES','','system'),('EXPORTS','','system'),('IMPORTS','','system'),('MIGRATIONS','','system');

-- settings and tools of Get-ly itself
update intelligence.report_plan p set status = 'not_possible', live_key = null,
  reason = 'This is a Get-ly setting or tool, not an area of your business, so there is nothing to report to an owner here.'
from h where h.heading = p.heading and h.kind = 'system';

-- 1 Business overview and 7 Growth & trending: the area's own report shows volumes, recency and the 90-day change
update intelligence.report_plan p set status = 'live', live_key = h.area, reason = null
from h where h.heading = p.heading and h.kind <> 'system' and p.n in (1, 7);

-- 2 Performance vs target and 8 Forecast vs actual: targets exist only as company goals, budgets and the forecast
update intelligence.report_plan p set status = 'live', reason = null,
  live_key = case p.n when 2 then 'page:/dashboard/analytics/variance' else 'page:/dashboard/analytics/forecast' end
from h where h.heading = p.heading and h.kind in ('planning') and p.n in (2, 8);
update intelligence.report_plan p set status = 'live', reason = null, live_key = 'pipeline'
from h where h.heading = p.heading and h.kind = 'sales' and h.heading = 'SALES' and p.n = 8;
update intelligence.report_plan p set status = 'not_possible', live_key = null,
  reason = 'No targets or forecasts are kept for this area. Set goals in Analytics → Goals, or a budget, and they can be measured against.'
from h where h.heading = p.heading and h.kind <> 'system' and p.n in (2, 8) and p.status = 'todo';

-- 3 Top issues & risks
update intelligence.report_plan p set status = 'live', live_key = case when h.kind = 'governance' then 'dept:governance' else 'ar_aging' end, reason = null
from h where h.heading = p.heading and h.kind in ('governance','collections') and p.n = 3;
update intelligence.report_plan p set status = 'not_possible', live_key = null,
  reason = 'Issues are not logged per area. Company-wide risks are ranked in the Strategic Review and the Risk heat map.'
from h where h.heading = p.heading and h.kind <> 'system' and p.n = 3 and p.status = 'todo';

-- 4 Resource utilisation: only where capacity is recorded
update intelligence.report_plan p set status = 'live', reason = null,
  live_key = case p.heading when 'FIELD SERVICE' then 'field_service' when 'MAINTENANCE' then 'field_service' when 'SCHEDULER' then 'bookings_use'
                            when 'HOSPITALITY' then 'bookings_use' when 'HEALTHCARE' then 'bookings_use' end
where p.n = 4 and p.heading in ('FIELD SERVICE','MAINTENANCE','SCHEDULER','HOSPITALITY','HEALTHCARE');
update intelligence.report_plan p set status = 'not_possible', live_key = null,
  reason = 'This area does not record capacity or hours available, so how much of it is used cannot be measured.'
from h where h.heading = p.heading and h.kind <> 'system' and p.n = 4 and p.status = 'todo';

-- 5 Quality & compliance
update intelligence.report_plan p set status = 'live', reason = null,
  live_key = case when h.kind = 'quality' then 'module:manufacturing' when h.heading = 'AUDIT' then 'book_quality' else 'dept:governance' end
from h where h.heading = p.heading and h.kind in ('quality','governance') and p.n = 5;
update intelligence.report_plan p set status = 'live', reason = null, live_key = 'support_sla' where p.n = 5 and p.heading = 'CHAT';
update intelligence.report_plan p set status = 'not_possible', live_key = null,
  reason = 'No quality or compliance checks are recorded for this area. Governance → Compliance holds the company''s checks.'
from h where h.heading = p.heading and h.kind <> 'system' and p.n = 5 and p.status = 'todo';

-- 6 Cost analysis: only where costs can be told apart for the area
update intelligence.report_plan p set status = 'live', reason = null,
  live_key = case p.heading when 'SPEND' then 'dept:spend' when 'PAYROLL' then 'payroll_share' when 'COMPENSATION' then 'payroll_share'
                            when 'PROCUREMENT' then 'top_suppliers' when 'SUPPLY CHAIN' then 'top_suppliers' when 'PLANNING' then 'cost_centers'
                            when 'ANALYTICS' then 'expense_trend' end
where p.n = 6 and p.heading in ('SPEND','PAYROLL','COMPENSATION','PROCUREMENT','SUPPLY CHAIN','PLANNING','ANALYTICS');
update intelligence.report_plan p set status = 'not_possible', live_key = null,
  reason = 'Costs are not tagged to this area. Give its bills and expenses a cost centre and Costs by cost centre will show them.'
from h where h.heading = p.heading and h.kind <> 'system' and p.n = 6 and p.status = 'todo';

-- 9 Profitability
update intelligence.report_plan p set status = 'live', reason = null,
  live_key = case when h.kind = 'pricing' then 'page:/dashboard/analytics/pricing' when h.kind = 'sales' then 'page:/dashboard/analytics/customer-profit'
                  when h.heading = 'PLANNING' or h.heading = 'ANALYTICS' then 'pnl_monthly' end
from h where h.heading = p.heading and (h.kind in ('pricing','sales') or h.heading in ('PLANNING','ANALYTICS')) and p.n = 9;
update intelligence.report_plan p set status = 'not_possible', live_key = null,
  reason = 'Sales and costs are not split by this area, so its own profit cannot be worked out.'
from h where h.heading = p.heading and h.kind <> 'system' and p.n = 9 and p.status = 'todo';

-- 10 Strategic KPIs: the area's measures where it has them, otherwise the company's industry numbers
update intelligence.report_plan p set status = 'live', reason = null,
  live_key = case when h.area like 'module:%' then h.area when h.kind in ('governance','planning') then 'page:/dashboard/analytics/ceo' else 'industry_kpis' end
from h where h.heading = p.heading and h.kind <> 'system' and p.n = 10;

-- pricing and collections headings: the title rows not yet covered
update intelligence.report_plan p set status = 'live', live_key = 'page:/dashboard/analytics/pricing', reason = null
where p.heading = 'PRICING' and p.status = 'todo';
update intelligence.report_plan p set status = 'live', live_key = 'collections', reason = null
where p.heading = 'COLLECTIONS' and p.status = 'todo';
