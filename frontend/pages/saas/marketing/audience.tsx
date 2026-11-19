import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead, Facts, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { dayText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function Unsubscribes() {
  return <AppShell><UnsubscribesApp /></AppShell>;
}

type Row = { address: string; name: string | null; status: 'unsubscribed' | 'bounced'; source: string; updated_at: string; removable: boolean };
type Data = { total: number; subscribed: number; rows: Row[] };

function UnsubscribesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [search, setSearch] = useState('');
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [peek, setPeek] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async (q = search) => {
    try {
      setData(await rpc<Data>('marketing', 'suppression_list', { p_search: q }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [search]);
  useEffect(() => {
    const timer = setTimeout(() => load(search), 250);
    return () => clearTimeout(timer);
  }, [search, load]);

  const remove = (row: Row) => run(async () => {
    if (!window.confirm(`Allow emails to ${row.address} again?`)) return;
    try {
      await rpc('marketing', 'remove_suppression', { p_email: row.address });
      toast.info('Taken off the list', { detail: `${row.address} can get campaigns again.` });
      load();
    } catch (err: any) { toast.error('Couldn’t take it off', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Unsubscribes and bounces" line="Nobody on this list gets a campaign, ever. It is checked when a campaign is queued and again just before each email goes out.">
      {canEdit && <button className="primary" onClick={() => setAdding(true)}>Add addresses</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<div className="card"><EmptyState icon="error" title="The list didn’t load" line={error} action={{ label: 'Try again', onClick: () => load() }} /></div></div>;

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">On the list</div><div className="stat-value">{data?.total ?? '-'}</div><span className="muted">Unsubscribed, marked as spam or bounced</span></div>
        <div className="card"><div className="stat-label">Said yes to emails</div><div className="stat-value">{data?.subscribed ?? '-'}</div><span className="muted">Ticked the box on a form</span></div>
      </div>
      <div className="report-filters"><input aria-label="Search" placeholder="Search by email or name" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 320 }} /></div>
      {data && <p className="sr-only" role="status" aria-live="polite">{data.rows.length} {data.rows.length === 1 ? 'address' : 'addresses'} shown</p>}
      {!data ? <SkeletonTable rows={4} columns={4} /> : data.rows.length === 0 ? (
        <div className="card"><EmptyState tone="done" icon="inbox" title={search ? 'No matches' : 'Nobody has unsubscribed'} line={search ? 'Try a different search.' : 'When someone unsubscribes or an address bounces, it shows here.'} /></div>
      ) : (
        <><div className="card table-wrap"><table>
          <thead><tr><th>Email</th><th>Why</th><th>Since</th><th /></tr></thead>
          <tbody>{data.rows.map((r) => (
            <tr key={r.address} {...rowOpener(() => setPeek(r))} tabIndex={0} aria-label={`Open ${r.address}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(r); } }}>
              <td><strong>{r.address}</strong>{r.name && <div className="muted small">{r.name}</div>}</td>
              <td><span className={`badge ${r.status === 'bounced' ? 'failed' : 'cancelled'}`}>{r.status === 'bounced' ? 'Bounced' : 'Unsubscribed'}</span><div className="muted small">{r.source}</div></td>
              <td>{dayText(r.updated_at)}</td>
              <td className="row-actions">{account?.isManager && r.removable && <button className="small ghost" onClick={() => remove(r)} disabled={busy}>Take off</button>}</td>
            </tr>
          ))}</tbody>
        </table></div>
        <Drawer open={!!peek} title={peek?.address} subtitle={peek?.name} onClose={() => setPeek(null)}
          footer={peek && account?.isManager && peek.removable ? <button onClick={() => { remove(peek); setPeek(null); }} disabled={busy}>Take off the list</button> : undefined}>
          {peek && <Facts items={[
            ['Why', peek.status === 'bounced' ? 'Bounced' : 'Unsubscribed'],
            ['Source', peek.source],
            ['Since', dayText(peek.updated_at)],
          ]} />}
        </Drawer></>
      )}
      <p className={m.hint}>People who unsubscribed themselves can only be taken off by signing up again on a form. Owners and admins can take off addresses that bounced or were added by hand.</p>
      {adding && <AddModal onClose={() => setAdding(false)} onDone={() => { setAdding(false); load(); }} />}
    </div>
  );
}

function AddModal({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [text, setText] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await rpc<{ added: number; skipped: number }>('marketing', 'add_suppression', { p_emails: text });
        toast.success(`${result.added} ${result.added === 1 ? 'address' : 'addresses'} added`, { detail: result.skipped ? `${result.skipped} didn’t look like email addresses.` : 'They won’t get campaigns.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Add to the unsubscribe list" onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        <label>Email addresses<textarea rows={6} value={text} onChange={(e) => setText(e.target.value)} placeholder="One per line, or separated by commas" required /></label>
        <span className={m.hint}>For example, people who asked by phone or email to stop getting marketing.</span>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy}>Add</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
