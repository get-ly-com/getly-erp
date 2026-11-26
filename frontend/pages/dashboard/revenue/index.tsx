import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { ShareBar } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Drawer from '@/components/Drawer';
import RevenueContractForm from '@/components/RevenueContractForm';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { RC_STATUS, cur, day, errorText, pill } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';

export default function Revenue() {
  return <AppShell><RevenueApp /></AppShell>;
}

export type Overview = {
  base_currency: string;
  contracts: { id: string; number: number; name: string; status: string; currency: string; start_date: string; transaction_price: number; customer: string;
    obligations: number; earned: number; due_to_post: number; billed: number }[];
  customers: { id: string; name: string }[];
  ssp: { id: string; name: string; item_id: string | null; currency: string; price: number; method: string; recognition: string; months: number | null; effective_from: string; notes: string | null }[];
  items: { id: string; name: string; sku: string }[];
};

export const rcLabel = (n: number) => `RC-${String(n).padStart(4, '0')}`;

function RevenueApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [peek, setPeek] = useState<Overview['contracts'][number] | null>(null);
  const [through, setThrough] = useState(today());
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'all' | 'post' | 'active' | 'draft'>('all');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('revenue', 'revenue_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const { busy, run } = useSubmit();
  const recognise = () => run(async () => {
    try {
      const n = await rpc<number>('revenue', 'run_recognition', { p_through: through });
      await load();
      if (n) toast.success('Revenue posted', { detail: `${n} ${n === 1 ? 'line' : 'lines'} moved from Deferred Revenue (2200) to Sales Revenue (4000)` });
      else toast.info('Nothing new to post', { detail: 'Months are earned once they end, and deliveries on their date.' });
    } catch (err) { toast.error('Could not post', { detail: errorText(err) }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Revenue contracts</h1>
        <p className="muted">One price for several things, earned as each is delivered. The price is shared out by standalone selling price (ASC 606 and IFRS 15), and earned revenue moves out of Deferred Revenue into Sales.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setAdding(true)}>New contract</button>}
    </div>
  );

  const list = useMemo(() => {
    const needle = q.trim().toLowerCase();
    return (data?.contracts || []).filter((c) =>
      (!needle || `${rcLabel(c.number)} ${c.name} ${c.customer}`.toLowerCase().includes(needle))
      && (show === 'all' || (show === 'post' ? Number(c.due_to_post) > 0 : c.status === show)));
  }, [data, q, show]);

  if (error && !data) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="Revenue didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><RevenueNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={7} /></div>;

  const base = data.contracts.filter((c) => c.currency === data.base_currency && c.status !== 'cancelled');
  const sum = (key: 'transaction_price' | 'earned' | 'billed' | 'due_to_post') => base.reduce((s, c) => s + Number(c[key] || 0), 0);
  const deferred = sum('billed') - sum('earned');
  const unbilled = Math.max(0, sum('transaction_price') - Math.max(sum('billed'), sum('earned')));
  const count = (f: (c: Overview['contracts'][number]) => boolean) => data.contracts.filter(f).length;
  const toPost = count((c) => Number(c.due_to_post) > 0);
  const ahead = base.filter((c) => Number(c.earned) > Number(c.billed));

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      <p className="sr-only" role="status" aria-live="polite">{data.contracts.length} revenue {data.contracts.length === 1 ? 'contract' : 'contracts'}, {cur(sum('due_to_post'), data.base_currency)} ready to post{busy ? '. Posting earned revenue' : ''}</p>

      <div className="stats">
        <div className="card"><div className="stat-label">Contract value</div><div className="stat-value">{cur(sum('transaction_price'), data.base_currency)}</div><span className="muted">{base.length} {base.length === 1 ? 'contract' : 'contracts'} in {data.base_currency}</span></div>
        <div className="card"><div className="stat-label">Earned and posted</div><div className="stat-value">{cur(sum('earned'), data.base_currency)}</div><span className="muted">In Sales Revenue (4000)</span></div>
        <div className="card"><div className="stat-label">Deferred</div><div className="stat-value">{cur(deferred, data.base_currency)}</div><span className="muted">{deferred < 0 ? 'Earned ahead of billing' : 'Billed, not yet earned'}</span></div>
        <div className="card"><div className="stat-label">Ready to post</div><div className="stat-value">{cur(sum('due_to_post'), data.base_currency)}</div><span className="muted">Earned up to today</span></div>
      </div>

      {base.length > 0 && (
        <div className="card">
          <ShareBar title={`Where ${cur(sum('transaction_price'), data.base_currency)} of contract value stands`} total={sum('transaction_price')}
            fmt={(n) => cur(n, data.base_currency)}
            parts={[
              { label: 'Earned', amount: sum('earned'), tone: 'good' },
              { label: 'Deferred (billed, not earned)', amount: Math.max(0, deferred), tone: 'accent' },
              { label: 'Not yet billed', amount: unbilled, tone: 'neutral' },
            ]} />
        </div>
      )}

      {(toPost > 0 || ahead.length > 0) && (
        <div className={`card ${r.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {toPost > 0 && <li><b>{toPost}</b> {toPost === 1 ? 'contract has' : 'contracts have'} {cur(sum('due_to_post'), data.base_currency)} earned but not posted. {canEdit ? 'Post it below.' : ''} <button type="button" className="link" onClick={() => setShow('post')}>Show them</button></li>}
            {ahead.length > 0 && <li><b>{ahead.length}</b> {ahead.length === 1 ? 'contract has' : 'contracts have'} earned more than was billed. Raise the next invoice.</li>}
          </ul>
        </div>
      )}

      {canEdit && (
        <div className="card">
          <div className={r.between}>
            <div className="report-filters" style={{ margin: 0 }}>
              <label>Post revenue earned through<input type="date" value={through} onChange={(e) => setThrough(e.target.value)} /></label>
            </div>
            <button className="primary" disabled={busy || !through} onClick={recognise}>Post earned revenue</button>
          </div>
          <p className="muted small" style={{ marginBottom: 0 }}>Each line posts Dr 2200 Deferred Revenue, Cr 4000 Sales Revenue on the day it is earned. Months count once they end.</p>
        </div>
      )}

      {data.contracts.length === 0 ? (
        <div className="card"><EmptyState icon="clock" title="No revenue contracts yet" line="Accept a quote as an order to draft one, or set one up by hand."
          action={canEdit ? { label: 'New contract', onClick: () => setAdding(true) } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <div className={r.toolbar}>
            <label className={r.search}><span className="sr-only">Search contracts</span>
              <input type="search" placeholder="Search number, name or customer" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Show contracts" size="sm" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${data.contracts.length}` },
              { value: 'post', label: `To post ${toPost}` },
              { value: 'active', label: `Earning ${count((c) => c.status === 'active')}` },
              { value: 'draft', label: `Draft ${count((c) => c.status === 'draft')}` },
            ]} />
          </div>
          {list.length === 0 ? (
            <EmptyState icon="search" title="No contracts match" line="Try another search or show all contracts."
              action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} />
          ) : (
          <table className={r.collapse}>
            <thead><tr><th>Contract</th><th>Customer</th><th className={r.lo}>Starts</th><th className={`num ${r.lo}`}>Obligations</th><th className="num">Price</th><th className={`num ${r.lo}`}>Billed</th><th className="num">Earned</th><th className={r.lo}>Progress</th><th>Status</th></tr></thead>
            <tbody>
              {list.map((c) => {
                const [cls, label] = pill(RC_STATUS, c.status);
                const share = Number(c.transaction_price) ? Math.min(100, (Number(c.earned) / Number(c.transaction_price)) * 100) : 0;
                return (
                  <tr key={c.id} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button,input,select')) setPeek(c); }}
                    onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setPeek(c); } }}
                    tabIndex={0} aria-label={`Open ${rcLabel(c.number)} details`} style={{ cursor: 'pointer' }}>
                    <td><Link href={`/dashboard/revenue/contracts/${c.id}`} onClick={(e) => e.stopPropagation()}><strong>{rcLabel(c.number)}</strong></Link><div className="muted small">{c.name}</div></td>
                    <td className="wrap">{c.customer}</td>
                    <td className={r.lo}>{day(c.start_date)}</td>
                    <td className={`num ${r.lo}`}>{c.obligations}</td>
                    <td className="num">{cur(c.transaction_price, c.currency)}</td>
                    <td className={`num ${r.lo}`}>{cur(c.billed, c.currency)}</td>
                    <td className="num">{cur(c.earned, c.currency)}</td>
                    <td className={r.lo}><div className={r.bar} role="img" aria-label={`${share.toFixed(0)}% earned`}><span style={{ width: `${share}%` }} /></div> <span className="muted small">{share.toFixed(0)}%</span></td>
                    <td><span className={`badge ${cls}`}>{label}</span></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          )}
        </div>
      )}

      <Drawer open={!!peek} title={peek ? rcLabel(peek.number) : ""} subtitle={peek ? `${peek.name}, ${peek.customer}` : undefined} onClose={() => setPeek(null)}
        footer={peek ? <Link className="button primary" href={`/dashboard/revenue/contracts/${peek.id}`}>Open contract</Link> : undefined}>
        {peek && (
          <dl className={r.peek}>
            <dt>Status</dt><dd><span className={`badge ${pill(RC_STATUS, peek.status)[0]}`}>{pill(RC_STATUS, peek.status)[1]}</span></dd>
            <dt>Starts</dt><dd>{day(peek.start_date)}</dd>
            <dt>Obligations</dt><dd className="num">{peek.obligations}</dd>
            <dt>Price</dt><dd className="num">{cur(peek.transaction_price, peek.currency)}</dd>
            <dt>Billed</dt><dd className="num">{cur(peek.billed, peek.currency)}</dd>
            <dt>Earned</dt><dd className="num">{cur(peek.earned, peek.currency)}</dd>
            <dt>Ready to post</dt><dd className="num">{cur(peek.due_to_post, peek.currency)}</dd>
          </dl>
        )}
      </Drawer>

      {adding && <RevenueContractForm data={data} onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/revenue/contracts/${id}`)} />}
    </div>
  );
}
