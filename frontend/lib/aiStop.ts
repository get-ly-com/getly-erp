import { rpc } from './db';

// The AI stop for the whole platform (brain.platform_stop_set). Every rule and the history live in the database.
export type StopEntry = { action: 'stop' | 'resume'; reason: string | null; by: string | null; at: string };
export type AiStop = {
  active: boolean; reason: string | null; changed_at: string | null; changed_by: string | null; companies_stopped: number; log: StopEntry[];
};

export const REASON_LIMITS = { min: 3, max: 500 };

// The same limits the database checks. Stopping needs a reason; starting again does not.
export function reasonProblems(reason: string, needed: boolean): { reason: string } | null {
  const length = reason.trim().length;
  if (needed && length < REASON_LIMITS.min) return { reason: `Give a reason of at least ${REASON_LIMITS.min} characters.` };
  if (length > REASON_LIMITS.max) return { reason: `${REASON_LIMITS.max} characters at most.` };
  return null;
}

export function stopHeadline(s: Pick<AiStop, 'active' | 'companies_stopped'>): string {
  if (s.active) return 'AI agents are stopped in every company.';
  if (!s.companies_stopped) return 'AI agents are allowed to run.';
  const who = s.companies_stopped === 1 ? '1 company that has stopped its own' : `${s.companies_stopped} companies that have stopped their own`;
  return `AI agents are allowed to run, except in ${who}.`;
}

export const entryLine = (e: StopEntry) =>
  `${e.action === 'stop' ? 'Stopped' : 'Started again'} by ${e.by || 'an account that no longer exists'}${e.reason ? `: ${e.reason}` : ''}`;

export const aiStopApi = {
  status: () => rpc<AiStop>('brain', 'platform_stop_status', {}, false),
  set: (stop: boolean, reason: string) => rpc('brain', 'platform_stop_set', { p_stop: stop, p_reason: reason.trim() || null }, false)
};
