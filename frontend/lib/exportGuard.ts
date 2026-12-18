// Export guard (migration 8660), the parts with no side effects: which columns of an export hold sensitive data,
// hiding them, the watermark line, and the limit rule (the database applies the same rule; the settings screen
// uses this one to show what a rule would do). No imports besides aiGuard on purpose: unit tests load this file.
import { maskPii } from './aiGuard';

export type Cell = string | number | null | undefined;
export type SensitiveKind = 'EMAIL' | 'PHONE' | 'IBAN' | 'CARD' | 'SALARY' | 'ID';
export const SENSITIVE_KINDS: { kind: SensitiveKind; label: string }[] = [
  { kind: 'EMAIL', label: 'Email addresses' },
  { kind: 'PHONE', label: 'Phone numbers' },
  { kind: 'IBAN', label: 'Bank accounts and IBANs' },
  { kind: 'CARD', label: 'Card numbers' },
  { kind: 'SALARY', label: 'Salaries and pay' },
  { kind: 'ID', label: 'National ID numbers (Emirates ID, SSN, NI number, passport)' }
];

export const HIDDEN = '[hidden]';
const SAMPLE_ROWS = 50;
const VALUE_SHARE = 0.3; // a column is sensitive by its values when at least this share of its filled cells match

// Column names first: they catch columns whose values the pattern check cannot (salary is just a number)
const NAME_RULES: { kind: SensitiveKind; re: RegExp }[] = [
  { kind: 'EMAIL', re: /e-?mail/i },
  { kind: 'PHONE', re: /phone|mobile|\bcell\b|whatsapp|\btel\b|telephone/i },
  { kind: 'IBAN', re: /\biban\b|bank.?(account|acct|no|number)|account.?(no|number)\b|routing|sort.?code|swift|\bbic\b/i },
  { kind: 'CARD', re: /card.?(no|number)|\bpan\b/i },
  { kind: 'SALARY', re: /salary|wage|\bpay\b|payroll|gross|net.?pay|basic.?pay|compensation|bonus|allowance/i },
  { kind: 'ID', re: /national.?id|emirates.?id|\bssn\b|social.?security|\bni.?(no|number)\b|national.?insurance|passport|\bnin\b|id.?number|iqama|cnic|aadhaar/i }
];

const PII_TO_KIND: Record<string, SensitiveKind> = { EMAIL: 'EMAIL', PHONE: 'PHONE', IBAN: 'IBAN', CARD: 'CARD', ID: 'ID' };

export function kindFromName(name: string): SensitiveKind | null {
  const text = String(name || '').trim();
  if (!text) return null;
  return NAME_RULES.find((r) => r.re.test(text))?.kind || null;
}

// The kind most cells of a column look like, using the AI guard's detectors (emails, phones, Luhn cards, IBANs, IDs)
export function kindFromValues(values: Cell[]): SensitiveKind | null {
  const filled = values.filter((v) => v !== null && v !== undefined && String(v).trim() !== '').slice(0, SAMPLE_ROWS);
  if (!filled.length) return null;
  const hits: Record<string, number> = {};
  for (const v of filled) {
    const { vault } = maskPii(String(v));
    for (const [kind, n] of Object.entries(vault.counts)) if (n > 0) hits[kind] = (hits[kind] || 0) + 1;
  }
  const best = Object.entries(hits).sort((a, b) => b[1] - a[1])[0];
  return best && best[1] / filled.length >= VALUE_SHARE ? PII_TO_KIND[best[0]] || null : null;
}

// rows[0] is the header line. Returns { "Column name": kind } for the sensitive columns.
export function sensitiveColumns(rows: Cell[][]): Record<string, SensitiveKind> {
  const [head = [], ...body] = rows;
  const found: Record<string, SensitiveKind> = {};
  head.forEach((h, i) => {
    const name = String(h ?? '').trim();
    if (!name) return;
    const kind = kindFromName(name) || kindFromValues(body.slice(0, SAMPLE_ROWS).map((r) => r[i]));
    if (kind) found[name] = kind;
  });
  return found;
}

// A copy with the named columns' cells replaced (the header line stays). The input is not changed.
export function maskColumns<T>(rows: T[][], columns: string[], hide: (value: T) => T): T[][] {
  if (!columns.length || !rows.length) return rows;
  const wanted = new Set(columns);
  const idx = rows[0].map((h, i) => (wanted.has(String(headerText(h) ?? '').trim()) ? i : -1)).filter((i) => i >= 0);
  if (!idx.length) return rows;
  return rows.map((row, r) => (r === 0 ? row : row.map((cell, i) => (idx.includes(i) && !isEmpty(cell) ? hide(cell) : cell))));
}

const headerText = (h: unknown): unknown => (h && typeof h === 'object' && 'v' in (h as any) ? (h as any).v : h);
const isEmpty = (c: unknown) => {
  const v = headerText(c);
  return v === null || v === undefined || String(v).trim() === '';
};

export const watermarkLine = (who: string, at: Date = new Date()) =>
  `Exported by ${who || 'unknown user'} on ${at.toISOString().slice(0, 16).replace('T', ' ')} UTC. Company data: do not share outside the company.`;

export type ExportRules = {
  export_roles: string[];
  max_rows_per_export: number | null;
  max_rows_per_day: number | null;
  over_limit: 'approve' | 'block';
  sensitive_kinds: SensitiveKind[];
  unmasked_roles: string[];
  watermark: boolean;
};
export const DEFAULT_RULES: ExportRules = {
  export_roles: ['owner', 'admin', 'accountant', 'viewer'], max_rows_per_export: null, max_rows_per_day: null,
  over_limit: 'approve', sensitive_kinds: [], unmasked_roles: ['owner', 'admin'], watermark: false
};

export type LimitVerdict = { decision: 'allow' | 'needs_approval' | 'block'; reason: string | null };

// Same rule as public.export_guard_check (8660): role first, then the per-export limit, then the daily total.
export function limitVerdict(rules: ExportRules, role: string, rows: number, exportedToday = 0): LimitVerdict {
  if (role !== 'owner' && !rules.export_roles.includes(role)) {
    return { decision: 'block', reason: `People with the ${role} role may not export data.` };
  }
  if (role === 'owner') return { decision: 'allow', reason: null };
  let reason: string | null = null;
  if (rules.max_rows_per_export && rows > rules.max_rows_per_export) {
    reason = `${rows} rows is over the limit of ${rules.max_rows_per_export} rows in one export.`;
  } else if (rules.max_rows_per_day && exportedToday + rows > rules.max_rows_per_day) {
    reason = `${exportedToday + rows} rows today is over the daily limit of ${rules.max_rows_per_day} rows.`;
  }
  if (!reason) return { decision: 'allow', reason: null };
  return { decision: rules.over_limit === 'block' ? 'block' : 'needs_approval', reason };
}

// Which detected columns a role must not see
export function columnsToMask(rules: ExportRules, role: string, sensitive: Record<string, SensitiveKind>): string[] {
  if (role === 'owner' || rules.unmasked_roles.includes(role)) return [];
  return Object.entries(sensitive).filter(([, k]) => rules.sensitive_kinds.includes(k)).map(([c]) => c).sort();
}
