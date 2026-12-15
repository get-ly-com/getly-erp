import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { day, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import { contractLabel } from './index';

export default function ContractCompliance() {
  return <AppShell><ComplianceApp /></AppShell>;
}

type Status = 'open' | 'met' | 'failed' | 'waived';
type Item = { id: string; contract_id: string; number: number; contract_title: string; counterparty: string; title: string; category: string;
  due_date: string | null; status: Status; note: string | null; checked_at: string | null; checked_by: string | null; overdue: boolean };
type Data = { contracts: { id: string; number: number; title: string; counterparty: string }[]; items: Item[] };
type Filter = 'problems' | 'open' | 'all';

const CATEGORY: Record<string, string> = {
  insurance: 'Insurance', licence: 'Licence or permit', data_protection: 'Data protection', audit: 'Audit', reporting: 'Reports', payment: 'Payment terms', other: 'Other'
};
const STATUS: Record<Status, [string, string]> = { open: ['pending', 'Not checked'], met: ['active', 'In place'], failed: ['overdue', 'Not in place'], waived: ['closed', 'Not needed'] };

function ComplianceApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<Filter>('problems');
  const [adding, setAdding] = useState(false);
  const [marking, setMarking] = useState<{ item: Item; status: Status } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('revenue', 'cc8270_list')); setError(''); } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const problems = (data?.items || []).filter((i) => i.status === 'failed' || i.overdue);
  const shown = (data?.items || []).filter((i) => filter === 'all' || (filter === 'open' ? i.status === 'open' : i.status === 'failed' || i.overdue));

  const add = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const f = new FormData(e.currentTarget);
    run(async () => {
      try {
        await rpc('revenue', 'cc8270_save', { p_id: null, p_data: { contract_id: f.get('contract_id'), title: f.get('title'), category: f.get('category'), due_date: f.get('due_date') } });
        toast.success('Check added');
        setAdding(false);
        await load();
      } catch (err) { toast.error(errorText(err)); }
    });
  };

  const mark = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    if (!marking) return;
    const note = String(new FormData(e.currentTarget).get('note') || '');
    run(async () => {
      try {
        await rpc('revenue', 'cc8270_set_status', { p_id: marking.item.id, p_status: marking.status, p_note: note });
        toast.success(`Marked ${STATUS[marking.status][1].toLowerCase()}`);
        setMarking(null);
        await load();
      } catch (err) { toast.error(errorText(err)); }
    });
  };

  const remove = (item: Item) => {
    if (!window.confirm(`Remove the check "${item.title}"?`)) return;
    run(async () => {
      try { await rpc('revenue', 'cc8270_delete', { p_id: item.id }); toast.success('Check removed'); await load(); } catch (err) { toast.error(errorText(err)); }
    });
  };

  return (
    <div className="stack">
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>Contract compliance</h1>
          <p className="muted">What each contract needs kept in place, such as insurance, licences or reports, and whether someone has checked it.</p>
        </div>
        {data && data.contracts.length > 0 && <button className="primary" onClick={() => setAdding(true)}>Add a check</button>}
      </div>

      {error && !data ? <ErrorNotice title="Compliance checks didn’t load" message={error} onRetry={load} />
        : !data ? <div aria-busy="true"><SkeletonTable rows={6} columns={5} /></div>
        : data.items.length === 0 ? (
          <div className="card">
            <EmptyState icon="check" title="No checks yet" line="Add what a contract asks you to keep in place, with a date to check it by. Overdue or failed checks also raise the contract's risk score."
              action={data.contracts.length ? { label: 'Add a check', onClick: () => setAdding(true) } : { label: 'Go to contracts', href: '/dashboard/docs/contracts' }} />
          </div>
        ) : (
          <>
            <div className="stats">
              <Stat label="Needs attention" value={problems.length} tone={problems.length ? 'bad' : 'good'} note="Failed or overdue" />
              <Stat label="Not checked yet" value={data.items.filter((i) => i.status === 'open').length} />
              <Stat label="In place" value={data.items.filter((i) => i.status === 'met').length} tone="good" />
            </div>
            <Segmented<Filter> label="Show" value={filter} onChange={setFilter}
              options={[{ value: 'problems', label: `Needs attention ${problems.length}` }, { value: 'open', label: 'Not checked' }, { value: 'all', label: `All ${data.items.length}` }]} />
            {shown.length === 0 ? (
              <div className="card"><EmptyState compact tone="done" icon="check" title="Nothing here" line="No checks match this filter." action={{ label: 'Show all', onClick: () => setFilter('all') }} /></div>
            ) : (
              <div className="card table-wrap">
                <table>
                  <caption className="sr-only">Compliance checks</caption>
                  <thead><tr><th scope="col">Check</th><th scope="col">Contract</th><th scope="col">Check by</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {shown.map((i) => (
                      <tr key={i.id}>
                        <td>{i.title}<div className="muted small">{CATEGORY[i.category] || i.category}</div></td>
                        <td><Link href={`/dashboard/docs/contracts/${i.contract_id}`}>{contractLabel(i.number)}</Link><div className="muted small">{i.counterparty}</div></td>
                        <td>{i.due_date ? day(i.due_date) : <span className="muted">No date</span>}{i.overdue && <div><span className="badge overdue">Overdue</span></div>}</td>
                        <td><span className={`badge ${STATUS[i.status][0]}`}>{STATUS[i.status][1]}</span>
                          {i.checked_at && <div className="muted small">{i.checked_by || 'Someone'}, {day(i.checked_at)}</div>}
                          {i.note && <div className="muted small">{i.note}</div>}</td>
                        <td className="row-actions">
                          {i.status !== 'met' && <button className="small" disabled={busy} onClick={() => setMarking({ item: i, status: 'met' })}>In place</button>}
                          {i.status !== 'failed' && <button className="small" disabled={busy} onClick={() => setMarking({ item: i, status: 'failed' })}>Not in place</button>}
                          {i.status !== 'waived' && <button className="small ghost" disabled={busy} onClick={() => setMarking({ item: i, status: 'waived' })}>Not needed</button>}
                          {i.status !== 'open' && <button className="small ghost" disabled={busy} onClick={() => setMarking({ item: i, status: 'open' })}>Reopen</button>}
                          <button className="small ghost" disabled={busy} onClick={() => remove(i)}>Remove</button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </>
        )}

      {adding && data && (
        <Modal title="Add a compliance check" onClose={() => setAdding(false)}>
          <form className="stack" onSubmit={add}>
            <label>Contract
              <select name="contract_id" required defaultValue="">
                <option value="" disabled>Choose a contract</option>
                {data.contracts.map((c) => <option key={c.id} value={c.id}>{contractLabel(c.number)} · {c.counterparty} · {c.title}</option>)}
              </select>
            </label>
            <label>What has to be in place<input name="title" required maxLength={200} placeholder="e.g. Public liability insurance certificate" /></label>
            <label>Kind
              <select name="category" defaultValue="other">{Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
            </label>
            <label>Check by (optional)<input name="due_date" type="date" /></label>
            <div className="row-actions">
              <button type="button" className="ghost" onClick={() => setAdding(false)}>Cancel</button>
              <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Add check'}</button>
            </div>
          </form>
        </Modal>
      )}

      {marking && (
        <Modal title={`Mark "${marking.item.title}" as ${STATUS[marking.status][1].toLowerCase()}`} onClose={() => setMarking(null)}>
          <form className="stack" onSubmit={mark}>
            <label>{marking.status === 'waived' ? 'Why is it not needed?' : 'Note (optional)'}
              <textarea name="note" maxLength={1000} rows={3} required={marking.status === 'waived'} defaultValue={marking.item.note || ''} />
            </label>
            <div className="row-actions">
              <button type="button" className="ghost" onClick={() => setMarking(null)}>Cancel</button>
              <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
