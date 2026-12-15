import { useEffect, useState } from 'react';
import Link from 'next/link';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function CostCenterProfit() {
  return <AppShell><ProfitApp /></AppShell>;
}

type Center = {
  id: string; code: string; name: string; parent_id: string | null; depth: number; path: string; is_active: boolean;
  children: number; own_revenue: number; own_cost: number; revenue: number; cost: number; profit: number;
  margin_pct: number | null; cost_share_pct: number | null; status: string; why: string;
};
type Data = { currency: string; from: string; to: string; untagged: { revenue: number; cost: number }; centers: Center[] };

const TONE: Record<string, string> = { healthy: 'good', thin: 'warn', loss: 'danger', 'cost only': 'accent', quiet: '' };
const LABEL: Record<string, string> = { healthy: 'Healthy', thin: 'Thin margin', loss: 'Loss', 'cost only': 'Cost only', quiet: 'Nothing posted' };

function ProfitApp() {
  const [from, setFrom] = useState(`${today().slice(0, 4)}-01-01`);
  const [to, setTo] = useState(today());
  const [view, setView] = useState<'rolled' | 'own'>('rolled');
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [open, setOpen] = useState<string | null>(null);

  const load = async () => {
    setLoading(true);
    try {
      setData(await rpc<Data>('accounting', 'cost_center_profit', { p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };
  useEffect(() => { load(); }, [from, to]); // eslint-disable-line react-hooks/exhaustive-deps

  const cur = data?.currency;
  const rows = data?.centers || [];
  const tops = rows.filter((c) => !c.parent_id);
  const total = tops.reduce((acc, c) => ({ revenue: acc.revenue + c.revenue, cost: acc.cost + c.cost }), { revenue: 0, cost: 0 });
  const losing = rows.filter((c) => c.status === 'loss').length;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cost center profit"
        line="Income, costs and profit for each branch or department. Rolled up adds in every center below it, so a region shows its branches together." />

      <div className="card">
        <div className="form-grid">
          <label>From<input type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} /></label>
          <div>
            <Segmented label="Figures" value={view} onChange={setView} options={[
              { value: 'rolled', label: 'Rolled up' }, { value: 'own', label: 'This center only' }]} />
          </div>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {loading && !data ? <SkeletonTable rows={5} columns={6} /> : rows.length === 0 ? (
        <div className="card">
          <EmptyState icon="company" title="No cost centers yet" line="Add cost centers and tag your invoices, bills and journal lines with them to see profit for each."
            action={{ label: 'Go to cost centers', onClick: () => { window.location.href = '/dashboard/accounting/cost-centers'; } }} />
        </div>
      ) : data && (
        <>
          <div className="card">
            <p>
              Top-level centers earned <strong>{money(total.revenue, cur)}</strong> and spent <strong>{money(total.cost, cur)}</strong>,
              leaving <strong>{money(total.revenue - total.cost, cur)}</strong>.
              {losing > 0 && <> {losing} center{losing === 1 ? ' is' : 's are'} making a loss.</>}
            </p>
            {(data.untagged.revenue !== 0 || data.untagged.cost !== 0) && (
              <p className="muted">
                Not tagged to any center: income {money(data.untagged.revenue, cur)}, costs {money(data.untagged.cost, cur)}.
                Shared costs can be spread over centers under <Link href="/dashboard/accounting/allocations">Allocations</Link>.
              </p>
            )}
          </div>

          <div className="card table-wrap" aria-live="polite">
            <table>
              <thead>
                <tr><th>Cost center</th><th className="num">Income</th><th className="num">Costs</th><th className="num">Profit</th>
                  <th className="num">Margin</th><th className="num">Share of costs</th><th>Status</th><th /></tr>
              </thead>
              <tbody>
                {rows.map((c) => {
                  const rev = view === 'rolled' ? c.revenue : c.own_revenue;
                  const cost = view === 'rolled' ? c.cost : c.own_cost;
                  const margin = rev > 0 ? Math.round((1000 * (rev - cost)) / rev) / 10 : null;
                  return [
                    <tr key={c.id}>
                      <td className="wrap" style={{ paddingLeft: `${0.75 + c.depth * 1.25}rem` }}>
                        <strong>{c.code}</strong> {c.name}{!c.is_active && <span className="muted"> (inactive)</span>}
                        {c.children > 0 && <div className="muted">{c.children} below</div>}
                      </td>
                      <td className="num">{money(rev, cur)}</td>
                      <td className="num">{money(cost, cur)}</td>
                      <td className={`num ${rev - cost < 0 ? 'negative' : ''}`}>{money(rev - cost, cur)}</td>
                      <td className="num">{margin === null ? '-' : `${margin}%`}</td>
                      <td className="num">{c.cost_share_pct === null ? '-' : `${c.cost_share_pct}%`}</td>
                      <td><span className={`badge ${TONE[c.status] || ''}`}>{LABEL[c.status] || c.status}</span></td>
                      <td><button className="small" aria-expanded={open === c.id} onClick={() => setOpen(open === c.id ? null : c.id)}>Why?</button></td>
                    </tr>,
                    open === c.id && (
                      <tr key={`${c.id}-why`}><td colSpan={8} className="wrap muted">{c.why} Status and share of costs use the rolled-up figures.</td></tr>
                    )
                  ];
                })}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}
