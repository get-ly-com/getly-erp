import { useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { IntegrationsLoading, dateTime } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Daily numbers from analytics.daily_rollup: rebuilt every night from the books (invoices, the cash,
// receivable, payable and inventory accounts, staff records and approved pay runs). Nothing is estimated.

type Day = { day: string; sales: number; invoices: number; cash_in: number; cash_out: number; ar: number; ap: number; stock_value: number; headcount: number; payroll: number | null };

const METRICS: { key: keyof Day; label: string; kind: 'flow' | 'balance'; money: boolean; payroll?: boolean }[] = [
  { key: 'sales', label: 'Invoiced (net of tax)', kind: 'flow', money: true },
  { key: 'cash_in', label: 'Cash in', kind: 'flow', money: true },
  { key: 'cash_out', label: 'Cash out', kind: 'flow', money: true },
  { key: 'ar', label: 'Customers owe you (end of day)', kind: 'balance', money: true },
  { key: 'ap', label: 'You owe suppliers (end of day)', kind: 'balance', money: true },
  { key: 'stock_value', label: 'Stock value in the books (end of day)', kind: 'balance', money: true },
  { key: 'headcount', label: 'Head count', kind: 'balance', money: false },
  { key: 'payroll', label: 'Payroll cost', kind: 'flow', money: true, payroll: true }
];

const iso = (d: Date) => d.toISOString().slice(0, 10);

export default function DailyRollupPanel() {
  const [days, setDays] = useState(90);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [off, setOff] = useState(false);
  const [metric, setMetric] = useState<keyof Day>('sales');
  const { busy, run } = useSubmit();

  const load = async (span = days) => {
    const to = new Date(Date.now() - 24 * 3600 * 1000);
    const from = new Date(to.getTime() - (span - 1) * 24 * 3600 * 1000);
    try {
      setData(await rpc('analytics', 'rollup_series', { p_from: iso(from), p_to: iso(to) }));
      setError('');
    } catch (err: any) {
      if (err?.status === 501) setOff(true);
      else setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  if (off) return <div className="card"><EmptyState compact icon="analytics" title="Not switched on yet" line="Daily numbers appear here once they are set up." /></div>;
  if (!data) return error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <IntegrationsLoading />;

  const rows: Day[] = data.days || [];
  const shown = METRICS.filter((m) => !m.payroll || data.sees_payroll);
  const m = shown.find((x) => x.key === metric) || shown[0];
  const values = rows.map((r) => Number(r[m.key] ?? 0));
  const max = Math.max(0, ...values);
  const min = Math.min(0, ...values);
  const total = values.reduce((a, b) => a + b, 0);
  const fmt = (v: number) => (m.money
    ? new Intl.NumberFormat(undefined, { style: 'currency', currency: data.currency || 'USD', maximumFractionDigits: 0 }).format(v)
    : new Intl.NumberFormat().format(v));

  const rebuild = () => run(async () => {
    try {
      await rpc('analytics', 'rollup_rebuild');
      toast.success('Daily numbers rebuilt');
      await load();
    } catch (err: any) {
      toast.error('Not rebuilt', { detail: err.message });
    }
  });

  const W = 720;
  const H = 180;
  const step = rows.length ? W / rows.length : W;
  const y = (v: number) => (max === min ? H : H - ((v - min) / (max - min)) * H);

  return (
    <div className="stack">
      <div className="page-head">
        <p className="muted" style={{ maxWidth: 720 }}>
          One row per day for the last 400 days, rebuilt every night at 02:45 UTC from your books, so a back-dated entry corrects every later day.
          Today is not included until tomorrow. {data.refreshed_at ? `Last built ${dateTime(data.refreshed_at)}.` : 'Not built yet.'}
        </p>
        {data.sees_payroll && <button disabled={busy} onClick={rebuild}>Rebuild now</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => { load(); }} />
      {rows.length === 0 ? (
        <div className="card"><EmptyState compact icon="analytics" title="No daily numbers yet" line="They are built every night once the company has books, staff or pay runs." /></div>
      ) : (
        <div className="card stack">
          <div className="form-grid">
            <label>Number
              <select value={m.key} onChange={(e) => setMetric(e.target.value as keyof Day)}>
                {shown.map((x) => <option key={x.key} value={x.key}>{x.label}</option>)}
              </select>
            </label>
            <label>Days
              <select value={days} onChange={(e) => { const n = Number(e.target.value); setDays(n); load(n); }}>
                {[30, 90, 180, 365].map((n) => <option key={n} value={n}>Last {n} days</option>)}
              </select>
            </label>
          </div>
          <p className="small">
            {m.kind === 'flow' ? `Total ${fmt(total)} over ${rows.length} days.` : `${fmt(values[values.length - 1] ?? 0)} at the end of ${rows[rows.length - 1]?.day}.`}
            {' '}Highest {fmt(max)}{min < 0 ? `, lowest ${fmt(min)}` : ''}.
          </p>
          <svg viewBox={`0 0 ${W} ${H}`} width="100%" height={H} role="img" aria-label={`${m.label}, ${rows.length} days`} preserveAspectRatio="none">
            {m.kind === 'flow'
              ? rows.map((r, i) => {
                const v = Number(r[m.key] ?? 0);
                const top = Math.min(y(v), y(0));
                return <rect key={r.day} x={i * step + step * 0.15} width={Math.max(step * 0.7, 1)} y={top} height={Math.max(Math.abs(y(0) - y(v)), v ? 1 : 0)} fill="var(--accent, #4f46e5)"><title>{`${r.day}: ${fmt(v)}`}</title></rect>;
              })
              : <polyline fill="none" stroke="var(--accent, #4f46e5)" strokeWidth={2} vectorEffect="non-scaling-stroke"
                points={rows.map((r, i) => `${i * step + step / 2},${y(Number(r[m.key] ?? 0))}`).join(' ')} />}
          </svg>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Day</th><th className="num">Invoiced</th><th className="num">Cash in</th><th className="num">Cash out</th><th className="num">Owed to you</th><th className="num">You owe</th><th className="num">Staff</th></tr></thead>
              <tbody>
                {rows.slice(-14).reverse().map((r) => {
                  const money = (v: number) => new Intl.NumberFormat(undefined, { style: 'currency', currency: data.currency || 'USD', maximumFractionDigits: 0 }).format(Number(v));
                  return (
                    <tr key={r.day}>
                      <td>{r.day}</td><td className="num">{money(r.sales)}</td><td className="num">{money(r.cash_in)}</td><td className="num">{money(r.cash_out)}</td>
                      <td className="num">{money(r.ar)}</td><td className="num">{money(r.ap)}</td><td className="num">{r.headcount}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
}
