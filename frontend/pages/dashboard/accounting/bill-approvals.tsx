import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, StatusPill } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function BillApprovals() {
  return <AppShell><BillApprovalsApp /></AppShell>;
}

type LogRow = { action: string; user: string | null; comment: string | null; at: string };
type Exception = { kind: string; message: string };
type Approval = {
  bill_id: string; bill_number: string; vendor: string; bill_date: string; due_date: string | null; amount: number; balance: number;
  bill_status: string; status: string; match_status: string; exceptions: Exception[]; po_id: string | null; created_by: string | null;
  mine: boolean; can_approve: boolean; override_reason: string | null; override_by: string | null; decided_by: string | null;
  decided_at: string | null; comment: string | null; log: LogRow[];
};
type Rule = { id: string; min_amount: number; vendor_id: string | null; vendor: string | null; approver_user: string | null;
  approver_name: string | null; approver_role: string | null; is_active: boolean };
type Option = { id: string; name: string };
type Member = { id: string; name: string | null; role: string };
type Data = { settings: { tolerance_pct: number; tolerance_amount: number }; rules: Rule[]; approvals: Approval[];
  vendors: Option[]; members: Member[]; is_manager: boolean };
type MatchLine = { description: string; stock: boolean; ordered: number; received: number; billed: number; po_price: number | null;
  bill_price: number | null; po_amount: number; billed_amount: number; over_amount: number; matched: boolean };
type Match = { status: string; lines: MatchLine[]; exceptions: Exception[] };

const ROLE: Record<string, string> = { manager: 'Any owner or admin', owner: 'Owner', admin: 'Admin', member: 'Any member' };
const MATCH: Record<string, string> = { no_po: 'No purchase order', matched: 'Matched', exceptions: 'Exceptions' };
const ACTION: Record<string, string> = { requested: 'Sent for approval', approved: 'Approved', rejected: 'Rejected',
  override: 'Match overridden', reset: 'Sent back for approval' };

function BillApprovalsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [rule, setRule] = useState<null | { id: string | null; min: string; vendor: string; who: string }>(null);
  const [tol, setTol] = useState<null | { pct: string; amount: string }>(null);
  const [match, setMatch] = useState<null | { a: Approval; m: Match }>(null);
  const [filter, setFilter] = useState<'pending' | 'all'>('pending');
  const [q, setQ] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'ap_approvals_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try {
      await fn();
      if (done) toast.success(done);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const decide = (a: Approval, approve: boolean) => {
    const comment = window.prompt(approve ? `Approve ${a.bill_number}? Add a comment (optional)` : `Why are you rejecting ${a.bill_number}?`, '');
    if (comment === null) return;
    return act(() => rpc('accounting', 'ap_decide_bill', { p_bill: a.bill_id, p_approve: approve, p_comment: comment }),
      approve ? `${a.bill_number} approved` : `${a.bill_number} rejected`);
  };

  const override = (a: Approval) => {
    const reason = window.prompt(`Why is it fine to approve ${a.bill_number} even though it does not match?`, '');
    if (!reason) return;
    return act(() => rpc('accounting', 'ap_override_match', { p_bill: a.bill_id, p_reason: reason }), 'Match overridden. The bill can now be approved.');
  };

  const showMatch = (a: Approval) => run(async () => {
    try {
      setMatch({ a, m: await rpc<Match>('accounting', 'ap_bill_match', { p_bill: a.bill_id }) });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const saveRule = (event: FormEvent) => {
    event.preventDefault();
    if (!rule) return;
    const isRole = rule.who.startsWith('role:');
    return act(async () => {
      await rpc('accounting', 'ap_save_rule', {
        p_rule: rule.id, p_min_amount: Number(rule.min), p_vendor: rule.vendor || null,
        p_approver_user: isRole ? null : rule.who.slice(5), p_approver_role: isRole ? rule.who.slice(5) : null, p_active: true
      });
      setRule(null);
    }, 'Approval rule saved');
  };

  const saveTol = (event: FormEvent) => {
    event.preventDefault();
    if (!tol) return;
    return act(async () => {
      await rpc('accounting', 'ap_save_settings', { p_tolerance_pct: Number(tol.pct), p_tolerance_amount: Number(tol.amount) });
      setTol(null);
    }, 'Match tolerance saved');
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Bill approvals didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={6} />}</div>;
  }

  const needle = q.trim().toLowerCase();
  const waitingAll = data.approvals.filter((a) => a.status !== 'approved');
  const shown = data.approvals.filter((a) => (filter === 'all' || a.status !== 'approved')
    && (!needle || [a.bill_number, a.vendor].some((v) => String(v || '').toLowerCase().includes(needle))));
  const mineToDecide = data.approvals.filter((a) => a.status === 'pending' && a.can_approve).length;
  const blocked = data.approvals.filter((a) => a.status !== 'approved' && a.match_status === 'exceptions' && !a.override_reason).length;
  const rejected = data.approvals.filter((a) => a.status === 'rejected').length;
  const whoLabel = (r: Rule) => r.approver_user ? (r.approver_name || 'A member') : ROLE[r.approver_role || ''] || r.approver_role;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Bill approvals" line="Bills over your approval limits, or that don't match their purchase order and goods received, must be approved before they can be paid. The person who entered a bill cannot approve it.">
        {data.is_manager && (
          <>
            <button onClick={() => act(async () => {
              const n = await rpc<number>('accounting', 'ap_refresh_approvals');
              toast.success(`${n} posted bills checked against the rules`);
            }, '')} disabled={busy}>Check existing bills</button>
            <button className="primary" onClick={() => setRule({ id: null, min: '', vendor: '', who: 'role:manager' })}>Add rule</button>
          </>
        )}
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {(mineToDecide > 0 || blocked > 0 || rejected > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {mineToDecide > 0 && <li><b>{mineToDecide}</b> {mineToDecide === 1 ? 'bill is' : 'bills are'} waiting for your approval. <button type="button" className="link" onClick={() => setFilter('pending')}>Show them</button></li>}
            {blocked > 0 && <li><b>{blocked}</b> {blocked === 1 ? 'bill doesn’t' : 'bills don’t'} match the purchase order and can’t be approved until the match is fixed or overridden.</li>}
            {rejected > 0 && <li><b>{rejected}</b> {rejected === 1 ? 'bill was' : 'bills were'} rejected and can’t be paid.</li>}
          </ul>
        </div>
      )}

      <div className="card table-wrap" aria-live="polite">
        <h2>Approval rules</h2>
        {data.rules.length === 0 ? (
          <p className="muted">No rules yet. Bills are only held for approval when their three-way match has exceptions.</p>
        ) : (
          <table>
            <thead><tr><th className="num">From amount</th><th>Vendor</th><th>Approver</th><th /></tr></thead>
            <tbody>{data.rules.map((r) => (
              <tr key={r.id}>
                <td className="num">{money(r.min_amount)}</td>
                <td>{r.vendor || 'All vendors'}</td>
                <td>{whoLabel(r)}</td>
                <td className="num">{data.is_manager && (
                  <>
                    <button className="ghost small" onClick={() => setRule({ id: r.id, min: String(r.min_amount), vendor: r.vendor_id || '',
                      who: r.approver_user ? `user:${r.approver_user}` : `role:${r.approver_role}` })}>Edit</button>
                    <button className="ghost small" disabled={busy} onClick={async () => (await confirmDialog('Delete this rule?')) &&
                      act(() => rpc('accounting', 'ap_delete_rule', { p_rule: r.id }), 'Rule deleted')}>Delete</button>
                  </>
                )}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
        <p className="muted">
          Three-way match tolerance: {Number(data.settings.tolerance_pct)}% or {money(data.settings.tolerance_amount)}, whichever is larger.{' '}
          {data.is_manager && <button className="ghost small" onClick={() => setTol({ pct: String(data.settings.tolerance_pct), amount: String(data.settings.tolerance_amount) })}>Change</button>}
        </p>
      </div>

      {rule && (
        <form className="card" onSubmit={saveRule}>
          <h2>{rule.id ? 'Edit rule' : 'Add an approval rule'}</h2>
          <div className="form-grid">
            <label>Bills from this amount<input required type="number" min="0" step="0.01" value={rule.min} onChange={(e) => setRule({ ...rule, min: e.target.value })} /></label>
            <label>Vendor
              <select value={rule.vendor} onChange={(e) => setRule({ ...rule, vendor: e.target.value })}>
                <option value="">All vendors</option>
                {data.vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
              </select>
            </label>
            <label>Must be approved by
              <select value={rule.who} onChange={(e) => setRule({ ...rule, who: e.target.value })}>
                {Object.entries(ROLE).map(([k, v]) => <option key={k} value={`role:${k}`}>{v}</option>)}
                {data.members.map((m) => <option key={m.id} value={`user:${m.id}`}>{m.name || m.id} ({m.role})</option>)}
              </select>
            </label>
          </div>
          <p className="muted">A rule for a specific vendor wins over an all-vendor rule. Otherwise the rule with the highest amount applies.</p>
          <div className="form-actions">
            <button type="button" onClick={() => setRule(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {tol && (
        <form className="card" onSubmit={saveTol}>
          <h2>Three-way match tolerance</h2>
          <div className="form-grid">
            <label>Percent<input required type="number" min="0" max="100" step="0.01" value={tol.pct} onChange={(e) => setTol({ ...tol, pct: e.target.value })} /></label>
            <label>Amount<input required type="number" min="0" step="0.01" value={tol.amount} onChange={(e) => setTol({ ...tol, amount: e.target.value })} /></label>
          </div>
          <p className="muted">A bill line is an exception when it is over the order price by more than this, or billed for more than was ordered or received (percent only).</p>
          <div className="form-actions">
            <button type="button" onClick={() => setTol(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {match && (
        <div className="card table-wrap">
          <h2>Three-way match: {match.a.bill_number} <StatusPill status={match.m.status === 'exceptions' ? 'overdue' : 'paid'} label={MATCH[match.m.status]} /></h2>
          {match.m.status === 'no_po' ? <p className="muted">This bill is not linked to a purchase order.</p> : (
            <table>
              <thead><tr><th>Line</th><th className="num">Ordered</th><th className="num">Received</th><th className="num">Billed</th>
                <th className="num">Order value</th><th className="num">Billed value</th><th className="num">Over</th><th>Result</th></tr></thead>
              <tbody>{match.m.lines.map((l, i) => (
                <tr key={i}>
                  <td>{l.description}</td>
                  <td className="num">{l.stock ? Number(l.ordered) : '—'}</td>
                  <td className="num">{l.stock ? Number(l.received) : '—'}</td>
                  <td className="num">{l.stock ? Number(l.billed) : '—'}</td>
                  <td className="num">{money(l.po_amount)}</td>
                  <td className="num">{money(l.billed_amount)}</td>
                  <td className="num">{money(l.over_amount)}</td>
                  <td>{l.matched ? 'Matched' : <strong>Exception</strong>}</td>
                </tr>
              ))}</tbody>
            </table>
          )}
          {match.m.exceptions.map((e, i) => <FieldError key={i} block>{e.message}</FieldError>)}
          <div className="form-actions"><button onClick={() => setMatch(null)}>Close</button></div>
        </div>
      )}

      <div className="card table-wrap">
        <h2>Bills</h2>
        <div className={k.listBar}>
          <label className={k.search}><span className="sr-only">Search bills</span>
            <input type="search" placeholder="Search bill number or vendor" value={q} onChange={(e) => setQ(e.target.value)} /></label>
          <Segmented label="Show bills" size="sm" value={filter} onChange={setFilter} options={[
            { value: 'pending', label: `Waiting ${waitingAll.length}` }, { value: 'all', label: `All ${data.approvals.length}` }]} />
        </div>
        {shown.length === 0 ? (
          needle ? <EmptyState compact icon="search" title="No bills match" line="Try another search." action={{ label: 'Clear filters', onClick: () => { setQ(''); setFilter('all'); } }} /> :
          <EmptyState compact icon="money" title="Nothing waiting for approval" line="Posted bills that need approval show here." />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Bill</th><th>Vendor</th><th className="num">Amount</th><th className={k.lo}>Due</th><th>Match</th><th>Approval</th><th className={k.lo}>History</th><th /></tr></thead>
            <tbody>{shown.map((a) => (
              <tr key={a.bill_id}>
                <td><strong>{a.bill_number}</strong><div className="muted">{formatDate(a.bill_date)}{a.created_by && ` · entered by ${a.created_by}`}</div></td>
                <td>{a.vendor}</td>
                <td className="num">{money(a.amount)}</td>
                <td className={k.lo}>{a.due_date ? formatDate(a.due_date) : '—'}</td>
                <td>
                  <button className="ghost small" disabled={busy} onClick={() => showMatch(a)}>{MATCH[a.match_status]}</button>
                  {a.match_status === 'exceptions' && a.exceptions.slice(0, 2).map((e, i) => <div key={i} className="muted">{e.message}</div>)}
                  {a.override_reason && <div className="muted">Overridden by {a.override_by}: {a.override_reason}</div>}
                </td>
                <td><StatusPill status={a.status === 'approved' ? 'paid' : a.status === 'rejected' ? 'void' : 'draft'} label={a.status === 'pending' ? 'Waiting' : a.status === 'approved' ? 'Approved' : 'Rejected'} />
                  {a.decided_by && <div className="muted">{a.decided_by}{a.comment && `: ${a.comment}`}</div>}</td>
                <td className={`muted ${k.lo}`}>{a.log.map((l, i) => <div key={i}>{formatDate(l.at)} {ACTION[l.action] || l.action}{l.user && ` by ${l.user}`}{l.comment && ` (${l.comment})`}</div>)}</td>
                <td className="num">
                  {a.status !== 'approved' && a.can_approve && (
                    <>
                      <button className="ghost small" disabled={busy || (a.match_status === 'exceptions' && !a.override_reason)} onClick={() => decide(a, true)}>Approve</button>
                      {a.status === 'pending' && <button className="ghost small" disabled={busy} onClick={() => decide(a, false)}>Reject</button>}
                    </>
                  )}
                  {a.status !== 'approved' && a.mine && <span className="muted">You entered this bill</span>}
                  {a.status !== 'approved' && data.is_manager && a.match_status === 'exceptions' && !a.override_reason && (
                    <button className="ghost small" disabled={busy} onClick={() => override(a)}>Override match</button>
                  )}
                </td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>
    </div>
  );
}
