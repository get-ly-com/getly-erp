import { rpc } from './db';
import type { Env } from './platformAdmin';

// Everything waiting for a decision, in one list. Each decision goes to its source's own function, so that function's
// rules stay in force. Platform admins only (admin + two-step sign-in, checked by the database).
const call = <T = unknown>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type ApprovalKind = 'eng_change' | 'contract_quote' | 'support_ready' | 'support_pending' | 'agent_ideas' | 'agent_levels' | 'agent_approval' | 'lifecycle_draft';

export type Approval = {
  kind: ApprovalKind; id: string; title: string; waiting_on: 'admin' | 'company';
  asked_by: string; asked_at: string; expires_at: string | null; env: Env | null;
  evidence: { area?: string; screen?: string; id?: string; tenant?: string; account?: string | null; ref?: string; run?: string | null; contract?: string | null };
  detail: Record<string, unknown>;
};

export type ApprovalsResult = { items: Approval[]; waiting_on_you: number; waiting_on_company: number; total: number; sources_unavailable?: string[]; as_of: string };

// The page a row opens, or null when this app has no page for it
export function approvalPage(a: Pick<Approval, 'evidence'>): string | null {
  switch (a.evidence.screen) {
    case 'contracts': return '/dashboard/platform/money?tab=contracts';
    case 'companies': return '/dashboard/platform?tab=companies';
    default: return null;
  }
}

// What a row's buttons do. Every one is the source's existing function; the inbox never decides by itself.
export type ApprovalAction = 'approve' | 'reject' | 'begin' | 'cancel' | 'open';

export function actionsFor(a: Pick<Approval, 'kind' | 'detail'>): ApprovalAction[] {
  switch (a.kind) {
    case 'eng_change': return a.detail.ready ? ['approve', 'reject'] : ['reject'];
    case 'contract_quote': return ['open'];
    case 'support_ready': return ['begin', 'cancel'];
    case 'support_pending': return ['cancel'];
    case 'agent_approval':
    case 'lifecycle_draft': return ['approve', 'reject'];
    // decided only by the company's own owners and admins (brain.decide / brain.decide_agent_level)
    case 'agent_ideas':
    case 'agent_levels': return [];
    default: return [];
  }
}

export const KIND_LABEL: Record<ApprovalKind, string> = {
  eng_change: 'Software change', contract_quote: 'Quote', support_ready: 'Support access', support_pending: 'Support access',
  agent_ideas: 'AI ideas', agent_levels: 'AI agent level', agent_approval: 'AI agent request', lifecycle_draft: 'Customer draft'
};

// The plain sentence under each row: what happens if you press the main button
export function whatHappens(a: Pick<Approval, 'kind' | 'detail'>): string {
  const d = a.detail;
  switch (a.kind) {
    case 'eng_change': return d.ready ? 'Approving lets this change be released to customers.' : `Not ready to approve yet. Still needed: ${(Array.isArray(d.missing) ? d.missing : []).join('; ') || 'evidence'}.`;
    case 'contract_quote': return 'Opens the contract: mark it signed (trial or active) or lost when the customer answers.';
    case 'support_ready': return `The company approved ${d.minutes ? `a ${d.minutes}-minute` : 'a'} read-only view. Look inside opens it now.`;
    case 'support_pending': return 'Waiting for the company’s owner or an admin to approve on their Access page. You can cancel the request.';
    case 'agent_ideas': return 'Only the company’s own owners and admins can decide these ideas. Shown as a count, never the text.';
    case 'agent_levels': return 'Only the company’s own owners and admins can raise an AI agent’s level.';
    case 'agent_approval': return typeof d.summary === 'string' && d.summary ? d.summary : 'Approving lets the AI agent do this. Its safety stops still apply.';
    case 'lifecycle_draft': return 'Approving records the decision only. Nothing is sent or changed.';
    default: return '';
  }
}

// "in 3 hours", "2 days ago": expiry and age in words
export function relTime(iso: string | null, now = Date.now()): string {
  if (!iso) return '';
  const ms = new Date(iso).getTime() - now;
  if (Number.isNaN(ms)) return '';
  const abs = Math.abs(ms);
  const unit = abs < 3_600_000 ? ['minute', 60_000] as const : abs < 86_400_000 ? ['hour', 3_600_000] as const : ['day', 86_400_000] as const;
  const n = Math.max(1, Math.round(abs / unit[1]));
  const words = `${n} ${unit[0]}${n === 1 ? '' : 's'}`;
  return ms >= 0 ? `in ${words}` : `${words} ago`;
}

export const approvalsApi = {
  list: (env: Env | null, limit = 100) => call<ApprovalsResult>('platform_approvals', { p_limit: limit, p_env: env }),
  // Each source's own decision function (their rules stay in force)
  engApprove: (change: string, note?: string) => call('eng_change_approve', { p_change: change, p_note: note || null }),
  engCancel: (change: string) => call('eng_change_save', { p_id: change, p_data: { status: 'cancelled' } }),
  supportBegin: (request: string) => call('platform_support_begin', { p_request: request }),
  supportCancel: (request: string) => call('platform_support_cancel', { p_request: request }),
  agentDecide: (id: string, approve: boolean, note?: string) => call('omni_approval_decide', { p_id: id, p_approve: approve, p_note: note || null }),
  draftDecide: (id: string, approve: boolean, note?: string) => call('platform_lc_draft_decide', { p_id: id, p_decision: approve ? 'approved' : 'rejected', p_note: note || null })
};
