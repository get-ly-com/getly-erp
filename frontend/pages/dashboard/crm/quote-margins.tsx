import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';

// Quote margins (migration 5352): every recent quote with what it earns, so thin quotes are caught before they are sent.

export default function QuoteMargins() {
  return <AppShell><QuoteMarginsApp /></AppShell>;
}

type Row = { id: string; quote_number: string; status: string; issue_date: string | null; total: number; customer: string | null;
  net: number; profit: number | null; margin_pct: number | null; below_target: boolean | null; lines_without_cost: number };
type List = { days: number; target_pct: number; quotes: number; below_target: number; rows: Row[] };

function QuoteMarginsApp() {
  const [days, setDays] = useState(90);
  const [data, setData] = useState<List | null>(null);
  const [error, setError] = useState('');
  const [target, setTarget] = useState('');
  const [onlyLow, setOnlyLow] = useState(false);

  const load = useCallback(async () => {
    setData(null);
    try {
      const d = await rpc<List>('crm', 'quote_margin_list', { p_days: days });
      setData(d); setTarget(String(d.target_pct)); setError('');
    } catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const saveTarget = async () => {
    try {
      await rpc('crm', 'quote_margin_target_save', { p_pct: Number(target) });
      toast.success('Target margin saved');
      load();
    } catch (err: any) { toast.error(err.message); }
  };

  const head = (
    <div className="page-head"><div>
      <h1>Quote margins</h1>
      <p className="muted">What each quote earns, from the cost of the items on it. Quotes under your target margin are marked, so you can fix the price before the customer says yes.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Quote margins didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={6} columns={6} /></div>;

  const rows = onlyLow ? data.rows.filter((r) => r.below_target) : data.rows;
  return (
    <div className="stack">
      <CrmNav />
      {head}
      <div className="row" style={{ gap: 16, flexWrap: 'wrap', alignItems: 'end' }}>
        <label>Period{' '}
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
            <option value={30}>Last 30 days</option><option value={90}>Last 90 days</option><option value={365}>Last 12 months</option>
          </select>
        </label>
        <label>Target margin %{' '}
          <input type="number" min={0} max={95} value={target} onChange={(e) => setTarget(e.target.value)} style={{ width: 80 }} />
        </label>
        <button onClick={saveTarget}>Save target</button>
        <label><input type="checkbox" checked={onlyLow} onChange={(e) => setOnlyLow(e.target.checked)} /> Only quotes under target ({data.below_target})</label>
      </div>
      {rows.length === 0 ? (
        <EmptyState title={onlyLow ? 'No quotes under target' : 'No quotes in this period'}
          line={onlyLow ? 'Every quote with a known cost meets your target margin.' : 'Quotes you create will show here with their margin.'} />
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Quote</th><th>Customer</th><th>Date</th><th>Status</th><th className="num">Before tax</th><th className="num">Profit</th><th className="num">Margin</th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.id}>
              <td><Link href={`/dashboard/crm/quote/${r.id}`}>{r.quote_number}</Link></td>
              <td>{r.customer || '—'}</td>
              <td>{r.issue_date ? formatDate(r.issue_date) : '—'}</td>
              <td>{r.status}</td>
              <td className="num">{money(r.net)}</td>
              <td className="num">{r.profit === null ? '—' : money(r.profit)}</td>
              <td className={`num${r.below_target ? ' text-danger' : ''}`}>
                {r.margin_pct === null ? <span className="muted">no cost</span> : `${r.margin_pct}%`}
                {r.lines_without_cost > 0 && r.margin_pct !== null && <div className="muted small">{r.lines_without_cost} line{r.lines_without_cost === 1 ? '' : 's'} without cost</div>}
              </td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </div>
  );
}
