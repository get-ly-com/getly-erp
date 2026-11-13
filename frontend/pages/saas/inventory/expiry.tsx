import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import { expiryBadge } from '@/components/LotsPanel';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function Expiry() {
  return <AppShell><ExpiryApp /></AppShell>;
}

type Bucket = { count: number; value: number };
type Row = { id: string; lot_number: string; expiry_date: string; quantity: number; item: string; sku: string | null;
  unit: string; value: number; days_left: number; location: string | null };
type Data = { days: number; expired: Bucket; d30: Bucket; d60: Bucket; d90: Bucket; lots: Row[]; tracked_items: number };

const WINDOWS = [30, 60, 90];

function ExpiryApp() {
  const [days, setDays] = useState(90);
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('inventory', 'expiring_lots', { p_days: days }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [days]);

  useEffect(() => { load(); }, [load]);

  const expired = (data?.lots || []).filter((row) => row.days_left < 0);
  const soon = (data?.lots || []).filter((row) => row.days_left >= 0);

  const table = (rows: Row[]) => (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Item</th><th>Lot</th><th>Expiry</th><th>Where</th><th className="num">On hand</th><th className="num">Value</th></tr></thead>
        <tbody>
          {rows.map((row) => {
            const badge = expiryBadge(row.days_left);
            return (
              <tr key={row.id}>
                <td>{row.item}{row.sku && <span className="muted small" style={{ display: 'block' }}>{row.sku}</span>}</td>
                <td>{row.lot_number}</td>
                <td>{formatDate(row.expiry_date)} <span className={`badge ${badge.tone}`}>{badge.word}</span></td>
                <td>{row.location || <span className="muted">Any</span>}</td>
                <td className="num">{row.quantity} <span className="muted small">{row.unit}</span></td>
                <td className="num">{money(row.value)}</td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );

  return (
    <div className="stack">
      <PageHead title="Expiry dates" line="Stock that has expired or will soon, lot by lot, so you can sell it first, mark it down or write it off." />
      <InventoryNav />
      <ErrorNotice message={error} />

      {!data ? <SkeletonStats count={4} /> : (
        <div className="stats">
          <div className="card"><div className="stat-label">Expired, still in stock</div><div className="stat-value">{money(data.expired.value)}</div><div className="muted">{data.expired.count} lot{data.expired.count === 1 ? '' : 's'}</div></div>
          <div className="card"><div className="stat-label">Next 30 days</div><div className="stat-value">{money(data.d30.value)}</div><div className="muted">{data.d30.count} lot{data.d30.count === 1 ? '' : 's'}</div></div>
          <div className="card"><div className="stat-label">31 to 60 days</div><div className="stat-value">{money(data.d60.value)}</div><div className="muted">{data.d60.count} lot{data.d60.count === 1 ? '' : 's'}</div></div>
          <div className="card"><div className="stat-label">61 to 90 days</div><div className="stat-value">{money(data.d90.value)}</div><div className="muted">{data.d90.count} lot{data.d90.count === 1 ? '' : 's'}</div></div>
        </div>
      )}

      <div className="row-actions">
        <span className="muted small">Show what expires in the next</span>
        {WINDOWS.map((n) => <button key={n} className={`small ${n === days ? 'primary' : ''}`} onClick={() => setDays(n)}>{n} days</button>)}
      </div>

      {!data ? <SkeletonTable rows={5} columns={6} /> : data.lots.length === 0 ? (
        <div className="card">
          {data.tracked_items === 0 ? (
            <EmptyState icon="inventory" title="No items tracked by lot yet" line="Open an item and choose Track lots. Goods in will then ask for the lot number and expiry date."
              action={{ label: 'Go to items', href: '/saas/inventory' }} />
          ) : (
            <EmptyState tone="done" icon="inventory" title="Nothing expiring soon" line={`No lots expire in the next ${data.days} days, and nothing on the shelf has expired.`} />
          )}
        </div>
      ) : (
        <>
          {expired.length > 0 && <><h2>Expired</h2>{table(expired)}</>}
          {soon.length > 0 && <><h2>Expiring in the next {data.days} days</h2>{table(soon)}</>}
          <p className="muted small">Values use each item&apos;s average cost. To remove expired stock, open the item and use Take out on the lot.</p>
        </>
      )}
    </div>
  );
}
