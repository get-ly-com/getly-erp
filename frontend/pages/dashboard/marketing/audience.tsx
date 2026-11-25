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
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dayText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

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
  const [why, setWhy] = useState<'all' | 'unsubscribed' | 'bounced'>('all');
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
    if (!(await confirmDialog(`Allow emails to ${row.address} again?`))) return;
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

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="The list didn’t load" message={error} onRetry={() => load()} /></div>;

  const all = data?.rows || [];
  const bounced = all.filter((r) => r.status === 'bounced').length;
  const shown = why === 'all' ? all : all.filter((r) => r.status === why);
  const filtered = !!search || why !== 'all';
  const clear = () => { setSearch(''); setWhy('all'); };

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      <div className="stats">
        <Stat label="On the list" value={data ? data.total.toLocaleString() : '-'} note="Unsubscribed, marked as spam or bounced" />
        <Stat label="Said yes to emails" value={data ? data.subscribed.toLocaleString() : '-'} note="Ticked the box on a form" />
        <Stat label="Bounced in this list" value={data ? bounced.toLocaleString() : '-'} tone={bounced ? 'warn' : undefined}
          note={bounced ? 'Check these addresses with the contact; a typo is the usual cause' : 'No bounced addresses'} />
      </div>
      <div className={m.toolbar}>
        <input type="search" aria-label="Search unsubscribes by email or name" placeholder="Search by email or name" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Filter by reason" value={why} onChange={setWhy} options={[
          { value: 'all', label: `All ${all.length}` },
          { value: 'unsubscribed', label: `Unsubscribed ${all.length - bounced}` },
          { value: 'bounced', label: `Bounced ${bounced}` }
        ]} />
      </div>
      {data && <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'address' : 'addresses'} shown</p>}
      {!data ? <SkeletonTable rows={4} columns={4} /> : shown.length === 0 ? (
        <div className="card"><EmptyState tone={filtered ? 'plain' : 'done'} icon="inbox" title={filtered ? 'No matches' : 'Nobody has unsubscribed'}
          line={filtered ? 'Nothing fits this search and reason.' : 'When someone unsubscribes or an address bounces, it shows here.'}
          action={filtered ? { label: 'Clear filters', onClick: clear } : undefined} /></div>
      ) : (
        <><div className="card table-wrap"><table>
          <caption className="sr-only">Addresses that never get campaigns</caption>
          <thead><tr><th scope="col">Email</th><th scope="col">Why</th><th scope="col" className={m.hideSm}>Since</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{shown.map((r) => (
            <tr key={r.address} {...rowOpener(() => setPeek(r))} tabIndex={0} aria-label={`Open ${r.address}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(r); } }}>
              <td className="wrap"><strong>{r.address}</strong>{r.name && <div className="muted small">{r.name}</div>}</td>
              <td><span className={`badge ${r.status === 'bounced' ? 'failed' : 'cancelled'}`}>{r.status === 'bounced' ? 'Bounced' : 'Unsubscribed'}</span><div className="muted small">{r.source}</div></td>
              <td className={m.hideSm}>{dayText(r.updated_at)}</td>
              <td className="row-actions">{account?.isManager && r.removable && <button className="small ghost" onClick={(e) => { e.stopPropagation(); remove(r); }} disabled={busy} aria-label={`Take ${r.address} off the list`}>Take off</button>}</td>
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
        {error && <div role="alert"><ErrorNotice message={error} /></div>}
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
