import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import b from '@/styles/brain.module.css';

// "Done on its own": runs where an agent that only adds to-dos or makes drafts approved its own
// proposal (companies in planning.auto_act_tenants). Undo (planning.undo_auto_proposal) removes the
// open to-dos and the drafts that run made; done to-dos and drafts already used are kept.

// Same list as planning.auto_act_agents() (migrations 4640, 4670): only these can be undone here.
export const AUTO_ACT_AGENTS: readonly string[] = [
  'accessrisk', 'payband', 'docchase', 'einvfail', 'fieldgaps', 'grcdue', 'devices', 'training',
  'mfglate', 'mktdeliver', 'projburn', 'bookings', 'shopship', 'socialreply', 'subsrisk', 'contractors',
  'budget_overrun', 'dq_fix_list', 'einv_mandate_check', 'filing_calendar_watch', 'close',
  'cert_expiry', 'policy_review_draft',
  'budget_draft_next_year', 'campaign_draft', 'cycle_count', 'onboarding_tasks', 'quote_to_proforma', 'rfq_draft'
];

export type AutoDone = { id: string; agent: string; title: string; executed_at: string | null; created_at: string; result: any };

export const isAutoDone = (x: { auto: boolean; status: string; agent: string }) =>
  x.auto && x.status === 'done' && AUTO_ACT_AGENTS.includes(x.agent);

const when = (v: string) => new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });
const todos = (n: number) => `${n} ${n === 1 ? 'to-do' : 'to-dos'}`;

// Same wording as the message planning.undo_auto_proposal returns, built from what it saves on the proposal.
function undoneText(result: any, agent: string) {
  const tasks = Number(result?.tasks_removed) || 0;
  const tasksKept = Number(result?.tasks_kept_done) || 0;
  const drafts = Number(result?.drafts_removed) || 0;
  const kept: { what?: string; why?: string }[] = Array.isArray(result?.drafts_kept) ? result.drafts_kept : [];
  if (drafts > 0 || kept.length > 0) {
    const unit = agent === 'onboarding_tasks' ? 'onboarding step' : 'draft';
    return `${drafts} ${unit}${drafts === 1 ? '' : 's'} removed`
      + (kept.length ? `; kept: ${kept.map((k) => `${k.what || 'one item'} (${k.why || 'already in use'})`).join(', ')}` : '')
      + (tasks > 0 ? `; ${todos(tasks)} removed` : '');
  }
  return `${todos(tasks)} removed${tasksKept > 0 ? `; ${tasksKept} already done were kept` : ''}`;
}

export default function AutoDoneAgents({ items, agentName, manager, onChanged }: {
  items: AutoDone[]; agentName: (key: string) => string; manager: boolean; onChanged: () => void;
}) {
  const busy = useSubmit();

  const undo = (x: AutoDone) => busy.run(async () => {
    const ok = await confirmDialog(`Undo what ${agentName(x.agent)} did on its own? The to-dos and drafts it made that are still open will be removed. This can’t be undone.`,
      { confirmLabel: 'Undo' });
    if (!ok) return;
    try {
      const r: any = await rpc('planning', 'undo_auto_proposal', { p_proposal: x.id });
      toast.success('Undone', { detail: r?.message });
      onChanged();
    } catch (err: any) { toast.error('Not undone', { detail: err.message }); }
  });

  const open = items.filter((x) => !x.result?.undone_at).length;
  return (
    <Card title="Done on its own" aside={open ? `${open} you can undo` : 'Last 90 days'}>
      <p className="muted small">These agents only add to-dos or make drafts, so they act without waiting for you. Undo removes what a run made that is still open; drafts already scheduled, tested or sent are kept.</p>
      {items.length === 0 && <EmptyState compact icon="inbox" title="Nothing yet" line="When an agent acts on its own, what it did shows here." />}
      {items.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Agent</th><th>What it did</th><th className={b.hideSm}>When</th><th><span className="sr-only">Undo</span></th></tr></thead>
            <tbody>
              {items.map((x) => (
                <tr key={x.id}>
                  <td>{agentName(x.agent)}</td>
                  <td className="wrap">{x.result?.message || x.title}</td>
                  <td className={`muted small ${b.hideSm}`}>{when(x.executed_at || x.created_at)}</td>
                  <td>
                    {x.result?.undone_at ? <span className="muted small">Undone, {undoneText(x.result, x.agent)}</span>
                      : manager ? <button type="button" className="small ghost" disabled={busy.busy} onClick={() => undo(x)} aria-label={`Undo what ${agentName(x.agent)} did`}>Undo</button>
                        : null}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {!manager && items.length > 0 && <div className="muted small">Only owners and admins can undo.</div>}
    </Card>
  );
}
