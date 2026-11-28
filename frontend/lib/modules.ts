// Module registry: what each real module does, who it is for and what it needs.
// "AI recommends, rules validate, configuration executes, customer approves": the Setup Assistant's
// research fills a Business DNA profile, these rules turn it into a tier and a reason per module,
// and the owner accepts or rejects each one. The AI never guesses what a module does; it is written here.
// Aliases in lib/nav.ts (shortcuts into other modules) are never recommended.

export type Dna = {
  model: '' | 'b2b' | 'b2c' | 'b2g' | 'mixed';
  sells: '' | 'products' | 'services' | 'both';
  recurring: boolean;
  projects: boolean;
  field_work: boolean;
  manufactures: boolean;
  locations: '' | 'one' | 'few' | 'many';
  countries: number;
  tools: string[];
  pains: string[];
  // Answers to the problem questions (see QUESTIONS)
  answers?: Record<string, string>;
};

export const EMPTY_DNA: Dna = { model: '', sells: '', recurring: false, projects: false, field_work: false, manufactures: false, locations: '', countries: 1, tools: [], pains: [], answers: {} };

export type Tier = 'required' | 'recommended' | 'optional' | 'skip';
export type ModuleSpec = {
  key: string;
  does: string; // one line, plain English
  needs?: string[]; // modules it depends on
  rule: (d: Dna, ctx: Ctx) => [Tier, string] | null; // null = fall back to optional
};
type Ctx = { industry: string; focus: string[] };

const has = (d: Dna, re: RegExp) => [...d.tools, ...d.pains].some((x) => re.test(x));
const ans = (d: Dna, q: string) => d.answers?.[q] || '';
const sellsGoods = (d: Dna) => d.sells === 'products' || d.sells === 'both';

export const MODULES: ModuleSpec[] = [
  { key: 'accounting', does: 'Books, invoices, tax returns and bank matching', rule: () => ['required', 'Every company needs its books and tax'] },
  { key: 'crm', does: 'Leads, deals, quotes and customers in one pipeline', rule: (d) => ['required', d.model === 'b2c' ? 'Keeps every customer and order history in one place' : 'Your sales pipeline from lead to invoice'] },
  { key: 'hr', does: 'People, leave, payroll and documents', rule: (d) => (ans(d, 'team') === 'solo' ? ['optional', 'Useful once you hire'] : ['required', 'Payroll and leave for your team']) },
  { key: 'inventory', does: 'Stock across warehouses, purchasing and reordering', rule: (d) => {
    if (d.manufactures) return ['required', 'You make products, so stock and materials must be tracked'];
    if (sellsGoods(d)) return [ans(d, 'stock') === 'spreadsheet' || d.locations !== 'one' ? 'required' : 'recommended', ans(d, 'stock') === 'spreadsheet' ? 'You track stock in spreadsheets today' : 'You sell physical products'];
    return ['skip', 'You sell services, not stock'];
  } },
  { key: 'shop', does: 'Online store and point of sale on the same stock', rule: (d) => (d.model === 'b2c' || d.model === 'mixed') && sellsGoods(d) ? ['recommended', has(d, /shopify|woo|store/i) ? 'Replaces your separate web shop' : 'You sell to consumers'] : null },
  { key: 'subscriptions', does: 'Recurring billing, renewals and MRR', rule: (d) => (d.recurring ? ['recommended', 'You charge on a recurring basis'] : ['skip', 'No recurring billing found']) },
  { key: 'revenue', does: 'Revenue recognition (IFRS 15 / ASC 606) and deferred revenue', needs: ['accounting'], rule: (d) => (d.recurring || d.projects ? ['optional', 'Helps when revenue is earned over time'] : null) },
  { key: 'projects', does: 'Projects, tasks, timesheets and billable hours', rule: (d) => (d.projects || ans(d, 'billing') === 'hours' ? ['recommended', ans(d, 'billing') === 'hours' ? 'You bill for time' : 'You deliver work as projects'] : null) },
  { key: 'field', does: 'Jobs, dispatch and technicians on site', rule: (d) => (d.field_work ? ['recommended', 'Your team works at customer sites'] : ['skip', 'No on-site work found']) },
  { key: 'manufacturing', does: 'Bills of materials, work orders, quality and maintenance', needs: ['inventory'], rule: (d) => (d.manufactures ? ['required', ans(d, 'make') === 'order' ? 'You make to order' : 'You make what you sell'] : ['skip', 'You don’t manufacture']) },
  { key: 'scheduler', does: 'Bookings and appointments customers can make online', rule: (d, c) => (/clinic|health|salon|beauty|fitness|education|hospitality/i.test(c.industry) ? ['recommended', 'Customers book time with you'] : null) },
  { key: 'marketing', does: 'Email campaigns, landing pages and attribution', rule: (d) => (d.model === 'b2c' || d.model === 'mixed' ? ['optional', 'Bring customers back with campaigns'] : null) },
  { key: 'discovery', does: 'AI prospect research for your ideal customer', rule: (d) => (d.model === 'b2b' || d.model === 'b2g' ? ['recommended', 'Finds companies that look like your best customers'] : null) },
  { key: 'spend', does: 'Company cards, expenses and petty cash', rule: (d) => (ans(d, 'team') === 'large' ? ['recommended', 'Many people spend company money'] : null) },
  { key: 'finance', does: 'Cash forecast, runway and treasury', needs: ['accounting'], rule: (d) => (d.countries > 1 ? ['recommended', 'Cash across several countries'] : null) },
  { key: 'workforce', does: 'Hiring, candidates and contractors', rule: (d) => (ans(d, 'team') === 'large' ? ['optional', 'You hire often'] : null) },
  { key: 'docs', does: 'Files, contracts and e-signatures', rule: (d) => (d.model === 'b2b' || d.model === 'b2g' ? ['optional', 'Contracts with business customers'] : null) },
  { key: 'governance', does: 'Compliance, audits, board and ESG', rule: (d) => (d.countries > 2 || ans(d, 'team') === 'large' ? ['optional', 'More entities and controls to manage'] : null) },
  { key: 'analytics', does: 'Reports, dashboards and forecasts', rule: () => ['recommended', 'See every number in one place'] },
  { key: 'chat', does: 'Live chat and support inbox for customers', rule: (d) => (has(d, /whatsapp|chat|support/i) ? ['recommended', 'You talk to customers on chat today'] : null) },
  { key: 'iot', does: 'Sensors, device alerts and fleet tracking', rule: (d) => (d.field_work && d.manufactures ? ['optional', 'Machines or vehicles to watch'] : null) }
];

export type Rec = { key: string; tier: Tier; why: string; does: string };

export const recommend = (d: Dna, ctx: Ctx, known: Set<string>): Rec[] => {
  const recs = MODULES.filter((m) => known.has(m.key)).map((m) => {
    const out = m.rule(d, ctx);
    const focused = ctx.focus.includes(m.key);
    const [tier, why] = out || (focused ? ['recommended', 'The research says this matters for you'] : ['optional', 'Available whenever you need it']);
    return { key: m.key, tier: focused && tier === 'optional' ? 'recommended' : tier, why, does: m.does } as Rec;
  });
  // Rules validate: a module that needs another pulls it up to at least the same tier
  const rank: Tier[] = ['skip', 'optional', 'recommended', 'required'];
  for (const m of MODULES) {
    const r = recs.find((x) => x.key === m.key);
    if (!r || r.tier === 'skip') continue;
    for (const need of m.needs || []) {
      const n = recs.find((x) => x.key === need);
      if (n && rank.indexOf(n.tier) < rank.indexOf(r.tier)) { n.tier = r.tier; n.why = `Needed by ${m.key}`; }
    }
  }
  return recs.sort((a, b) => rank.indexOf(b.tier) - rank.indexOf(a.tier));
};

// Switching modules on and off respects `needs`.
// The modules `key` needs (and what those need) that are not in `on`.
export const missingNeeds = (key: string, on: string[]): string[] => {
  const out: string[] = [];
  const walk = (k: string) => {
    for (const need of MODULES.find((m) => m.key === k)?.needs || []) {
      if (need === key || out.includes(need)) continue;
      if (!on.includes(need)) out.push(need);
      walk(need);
    }
  };
  walk(key);
  return out;
};

// The modules in `on` that need `key`, directly or through another module.
export const neededBy = (key: string, on: string[]): string[] => {
  const out: string[] = [];
  const walk = (k: string) => {
    for (const m of MODULES) {
      if (m.key === key || out.includes(m.key) || !(m.needs || []).includes(k)) continue;
      if (on.includes(m.key)) out.push(m.key);
      walk(m.key);
    }
  };
  walk(key);
  return out;
};

// Questions about problems, not features. Each one is only asked when its answer changes the setup.
export type Question = { id: string; ask: string; options: [string, string][]; when: (d: Dna) => boolean };
export const QUESTIONS: Question[] = [
  { id: 'team', ask: 'How many people will work in Getly?', options: [['solo', 'Just me'], ['small', '2 to 20'], ['large', 'More than 20']], when: () => true },
  { id: 'stock', ask: 'How do you know what’s in stock today?', options: [['spreadsheet', 'A spreadsheet'], ['system', 'Another system'], ['memory', 'We just know']], when: (d) => sellsGoods(d) || d.manufactures },
  { id: 'make', ask: 'Do you make products when an order comes in, or ahead of time?', options: [['order', 'When ordered'], ['stock', 'Ahead of time'], ['both', 'Both']], when: (d) => d.manufactures },
  { id: 'billing', ask: 'How do customers pay you?', options: [['once', 'Once per sale'], ['monthly', 'Every month or year'], ['hours', 'By the hour or project']], when: (d) => d.sells !== 'products' },
  { id: 'chase', ask: 'What happens when a customer pays late?', options: [['manual', 'Someone chases by hand'], ['rarely', 'It rarely happens'], ['lost', 'It slips through']], when: () => true }
];

// Answers feed the DNA so the rules see them
export const applyAnswer = (d: Dna, id: string, value: string): Dna => {
  const next = { ...d, answers: { ...(d.answers || {}), [id]: value } };
  if (id === 'billing') { next.recurring = value === 'monthly' || d.recurring; next.projects = value === 'hours' || d.projects; }
  return next;
};

export const TIER_LABEL: Record<Tier, string> = { required: 'Required', recommended: 'Recommended', optional: 'Optional', skip: 'Not needed' };
