import { FormEvent, ReactNode, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import DocsNav from '@/components/DocsNav';
import { select } from '@/components/DocsUi';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

export default function DocumentControls() {
  return <AppShell><ControlsApp /></AppShell>;
}

type Tab = 'out' | 'approvals' | 'expiry' | 'retention';
type Person = { id: string; name: string };
type Overview = {
  can_edit: boolean; is_manager: boolean; me: string;
  checkouts: { document_id: string; name: string; user_id: string; person: string; reason: string | null; due_back: string | null; checked_out_at: string; overdue: boolean }[];
  expiry: { document_id: string; name: string; expires_on: string; remind_days: number; note: string | null; days_left: number; state: 'expired' | 'soon' | 'ok'; why: string }[];
  approvals: { id: string; document_id: string; name: string; version: number; current_version: number; status: string; note: string | null; decision_note: string | null; created_at: string; approver_id: string; approver: string; asked_by: string; mine: boolean }[];
  rules: { id: string; name: string; match_tag: string | null; workspace_id: string | null; keep_years: number; active: boolean; due: number }[];
  people: Person[];
};
type DocRow = { id: string; name: string; version: number };
type Action = 'checkout' | 'approval' | 'expiry';

const TABS: { value: Tab; label: string }[] = [
  { value: 'out', label: 'Checked out' },
  { value: 'approvals', label: 'Approvals' },
  { value: 'expiry', label: 'Expiry dates' },
  { value: 'retention', label: 'Keep-for rules' }
];
// Uses the shared badge colours: good = green, warn = amber, bad = red
const TONE = { good: 'done', warn: 'pending', bad: 'overdue' } as const;
function Pill({ tone, children }: { tone?: keyof typeof TONE; children: ReactNode }) {
  return <span className={`badge ${tone ? TONE[tone] : 'void'}`}>{children}</span>;
}
const STATUS: Record<string, string> = { pending: 'Waiting', approved: 'Approved', rejected: 'Sent back', cancelled: 'Cancelled' };

function ControlsApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('out');
  const [action, setAction] = useState<Action | null>(null);
  const [ruleForm, setRuleForm] = useState(false);
  const [due, setDue] = useState<{ rule: Overview['rules'][number]; rows: any[] } | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc<Overview>('docs', 'controls_overview').then((x) => { setData(x); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const act = (label: string, fn: () => Promise<unknown>) => run(async () => {
    try {
      await fn();
      toast.success(label);
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const decide = async (id: string, approve: boolean) => {
    const note = approve ? '' : window.prompt('What needs changing?') || '';
    if (!approve && !note.trim()) return;
    act(approve ? 'Approved' : 'Sent back', () => rpc('docs', 'doc_approval_decide', { p_approval: id, p_approve: approve, p_note: note || null }));
  };

  const showDue = (rule: Overview['rules'][number]) => run(async () => {
    try {
      setDue({ rule, rows: await rpc<any[]>('docs', 'retention_due', { p_rule: rule.id }) });
    } catch (err: any) {
      toast.error('Could not list files', { detail: err.message });
    }
  });

  const applyRule = async (rule: Overview['rules'][number]) => {
    if (!(await confirmDialog(`Move every file past “${rule.name}” to the trash? Checked-out files and files waiting for approval are skipped. You can restore them from Documents > Trash.`))) return;
    run(async () => {
      try {
        const n = await rpc<number>('docs', 'retention_apply', { p_rule: rule.id });
        toast.success(`${n} file(s) moved to the trash`);
        setDue(null);
        await load();
      } catch (err: any) {
        toast.error('Not applied', { detail: err.message });
      }
    });
  };

  const mineWaiting = data?.approvals.filter((a) => a.mine).length || 0;
  const soon = data?.expiry.filter((e) => e.state !== 'ok').length || 0;

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>Document controls</h1>
          <p className="muted">Who is editing what, what needs sign-off, what is about to expire and how long files are kept.</p>
        </div>
        {data?.can_edit && (
          <div className="row">
            <button onClick={() => setAction('checkout')}><Icon name="lock" size={16} /> Check out a file</button>
            <button onClick={() => setAction('approval')}>Ask for approval</button>
            <button className="primary" onClick={() => setAction('expiry')}><Icon name="plus" size={16} /> Set an expiry date</button>
          </div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={load} />

      {!data ? <div aria-busy="true"><SkeletonStats count={4} /><SkeletonTable rows={5} /></div> : (
        <>
          <div className="stats">
            <Stat label="Checked out" value={data.checkouts.length} tone={data.checkouts.some((c) => c.overdue) ? 'warn' : undefined} note="Being edited by someone" />
            <Stat label="Waiting for you" value={mineWaiting} tone={mineWaiting ? 'warn' : 'good'} note={mineWaiting ? 'Approvals to decide' : 'Nothing to approve'} />
            <Stat label="Expiring or expired" value={soon} tone={soon ? 'bad' : 'good'} note="Inside the reminder window" />
            <Stat label="Past keep-for date" value={data.rules.reduce((n, r) => n + r.due, 0)} note="Across your rules" />
          </div>

          <Segmented label="Show" options={TABS} value={tab} onChange={setTab} />

          {tab === 'out' && (data.checkouts.length === 0 ? (
            <EmptyState icon="inbox" title="Nothing is checked out" line="Check out a file while you edit it so nobody else uploads a clashing version." />
          ) : (
            <table className="table">
              <thead><tr><th>File</th><th>Held by</th><th>Since</th><th>Back by</th><th>Why</th><th /></tr></thead>
              <tbody>{data.checkouts.map((c) => (
                <tr key={c.document_id}>
                  <td>{c.name}</td><td>{c.person}</td><td>{formatDate(c.checked_out_at)}</td>
                  <td>{c.due_back ? <>{formatDate(c.due_back)} {c.overdue && <Pill tone="bad">Late</Pill>}</> : '—'}</td>
                  <td className="muted">{c.reason || '—'}</td>
                  <td>{data.can_edit && (c.user_id === data.me || data.is_manager) && (
                    <button disabled={busy} onClick={() => act('Checked back in', () => rpc('docs', 'doc_checkin', { p_document: c.document_id }))}>Check in</button>
                  )}</td>
                </tr>
              ))}</tbody>
            </table>
          ))}

          {tab === 'approvals' && (data.approvals.length === 0 ? (
            <EmptyState icon="inbox" title="No approvals yet" line="Ask a teammate to approve a file before it is used or sent out." />
          ) : (
            <table className="table">
              <thead><tr><th>File</th><th>Version</th><th>Approver</th><th>Asked by</th><th>Status</th><th>Notes</th><th /></tr></thead>
              <tbody>{data.approvals.map((a) => (
                <tr key={a.id}>
                  <td>{a.name}</td>
                  <td>v{a.version}{a.status === 'pending' && a.current_version !== a.version && <span className="muted"> (now v{a.current_version})</span>}</td>
                  <td>{a.approver}</td><td>{a.asked_by}</td>
                  <td><Pill tone={a.status === 'approved' ? 'good' : a.status === 'rejected' ? 'bad' : a.status === 'pending' ? 'warn' : undefined}>{STATUS[a.status] || a.status}</Pill></td>
                  <td className="muted">{a.decision_note || a.note || '—'}</td>
                  <td className="row">
                    {a.mine && <>
                      <button className="primary" disabled={busy} onClick={() => decide(a.id, true)}>Approve</button>
                      <button disabled={busy} onClick={() => decide(a.id, false)}>Send back</button>
                    </>}
                    {a.status === 'pending' && data.can_edit && !a.mine && (
                      <button disabled={busy} onClick={() => act('Approval cancelled', () => rpc('docs', 'doc_approval_cancel', { p_approval: a.id }))}>Cancel</button>
                    )}
                  </td>
                </tr>
              ))}</tbody>
            </table>
          ))}

          {tab === 'expiry' && (data.expiry.length === 0 ? (
            <EmptyState icon="inbox" title="No expiry dates set" line="Add one for licences, certificates, insurance or anything that runs out." />
          ) : (
            <table className="table">
              <thead><tr><th>File</th><th>Expires</th><th>Status</th><th>Why?</th><th>Note</th><th /></tr></thead>
              <tbody>{data.expiry.map((e) => (
                <tr key={e.document_id}>
                  <td>{e.name}</td><td>{formatDate(e.expires_on)}</td>
                  <td><Pill tone={e.state === 'expired' ? 'bad' : e.state === 'soon' ? 'warn' : 'good'}>{e.state === 'expired' ? 'Expired' : e.state === 'soon' ? 'Renew soon' : 'In date'}</Pill></td>
                  <td className="muted">{e.why}</td><td className="muted">{e.note || '—'}</td>
                  <td>{data.can_edit && <button disabled={busy} onClick={() => act('Expiry date removed', () => rpc('docs', 'doc_expiry_clear', { p_document: e.document_id }))}>Remove</button>}</td>
                </tr>
              ))}</tbody>
            </table>
          ))}

          {tab === 'retention' && (
            <section className="stack">
              {data.can_edit && <div><button onClick={() => setRuleForm(true)}><Icon name="plus" size={16} /> New keep-for rule</button></div>}
              {data.rules.length === 0 ? (
                <EmptyState icon="inbox" title="No keep-for rules" line="For example: keep files tagged “invoice” for 7 years, then clear them out." />
              ) : (
                <table className="table">
                  <thead><tr><th>Rule</th><th>Covers</th><th>Keep for</th><th>Past it</th><th /></tr></thead>
                  <tbody>{data.rules.map((r) => (
                    <tr key={r.id}>
                      <td>{r.name} {!r.active && <Pill>Off</Pill>}</td>
                      <td>{r.match_tag ? `Tag “${r.match_tag}”` : ''}{r.match_tag && r.workspace_id ? ' in one workspace' : r.workspace_id ? 'One workspace' : ''}</td>
                      <td>{r.keep_years} year(s)</td><td>{r.due}</td>
                      <td className="row">
                        {data.can_edit && <button disabled={busy || !r.due} onClick={() => showDue(r)}>See files</button>}
                        {data.can_edit && <button disabled={busy} onClick={async () => {
                          if (await confirmDialog(`Delete the rule “${r.name}”? No files are touched.`)) act('Rule deleted', () => rpc('docs', 'retention_delete', { p_rule: r.id }));
                        }}>Delete</button>}
                      </td>
                    </tr>
                  ))}</tbody>
                </table>
              )}
            </section>
          )}
        </>
      )}

      {action && data && <ActionModal action={action} people={data.people} onClose={() => setAction(null)} onDone={() => { setAction(null); load(); }} />}
      {ruleForm && <RuleModal onClose={() => setRuleForm(false)} onDone={() => { setRuleForm(false); load(); }} />}
      {due && (
        <Modal title={`Past “${due.rule.name}”`} wide onClose={() => setDue(null)}>
          <ul className="stack">{due.rows.map((x) => (
            <li key={x.id}><strong>{x.name}</strong> {x.held && <Pill tone="warn">Held: in use or waiting for approval</Pill>}<br /><span className="muted">Why? {x.why}</span></li>
          ))}</ul>
          {data?.is_manager && <div className="row"><button className="primary" disabled={busy} onClick={() => applyRule(due.rule)}>Move these to the trash</button></div>}
        </Modal>
      )}
    </div>
  );
}

function ActionModal({ action, people, onClose, onDone }: { action: Action; people: Person[]; onClose: () => void; onDone: () => void }) {
  const [docs, setDocs] = useState<DocRow[] | null>(null);
  const [doc, setDoc] = useState('');
  const [text, setText] = useState('');
  const [date, setDate] = useState('');
  const [remind, setRemind] = useState('30');
  const [approver, setApprover] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    select<DocRow>('documents', 'id,name,version', (q) => q.is('deleted_at', null).order('name').limit(1000))
      .then(setDocs).catch((err) => { toast.error('Files did not load', { detail: err.message }); setDocs([]); });
  }, []);

  const title = action === 'checkout' ? 'Check out a file' : action === 'approval' ? 'Ask for approval' : 'Set an expiry date';
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        if (action === 'checkout') await rpc('docs', 'doc_checkout', { p_document: doc, p_reason: text || null, p_due: date || null });
        if (action === 'approval') await rpc('docs', 'doc_approval_request', { p_document: doc, p_approver: approver, p_note: text || null });
        if (action === 'expiry') await rpc('docs', 'doc_expiry_set', { p_document: doc, p_expires: date, p_remind: Number(remind), p_note: text || null });
        toast.success(action === 'checkout' ? 'Checked out to you' : action === 'approval' ? 'Approval requested' : 'Expiry date saved');
        onDone();
      } catch (err: any) {
        toast.error('Not saved', { detail: err.message });
      }
    });
  };

  return (
    <Modal title={title} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>File
          <select required value={doc} onChange={(e) => setDoc(e.target.value)} disabled={!docs}>
            <option value="">{docs ? 'Pick a file' : 'Loading…'}</option>
            {(docs || []).map((x) => <option key={x.id} value={x.id}>{x.name} (v{x.version})</option>)}
          </select>
        </label>
        {action === 'approval' && (
          <label>Who should approve it
            <select required value={approver} onChange={(e) => setApprover(e.target.value)}>
              <option value="">Pick a teammate</option>
              {people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        )}
        {action !== 'approval' && (
          <label>{action === 'checkout' ? 'Back by (optional)' : 'Expires on'}
            <input type="date" required={action === 'expiry'} value={date} onChange={(e) => setDate(e.target.value)} />
          </label>
        )}
        {action === 'expiry' && (
          <label>Remind me this many days before
            <input type="number" min={0} max={365} required value={remind} onChange={(e) => setRemind(e.target.value)} />
          </label>
        )}
        <label>{action === 'checkout' ? 'What are you changing? (optional)' : 'Note (optional)'}
          <input value={text} maxLength={300} onChange={(e) => setText(e.target.value)} />
        </label>
        <div className="row"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

function RuleModal({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [name, setName] = useState('');
  const [tag, setTag] = useState('');
  const [years, setYears] = useState('7');
  const { busy, run } = useSubmit();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('docs', 'retention_save', { p_rule: null, p_data: { name, match_tag: tag, keep_years: Number(years), active: true } });
        toast.success('Rule saved', { detail: 'Nothing is removed until an owner or admin applies it.' });
        onDone();
      } catch (err: any) {
        toast.error('Not saved', { detail: err.message });
      }
    });
  };

  return (
    <Modal title="New keep-for rule" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Rule name<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="Invoices: 7 years" /></label>
        <label>Files with this tag<input required maxLength={60} value={tag} onChange={(e) => setTag(e.target.value)} placeholder="invoice" /></label>
        <label>Keep for (years)<input type="number" min={1} max={100} required value={years} onChange={(e) => setYears(e.target.value)} /></label>
        <p className="muted">Files are counted from the day they were added. Nothing is removed until an owner or admin chooses to.</p>
        <div className="row"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save rule</button></div>
      </form>
    </Modal>
  );
}
