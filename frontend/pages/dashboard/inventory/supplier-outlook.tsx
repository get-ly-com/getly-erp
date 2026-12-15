import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Supplier outlook (8181): where each supplier's score is heading, from a straight line through the last 120 days
// of daily scores. The score is the Supplier performance score; this only reads its trend. Each row says why.

type Outlook = 'turning_red' | 'sliding' | 'improving' | 'steady' | 'unknown';
type Row = {
  vendor_id: string; name: string; score: number; risk: string | null; on_time_pct: number | null; return_pct: number | null;
  spend: number; last_delivery: string | null; points: number; pace: number | null; in_30_days: number | null;
  in_90_days: number | null; outlook: Outlook; why: string;
};
type View = { history_ready: boolean; suppliers: Row[]; counts: Record<'turning_red' | 'sliding' | 'improving' | 'unknown', number> };

const LABEL: Record<Outlook, { text: string; badge: string }> = {
  turning_red: { text: 'Likely to turn red', badge: 'failed' },
  sliding: { text: 'Getting worse', badge: 'pending' },
  improving: { text: 'Getting better', badge: 'paid' },
  steady: { text: 'Steady', badge: '' },
  unknown: { text: 'Not enough history', badge: '' }
};
const FILTERS: { key: Outlook | 'all'; name: string }[] = [
  { key: 'all', name: 'All' }, { key: 'turning_red', name: 'Likely to turn red' }, { key: 'sliding', name: 'Getting worse' },
  { key: 'improving', name: 'Getting better' }, { key: 'steady', name: 'Steady' }
];

export default function SupplierOutlook() {
  return <AppShell><SupplierOutlookApp /></AppShell>;
}

function SupplierOutlookApp() {
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<Outlook | 'all'>('all');
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(async () => {
    setView(null);
    try { setView(await rpc<View>('analytics', 'vpo8181_outlook')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Supplier outlook</h1>
      <p className="muted">Where each supplier&apos;s performance score is heading, so you can act before a good supplier goes bad.
        It draws a straight line through the last 120 days of daily scores. That is a simple guess, not a promise.</p>
    </div></div>
  );
  if (error) return <div className="stack"><InventoryNav />{head}<ErrorNotice title="Supplier outlook didn’t load" message={error} onRetry={load} /></div>;
  if (!view) return <div className="stack"><InventoryNav />{head}<SkeletonTable rows={6} columns={6} /></div>;

  const rows = view.suppliers.filter((r) => filter === 'all' || r.outlook === filter);
  return (
    <div className="stack">
      <InventoryNav />
      {head}
      {view.suppliers.length === 0 ? (
        <EmptyState title="No supplier scores yet" line="Scores appear once suppliers have delivered against purchase orders." />
      ) : (
        <>
          <section className="card">
            <strong style={{ fontSize: 18 }}>
              {view.counts.turning_red} supplier{view.counts.turning_red === 1 ? '' : 's'} likely to turn red in the next 30 days,
              {' '}{view.counts.sliding} getting worse, {view.counts.improving} getting better.
            </strong>
            {view.counts.unknown > 0 && <p className="muted" style={{ margin: '6px 0 0' }}>
              {view.counts.unknown} have too little history yet. Scores are saved once a day, so this fills in over a few weeks.</p>}
          </section>
          <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
            {FILTERS.map((f) => (
              <button key={f.key} type="button" className={`small ${filter === f.key ? '' : 'ghost'}`} onClick={() => setFilter(f.key)}>{f.name}</button>
            ))}
          </div>
          {rows.length === 0 ? <EmptyState compact title="No suppliers here" line="Try another filter." /> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Supplier</th><th>Score now</th><th>Change a month</th><th>In 30 days</th><th>In 90 days</th><th>Outlook</th><th /></tr></thead>
              <tbody>{rows.map((r) => (
                <OutlookRow key={r.vendor_id} r={r} open={open === r.vendor_id} onToggle={() => setOpen(open === r.vendor_id ? null : r.vendor_id)} />
              ))}</tbody>
            </table></div>
          )}
        </>
      )}
    </div>
  );
}

function OutlookRow({ r, open, onToggle }: { r: Row; open: boolean; onToggle: () => void }) {
  const label = LABEL[r.outlook];
  return (
    <>
      <tr>
        <td><b>{r.name}</b><div className="muted small">{money(r.spend)} spent{r.last_delivery ? `, last delivery ${formatDate(r.last_delivery)}` : ''}</div></td>
        <td>{r.score}<div className="muted small">{r.on_time_pct != null ? `${r.on_time_pct}% on time` : 'No timed deliveries'}</div></td>
        <td>{r.pace == null ? '—' : `${r.pace > 0 ? '+' : ''}${r.pace}`}</td>
        <td>{r.in_30_days ?? '—'}</td>
        <td>{r.in_90_days ?? '—'}</td>
        <td><span className={`badge ${label.badge}`}>{label.text}</span></td>
        <td><button type="button" className="small ghost" onClick={onToggle} aria-expanded={open}>Why?</button></td>
      </tr>
      {open && <tr><td colSpan={7} className="small muted">{r.why}</td></tr>}
    </>
  );
}
