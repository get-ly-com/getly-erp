import { rpc } from './db';
import type { Env } from './platformAdmin';

// Customer health for the platform's own admins: a score per customer from fixed rules, warning signs, renewals and the
// drafts waiting for a person. The database refuses everyone who is not an admin with two-step sign-in.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type Band = 'healthy' | 'watch' | 'at_risk' | 'not_enough_history';

// ------------------------------------------------------------------ health
export type HealthFactor = { factor: string; label: string; weight: number; points: number | null; value: string | null; reason: string };
export type HealthRule = { factor: string; label: string; weight: number; rule: string };
export type HealthAccount = {
  account_id: string; name: string; country: string | null; stage: string; score: number | null; band: Band;
  age_days: number; measured_weight: number; factors: HealthFactor[]; score_30d_ago: number | null;
};
export type Health = {
  environment: Env; as_of: string | null; day: string | null; rules: HealthRule[];
  bands: Record<Band, number> | null; accounts: HealthAccount[];
};

// ------------------------------------------------------------------ signals and drafts
export type Signal = { account_id: string; name: string; signal: 'churn' | 'expansion'; kind: string; reason: string };
export type Renewal = { contract_id: string; account_id: string | null; name: string; plan_name: string; monthly_usd?: number; ends_on: string; days_left: number };
export type Signals = { environment: Env; signals: Signal[]; renewals: Renewal[]; not_measured: string[]; ai_stopped: boolean };
export type DraftStatus = 'pending' | 'approved' | 'rejected' | 'expired' | 'withdrawn';
export type Draft = {
  id: string; agent: 'customer_success' | 'renewal' | 'autonomy_review'; kind: 'churn_risk' | 'expansion' | 'renewal' | 'grant_widen';
  environment: Env; account_id: string | null; account: string | null; contract_id: string | null; title: string; body: string;
  evidence: Record<string, unknown>; status: DraftStatus; expires_at: string; created_at: string; decided_at: string | null; decision_note: string | null;
};

export const healthApi = {
  health: (env: Env) => call<Health>('platform_lc_health', { p_env: env }),
  signals: (env: Env) => call<Signals>('platform_lc_signals', { p_env: env }),
  drafts: (env: Env, status: DraftStatus | null = 'pending') => call<Draft[]>('platform_lc_drafts', { p_status: status, p_env: env }),
  decide: (id: string, decision: 'approved' | 'rejected', note?: string) =>
    call<Draft>('platform_lc_draft_decide', { p_id: id, p_decision: decision, p_note: note || null })
};

// ------------------------------------------------------------------ helpers (tested in tests/customer-health.test.mts)
export const BAND_LABEL: Record<Band, string> = {
  healthy: 'Healthy', watch: 'Watch', at_risk: 'At risk', not_enough_history: 'Not enough history'
};
// Status pill names the existing StatusPill already colours
export const BAND_PILL: Record<Band, string> = { healthy: 'paid', watch: 'partial', at_risk: 'overdue', not_enough_history: 'draft' };

export const AGENT_LABEL: Record<Draft['agent'], string> = {
  customer_success: 'Customer care helper', renewal: 'Renewals helper', autonomy_review: 'AI permission check'
};

// "Up 12 points on 30 days ago": no score then means no comparison, never a made-up change
export function trendLine(score: number | null, before: number | null): string {
  if (score == null) return 'No score yet';
  if (before == null) return 'No score 30 days ago';
  const d = score - before;
  if (d === 0) return 'Same as 30 days ago';
  return `${d > 0 ? 'Up' : 'Down'} ${Math.abs(d)} ${Math.abs(d) === 1 ? 'point' : 'points'} on 30 days ago`;
}

// Points a factor earned, in the rule's own weight: "10 of 20", or "Not measured"
export function pointsLine(f: Pick<HealthFactor, 'points' | 'weight'>): string {
  if (f.points == null) return 'Not measured';
  return `${Math.round(f.points * f.weight * 10) / 10} of ${f.weight}`;
}

// Which rules were left out of a score, so the screen can say what the score is made of
export function measuredLine(a: Pick<HealthAccount, 'factors' | 'measured_weight' | 'band'>): string {
  if (a.band === 'not_enough_history') return 'Under 30 days old: no score until there is a month of history.';
  const missing = a.factors.filter((f) => f.points == null).map((f) => f.label.toLowerCase());
  if (!missing.length) return 'Every rule was measured.';
  return `Scored on ${a.measured_weight} of 100 weight; not measured yet: ${joinWords(missing)}.`;
}

export function joinWords(words: string[]): string {
  if (words.length <= 1) return words.join('');
  return `${words.slice(0, -1).join(', ')} and ${words[words.length - 1]}`;
}
