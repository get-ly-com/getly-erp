// Where everything lives: the sidebar, the breadcrumb, the command palette and the
// "g" shortcuts all read from here. Each product's sections come from its own Nav
// component, so a section added there shows up everywhere.
import { GROUPS as ACCOUNTING } from '@/components/AccountingNav';
import { SECTIONS as ANALYTICS } from '@/components/AnalyticsNav';
import { SECTIONS as CHAT } from '@/components/ChatNav';
import { SECTIONS as CRM } from '@/components/CrmNav';
import { SECTIONS as HR } from '@/components/HrNav';
import { SECTIONS as INTEGRATIONS } from '@/components/IntegrationsNav';
import { GROUPS as INVENTORY } from '@/components/InventoryNav';
import { SECTIONS as PROJECTS } from '@/components/ProjectsNav';
import { SECTIONS as MANUFACTURING } from '@/components/ManufacturingNav';
import { SECTIONS as IOT } from '@/components/IotNav';
import { SECTIONS as WORKFORCE } from '@/components/WorkforceNav';
import { SECTIONS as DISCUSS } from '@/components/DiscussNav';
import { SECTIONS as MEETINGS } from '@/components/MeetingsNav';
import { SECTIONS as SUBSCRIPTIONS } from '@/components/SubscriptionsNav';
import { SECTIONS as FIELD } from '@/components/FieldNav';
import { SECTIONS as DOCS } from '@/components/DocsNav';
import { SECTIONS as SCHEDULER } from '@/components/SchedulerNav';
import { SECTIONS as SOCIAL } from '@/components/SocialNav';
import { GROUPS as FINANCE } from '@/components/FinanceNav';
import { SECTIONS as SHOP } from '@/components/ShopNav';
import { SECTIONS as PARTNERS } from '@/components/PartnersNav';
import { GROUPS as GOVERNANCE } from '@/components/GovernanceNav';
import { SECTIONS as MARKETING } from '@/components/MarketingNav';
import { SECTIONS as REVENUE } from '@/components/RevenueNav';
import { SECTIONS as TRAVEL } from '@/components/TravelNav';
import { SECTIONS as SPEND } from '@/components/SpendNav';
import { SECTIONS as COMP } from '@/components/CompNav';
import { SECTIONS as PROPERTY } from '@/components/property/sections';
import { SECTIONS as SCHOOL } from '@/components/SchoolNav';
import { SECTIONS as BACKUPS } from '@/components/BackupsNav';

// needs: the module a person must be able to open to see this page, when it isn't the product's own
export type Section = { name: string; path: string; needs?: string };
export type SectionGroup = { name: string; sections: Section[] };
export type NavProduct = {
  key: string;
  name: string;
  path: string;
  icon: string;
  // The second key of the "g" shortcut, so "g a" opens Accounting
  key2?: string;
  groups?: SectionGroup[];
  sections?: Section[];
  // Extra words the command palette matches
  words?: string;
  // Module status: live, beta, or coming
  status?: 'live' | 'beta' | 'coming';
  // A shortcut to pages another product owns; those pages keep their home product's breadcrumb and sections
  alias?: boolean;
  // An industry area that is part of another module: it is on, off or locked together with that module
  within?: string;
  // Only shown to companies with one of these industry packs (or with no pack chosen)
  packs?: string[];
};

export const TODAY: NavProduct = { key: 'today', name: 'Today', path: '/dashboard/today', icon: 'today', key2: 't', words: 'home start dashboard' };

const P = {
  assistant: { key: 'assistant', name: 'Assistant', path: '/dashboard/assistant', icon: 'assistant', key2: 'q', words: 'ai ask help to do' },
  brain: { key: 'brain', name: 'Brain', path: '/dashboard/brain', icon: 'brain', key2: 'b', sections: [{ name: 'Ideas', path: '/dashboard/brain' }, { name: 'My work', path: '/dashboard/brain/my-work' }, { name: 'AI staff', path: '/dashboard/brain/staff' }, { name: 'AI staff audit', path: '/dashboard/brain/audit' }, { name: 'Agents', path: '/dashboard/brain/agents' }, { name: 'Autopilot', path: '/dashboard/brain/autopilot' }], words: 'ai staff audit report team employees my work inbox to-dos tasks ai ideas advice suggestions approve forecast what if mcp agents autopilot autonomy trust collections purchasing close approvals' },
  crm: { key: 'crm', name: 'CRM', path: '/dashboard/crm', icon: 'crm', key2: 'c', sections: CRM, words: 'sales customers contacts deals' },
  discovery: { key: 'discovery', name: 'Discovery', path: '/dashboard/discovery', icon: 'search', words: 'prospects find companies leads prospecting icp ideal customer buying signals outbound' },
  chat: { key: 'chat', name: 'Chat', path: '/dashboard/chat', icon: 'chat', key2: 'l', sections: CHAT, words: 'live chat inbox support tickets' },
  social: { key: 'social', name: 'Social', path: '/dashboard/social', icon: 'social', key2: 'p', sections: SOCIAL, words: 'posts marketing' },
  accounting: { key: 'accounting', name: 'Accounting', path: '/dashboard/accounting', icon: 'accounting', key2: 'a', groups: ACCOUNTING, words: 'money books invoices finance' },
  finance: { key: 'finance', name: 'Finance', path: '/dashboard/finance', icon: 'finance', key2: 'e', groups: FINANCE, words: 'cash flow forecast runway command centre get paid overdue idle cash capital markets trading portfolio risk treasury derivatives options bonds fixed income attribution var greeks fx' },
  inventory: { key: 'inventory', name: 'Inventory', path: '/dashboard/inventory', icon: 'inventory', key2: 'i', groups: INVENTORY, words: 'stock items products purchase requests rfq quotes receiving three way match bins pick pack ship forecast replenishment suppliers' },
  projects: { key: 'projects', name: 'Projects', path: '/dashboard/projects', icon: 'projects', key2: 'j', sections: PROJECTS, words: 'tasks board kanban timesheet time tracking billable hours jobs' },
  docs: { key: 'docs', name: 'Documents', path: '/dashboard/docs', icon: 'docs', key2: 'o', sections: DOCS, words: 'files folders spreadsheet excel worksheet workbook formulas knowledge base wiki sop sops standard operating procedures how-to e-sign signature contracts' },
  field: { key: 'field', name: 'Field service', path: '/dashboard/field', icon: 'field', key2: 'f', sections: FIELD, words: 'jobs dispatch technicians visits repairs service calls' },
  property: { key: 'property', name: 'Property', path: '/dashboard/property', icon: 'company', sections: PROPERTY, within: 'crm', packs: ['real_estate_dev', 'property_mgmt'], words: 'real estate agency broker listings homes villas apartments buyers viewings offers deals commission off-market private collection owners landlord rent website brochure' },
  school: { key: 'school', name: 'School', path: '/dashboard/school', icon: 'docs', sections: SCHOOL, words: 'school students classes sections attendance register absence report cards marks grades terms subjects parents guardians fees education' },
  subscriptions: { key: 'subscriptions', name: 'Subscriptions', path: '/dashboard/subscriptions', icon: 'subscriptions', key2: 'r', sections: SUBSCRIPTIONS, words: 'recurring billing mrr plans rentals churn' },
  discuss: { key: 'discuss', name: 'Team chat', path: '/dashboard/discuss', icon: 'discuss', key2: 'k', sections: DISCUSS, words: 'messages channels team slack dm' },
  workforce: { key: 'workforce', name: 'Hiring', path: '/dashboard/workforce', icon: 'workforce', key2: 'w', sections: WORKFORCE, words: 'recruitment candidates contractors freelancers jobs agency' },
  iot: { key: 'iot', name: 'Devices', path: '/dashboard/iot', icon: 'iot', key2: 'v', sections: IOT, words: 'iot sensors temperature alerts fleet tracking' },
  manufacturing: { key: 'manufacturing', name: 'Manufacturing', path: '/dashboard/manufacturing', icon: 'manufacturing', key2: 'y', sections: MANUFACTURING, words: 'production bill of materials bom work orders quality maintenance mrp' },
  hr: { key: 'hr', name: 'HR', path: '/dashboard/hr', icon: 'hr', key2: 'h', sections: HR, words: 'people staff employees' },
  scheduler: { key: 'scheduler', name: 'Scheduler', path: '/dashboard/scheduler', icon: 'scheduler', key2: 's', sections: SCHEDULER, words: 'bookings calendar appointments' },
  meetings: { key: 'meetings', name: 'Meetings', path: '/dashboard/video', icon: 'meetings', key2: 'm', sections: MEETINGS, words: 'video calls' },
  analytics: { key: 'analytics', name: 'Analytics', path: '/dashboard/analytics', icon: 'analytics', key2: 'n', sections: ANALYTICS, words: 'numbers reports insights' },
  integrations: { key: 'integrations', name: 'Integrations', path: '/dashboard/integrations', icon: 'integrations', key2: 'x', sections: INTEGRATIONS, words: 'api webhooks keys connect mcp claude chatgpt cursor ai tools' },
  developer_api: { key: 'developer_api', name: 'Developer API', path: '/dashboard/api', icon: 'integrations', words: 'api keys usage billing pay as you go developers metered charges spend limit' },
  import: { key: 'import', name: 'Import', path: '/dashboard/import', icon: 'import', words: 'csv upload spreadsheet' },
  shop: { key: 'shop', name: 'Shop', path: '/dashboard/shop', icon: 'shop', key2: 'z', sections: SHOP, words: 'ecommerce online store storefront pos point of sale register till checkout orders cash drawer loyalty' },
  marketing: { key: 'marketing', name: 'Marketing', path: '/dashboard/marketing', icon: 'social', sections: MARKETING, words: 'email campaigns newsletter content library templates images blocks performance roi reports ai assistant recommendations in-app journeys automation workflows drip lifecycle behaviour analytics events funnels rfm churn tracking landing pages personalize personalization experiences profiles ad audiences facebook google tiktok custom audience attribution roi utm unsubscribe portal' },
  partners: { key: 'partners', name: 'Partners', path: '/dashboard/partners', icon: 'partners', sections: PARTNERS, words: 'channel resellers referral agency commission deal registration marketplace sellers payouts gmv apps add-ons integrations' },
  revenue: { key: 'revenue', name: 'Revenue', path: '/dashboard/revenue', icon: 'money', sections: REVENUE, words: 'asc 606 ifrs 15 revenue recognition deferred revenue ssp allocation waterfall orders usage fulfilment delivery notes backorders customer returns rma credit notes' },
  spend: { key: 'spend', name: 'Spend', path: '/dashboard/spend', icon: 'money', sections: SPEND, words: 'company cards corporate card statements card transactions employee advances float petty cash spend management' },
  compensation: { key: 'compensation', name: 'Compensation', path: '/dashboard/compensation', icon: 'money', sections: COMP, words: 'pay bands grades salary ranges compa ratio equity options rsu vesting benefits health pension total rewards' },
  travel: { key: 'travel', name: 'Travel', path: '/dashboard/travel', icon: 'travel', sections: TRAVEL, words: 'trips travel policy per diem hotel flights booking expenses' },
  governance: { key: 'governance', name: 'Governance', path: '/dashboard/governance', icon: 'governance', key2: 'd', groups: GOVERNANCE, words: 'compliance soc 2 iso 27001 gdpr pdpl controls evidence policies audit findings auditor board directors shareholders entities minutes resolutions statutory filings esg carbon emissions sustainability' },
  mobile: { key: 'mobile', name: 'Mobile app', path: '/dashboard/mobile', icon: 'monitor', words: 'install offline push notifications phone' },
  countries: { key: 'countries', name: 'Countries', path: '/dashboard/countries', icon: 'governance', words: 'country packs local rules vat gst sales tax currency fiscal year weekend date format localisation localization e-invoicing payroll per diem' },
  templates: { key: 'templates', name: 'Templates', path: '/dashboard/templates', icon: 'docs', words: 'templates ready-made email text sms letter document checklist workflow report invoice reminder quote contract onboarding agenda policy' },
  industries: { key: 'industries', name: 'Industries', path: '/dashboard/industries', icon: 'governance', words: 'industry industries sector sub-industry taxonomy classification isic naics nace business model company size sme enterprise multinational ownership niche specialisation b2b b2c' },
  setup: { key: 'setup', name: 'Setup', path: '/dashboard/setup', icon: 'settings', sections: [{ name: 'Get started', path: '/dashboard/setup' }, { name: 'Company profile', path: '/dashboard/setup/company' }, { name: 'Import data', path: '/dashboard/setup/import' }, { name: 'Country and industry packs', path: '/dashboard/setup/packs' }, { name: 'Modules', path: '/dashboard/setup/modules' }, { name: 'Company links', path: '/dashboard/setup/company-links' }, { name: 'Approval chains', path: '/dashboard/setup/approval-chains' }, { name: 'Words and language', path: '/dashboard/setup/words' }, { name: 'Plan & billing', path: '/dashboard/setup/plan' }, { name: 'AI', path: '/dashboard/setup/ai' }], words: 'words language translation translate wording labels rename approval chains approvals approve sign-off escalate modules switch on off install uninstall enable disable plan billing upgrade price card payment subscription company profile website competitors research edge onboarding wizard get started country pack industry pack implementation migrate import quickbooks xero tally sage opening balances ai api key claude haiku' },
  access: { key: 'access', name: 'Access', path: '/dashboard/access', icon: 'governance', words: 'permissions roles super admin rbac security segregation of duties sod break glass delegation access review mfa field security' },
  security: { key: 'security', name: 'Security', path: '/dashboard/security', icon: 'governance', words: 'two step two factor 2fa mfa authenticator totp password sign in verify' },
  backups: { key: 'backups', name: 'Backups', path: '/dashboard/backups', icon: 'copy', sections: BACKUPS, words: 'backup restore disaster recovery copy download schedule ftp sftp webdav amazon s3 storage undo deleted records' },
  morning: { key: 'morning', name: 'Morning email', path: '/dashboard/morning', icon: 'today', words: 'daily email digest briefing morning summary my shift tasks cash shortfall who owes approvals whatsapp send time' },
  team: { key: 'team', name: 'Team and settings', path: '/dashboard/team', icon: 'settings', key2: 'u', words: 'members invite roles company' },

  // Shortcuts: each opens the product that already does this job
  procurement: { key: 'procurement', name: 'Procurement', path: '/dashboard/inventory/requests', icon: 'inventory', alias: true, words: 'purchase requests suppliers quotes purchase orders sourcing rfq' },
  supply_chain: { key: 'supply_chain', name: 'Supply Chain', path: '/dashboard/inventory/replenishment', icon: 'inventory', alias: true, words: 'logistics demand forecast replenishment reorder fulfillment' },
  report_coverage: { key: 'report_coverage', name: 'Report coverage', path: '/dashboard/analytics/report-coverage', icon: 'analytics', alias: true, words: 'report coverage 970 reports 740 report plan all reports list audit which reports exist missing reports' },
  strategic_review: { key: 'strategic_review', name: 'Strategic Review', path: '/dashboard/analytics/strategic-review', icon: 'analytics', alias: true, words: 'strategic review board report board pack framework report consulting report strategy report executive summary recommendations 90 day plan scorecard risks full potential diagnostic turnaround' },
  toolkit: { key: 'toolkit', name: 'Consulting toolkit', path: '/dashboard/analytics/toolkit', icon: 'analytics', alias: true, words: 'consulting frameworks strategy swot pestel porter five forces bcg matrix ge mckinsey nine box 7s three horizons vrio value chain mece issue tree scqa pyramid principle 2x2 star balanced scorecard influence model kpi tree decision tree root cause 5 whys dmaic dmadv six sigma raci sipoc' },
  ceo: { key: 'ceo', name: 'CEO view', path: '/dashboard/analytics/ceo', icon: 'analytics', alias: true, words: 'ceo intelligence executive owner kpi alerts runway margin cash overdue decisions' },
  forecasting: { key: 'forecasting', name: 'Forecasting', path: '/dashboard/analytics/forecast', icon: 'analytics', alias: true, words: 'forecast revenue cash runway projections' },
  contracts: { key: 'contracts', name: 'Contracts', path: '/dashboard/docs/contracts', icon: 'docs', alias: true, words: 'agreements legal renewal obligations terms clauses' },
  tax: { key: 'tax', name: 'Tax', path: '/dashboard/accounting/taxes', icon: 'finance', alias: true, words: 'tax return filing compliance gst vat' },
  partners_portal: { key: 'partners_portal', name: 'Partner Portal', path: '/dashboard/partners', icon: 'partners', alias: true, words: 'channel resellers partner management' },
  learning: { key: 'learning', name: 'Learning', path: '/dashboard/hr/learning', icon: 'docs', alias: true, words: 'training courses education certificates' },
  ecommerce: { key: 'ecommerce', name: 'E-commerce', path: '/dashboard/shop/products', icon: 'shop', alias: true, words: 'online store catalog products checkout' },
  pos: { key: 'pos', name: 'POS', path: '/dashboard/shop/register', icon: 'shop', alias: true, words: 'point of sale register cash drawer till' },
  marketplace: { key: 'marketplace', name: 'Marketplace', path: '/dashboard/partners/sellers', icon: 'shop', alias: true, words: 'vendors sellers products commission payouts' },
  sustainability: { key: 'sustainability', name: 'Sustainability', path: '/dashboard/governance/carbon', icon: 'governance', alias: true, words: 'esg carbon emissions climate' },
  audit: { key: 'audit', name: 'Audit', path: '/dashboard/governance/audits', icon: 'governance', alias: true, words: 'audit trail findings auditor' },
  planning: { key: 'planning', name: 'Planning', path: '/dashboard/accounting/planning', icon: 'analytics', alias: true, words: 'budget plan variance fp&a drivers scenarios rolling forecast' },
  compliance: { key: 'compliance', name: 'Compliance', path: '/dashboard/governance/compliance', icon: 'governance', alias: true, words: 'regulations policies controls frameworks soc 2 iso' },
  scenarios: { key: 'scenarios', name: 'Scenario Planning', path: '/dashboard/analytics/plans', icon: 'analytics', alias: true, words: 'what-if modeling financial scenarios' }
} satisfies Record<string, NavProduct>;

// The sidebar, top to bottom. A group with no label sits at the top.
export const NAV_GROUPS: { label: string; items: NavProduct[] }[] = [
  { label: '', items: [TODAY, P.assistant, P.brain] },
  { label: 'Sales', items: [P.crm, P.property, P.discovery, P.shop, P.marketing, P.partners, P.chat, P.social, P.ecommerce, P.pos, P.marketplace] },
  { label: 'Money', items: [P.accounting, P.finance, P.revenue, P.spend, P.inventory, P.subscriptions, P.procurement, P.supply_chain, P.tax] },
  { label: 'Operations', items: [P.projects, P.field, P.manufacturing, P.iot, P.contracts] },
  { label: 'People', items: [P.hr, P.compensation, P.workforce, P.travel, P.scheduler, P.meetings, P.learning] },
  { label: 'Education', items: [P.school] },
  { label: 'Insights', items: [P.analytics, P.ceo, P.strategic_review, P.toolkit, P.forecasting, P.planning, P.scenarios] },
  { label: 'Governance', items: [P.governance, P.compliance, P.audit, P.sustainability] },
  { label: 'Workspace', items: [P.setup, P.discuss, P.docs, P.integrations, P.developer_api, P.import, P.countries, P.industries, P.templates, P.mobile, P.partners_portal] }
];

// Last group of the scrolling list, always shown (never folded under "More modules")
export const NAV_ADMIN: NavProduct[] = [P.access, P.security, P.backups, P.morning];

// Pinned to the bottom of the sidebar; kept short so the module list gets the height
export const NAV_FOOT: NavProduct[] = [P.team];

export const ALL_PRODUCTS: NavProduct[] = [...NAV_GROUPS.flatMap(({ items }) => items), ...NAV_ADMIN, ...NAV_FOOT];

export const sectionsOf = (product: NavProduct): Section[] =>
  product.groups ? product.groups.flatMap(({ sections }) => sections) : product.sections || [];

export const productFor = (pathname: string): NavProduct | undefined =>
  ALL_PRODUCTS
    .filter(({ path, alias }) => !alias && (pathname === path || pathname.startsWith(`${path}/`)))
    .sort((a, b) => b.path.length - a.path.length)[0]
  // Pages that live outside their product's own address, such as Marketing's /dashboard/portal
  ?? ALL_PRODUCTS.find(({ sections, alias }) => !alias && sections?.some(({ path }) => path === pathname));

// Record pages belong to the list they were opened from
const DETAIL: [string, string][] = [
  ['/dashboard/crm/contact/', '/dashboard/crm/contacts'],
  ['/dashboard/crm/company/', '/dashboard/crm/companies'],
  ['/dashboard/crm/deal/', '/dashboard/crm/pipeline'],
  ['/dashboard/crm/lead/', '/dashboard/crm/leads'],
  ['/dashboard/crm/quote/', '/dashboard/crm/quotes'],
  ['/dashboard/accounting/invoice/', '/dashboard/accounting'],
  ['/dashboard/hr/employee/', '/dashboard/hr'],
  ['/dashboard/hr/payroll/', '/dashboard/hr/payroll'],
  ['/dashboard/hr/payslip/', '/dashboard/hr/payroll'],
  ['/dashboard/inventory/counts/', '/dashboard/inventory/counts'],
  ['/dashboard/projects/', '/dashboard/projects'],
  ['/dashboard/revenue/contracts/', '/dashboard/revenue'],
  ['/dashboard/travel/trips/', '/dashboard/travel']
];

export const sectionFor = (pathname: string, product?: NavProduct): Section | undefined => {
  if (!product) return undefined;
  const sections = sectionsOf(product);
  const exact = sections.find(({ path }) => path === pathname);
  if (exact) return exact;
  const detail = DETAIL.find(([prefix]) => pathname.startsWith(prefix));
  if (detail) return sections.find(({ path }) => path === detail[1]);
  return sections
    .filter(({ path }) => path !== product.path && pathname.startsWith(`${path}/`))
    .sort((a, b) => b.path.length - a.path.length)[0];
};

export const groupFor = (product: NavProduct, section?: Section) =>
  product.groups?.find(({ sections }) => sections.some(({ path }) => path === section?.path)) || product.groups?.[0];

// Every page, for the command palette
export type PageEntry = { id: string; title: string; hint: string; path: string; icon: string; words: string };

export const PAGE_INDEX: PageEntry[] = ALL_PRODUCTS.flatMap((product) => {
  const own: PageEntry = { id: `page:${product.path}`, title: product.name, hint: 'App', path: product.path, icon: product.icon, words: product.words || '' };
  const sections = sectionsOf(product)
    .filter(({ path }) => path !== product.path)
    .map(({ name, path }) => ({
      id: `page:${path}`,
      title: name,
      hint: product.name,
      path,
      icon: product.icon,
      words: `${product.name} ${product.groups?.find(({ sections: list }) => list.some((s) => s.path === path))?.name || ''}`
    }));
  // The first section shares the product's address, so its name is worth finding too
  const first = sectionsOf(product).find(({ path }) => path === product.path);
  if (first) own.words = `${own.words} ${first.name}`;
  return [own, ...sections];
});

// Quick actions. "?new=1" asks the page to open its "New ..." form (see AppShell).
// keys is the shortcut: press n, then the letter.
export type QuickAction = { id: string; title: string; path: string; icon: string; keys: string[] };

export const QUICK_ACTIONS: QuickAction[] = [
  { id: 'new:invoice', title: 'New invoice', path: '/dashboard/accounting?new=1', icon: 'invoice', keys: ['n', 'i'] },
  { id: 'new:contact', title: 'New contact', path: '/dashboard/crm/contacts?new=1', icon: 'contact', keys: ['n', 'c'] },
  { id: 'new:employee', title: 'New employee', path: '/dashboard/hr?new=1', icon: 'hr', keys: ['n', 'e'] },
  { id: 'new:booking', title: 'New booking', path: '/dashboard/scheduler?new=1', icon: 'scheduler', keys: ['n', 'b'] },
  { id: 'new:lead', title: 'New lead', path: '/dashboard/crm/leads?new=1', icon: 'lead', keys: ['n', 'l'] },
  { id: 'new:deal', title: 'New deal', path: '/dashboard/crm/pipeline?new=1', icon: 'deal', keys: ['n', 'd'] },
  { id: 'new:project', title: 'New project', path: '/dashboard/projects?new=1', icon: 'projects', keys: ['n', 'j'] },
  { id: 'new:item', title: 'New item', path: '/dashboard/inventory?new=1', icon: 'item', keys: ['n', 't'] }
];

export const titleFor = (pathname: string) => {
  const product = productFor(pathname);
  const section = sectionFor(pathname, product);
  return { product, section };
};
