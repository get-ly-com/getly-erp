// Screen designer: turns any industry record screen (17k+ trade screens, pack record types)
// into its own layout. Rules only, no AI. Nine archetypes, each modelled on a studied pattern:
//   inspection  -> pass/fail check cards (Klaviyo review list)
//   case        -> severity summary + lanes (incident.io, Searchable issues, Plane)
//   credential  -> expiry cards (n8n credentials, Upwork certifications)
//   log         -> readings table with a featured measure and trend (Stripe activity)
//   agreement   -> document cards with term dates and signatures (Upwork contract)
//   work        -> work-order lanes open / done / failed (Plane work items)
//   booking     -> agenda grouped by day (Calendly)
//   movement    -> chain-of-custody table with quantity totals
//   register    -> dense register table
// Kept free of TS-only syntax so scripts/build-screen-designs.mjs can run it under plain Node.

export type DField = { key: string; label: string; type: string; options?: string[]; required?: boolean };
export type DScreen = { code: string; name: string; link?: string; fields: DField[]; balance?: { out?: string; count?: boolean; label?: string } };
export type Archetype = 'inspection' | 'case' | 'credential' | 'log' | 'agreement' | 'work' | 'booking' | 'movement' | 'register';
export type View = 'table' | 'agenda' | 'cards' | 'checklist' | 'board';
export type Tone = 'good' | 'warn' | 'bad' | '';
export type FormField = { key: string; width: 'half' | 'full'; control: 'input' | 'textarea' | 'select' | 'segmented' | 'toggle' };
export type Section = { title: string; fields: FormField[] };
export type Design = {
  archetype: Archetype; label: string; icon: string; view: View; viewLabel: string;
  titleKey: string | null;      // headline field on cards and rows
  partyKey: string | null;      // who: staff, inspector, client name
  chipKeys: string[];           // selects shown as coloured chips
  resultKey: string | null;     // pass / fail style outcome
  severityKey: string | null;   // severity / priority / risk
  metricKey: string | null;     // featured number
  dateKey: string | null;       // the date the screen is about (expiry, visit, sampled on)
  endKey: string | null;        // end of a term (agreements)
  checkKeys: string[];          // yes/no items, drawn as a checklist
  columns: string[];            // list columns (field keys), best first
  sections: Section[];          // form layout
  why: string;                  // one line on why this layout was picked
};

export const ARCHETYPES: Record<Archetype, { label: string; icon: string; view: View; viewLabel: string }> = {
  inspection: { label: 'Inspection', icon: 'check', view: 'checklist', viewLabel: 'Checks' },
  case: { label: 'Case', icon: 'warn', view: 'board', viewLabel: 'Lanes' },
  credential: { label: 'Credential', icon: 'star', view: 'cards', viewLabel: 'Cards' },
  log: { label: 'Log', icon: 'analytics', view: 'table', viewLabel: 'Readings' },
  agreement: { label: 'Agreement', icon: 'docs', view: 'cards', viewLabel: 'Documents' },
  work: { label: 'Work order', icon: 'settings', view: 'board', viewLabel: 'Lanes' },
  booking: { label: 'Booking', icon: 'scheduler', view: 'agenda', viewLabel: 'Agenda' },
  movement: { label: 'Movement', icon: 'arrow-right', view: 'table', viewLabel: 'Chain' },
  register: { label: 'Register', icon: 'inventory', view: 'table', viewLabel: 'Register' },
};

// Name words decide first; the last word of the screen name weighs most ("Allergen training log" is a log).
const WORDS: [Archetype, RegExp][] = [
  ['booking', /\b(booking|bookings|appointment|appointments|visit|visits|reservation|reservations|schedule|session|sessions|class|classes|rota|roster|shift|shifts|diary|itinerary|slot)\b/],
  ['credential', /\b(training|competence|competency|certificate|certificates|certification|certifications|licen[cs]e|licen[cs]es|permit|permits|registration|registrations|qualification|qualifications|accreditation|cpd|induction|vetting|dbs|insurance)\b/],
  ['agreement', /\b(agreement|agreements|contract|contracts|consent|consents|sla|slas|approval|approvals|waiver|waivers|policy|policies|terms|nda|mandate|authori[sz]ation|lease|leases)\b/],
  ['case', /\b(complaint|complaints|incident|incidents|claim|claims|ticket|tickets|request|requests|feedback|refund|refunds|return|returns|recall|recalls|dispute|disputes|grievance|near miss|accident|accidents|defect|defects|nonconformance|non-conformance|capa|escalation|query|queries|enquir(y|ies))\b/],
  ['work', /\b(maintenance|service|servicing|repair|repairs|work order|work orders|job|jobs|task|tasks|cleaning|install|installation|installations|breakdown|breakdowns|ppm|overhaul|callout|callouts)\b/],
  ['inspection', /\b(assessment|assessments|audit|audits|check|checks|checklist|inspection|inspections|review|reviews|test|tests|testing|calibration|analysis|survey|surveys|evaluation|appraisal|walkthrough|walk-round|verification|validation|sampling|swab|swabs|qc|qa)\b/],
  ['movement', /\b(trace|traceability|custody|waste|disposal|transfer|transfers|movement|movements|delivery|deliveries|dispatch|despatch|shipment|shipments|consignment|consignments|batch|batches|lot|lots|intake|receipt|receipts|issue|issues|collection|collections|chain)\b/],
  ['log', /\b(log|logs|logbook|reading|readings|run|runs|monitoring|tracker|record|records|diary|journal|meter|meters|yield|yields|output|production|tally|count|counts|weigh|weighing|temperature|temperatures)\b/],
  ['register', /\b(register|registers|list|inventory|directory|roll|index|schedule of|catalogue|catalog)\b/],
];

const rx = {
  expiry: /(expir|valid until|valid to|renewal|renew by|due for renewal|review date|next due|next review|retest|recert)/i,
  end: /(end date|ends|expiry|expires|valid until|valid to|term end|until|finish)/i,
  start: /(start|begin|from|commenc|effective|issued|signed on|date signed)/i,
  when: /(date|when|time|on$|day|scheduled|booked|visit|appointment|arrival|collected|sampled|performed|carried out|inspected|tested|received|reported|occurred|raised)/i,
  severity: /(severity|priority|risk level|risk rating|^risk$|impact|urgency|grade of|category of harm|seriousness|likelihood)/i,
  result: /(result|outcome|status|verdict|pass|finding|decision|conclusion|overall|rating|compliance|condition|grade)/i,
  party: /(name|staff|employee|worker|operator|technician|engineer|inspector|assessor|auditor|trainee|learner|driver|carer|nurse|officer|person|owner|by$|signed by|lead|vet|doctor|tutor|coach|instructor|contractor|supplier|guest|patient|client|pupil|member)/i,
  title: /(title|subject|reference|ref|description|item|asset|site|location|area|field|room|vehicle|equipment|machine|product|batch|lot|job|address|unit|plot|zone|line|tank|pond|herd|flock|crop)/i,
  note: /(note|notes|comment|comments|description|details|summary|action|actions|reason|cause|findings|remarks|observations|address)/i,
};

const GOOD = /^(pass|passed|ok|okay|yes|compliant|approved|valid|complete|completed|resolved|closed|good|excellent|satisfactory|accepted|in date|normal|clear|negative|safe|fit|competent|signed|active|current|green|low|none|no issues|no action|conforming|within limits|achieved|met)$/i;
const BAD = /^(fail|failed|no|non-compliant|noncompliant|rejected|critical|high|very high|severe|major|expired|unsafe|unsatisfactory|unfit|not competent|red|overdue|breach|dangerous|out of limits|not met|not achieved|nonconforming|non-conforming|condemned|lapsed|revoked|suspended|catastrophic|serious)$/i;
const WARN = /^(medium|moderate|minor|pending|partial|partially|conditional|in progress|under review|review|observation|advisory|amber|requires improvement|improvement needed|needs attention|borderline|due soon|monitor|recheck|follow up|follow-up|limited|probation|provisional|open|awaiting)$/i;

export function toneFor(value: unknown): Tone {
  const v = String(value ?? '').trim();
  if (!v) return '';
  if (GOOD.test(v)) return 'good';
  if (BAD.test(v)) return 'bad';
  if (WARN.test(v)) return 'warn';
  // longer option text: look at the leading word ("Fail - retest", "Pass with notes")
  const head = v.split(/[\s,(–-]+/)[0];
  if (head !== v) return toneFor(head);
  return '';
}

const hasTones = (f: DField) => (f.options || []).filter((o) => toneFor(o)).length >= 2;
const words = (s: string) => s.toLowerCase().replace(/[^a-z0-9 -]/g, ' ');

export function archetypeOf(s: DScreen): Archetype {
  const name = words(s.name);
  const last = name.trim().split(/\s+/).slice(-2).join(' ');
  for (const [a, re] of WORDS) if (re.test(last)) return a;
  for (const [a, re] of WORDS) if (re.test(name)) return a;
  // no name hint: read the shape of the fields
  const f = s.fields;
  if (f.some((x) => x.type === 'datetime')) return 'booking';
  if (f.some((x) => x.type === 'date' && rx.expiry.test(x.label))) return 'credential';
  if (f.filter((x) => x.type === 'check').length >= 3 || f.some((x) => x.type === 'select' && rx.result.test(x.label) && hasTones(x))) return 'inspection';
  if (f.some((x) => x.type === 'select' && rx.severity.test(x.label))) return 'case';
  if (f.filter((x) => x.type === 'number').length >= 2) return 'log';
  return 'register';
}

function pick(fields: DField[], test: (f: DField) => boolean) { return fields.find(test)?.key ?? null; }

export function designScreen(s: DScreen): Design {
  const a = archetypeOf(s);
  const meta = ARCHETYPES[a];
  const F = s.fields || [];
  const sel = F.filter((f) => f.type === 'select');
  const nums = F.filter((f) => f.type === 'number');
  const dates = F.filter((f) => f.type === 'date' || f.type === 'datetime');

  const severityKey = pick(sel, (f) => rx.severity.test(f.label)) ?? (a === 'case' ? pick(sel, (f) => (f.options || []).some((o) => /^(high|critical|major|severe)$/i.test(o))) : null);
  const resultKey = pick(sel, (f) => f.key !== severityKey && rx.result.test(f.label) && hasTones(f)) ?? pick(sel, (f) => f.key !== severityKey && hasTones(f));
  const bal = s.balance && !s.balance.count ? s.balance.out : null;
  const metricKey = (bal && nums.some((n) => n.key === bal) ? bal : null) ?? nums.find((n) => n.required)?.key ?? nums[0]?.key ?? null;

  let dateKey: string | null = null, endKey: string | null = null;
  if (a === 'credential') dateKey = pick(dates, (f) => rx.expiry.test(f.label)) ?? dates[dates.length - 1]?.key ?? null;
  else if (a === 'agreement') {
    endKey = pick(dates, (f) => rx.end.test(f.label) || rx.expiry.test(f.label));
    dateKey = pick(dates, (f) => f.key !== endKey && rx.start.test(f.label)) ?? pick(dates, (f) => f.key !== endKey);
  } else if (a === 'booking') dateKey = pick(dates, (f) => f.type === 'datetime') ?? pick(dates, (f) => rx.when.test(f.label)) ?? dates[0]?.key ?? null;
  else dateKey = pick(dates, (f) => !rx.expiry.test(f.label) && rx.when.test(f.label)) ?? dates[0]?.key ?? null;

  const texts = F.filter((f) => f.type === 'text');
  const partyKey = pick(texts, (f) => rx.party.test(f.label) && !rx.title.test(f.label)) ?? null;
  const titleKey = pick(texts, (f) => f.key !== partyKey && f.required) ?? pick(texts, (f) => f.key !== partyKey && rx.title.test(f.label)) ?? pick(texts, (f) => f.key !== partyKey) ?? partyKey ?? (sel[0]?.key ?? dates[0]?.key ?? nums[0]?.key ?? F[0]?.key ?? null);
  const checkKeys = F.filter((f) => f.type === 'check').map((f) => f.key);
  const chipKeys = [resultKey, severityKey, ...sel.filter((f) => f.key !== resultKey && f.key !== severityKey && hasTones(f)).map((f) => f.key)]
    .filter((k): k is string => !!k).slice(0, 3);

  // List columns: the headline, who, the outcome, the measure, the date; then fill with what is left.
  const order: (string | null)[] = a === 'booking' ? [dateKey, titleKey, partyKey, chipKeys[0]]
    : a === 'credential' || a === 'agreement' ? [titleKey, partyKey, chipKeys[0], dateKey, endKey]
    : a === 'log' || a === 'movement' ? [dateKey, titleKey, metricKey, chipKeys[0], partyKey]
    : a === 'inspection' ? [titleKey, resultKey, metricKey, partyKey, dateKey]
    : [titleKey, severityKey, chipKeys[0], partyKey, dateKey, metricKey];
  const columns: string[] = [];
  for (const k of [...order, ...F.filter((f) => f.type !== 'longtext' && f.type !== 'check').map((f) => f.key)]) {
    if (k && !columns.includes(k)) columns.push(k);
    if (columns.length === 4) break;
  }

  // Form: group by meaning, order the groups by what this kind of screen is about.
  const control = (f: DField): FormField['control'] => f.type === 'check' ? 'toggle' : f.type === 'longtext' ? 'textarea'
    : f.type === 'select' ? ((f.options || []).length <= 4 && (f.options || []).every((o) => o.length <= 16) ? 'segmented' : 'select') : 'input';
  const width = (f: DField): FormField['width'] => {
    const c = control(f);
    if (c === 'textarea' || c === 'segmented') return 'full';
    if (f.type === 'text' && (rx.note.test(f.label) || f.label.length > 28)) return 'full';
    return 'half';
  };
  const ff = (f: DField): FormField => ({ key: f.key, width: width(f), control: control(f) });
  const used = new Set<string>();
  const take = (list: DField[]) => list.filter((f) => !used.has(f.key) && (used.add(f.key), true)).map(ff);
  const groups: Record<string, FormField[]> = {};
  groups.who = take(F.filter((f) => f.key === titleKey || f.key === partyKey));
  groups.when = take(dates);
  groups.outcome = take(F.filter((f) => f.type === 'select' && (f.key === resultKey || f.key === severityKey || hasTones(f))));
  groups.measure = take(nums);
  groups.checks = take(F.filter((f) => f.type === 'check'));
  groups.notes = take(F.filter((f) => f.type === 'longtext'));
  groups.who.push(...take(F)); // anything else sits with the headline
  const TITLES: Record<string, string> = {
    who: a === 'booking' ? 'Who and what' : a === 'credential' ? 'Holder' : a === 'agreement' ? 'Parties' : a === 'case' ? 'What happened' : 'Details',
    when: a === 'booking' ? 'When' : a === 'credential' ? 'Dates' : a === 'agreement' ? 'Term' : 'When', outcome: a === 'case' ? 'Severity and outcome' : 'Outcome',
    measure: a === 'movement' ? 'Quantities' : 'Measurements', checks: 'Checklist', notes: 'Notes',
  };
  const ORDER: Record<Archetype, string[]> = {
    booking: ['when', 'who', 'outcome', 'measure', 'checks', 'notes'],
    inspection: ['who', 'checks', 'measure', 'outcome', 'when', 'notes'],
    case: ['who', 'outcome', 'when', 'measure', 'checks', 'notes'],
    credential: ['who', 'when', 'outcome', 'measure', 'checks', 'notes'],
    agreement: ['who', 'when', 'outcome', 'measure', 'checks', 'notes'],
    log: ['when', 'measure', 'who', 'outcome', 'checks', 'notes'],
    movement: ['who', 'measure', 'when', 'outcome', 'checks', 'notes'],
    work: ['who', 'when', 'outcome', 'checks', 'measure', 'notes'],
    register: ['who', 'outcome', 'measure', 'when', 'checks', 'notes'],
  };
  // A lone outcome, date or measure joins the details section rather than mislabelling the one before it
  // (a risk rating under "Measurements"); the checklist and notes keep their own sections.
  if (groups.who.length) for (const g of ['when', 'outcome', 'measure']) if (groups[g].length === 1) { groups.who.push(...groups[g]); groups[g] = []; }
  let sections: Section[] = ORDER[a].filter((g) => groups[g].length).map((g) => ({ title: TITLES[g], fields: groups[g] }));
  // Tiny groups read better merged: a lone field joins the section before it (never the checklist).
  sections = sections.reduce<Section[]>((out, sec) => {
    const prev = out[out.length - 1];
    if (prev && sec.fields.length === 1 && sec.title !== 'Checklist' && sec.title !== 'Notes' && prev.title !== 'Checklist') prev.fields.push(...sec.fields);
    else out.push({ title: sec.title, fields: [...sec.fields] });
    return out;
  }, []);
  if (sections.length === 1) sections[0].title = '';

  const why = `${meta.label} layout: named "${s.name}"${resultKey ? ', has a pass/fail outcome' : ''}${severityKey ? ', has a severity' : ''}${dateKey ? `, dated by ${F.find((f) => f.key === dateKey)?.label.toLowerCase()}` : ''}.`;
  return { archetype: a, label: meta.label, icon: meta.icon, view: meta.view, viewLabel: meta.viewLabel, titleKey, partyKey, chipKeys, resultKey, severityKey, metricKey, dateKey, endKey, checkKeys, columns, sections, why };
}

// Days from today to a date value (negative = past). Null when no date.
export function daysUntil(v: unknown, today = new Date()): number | null {
  if (!v) return null;
  const d = new Date(String(v).slice(0, 10) + 'T00:00:00');
  if (isNaN(d.getTime())) return null;
  const t = new Date(today.toISOString().slice(0, 10) + 'T00:00:00');
  return Math.round((d.getTime() - t.getTime()) / 86400000);
}
