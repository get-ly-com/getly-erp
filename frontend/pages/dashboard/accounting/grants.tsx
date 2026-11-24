import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Grants with a budget per cost line. Spend is read from costs tagged to the grant's fund.
export default function Grants() {
  return <AppShell><GrantsApp /></AppShell>;
}

type Line = { account_id: string; label: string; budget: string };
type Data = { can_edit: boolean; funds: { id: string; name: string; kind: string }[]; accounts: { id: string; code: string; name: string }[]; grants: any[] };

function GrantsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [lines, setLines] = useState<Line[]>([]);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('accounting', 'grants_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const open = (g?: any) => {
    setEditing(g ? { ...g } : { fund_id: data?.funds[0]?.id || '', status: 'active' });
    setLines(g ? g.lines.map((l: any) => ({ account_id: l.account_id, label: l.label || '', budget: String(Number(l.budget)) })) : [{ account_id: '', label: '', budget: '' }]);
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const clean = lines.filter((l) => l.account_id).map((l) => ({ account_id: l.account_id, label: l.label, budget: Number(l.budget || 0) }));
        await rpc('accounting', 'grant_save', { p_data: { ...editing, lines: clean } });
        toast.success(editing.id ? 'Grant saved' : 'Grant added', { detail: editing.name });
        setEditing(null);
        await load();
      } catch (err: any) { toast.error('Could not save the grant', { detail: err.message }); }
    });
  };

  const setLine = (i: number, patch: Partial<Line>) => setLines(lines.map((l, j) => (j === i ? { ...l, ...patch } : l)));
  const live = (data?.grants || []).filter((g) => g.status !== 'closed');
  const over = live.filter((g) => Number(g.spent) > Number(g.budget) && Number(g.budget) > 0);
  const soon = new Date(Date.now() + 60 * 86400000).toISOString().slice(0, 10);
  const ending = live.filter((g) => g.ends_on && g.ends_on >= new Date().toISOString().slice(0, 10) && g.ends_on <= soon);
  const budgetTotal = lines.reduce((n, l) => n + Number(l.budget || 0), 0);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Grants" line="Each grant pays into a fund and has a budget by cost line. Spend comes from the costs tagged to that fund during the grant period.">
        {data?.can_edit && data.funds.length > 0 && <button className="primary" onClick={() => open()}>New grant</button>}
      </PageHead>
      {error && <ErrorNotice title={data ? 'Something went wrong' : 'Grants didn’t load'} message={error} onRetry={load} />}
      {data && (over.length > 0 || ending.length > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {over.length > 0 && <li>{over.length} grant{over.length === 1 ? ' is' : 's are'} over budget: {over.map((g) => g.name).join(', ')}</li>}
            {ending.length > 0 && <li>{ending.length} active grant{ending.length === 1 ? ' ends' : 's end'} within 60 days: {ending.map((g) => g.name).join(', ')}</li>}
          </ul>
        </div>
      )}
      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : data.funds.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="Add a fund first" line="A grant pays into a restricted fund, so its costs can be tracked." action={{ label: 'Go to funds', href: '/dashboard/accounting/funds' }} /></div>
      ) : data.grants.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="No grants yet" line="Add a grant with its budget lines, then compare spend to budget at any time."
          action={data.can_edit ? { label: 'New grant', onClick: () => open() } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Grant</th><th className={k.lo}>Fund</th><th className={k.lo}>Period</th><th className={k.lo}>Awarded</th><th>Budget</th><th>Spent</th><th>Left</th><th /></tr></thead>
            <tbody>
              {data.grants.map((g) => (
                <tr key={g.id}>
                  <td><Link href={`/dashboard/accounting/grant/${g.id}`}><strong>{g.name}</strong></Link>{g.funder && <div className="muted small">{g.funder}{g.reference ? ` · ${g.reference}` : ''}</div>}{g.status === 'closed' && <span className="badge">Closed</span>}</td>
                  <td className={k.lo}>{g.fund}</td>
                  <td className={`small ${k.lo}`}>{g.starts_on ? `${formatDate(g.starts_on)} to ${g.ends_on ? formatDate(g.ends_on) : 'open'}` : 'No dates'}</td>
                  <td className={k.lo}><Amount value={g.awarded} /></td>
                  <td><Amount value={g.budget} /></td>
                  <td><Amount value={g.spent} /></td>
                  <td><Amount value={Number(g.budget) - Number(g.spent)} strong /></td>
                  <td><div className="actions"><Link href={`/dashboard/accounting/grant/${g.id}`}>Report</Link>{data.can_edit && <button className="ghost small" onClick={() => open(g)} aria-label={`Edit ${g.name}`}>Edit</button>}</div></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {editing && data && (
        <Modal title={editing.id ? `Edit ${editing.name}` : 'New grant'} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={save}>
            <label>Name<input required autoFocus value={editing.name || ''} onChange={(e) => setEditing({ ...editing, name: e.target.value })} /></label>
            <div className="form-grid">
              <label>Funder<input value={editing.funder || ''} onChange={(e) => setEditing({ ...editing, funder: e.target.value })} /></label>
              <label>Reference<input value={editing.reference || ''} onChange={(e) => setEditing({ ...editing, reference: e.target.value })} /></label>
              <label>Pays into fund<select required value={editing.fund_id || ''} onChange={(e) => setEditing({ ...editing, fund_id: e.target.value })}>{data.funds.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
              <label>Amount awarded<input type="number" min="0" step="0.01" value={editing.awarded ?? ''} onChange={(e) => setEditing({ ...editing, awarded: e.target.value })} /></label>
              <label>Starts<input type="date" value={editing.starts_on || ''} onChange={(e) => setEditing({ ...editing, starts_on: e.target.value })} /></label>
              <label>Ends<input type="date" value={editing.ends_on || ''} onChange={(e) => setEditing({ ...editing, ends_on: e.target.value })} /></label>
              {editing.id && <label>Status<select value={editing.status} onChange={(e) => setEditing({ ...editing, status: e.target.value })}><option value="active">Active</option><option value="closed">Closed</option></select></label>}
            </div>
            <fieldset className="stack">
              <legend>Budget lines</legend>
              {lines.map((l, i) => (
                <div key={i} className="form-grid">
                  <label>Cost account<select value={l.account_id} onChange={(e) => setLine(i, { account_id: e.target.value })}><option value="">Pick an account</option>{data.accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
                  <label>Label<input value={l.label} onChange={(e) => setLine(i, { label: e.target.value })} placeholder="Staff, travel…" /></label>
                  <label>Budget<input type="number" min="0" step="0.01" value={l.budget} onChange={(e) => setLine(i, { budget: e.target.value })} /></label>
                  <div className="actions" style={{ alignItems: 'end' }}><button type="button" className="ghost" onClick={() => setLines(lines.filter((_, j) => j !== i))}>Remove</button></div>
                </div>
              ))}
              <div className="actions"><button type="button" onClick={() => setLines([...lines, { account_id: '', label: '', budget: '' }])}>Add line</button><span className="muted">Total budget <Amount value={budgetTotal} /></span></div>
            </fieldset>
            <label>Notes<textarea value={editing.notes || ''} onChange={(e) => setEditing({ ...editing, notes: e.target.value })} /></label>
            <div className="actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
