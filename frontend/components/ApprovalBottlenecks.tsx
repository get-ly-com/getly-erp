import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Approval bottlenecks (migration 7050): approval requests still open past their limit (order exceptions from the
// approval engine, timesheets, purchase requests, contract approvals, change orders), who has them and what each one
// holds up. Expense claims have their own card (6720). Owners, admins and accountants only; for anyone else, or
// before 7050 is applied, nothing is drawn.

type Approver = { approver: string; assigned: boolean; count: number; very_late: number; oldest_days: number; avg_days: number; held: number; kinds: string[] };
type Kind = { kind: string; count: number; very_late: number; oldest_days: number; held: number; limit_days: number };
type Item = { kind: string; label: string; approver: string; waiting_days: number; limit_days: number; level: 'late' | 'very_late'; holds: string; amount: number; link: string };
type Wait = { currency: string; count: number; very_late: number; held: number; oldest_days: number; sentence: string; by_approver: Approver[]; by_kind: Kind[]; items: Item[] };

const days = (n: number) => `${n} day${n === 1 ? '' : 's'}`;

export default function ApprovalBottlenecks() {
  const [d, setD] = useState<Wait | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Wait>('analytics', 'aw7050_approval_wait').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || !d.count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const items = all ? d.items : d.items.slice(0, 6);

  return (
    <section className="card stack" id="approval-wait" aria-label="Approval bottlenecks">
      <span className="muted">Approval bottlenecks</span>
      <strong style={{ fontSize: 28, color: d.very_late ? 'var(--danger, #b42318)' : undefined }}>{d.count} waiting</strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      {d.held > 0 && <p className="muted" style={{ margin: 0 }}>About {m(d.held)} of orders, hours, purchases, contracts and change orders is on hold behind them.</p>}

      <table className="table">
        <caption className="muted" style={{ textAlign: 'left' }}>By approver</caption>
        <thead><tr><th scope="col">Approver</th><th scope="col">Waiting</th><th scope="col">Oldest</th><th scope="col">On hold</th><th scope="col">Types</th></tr></thead>
        <tbody>
          {d.by_approver.slice(0, 8).map((a) => (
            <tr key={a.approver}>
              <td>{a.approver}{!a.assigned && <span className="muted"> (no one assigned)</span>}</td>
              <td>{a.count}{a.very_late ? <span className="muted"> · {a.very_late} very late</span> : null}</td>
              <td>{days(a.oldest_days)}</td>
              <td>{m(a.held)}</td>
              <td>{a.kinds.join(', ')}</td>
            </tr>
          ))}
        </tbody>
      </table>

      <p className="muted" style={{ margin: 0 }}>
        {d.by_kind.map((k) => `${k.kind}: ${k.count} (limit ${days(k.limit_days)}, oldest ${days(k.oldest_days)})`).join(' · ')}
      </p>

      <ul className="stack" style={{ margin: 0, paddingLeft: 18 }}>
        {items.map((i) => (
          <li key={i.kind + i.label + i.approver}>
            <Link href={i.link}>{i.label}</Link>{' '}
            <span className="muted">· {i.kind} · {i.approver} · {days(i.waiting_days)}{i.level === 'very_late' ? ' (very late)' : ''}</span>
            <br />{i.holds}{i.amount > 0 ? ` · ${m(i.amount)}` : ''}
          </li>
        ))}
      </ul>
      {d.items.length > 6 && (
        <button type="button" className="btn" onClick={() => setAll((v) => !v)}>{all ? 'Show fewer' : `Show all ${d.items.length}`}</button>
      )}
      <p className="muted" style={{ margin: 0 }}>Expense claims waiting are on the expense claim delay card.</p>
    </section>
  );
}
