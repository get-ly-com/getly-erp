import { rpc } from './db';

// Company lifecycle for platform admins: trial, active, payment overdue, suspended, export window, closed, erased.
// Every rule lives in the database; these are the types, small tested helpers and thin calls.

export type LifecycleState = 'trial' | 'active' | 'past_due' | 'suspended' | 'export_window' | 'deleted';
export const STATES: LifecycleState[] = ['trial', 'active', 'past_due', 'suspended', 'export_window', 'deleted'];
export const STATE_LABEL: Record<LifecycleState, string> = {
  trial: 'Trial', active: 'Active', past_due: 'Payment overdue (read-only)', suspended: 'Suspended (read-only)',
  export_window: 'Export window', deleted: 'Closed'
};
export const STATE_LINE: Record<LifecycleState, string> = {
  trial: 'Full use until the trial ends.',
  active: 'Full use.',
  past_due: 'A payment is overdue. People can view and export, not change anything.',
  suspended: 'Read-only, set by ErpJoy. People can view and export.',
  export_window: 'Closed for changes. Data can be viewed and exported until the window ends.',
  deleted: 'Closed. Nobody in the company can open it. Data is erased after the erase wait, by a separate confirmed step.'
};

// The moves the database allows (platform.lifecycle_allowed). Closing only from the export window.
export function allowedMoves(from: LifecycleState): LifecycleState[] {
  if (from === 'deleted') return ['export_window'];
  return STATES.filter((to) => {
    if (to === from) return false;
    if (to === 'deleted') return from === 'export_window';
    if (to === 'trial') return from === 'active' || from === 'past_due' || from === 'suspended';
    return true;
  });
}

export type Policy = {
  trial_days: number; past_due_days: number; suspended_days: number; export_window_days: number;
  deletion_grace_days: number; erase_after_days: number; auto_advance?: boolean; erase_enabled?: boolean;
  updated_at?: string; updated_by?: string | null;
};

// The rules in plain sentences
export function retentionLines(p: Policy): string[] {
  const d = (n: number) => `${n} day${n === 1 ? '' : 's'}`;
  return [
    `A trial lasts ${d(p.trial_days)}.`,
    `When a payment is overdue the company is read-only for ${d(p.past_due_days)} before it is suspended.`,
    `A suspended company stays read-only for ${d(p.suspended_days)}, then moves to the export window.`,
    `The export window lasts ${d(p.export_window_days)}: its people can still view and download everything.`,
    `If the owner asks for deletion, the company keeps working for ${d(p.deletion_grace_days)} and the owner can cancel at any time.`,
    `After a company is closed, its data is kept ${d(p.erase_after_days)} and then erased. ErpJoy keeps only its own billing records, as tax law requires.`
  ];
}

export const shortDate = (iso: string | null | undefined) =>
  iso ? new Date(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '';

export type LifecycleCompany = {
  tenant_id: string; company: string; state: LifecycleState; label: string; since: string; next_step_at: string | null;
  reason: string; deletion_due_at: string | null; deletion_reason: string | null; environment: 'live' | 'test' | null;
};
export type LifecycleOverview = {
  policy: Policy; readiness: string[]; counts: Partial<Record<LifecycleState, number>>; companies: LifecycleCompany[];
  events: { tenant_id: string; company: string; from: LifecycleState; to: LifecycleState; reason: string; actor_type: 'human' | 'system'; at: string }[];
  search: { tenant_id: string; company: string; state: LifecycleState; environment: 'live' | 'test' | null }[];
};
export type Erasures = {
  erase_enabled: boolean;
  due: { tenant_id: string; company: string; closed_since: string; erase_from: string | null; can_erase_now: boolean }[];
  erasures: { id: string; tenant_id: string; company: string; status: 'queued' | 'running' | 'done' | 'failed'; requested_at: string;
    finished_at: string | null; rows_erased: number | null; rows_left: number | null; tables_cleared: number | null; problem: string | null }[];
};

export const POLICY_LIMITS: Record<keyof Omit<Policy, 'auto_advance' | 'erase_enabled' | 'updated_at' | 'updated_by'>, [number, number, string]> = {
  trial_days: [1, 90, 'Trial'],
  past_due_days: [1, 90, 'Overdue, read-only'],
  suspended_days: [1, 180, 'Suspended'],
  export_window_days: [7, 180, 'Export window'],
  deletion_grace_days: [30, 90, 'Deletion grace'],
  erase_after_days: [0, 365, 'Keep after closing']
};

// Problems with the policy form before it is sent; null when fine
export function policyProblems(p: Record<string, string>): Record<string, string> | null {
  const out: Record<string, string> = {};
  for (const [key, [min, max]] of Object.entries(POLICY_LIMITS)) {
    const raw = (p[key] ?? '').trim();
    if (!/^\d+$/.test(raw)) { out[key] = 'Whole days only.'; continue; }
    const n = Number(raw);
    if (n < min || n > max) out[key] = `Between ${min} and ${max} days.`;
  }
  return Object.keys(out).length ? out : null;
}

// Checks the "change state" form before it is sent
export function setStateProblems(from: LifecycleState, to: string, reason: string): Record<string, string> | null {
  const out: Record<string, string> = {};
  if (!allowedMoves(from).includes(to as LifecycleState)) out.state = 'Pick one of the allowed next states.';
  if (reason.trim().length < 3) out.reason = 'Give a reason of at least 3 characters.';
  else if (reason.length > 500) out.reason = '500 characters at most.';
  return Object.keys(out).length ? out : null;
}

export const sameName = (typed: string, name: string) => typed.trim().toLowerCase() === name.trim().toLowerCase();

// Moves that take something away from a company, with the sentence to confirm; null when no confirm is needed
export function moveWarning(to: LifecycleState, company: string): string | null {
  switch (to) {
    case 'past_due':
    case 'suspended': return `Make ${company} read-only now? Its people can view and export, but cannot change anything.`;
    case 'export_window': return `Close ${company} for changes now? Its people can only view and export until the window ends.`;
    case 'deleted': return `Close ${company} now? Nobody in the company will be able to open it, and its data can be erased after the wait.`;
    default: return null;
  }
}

const call = <T = unknown>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export const lifecycleApi = {
  overview: (query = '') => call<LifecycleOverview>('platform_lifecycle', { p_query: query || null, p_limit: 50 }),
  setState: (tenantId: string, state: string, reason: string) =>
    call('platform_lifecycle_set', { p_tenant: tenantId, p_state: state, p_reason: reason.trim() }),
  setPolicy: (p: Partial<Policy>) => call<Policy>('platform_lifecycle_policy_set', { p }),
  erasures: () => call<Erasures>('platform_lifecycle_erasures', { p_limit: 30 }),
  erase: (tenantId: string, confirmName: string) => call('platform_lifecycle_erase', { p_tenant: tenantId, p_confirm_name: confirmName })
};
