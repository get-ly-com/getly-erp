// The 50 screen patterns (each studied from top apps, specs in scripts/screen-designs/patterns/*.json,
// compiled into screenPatterns.data.ts by scripts/build-screen-designs.mjs). This file picks a pattern
// for a screen and works out its summary numbers. Plain TS so the build script can run it under Node.
import { PATTERNS } from './screenPatterns.data';
import { archetypeOf, daysUntil, designScreen, toneFor } from './screenDesign';
import type { Design, DScreen } from './screenDesign';

export type PView = 'table' | 'agenda' | 'cards' | 'checklist' | 'board' | 'timeline' | 'matrix' | 'gauge' | 'stepper' | 'chart' | 'ledger' | 'wallet' | 'roster' | 'calendar';
export type Calc = 'open' | 'late' | 'failed' | 'done_month' | 'pass_rate' | 'in_range_rate' | 'avg_metric' | 'sum_metric' | 'latest_metric' | 'expiring_30' | 'expired'
  | 'valid' | 'by_severity_high' | 'unsigned' | 'this_week' | 'today' | 'next_up' | 'sla_breached' | 'active_now' | 'ending_30' | 'total_records';
export type Block = 'properties_row' | 'metric_tiles' | 'checklist' | 'stepper' | 'term_bar' | 'expiry_ring' | 'matrix_cell' | 'timeline' | 'facts' | 'notes' | 'photos' | 'signatures' | 'history';
export type Pattern = {
  id: number; slug: string; name: string;
  triggers: { nameWords: string[]; fieldHints: string[]; weakWords?: string[] };
  list: { view: PView; groupBy: string; sort: string };
  summary: { label: string; calc: Calc }[];
  detail: { blocks: Block[] };
  form: { style: 'sections' | 'single' | 'wizard'; first: string };
  stages: string[];
  copy: { primaryVerb: string; emptyTitle: string; emptyLine: string; nextUp: string };
};
export type FullDesign = Design & { pattern: Pattern; likelihoodKey: string | null; impactKey: string | null; targetKey: string | null; minKey: string | null; maxKey: string | null; hazardKey: string | null; ratingKey: string | null };

// Which archetype a pattern belongs to when nothing in the name matches (fallback pattern per archetype).
const FALLBACK: Record<string, string> = {
  inspection: 'inspection-checklist', case: 'incident', credential: 'certificate-licence', log: 'monitoring-readings', agreement: 'agreement-contract',
  work: 'maintenance-work-order', booking: 'booking-reservation', movement: 'lot-traceability', register: 'asset-register',
};

// Lower-case, words only, each word singular, so "risk assessments" matches the trigger "risk assessment".
// "batches" -> "batch", "dispatches" -> "dispatch", "taxes" -> "tax" (a plain -s strip would leave "batche").
const sing = (w: string) => (w.length <= 3 ? w : w.endsWith('ies') ? `${w.slice(0, -3)}y` : /(ch|sh|x)es$/.test(w) ? w.slice(0, -2) : /(ss|us|is)$/.test(w) ? w : w.endsWith('s') ? w.slice(0, -1) : w);
const norm = (s: string) => ` ${s.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim().split(' ').map(sing).join(' ')} `;

// Score every pattern: a phrase in the last two words of the name counts most, anywhere in the name next,
// longer phrases beat shorter ones, field-label hints break ties.
export function patternFor(s: DScreen): Pattern {
  const name = norm(s.name);
  const tail = norm(s.name.split(/\s+/).slice(-2).join(' '));
  const labels = s.fields.map((f) => f.label).join(' | ');
  let best: Pattern | null = null, bestScore = 0;
  for (const p of PATTERNS) {
    let score = 0;
    for (const w of p.triggers.nameWords) {
      const n = norm(w);
      if (tail.includes(n)) score = Math.max(score, 100 + n.length * 2);
      else if (name.includes(n)) score = Math.max(score, 50 + n.length * 2);
    }
    if (score) for (const h of p.triggers.fieldHints) { try { if (new RegExp(h, 'i').test(labels)) score += 3; } catch { /* bad hint */ } }
    if (score > bestScore) { best = p; bestScore = score; }
  }
  if (best) return best;
  // Weak words are generic endings ("log", "fees"): they decide only when no specific phrase matched,
  // so "Incident and emergency log" stays an incident while "Chiller plant log" becomes a reading log.
  let weak: Pattern | null = null, weakLen = 0;
  for (const p of PATTERNS) for (const w of p.triggers.weakWords || []) { const n = norm(w); if (name.endsWith(n) && n.length > weakLen) { weak = p; weakLen = n.length; } }
  if (weak) return weak;
  const slug = FALLBACK[archetypeOf(s)];
  return PATTERNS.find((p) => p.slug === slug) || PATTERNS[0];
}

const find = (s: DScreen, re: RegExp, type?: string) => s.fields.find((f) => (!type || f.type === type) && re.test(f.label))?.key ?? null;

export function fullDesign(s: DScreen): FullDesign {
  const d = designScreen(s);
  const pattern = patternFor(s);
  // The pattern knows what the screen measures (temperature on a fridge log, yield on a batch):
  // a number field matching one of its field hints becomes the featured measure.
  const targetish = /(target|expected|planned|budget|required|agreed|quota|goal|^min|minimum|^max|maximum|limit|threshold)/i;
  const hinted = s.fields.find((f) => f.type === 'number' && !targetish.test(f.label) && pattern.triggers.fieldHints.some((h) => { try { return new RegExp(h, 'i').test(f.label); } catch { return false; } }));
  if (hinted) {
    const old = d.metricKey;
    d.metricKey = hinted.key;
    if (old && d.columns.includes(old) && !d.columns.includes(hinted.key)) d.columns = d.columns.map((k) => (k === old ? hinted.key : k));
    else if (!d.columns.includes(hinted.key)) d.columns = [...d.columns.slice(0, 3), hinted.key];
  }
  // A Low..Very high scale picked up as the outcome ("Risk before controls") is a severity, not a pass/fail result.
  const sevScale = /^(very low|low|minor|negligible|moderate|medium|significant|high|very high|major|severe|critical|extreme|catastrophic)$/i;
  const rf = d.resultKey ? s.fields.find((f) => f.key === d.resultKey) : undefined;
  if (!d.severityKey && rf?.options?.length && rf.options.every((o) => sevScale.test(o))) { d.severityKey = rf.key; d.resultKey = null; }
  // No severity field by name: a select whose options run Low..High is the severity.
  if (!d.severityKey) d.severityKey = s.fields.find((f) => f.type === 'select' && f.key !== d.resultKey && (f.options || []).some((o) => /^(high|very high|critical|major|severe|extreme)$/i.test(o)) && (f.options || []).some((o) => /^(low|minor|negligible|very low)$/i.test(o)))?.key ?? null;
  if (d.severityKey && !d.chipKeys.includes(d.severityKey)) d.chipKeys = [d.severityKey, ...d.chipKeys].slice(0, 3);
  const likelihoodKey = find(s, /(likelihood|probability|frequency|chance)/i, 'select') ?? find(s, /(likelihood|probability|chance)/i, 'number');
  const impactKey = s.fields.find((f) => (f.type === 'select' || f.type === 'number') && f.key !== likelihoodKey && /(impact|severity|consequence|harm|outcome if|worst outcome)/i.test(f.label))?.key ?? null;
  // Risk screens with only one scale (a hazard plus one rating) get a hazard-by-rating heat grid
  // instead of a 5x5 matrix, which would need a second scale the screen does not record.
  const rateable = (f: DScreen['fields'][number]) => f.type === 'select' && (f.options || []).length >= 2;
  const ratingKey = likelihoodKey && impactKey ? null
    : likelihoodKey ?? s.fields.find((f) => rateable(f) && /(risk|rating|chance|likelihood|probability|severity|worst outcome|level)/i.test(f.label) && !/(who|area|category|type|class)/i.test(f.label))?.key ?? d.severityKey ?? null;
  const hazardKey = ratingKey ? s.fields.find((f) => rateable(f) && f.key !== ratingKey && /(hazard|threat|who is at risk|people at risk|activity|area|task)/i.test(f.label))?.key ?? null : null;
  return {
    ...d, pattern,
    hazardKey: hazardKey && ratingKey ? hazardKey : null,
    ratingKey: hazardKey && ratingKey ? ratingKey : null,
    likelihoodKey: impactKey ? likelihoodKey : null,
    impactKey: likelihoodKey ? impactKey : null,
    targetKey: find(s, /(target|expected|planned|budget|required|agreed|sla|quota|goal)/i, 'number'),
    minKey: find(s, /(^min|minimum|lower limit|low limit|lcl)/i, 'number'),
    maxKey: find(s, /(^max|maximum|upper limit|limit|ucl|threshold)/i, 'number'),
  };
}

// ---- record helpers shared by the views ----
export type Rec = { id: string; number: string; status: string; due_on?: string | null; created_at: string; locked?: boolean; data?: Record<string, any>; customer?: string; item?: string; title?: string };
export const today = () => new Date().toISOString().slice(0, 10);
export const isLate = (r: Rec) => r.status === 'open' && !!r.due_on && String(r.due_on).slice(0, 10) < today();
export const dateOf = (r: Rec, d: FullDesign) => String((d.dateKey && r.data?.[d.dateKey]) || r.due_on || r.created_at || '').slice(0, 10);

// Pass / fail of one record: outcome field first, then checks, then status.
export function resultTone(r: Rec, d: FullDesign): 'good' | 'bad' | 'warn' | '' {
  if (d.resultKey) { const t = toneFor(r.data?.[d.resultKey]); if (t) return t; }
  if (d.checkKeys.length) {
    const vals = d.checkKeys.map((k) => r.data?.[k]);
    if (vals.some((v) => v === false)) return vals.every((v) => v === false) ? 'bad' : 'warn';
    if (vals.every((v) => v === true)) return 'good';
  }
  return r.status === 'failed' ? 'bad' : r.status === 'done' ? 'good' : '';
}
export const severityRank = (r: Rec, d: FullDesign) => {
  const t = d.severityKey ? toneFor(r.data?.[d.severityKey]) : '';
  return t === 'bad' ? 3 : t === 'warn' ? 2 : t === 'good' ? 1 : 0;
};
export function inRange(r: Rec, d: FullDesign): boolean | null {
  const v = d.metricKey ? Number(r.data?.[d.metricKey]) : NaN;
  if (!isFinite(v)) return null;
  const lo = d.minKey ? Number(r.data?.[d.minKey]) : NaN, hi = d.maxKey && d.maxKey !== d.metricKey ? Number(r.data?.[d.maxKey]) : NaN;
  if (!isFinite(lo) && !isFinite(hi)) return null;
  return (!isFinite(lo) || v >= lo) && (!isFinite(hi) || v <= hi);
}

// Stage index along pattern.stages: open -> first, done unsigned -> middle, signed/locked -> last.
export function stageOf(r: Rec, stages: string[]): { index: number; failed: boolean } {
  const last = Math.max(stages.length - 1, 0);
  if (r.status === 'failed' || r.status === 'cancelled') return { index: 0, failed: true };
  if (r.status === 'done') return { index: r.locked || stages.length < 3 ? last : Math.max(1, last - 1), failed: false };
  return { index: 0, failed: false };
}

export type SumOut = { label: string; value: string; sub?: string; tone?: 'good' | 'warn' | 'bad' };
const fmt = (n: number) => (Math.abs(n) >= 1000 ? Math.round(n).toLocaleString() : Number(n.toFixed(2)).toLocaleString());

// A tile whose data the screen does not record (a severity count with no severity field) would sit
// there saying "no severity field": swap it for a count every screen can show, without repeating one.
const SPARE: { label: string; calc: Calc }[] = [
  { label: 'Open', calc: 'open' }, { label: 'Overdue', calc: 'late' }, { label: 'Closed this month', calc: 'done_month' },
  { label: 'Due this week', calc: 'this_week' }, { label: 'Records', calc: 'total_records' },
];
const usable = (c: Calc, d: FullDesign) =>
  c === 'by_severity_high' ? !!d.severityKey
    : c === 'pass_rate' || c === 'failed' ? !!d.resultKey
      : c === 'in_range_rate' ? !!d.metricKey && !!(d.minKey || d.maxKey)
        : c === 'avg_metric' || c === 'sum_metric' || c === 'latest_metric' ? !!d.metricKey
          : true;
// Adding up a rate, percentage or temperature means nothing (yield per hectare): those are averaged.
const rateLike = (label: string) => /(%|\/|per |rate|ratio|yield|score|temp|°|ph\b|level|grade)/i.test(label);
export function summaryFor(d: FullDesign, metricLabel = ''): { label: string; calc: Calc }[] {
  const want = d.pattern.summary.map((s) => (s.calc === 'sum_metric' && rateLike(metricLabel) ? { label: s.label, calc: 'avg_metric' as Calc } : s));
  // Unusable tiles, and a second tile with the same sum (two averages), give way to a spare count.
  const ok = want.map((s, i) => usable(s.calc, d) && want.findIndex((x) => x.calc === s.calc) === i);
  const spare = SPARE.filter((x) => !want.some((k, i) => ok[i] && (k.calc === x.calc || (x.calc === 'late' && k.calc === 'sla_breached'))));
  return want.map((s, i) => (ok[i] ? s : spare.shift() || s));
}
// Keep the layout's tile name ("Average yield") only when it shares a word with the screen's number
// ("Yield (t/ha)"); otherwise name the real field ("Total alarms on shift", not "Hours logged").
const GENERIC = new Set(['average', 'latest', 'total', 'this', 'month', 'period', 'logged', 'used']);
const stems = (x: string) => x.toLowerCase().split(/[^a-z]+/).filter((w) => w.length >= 4 && !GENERIC.has(w)).map((w) => w.slice(0, 5));
const sameMeasure = (tile: string, field: string) => { const f = new Set(stems(field)); return stems(tile).some((w) => f.has(w)); };

export function summarise(rows: Rec[], d: FullDesign, metricLabel: string): SumOut[] {
  const t = today();
  const month = t.slice(0, 7);
  const weekEnd = new Date(Date.now() + 7 * 86400000).toISOString().slice(0, 10);
  const metric = (r: Rec) => (d.metricKey ? Number(r.data?.[d.metricKey]) : NaN);
  const nums = rows.map(metric).filter((n) => isFinite(n));
  const exp = (r: Rec) => daysUntil(d.archetype === 'agreement' ? (d.endKey && r.data?.[d.endKey]) : (d.dateKey && r.data?.[d.dateKey]));
  const out: SumOut[] = [];
  // The layout names its measure ("Average rating"); when the screen's number is something else
  // (hours of training), name the real field instead of claiming it is a rating.
  const ml = metricLabel && !/^[A-Z0-9]{2,}/.test(metricLabel) ? metricLabel.charAt(0).toLowerCase() + metricLabel.slice(1) : metricLabel;
  const keep = (s: { label: string }) => !metricLabel || sameMeasure(s.label, metricLabel);
  const named = (s: { label: string; calc: Calc }) => (keep(s) ? s.label : `${s.calc === 'avg_metric' ? 'Average' : s.calc === 'sum_metric' ? 'Total' : 'Latest'} ${ml}`);
  const sub = (s: { label: string }) => (keep(s) ? metricLabel : undefined);
  for (const s of summaryFor(d, metricLabel)) {
    let v: SumOut | null = null;
    switch (s.calc) {
      case 'open': { const n = rows.filter((r) => r.status === 'open').length; v = { label: s.label, value: String(n) }; break; }
      case 'late': case 'sla_breached': { const n = rows.filter(isLate).length; v = { label: s.label, value: String(n), tone: n ? 'bad' : 'good', sub: n ? 'past due' : 'none overdue' }; break; }
      case 'failed': { const n = rows.filter((r) => resultTone(r, d) === 'bad').length; v = { label: s.label, value: String(n), tone: n ? 'bad' : undefined }; break; }
      case 'done_month': v = { label: s.label, value: String(rows.filter((r) => r.status === 'done' && dateOf(r, d).slice(0, 7) === month).length) }; break;
      case 'pass_rate': { const judged = rows.map((r) => resultTone(r, d)).filter(Boolean); const p = judged.length ? Math.round((judged.filter((x) => x === 'good').length / judged.length) * 100) : null;
        v = { label: s.label, value: p == null ? '—' : `${p}%`, sub: `${judged.length} judged`, tone: p == null ? undefined : p >= 90 ? 'good' : p >= 70 ? 'warn' : 'bad' }; break; }
      case 'in_range_rate': { const j = rows.map((r) => inRange(r, d)).filter((x) => x !== null); const p = j.length ? Math.round((j.filter(Boolean).length / j.length) * 100) : null;
        v = { label: s.label, value: p == null ? '—' : `${p}%`, sub: p == null ? 'no limits set' : `${j.length} readings`, tone: p == null ? undefined : p >= 95 ? 'good' : p >= 80 ? 'warn' : 'bad' }; break; }
      case 'avg_metric': v = { label: named(s), value: nums.length ? fmt(nums.reduce((a, b) => a + b, 0) / nums.length) : '—', sub: sub(s) }; break;
      case 'sum_metric': v = { label: named(s), value: nums.length ? fmt(nums.reduce((a, b) => a + b, 0)) : '—', sub: sub(s) }; break;
      case 'latest_metric': { const r = [...rows].sort((a, b) => dateOf(b, d).localeCompare(dateOf(a, d))).find((x) => isFinite(metric(x))); v = { label: named(s), value: r ? fmt(metric(r)) : '—', sub: sub(s) }; break; }
      case 'expiring_30': case 'ending_30': { const n = rows.filter((r) => { const x = exp(r); return x != null && x >= 0 && x <= 30; }).length; v = { label: s.label, value: String(n), tone: n ? 'warn' : undefined, sub: 'next 30 days' }; break; }
      case 'expired': { const n = rows.filter((r) => { const x = exp(r); return x != null && x < 0; }).length; v = { label: s.label, value: String(n), tone: n ? 'bad' : 'good' }; break; }
      case 'valid': case 'active_now': { const n = rows.filter((r) => { const x = exp(r); return r.status !== 'cancelled' && r.status !== 'failed' && (x == null ? r.status === 'done' || r.status === 'open' : x >= 0); }).length; v = { label: s.label, value: String(n) }; break; }
      case 'by_severity_high': { const n = rows.filter((r) => r.status === 'open' && severityRank(r, d) === 3).length; v = { label: s.label, value: String(n), tone: n ? 'bad' : undefined, sub: d.severityKey ? 'open, high' : 'no severity field' }; break; }
      case 'unsigned': { const n = rows.filter((r) => r.status === 'done' && !r.locked).length; v = { label: s.label, value: String(n), tone: n ? 'warn' : undefined }; break; }
      case 'this_week': v = { label: s.label, value: String(rows.filter((r) => { const x = dateOf(r, d); return x >= t && x <= weekEnd; }).length), sub: 'next 7 days' }; break;
      case 'today': v = { label: s.label, value: String(rows.filter((r) => dateOf(r, d) === t).length) }; break;
      case 'next_up': { const r = rows.filter((x) => x.status === 'open' && dateOf(x, d) >= t).sort((a, b) => dateOf(a, d).localeCompare(dateOf(b, d)))[0];
        v = { label: s.label, value: r ? new Date(dateOf(r, d) + 'T00:00:00').toLocaleDateString(undefined, { day: 'numeric', month: 'short' }) : '—', sub: r ? r.number : 'nothing booked' }; break; }
      case 'total_records': v = { label: s.label, value: rows.length.toLocaleString() }; break;
    }
    if (v) out.push(v);
  }
  return out;
}
