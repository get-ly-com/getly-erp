import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Promise graph (5510): the other side of Promise Keeper. Supplier bills and the next pay day, each checked
// against the 13-week cash forecast, plus the customer promises whose money other promises depend on.
// Hides until 5510 is applied.

type Out = { side: 'supplier' | 'staff'; kind: string; id: string | null; ref: string; what: string; who: string | null;
  due: string; days_left: number; state: 'late' | 'today' | 'soon'; amount: number; link: string; estimate: boolean;
  cash_on_day: number; at_risk: boolean };
type Cust = { kind: string; id: string; what: string; customer: string | null; due: string; amount: number | null; link: string;
  breaks: { what: string; due: string; amount: number; side: string }[] };
type Graph = { days: number; currency: string; suppliers: Out[]; staff: Out[]; customers: Cust[];
  summary: { customer_late: number; supplier_late: number; at_risk: number; chains: number } };

function when(o: Out) {
  if (o.state === 'today') return 'Today';
  if (o.state === 'late') return `${-o.days_left} day${o.days_left === -1 ? '' : 's'} late`;
  return `In ${o.days_left} day${o.days_left === 1 ? '' : 's'}`;
}

export default function PromiseGraph({ days }: { days: number }) {
  const [g, setG] = useState<Graph | null>(null);
  useEffect(() => { rpc<Graph>('analytics', 'promise_graph', { p_days: Math.max(days, 30) }).then(setG).catch(() => setG(null)); }, [days]);
  if (!g) return null;

  const out = [...g.staff, ...g.suppliers].sort((a, b) => a.due.localeCompare(b.due));
  const chains = g.customers.filter((c) => c.breaks.length > 0);
  const s = g.summary;

  return (
    <section className="card" id="graph">
      <h3 style={{ marginTop: 0 }}><NewTag />What you promised others</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        Supplier bills and pay day, checked against your cash forecast. A promise is at risk when the forecast says cash on that day is below zero.
      </p>
      <p className="small">
        <b className={s.at_risk > 0 ? 'text-danger' : ''}>{s.at_risk}</b> at risk ·{' '}
        <b className={s.supplier_late > 0 ? 'text-danger' : ''}>{s.supplier_late}</b> supplier bill{s.supplier_late === 1 ? '' : 's'} late ·{' '}
        <b>{s.chains}</b> customer promise{s.chains === 1 ? '' : 's'} others depend on
      </p>

      {chains.length > 0 && (
        <div className="stack" style={{ gap: 6, marginBottom: 12 }}>
          {chains.map((c) => (
            <div key={`${c.kind}-${c.id}`} className="card" style={{ borderColor: 'var(--warn)' }}>
              <div><b><Link href={c.link}>{c.what}</Link></b>{c.customer ? ` for ${c.customer}` : ''}, due {formatDate(c.due)}
                {c.amount != null && <> · {money(c.amount, g.currency)}</>}</div>
              <div className="small muted">If this money comes 14 days late, cash goes below zero for:{' '}
                {c.breaks.map((b) => `${b.what} on ${formatDate(b.due)} (${money(b.amount, g.currency)})`).join(', ')}</div>
            </div>
          ))}
        </div>
      )}

      {out.length === 0 ? <p className="muted">No supplier bills or pay day in the next {Math.max(days, 30)} days.</p> : (
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>Promise</th><th>To</th><th>Date</th><th className="num">Amount</th><th className="num">Cash that day</th></tr></thead>
          <tbody>{out.map((o) => (
            <tr key={`${o.kind}-${o.id ?? 'est'}-${o.due}`}>
              <td>{o.state === 'soon' ? when(o) : <span className={`badge ${o.state === 'late' ? 'failed' : 'pending'}`}>{when(o)}</span>}</td>
              <td><Link href={o.link}>{o.what}</Link><div className="muted small">{o.ref}{o.estimate ? ' · estimated from past runs' : ''}</div></td>
              <td>{o.side === 'staff' ? 'Staff' : o.who || <span className="muted">—</span>}</td>
              <td>{formatDate(o.due)}</td>
              <td className="num">{money(o.amount, g.currency)}</td>
              <td className="num">{o.at_risk ? <span className="badge failed">{money(o.cash_on_day, g.currency)}</span> : money(o.cash_on_day, g.currency)}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}
