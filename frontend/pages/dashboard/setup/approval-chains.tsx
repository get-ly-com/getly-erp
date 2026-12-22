import Link from 'next/link';
import { FormEvent, Fragment, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { dateTime } from '@/components/IntegrationsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Approval chains (migration 8390): steps in order, each with a time limit; overdue steps escalate.

type Step = { role: string; sla_hours: number };
type Chain = { id: string; name: string; applies_to: string; min_amount: number; steps: Step[]; escalate_role: string; is_active: boolean; waiting: number };
type Req = {
  id: string; title: string; reference: string | null; amount: number; status: string; chain: string; step: number; steps: number;
  step_role: string; escalate_role: string; due_at: string; escalated_at: string | null; created_at: string; closed_at: string | null;
  mine: boolean; requested_by: string; can_decide: boolean;
};
type LogRow = { request_id: string; step: number; action: string; note: string | null; at: string; by: string };
type Overview = { role: string; chains: Chain[]; requests: Req[]; log: LogRow[] };
type Draft = { id: string | null; name: string; applies_to: string; min_amount: number; steps: Step[]; escalate_role: string; is_active: boolean };

const ROLES = ['owner', 'admin', 'accountant', 'member'];
const NEW: Draft = { id: null, name: '', applies_to: '', min_amount: 0, steps: [{ role: 'admin', sla_hours: 24 }], escalate_role: 'owner', is_active: true };
const ACTION: Record<string, string> = { started: 'asked', approved: 'approved', rejected: 'turned down', escalated: 'escalated', cancelled: 'cancelled' };

function timeLeft(due: string) {
  const hours = Math.round((new Date(due).getTime() - Date.now()) / 36e5);
  if (hours >= 0) return hours < 1 ? 'due within the hour' : `due in ${hours < 48 ? `${hours} h` : `${Math.round(hours / 24)} days`}`;
  const late = -hours;
  return `overdue by ${late < 48 ? `${late} h` : `${Math.round(late / 24)} days`}`;
}

export default function ApprovalChainsPage() {
  return <AppShell><ApprovalChains /></AppShell>;
}

function ApprovalChains() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [ask, setAsk] = useState<{ chain: string; title: string; reference: string; amount: string } | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [showClosed, setShowClosed] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('core', 'ac8390_overview')); setError(''); } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const saveChain = (event: FormEvent) => {
    event.preventDefault();
    if (!draft) return;
    return run(async () => {
      try {
        const { id, ...rest } = draft;
        await rpc('core', 'ac8390_chain_save', { p_id: id, p_data: rest });
        toast.success('Approval chain saved'); setDraft(null); await load();
      } catch (e: any) { setError(e.message); }
    });
  };
  const removeChain = (c: Chain) => run(async () => {
    if (!(await confirmDialog(`Delete the approval chain “${c.name}”?`, { detail: 'Finished requests that used it are deleted with it.' }))) return;
    try { await rpc('core', 'ac8390_chain_delete', { p_id: c.id }); toast.success('Chain deleted'); await load(); } catch (e: any) { setError(e.message); }
  });
  const startRequest = (event: FormEvent) => {
    event.preventDefault();
    if (!ask) return;
    return run(async () => {
      try {
        await rpc('core', 'ac8390_start', { p_chain: ask.chain, p_title: ask.title, p_reference: ask.reference || null, p_amount: Number(ask.amount) || 0 });
        toast.success('Request sent for approval'); setAsk(null); await load();
      } catch (e: any) { setError(e.message); }
    });
  };
  const decide = (r: Req, approve: boolean) => run(async () => {
    let note = '';
    if (!approve) {
      const typed = window.prompt('Why are you turning this down? (optional)');
      if (typed === null) return;
      note = typed;
    }
    try {
      const result = await rpc<string>('core', 'ac8390_decide', { p_request: r.id, p_approve: approve, p_note: note || null });
      toast.success(result === 'next step' ? 'Approved; passed to the next step' : result === 'approved' ? 'Fully approved' : 'Turned down');
      await load();
    } catch (e: any) { setError(e.message); }
  });
  const cancel = (r: Req) => run(async () => {
    if (!(await confirmDialog(`Cancel the request “${r.title}”?`))) return;
    try { await rpc('core', 'ac8390_cancel', { p_request: r.id }); toast.success('Request cancelled'); await load(); } catch (e: any) { setError(e.message); }
  });

  if (!data) return <div className="stack">{error ? <ErrorNotice message={error} onRetry={load} /> : <div role="status" aria-label="Loading approval chains"><SkeletonTable rows={4} columns={4} /></div>}</div>;

  const manager = data.role === 'owner' || data.role === 'admin';
  const active = data.chains.filter((c) => c.is_active);
  const waiting = data.requests.filter((r) => r.status === 'waiting');
  const closed = data.requests.filter((r) => r.status !== 'waiting');
  const mineToDecide = waiting.filter((r) => r.can_decide).length;
  const setStep = (i: number, s: Partial<Step>) => draft && setDraft({ ...draft, steps: draft.steps.map((x, n) => (n === i ? { ...x, ...s } : x)) });

  const requestRow = (r: Req) => (
    <Fragment key={r.id}>
      <tr>
        <td>{r.title}{r.reference && <div className="muted small">{r.reference}</div>}<div className="muted small">by {r.requested_by} · {r.chain}</div></td>
        <td className="num">{Number(r.amount).toLocaleString()}</td>
        <td className="small">
          {r.status === 'waiting' ? <>
            Step {r.step} of {r.steps}: waits on {r.step_role}
            <div className={new Date(r.due_at) < new Date() ? 'error small' : 'muted small'}>{timeLeft(r.due_at)}</div>
            {r.escalated_at && <div className="small"><span className="badge void">Escalated</span> {r.escalate_role} can decide too</div>}
          </> : <span className={`badge ${r.status === 'approved' ? 'paid' : 'void'}`}>{r.status === 'rejected' ? 'Turned down' : r.status[0].toUpperCase() + r.status.slice(1)}</span>}
        </td>
        <td className="num" style={{ whiteSpace: 'nowrap' }}>
          {r.can_decide && <><button type="button" className="primary small" disabled={busy} onClick={() => decide(r, true)}>Approve</button>
            <button type="button" className="ghost small" disabled={busy} onClick={() => decide(r, false)}>Turn down</button></>}
          {r.status === 'waiting' && (r.mine || manager) && <button type="button" className="ghost small" disabled={busy} onClick={() => cancel(r)}>Cancel</button>}
          <button type="button" className="ghost small" onClick={() => setOpen(open === r.id ? null : r.id)}>{open === r.id ? 'Hide history' : 'History'}</button>
        </td>
      </tr>
      {open === r.id && (
        <tr><td colSpan={4}>
          <ul className="small" style={{ margin: 0 }}>{data.log.filter((l) => l.request_id === r.id).map((l, i) => (
            <li key={i}>{dateTime(l.at)} · step {l.step} · {l.action === 'escalated' ? 'Escalated' : `${l.by} ${ACTION[l.action] || l.action}`}{l.note ? `: ${l.note}` : ''}</li>
          ))}</ul>
        </td></tr>
      )}
    </Fragment>
  );

  return (
    <div className="stack">
      <div className="page-head">
        <div><h1>Approval chains</h1><p className="muted">Send something for sign-off through set steps. Each step has a time limit; if it runs out, the request is escalated.</p></div>
        <div className="row-actions">
          {!ask && active.length > 0 && data.role !== 'viewer' && <button type="button" className="primary" onClick={() => setAsk({ chain: active[0].id, title: '', reference: '', amount: '' })}>Ask for approval</button>}
          {manager && !draft && <button type="button" className="ghost" onClick={() => setDraft(NEW)}>New chain</button>}
          <Link href="/dashboard/setup" className="button ghost">Back to setup</Link>
        </div>
      </div>
      <ErrorNotice message={error} />
      {mineToDecide > 0 && <div className="card"><strong>{mineToDecide} waiting on you.</strong> <span className="muted">Approve or turn them down below.</span></div>}

      {ask && (
        <form className="card stack" onSubmit={startRequest}>
          <label>Chain<select value={ask.chain} onChange={(e) => setAsk({ ...ask, chain: e.target.value })}>
            {active.map((c) => <option key={c.id} value={c.id}>{c.name} ({c.applies_to}{c.min_amount > 0 ? `, ${c.min_amount.toLocaleString()} or more` : ''})</option>)}
          </select></label>
          <label>What needs approving<input required maxLength={200} value={ask.title} placeholder="Refund for order 1042" onChange={(e) => setAsk({ ...ask, title: e.target.value })} /></label>
          <label>Reference (optional)<input maxLength={120} value={ask.reference} onChange={(e) => setAsk({ ...ask, reference: e.target.value })} /></label>
          <label>Amount (optional)<input type="number" min={0} step="0.01" value={ask.amount} onChange={(e) => setAsk({ ...ask, amount: e.target.value })} /></label>
          <div className="row-actions">
            <button type="submit" className="primary" disabled={busy}>{busy ? 'Sending…' : 'Send for approval'}</button>
            <button type="button" className="ghost" onClick={() => setAsk(null)}>Cancel</button>
          </div>
        </form>
      )}

      {draft && (
        <form className="card stack" onSubmit={saveChain}>
          <label>Name<input required maxLength={120} value={draft.name} placeholder="Refunds over 500" onChange={(e) => setDraft({ ...draft, name: e.target.value })} /></label>
          <label>Used for<input maxLength={80} value={draft.applies_to} placeholder="Refunds, discounts, new suppliers…" onChange={(e) => setDraft({ ...draft, applies_to: e.target.value })} /></label>
          <label>Only for amounts of at least<input type="number" min={0} step="0.01" value={draft.min_amount} onChange={(e) => setDraft({ ...draft, min_amount: Number(e.target.value) || 0 })} /></label>
          <div className="stack">
            <strong>Steps, in order</strong>
            {draft.steps.map((s, i) => (
              <div key={i} style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                <span className="small">Step {i + 1}: a</span>
                <select aria-label={`Step ${i + 1} role`} value={s.role} onChange={(e) => setStep(i, { role: e.target.value })}>{ROLES.map((r) => <option key={r} value={r}>{r}</option>)}</select>
                <span className="small">approves within</span>
                <input aria-label={`Step ${i + 1} hours`} type="number" min={1} max={720} value={s.sla_hours} style={{ maxWidth: 90 }} onChange={(e) => setStep(i, { sla_hours: Number(e.target.value) || 1 })} />
                <span className="small">hours</span>
                {draft.steps.length > 1 && <button type="button" className="ghost small" onClick={() => setDraft({ ...draft, steps: draft.steps.filter((_, n) => n !== i) })}>Remove</button>}
              </div>
            ))}
            {draft.steps.length < 6 && <div><button type="button" className="ghost small" onClick={() => setDraft({ ...draft, steps: [...draft.steps, { role: 'owner', sla_hours: 24 }] })}>Add a step</button></div>}
          </div>
          <label>If a step runs out of time, also let this role decide
            <select value={draft.escalate_role} onChange={(e) => setDraft({ ...draft, escalate_role: e.target.value })}>{ROLES.map((r) => <option key={r} value={r}>{r}</option>)}</select>
          </label>
          <label className="check"><input type="checkbox" checked={draft.is_active} onChange={(e) => setDraft({ ...draft, is_active: e.target.checked })} /> On (people can send requests through it)</label>
          <p className="muted small" style={{ margin: 0 }}>Owners can always decide. Nobody can approve their own request.</p>
          <div className="row-actions">
            <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save chain'}</button>
            <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        <h2>Waiting</h2>
        {waiting.length === 0 ? <EmptyState compact title="Nothing waiting" line="Requests sent for approval show here until they are decided." /> : (
          <table>
            <thead><tr><th>Request</th><th className="num">Amount</th><th>Where it is</th><th /></tr></thead>
            <tbody>{waiting.map(requestRow)}</tbody>
          </table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Chains</h2>
        {data.chains.length === 0 ? <EmptyState compact title="No approval chains yet" line="For example: refunds over 500 need an admin within 24 hours, then the owner within 48."
          action={manager ? { label: 'New chain', onClick: () => setDraft(NEW) } : undefined} /> : (
          <table>
            <thead><tr><th>Chain</th><th>Steps</th><th>If late</th><th className="num">Waiting</th><th /></tr></thead>
            <tbody>{data.chains.map((c) => (
              <tr key={c.id}>
                <td>{c.name}{!c.is_active && <span className="badge void" style={{ marginLeft: 6 }}>Off</span>}<div className="muted small">{c.applies_to}{c.min_amount > 0 ? ` · ${Number(c.min_amount).toLocaleString()} or more` : ''}</div></td>
                <td className="small">{c.steps.map((s) => `${s.role} (${s.sla_hours} h)`).join(' → ')}</td>
                <td className="small">{c.escalate_role} steps in</td>
                <td className="num">{c.waiting}</td>
                <td className="num" style={{ whiteSpace: 'nowrap' }}>{manager && <>
                  <button type="button" className="ghost small" onClick={() => setDraft({ id: c.id, name: c.name, applies_to: c.applies_to, min_amount: Number(c.min_amount), steps: c.steps, escalate_role: c.escalate_role, is_active: c.is_active })}>Edit</button>
                  <button type="button" className="ghost small" disabled={busy} onClick={() => removeChain(c)}>Delete</button>
                </>}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>

      {closed.length > 0 && (
        <div className="card table-wrap">
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
            <h2>Decided in the last 90 days ({closed.length})</h2>
            <button type="button" className="ghost small" onClick={() => setShowClosed(!showClosed)}>{showClosed ? 'Hide' : 'Show'}</button>
          </div>
          {showClosed && <table><thead><tr><th>Request</th><th className="num">Amount</th><th>Result</th><th /></tr></thead><tbody>{closed.map(requestRow)}</tbody></table>}
        </div>
      )}
    </div>
  );
}
