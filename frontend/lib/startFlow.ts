// The five-screen start: business, pains, team, your ErpJoy, get your price.
// Customers pick problems in their own words; each problem switches on the modules that fix it.
// The first line of a pain's plan is the promise shown next to that module on the preview.

export type Pain = { key: string; label: string; line: string; modules: string[]; plan: [string, string, string] };

// For any trade without its own list
export const GENERAL_PAINS: Pain[] = [
  { key: 'cash', label: 'Cash flow', line: 'Money in arrives later than money out', modules: ['finance', 'accounting', 'revenue'],
    plan: ['See every bank balance and unpaid invoice in one place', 'Cut the time it takes customers to pay', 'A 13-week cash forecast you trust'] },
  { key: 'paid', label: 'Getting paid', line: 'Invoices go out late or get chased by hand', modules: ['accounting', 'revenue', 'crm'],
    plan: ['Every invoice sent the day the work is done', 'Automatic reminders on every overdue invoice', 'Fewer than 10% of invoices paid late'] },
  { key: 'stock', label: 'Stock and orders', line: 'Running out, over-ordering or losing track', modules: ['inventory', 'spend'],
    plan: ['Every item counted and priced', 'Reorder points on your top sellers', 'Fewer stock-outs and less dead stock'] },
  { key: 'sales', label: 'Growth and sales', line: 'Not enough new customers or deals slip', modules: ['crm', 'marketing', 'revenue'],
    plan: ['Every lead and deal in one pipeline', 'A follow-up on every open deal each week', 'A sales forecast you can plan around'] },
  { key: 'people', label: 'People and payroll', line: 'Hiring, leave, payroll and timesheets take too long', modules: ['hr', 'workforce'],
    plan: ['Everyone in one place, with contracts and leave', 'Payroll run in ErpJoy', 'Approvals and timesheets on mobile'] },
  { key: 'control', label: 'Control and compliance', line: 'Tax, audit or approvals keep you up at night', modules: ['accounting', 'governance'],
    plan: ['Tax set up for your country, with a filing calendar', 'Approvals and an audit trail on spending', 'Month-end closed in days, not weeks'] },
  { key: 'visibility', label: 'Knowing the numbers', line: 'Reports are late, in spreadsheets or missing', modules: ['analytics', 'finance'],
    plan: ['A live dashboard of the numbers that matter', 'A weekly business summary every Monday', 'A board pack in one click'] }
];

// Trades with their own list, keyed by industry pack. Written in the words the owner uses.
const PACK_PAINS: Record<string, Pain[]> = {
  cleaning_facility: [
    { key: 'visits', label: 'Missed visits', line: 'Visits get missed, done late or done badly', modules: ['field'],
      plan: ['Every visit scheduled, checked off and photographed', 'Supervisors see late visits the same morning', 'Clients get a signed checklist after every visit'] },
    { key: 'billing', label: 'Monthly billing', line: 'Contract invoices go out late or get chased by hand', modules: ['subscriptions', 'accounting'],
      plan: ['Every contract client billed on the same day each month', 'Reminders go out on overdue invoices by themselves', 'VAT invoices that meet the rules in your country'] },
    { key: 'payroll', label: 'Crew and payroll', line: 'Attendance, timesheets and payroll take days', modules: ['hr'],
      plan: ['Crew attendance flows straight into payroll', 'Leave and overtime approved on the phone', 'Payroll and payslips in an hour, not days'] },
    { key: 'supplies', label: 'Supplies', line: 'Supplies run out on site or go missing', modules: ['inventory'],
      plan: ['Stock held at each site, counted on the phone', 'Low-stock alerts before a site runs out', 'Supply cost per site, every month'] },
    { key: 'renewals', label: 'Quotes and renewals', line: 'Quotes take too long and renewals slip through', modules: ['crm'],
      plan: ['Every quote, tender and renewal in one pipeline', 'A follow-up on every open quote each week', 'Renewal reminders 60 days before a contract ends'] },
    { key: 'profit', label: 'Profit per site', line: 'No idea which sites and contracts make money', modules: ['analytics', 'projects'],
      plan: ['Profit per site and per contract, every month', 'Crew hours against what each contract pays', 'A Monday summary of the week that just ended'] }
  ]
};

export const painsFor = (pack: string | null | undefined): Pain[] => (pack && PACK_PAINS[pack]) || GENERAL_PAINS;

export const MAX_PAINS = 3;
export const SIZES = ['Just me', '2-10', '11-50', '51-200', '201-1000', '1000+'] as const;
export const LOCATIONS = ['1', '2-5', '6+'] as const;
export const TOOLS = ['Excel or Google Sheets', 'Paper or WhatsApp', 'QuickBooks', 'Zoho', 'Tally', 'Odoo', 'Another ERP'] as const;
export const BEST_TIMES = ['Morning', 'Afternoon', 'Evening'] as const;

// What the sales team receives with every price request (crm.leads.custom), plus a readable note
export type Brief = {
  company: string; contact_name: string; email: string; phone: string; best_time: string;
  country: string; country_name: string; trade: string; trade_name: string; pack: string | null;
  pains: string[]; size: string; locations: string; tools: string[];
  modules: string[]; switched_off: string[]; seconds: number;
};

export function briefNote(b: Brief, painLabel: (key: string) => string, moduleName: (key: string) => string): string {
  return [
    `${b.trade_name || 'Business type not picked'} in ${b.country_name || b.country || 'an unknown country'}`,
    `Size: ${b.size === 'Just me' ? 'just the owner' : `${b.size} people`}, ${b.locations} location${b.locations === '1' ? '' : 's'}`,
    `Fix first: ${b.pains.map(painLabel).join('; ') || 'not given'}`,
    `Uses today: ${b.tools.join(', ') || 'not given'}`,
    `Kept on: ${b.modules.map(moduleName).join(', ')}`,
    b.switched_off.length ? `Switched off from our suggestion: ${b.switched_off.map(moduleName).join(', ')}` : '',
    `Best time to reach: ${b.best_time}`,
    `Finished setup in ${Math.max(1, Math.round(b.seconds / 60))} min`
  ].filter(Boolean).join('\n');
}
