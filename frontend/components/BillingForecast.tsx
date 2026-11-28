// Billing forecast (migration 1613): what running subscriptions will invoice in the coming months,
// and which ones stop billing in that window. Same rules as the billing run, nothing is written.
// Hides itself if the function is missing or errors, so the page is unchanged until the migration runs.
import Link from 'next/link';
import { EstimateBadge } from '@/components/OriginBadge';
import { useEffect, useState } from 'react';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/subscriptions.module.css';

type Forecast = {
  currency: string;
  months: { month: string; invoices: number; amount: number }[];
  total: number;
  invoices: number;
  ending: { id: string; number: string; customer_name: string | null; date: string; why: 'cancels' | 'term_ends'; mrr: number }[];
  ending_count: number;
  ending_mrr: number;
  usage_subscriptions: number;
  paused: number;
};

const WHY = { cancels: 'Set to cancel', term_ends: 'Fixed term ends' };

const monthLabel = (key: string) => {
  const [year, month] = key.split('-').map(Number);
  return new Date(year, month - 1, 1).toLocaleDateString(undefined, { month: 'short' });
};

export default function BillingForecast() {
  const [span, setSpan] = useState<'3' | '6' | '12'>('3');
  const [data, setData] = useState<Forecast | null>(null);
  const [hidden, setHidden] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Forecast>('billing', 'billing_forecast', { p_months: Number(span) })
      .then((res) => { if (live) setData(res); })
      .catch(() => { if (live) setHidden(true); });
    return () => { live = false; };
  }, [span]);

  if (hidden || !data) return null;
  const cur = data.currency;
  const notes = [
    'Before tax',
    data.usage_subscriptions > 0 ? `metered usage on ${data.usage_subscriptions} subscription${data.usage_subscriptions === 1 ? '' : 's'} is billed on top` : '',
    data.paused > 0 ? `${data.paused} paused subscription${data.paused === 1 ? ' is' : 's are'} left out` : ''
  ].filter(Boolean).join(', ');

  return (
    <section className="card" aria-labelledby="billing-forecast" style={{ display: 'grid', gap: 12 }}>
      <div className={s.panelHead}>
        <h2 id="billing-forecast" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Billing forecast <EstimateBadge /></h2>
        <span className="muted small">What your running subscriptions will invoice, from their plans, dates, coupons and credit</span>
      </div>

      <BarChart label="Expected subscription invoices by month" fmt={(n) => money(n, cur)}
        rows={data.months.map((row) => ({
          key: row.month, label: monthLabel(row.month), value: Number(row.amount),
          detail: `${row.invoices} invoice${row.invoices === 1 ? '' : 's'}`
        }))}
        summary={<><b>{money(data.total, cur)}</b> over {data.months.length} month{data.months.length === 1 ? '' : 's'} ({data.invoices} invoice{data.invoices === 1 ? '' : 's'})</>}
        toolbar={<Segmented label="Months ahead" size="sm" value={span} onChange={setSpan}
          options={[{ value: '3', label: '3 mo' }, { value: '6', label: '6 mo' }, { value: '12', label: '12 mo' }]} />} />
      <p className="muted small" style={{ margin: 0 }}>{notes}. This month includes anything already due and not billed yet.</p>

      {data.ending_count > 0 && (
        <>
          <div className={s.panelHead}>
            <h3 style={{ margin: 0, fontSize: 'var(--text-sm)' }}>Stops billing in this window</h3>
            <span className="muted small">{data.ending_count} subscription{data.ending_count === 1 ? '' : 's'}, {money(data.ending_mrr, cur)} a month</span>
          </div>
          <div className="table-wrap">
            <table>
              <thead>
                <tr><th>Customer</th><th>Why</th><th>Date</th><th className="num">MRR</th></tr>
              </thead>
              <tbody>
                {data.ending.map((row) => (
                  <tr key={row.id}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/dashboard/subscriptions/${row.id}`}>{row.customer_name || row.number}</Link>
                        <span className={s.sub}>{row.number}</span>
                      </div>
                    </td>
                    <td>{WHY[row.why] || row.why}</td>
                    <td>{formatDate(row.date)}</td>
                    <td className="num">{money(row.mrr, cur)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {data.ending_count > data.ending.length && (
            <p className="muted small" style={{ margin: 0 }}>Showing the first {data.ending.length}.</p>
          )}
        </>
      )}
    </section>
  );
}
