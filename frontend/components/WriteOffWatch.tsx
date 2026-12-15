import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Write-off Watch (migration 6920): customer balances and stock written off in the last 90 days, by person and pattern,
// with the total lost. Owners, admins and accountants only; for anyone else, or before 6920 is applied, nothing is drawn.

type Person = {
  user: string; count: number; total: number; share_pct: number | null; balances: number; small: number; stock: number;
  month_end: number; no_reason: number; flags: ('small_habit' | 'month_end' | 'no_reason' | 'concentrated')[];
};
type Repeat = { count: number; total: number; customer?: string; item?: string };
type Watch = {
  currency: string; days: number; total: number; balances: number; stock: number; count: number; small_count: number;
  previous_total: number; change_pct: number | null; flagged_people: number; sentence: string;
  by_user: Person[]; repeat_customers: Repeat[]; repeat_items: Repeat[];
};

const FLAG: Record<Person['flags'][number], string> = {
  small_habit: 'many small balances',
  month_end: 'mostly at month end',
  no_reason: 'stock removed with no reason',
  concentrated: 'most of the value',
};

export default function WriteOffWatch() {
  const [w, setW] = useState<Watch | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Watch>('analytics', 'write_off_watch').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, []);

  if (!w || !w.count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);
  const up = w.change_pct != null && w.change_pct > 0;

  return (
    <section className="card stack" id="write-offs" aria-label="Write-off watch">
      <span className="muted">Write-off watch · last {w.days} days</span>
      <strong style={{ fontSize: 28, color: w.flagged_people ? 'var(--danger, #b42318)' : undefined }}>{m(w.total)} lost</strong>
      <span className="muted" style={{ margin: 0 }}>
        Balances {m(w.balances)} · Stock {m(w.stock)}
        {w.change_pct != null ? ` · ${up ? 'up' : 'down'} ${Math.abs(w.change_pct)}% on the ${w.days} days before` : ''}
      </span>
      <p style={{ margin: 0 }}>{w.sentence}</p>
      {!!w.by_user.length && (
        <table className="table">
          <thead><tr><th>Who</th><th className="num">Write-offs</th><th className="num">Value</th><th>Pattern</th></tr></thead>
          <tbody>
            {w.by_user.slice(0, 6).map((p) => (
              <tr key={p.user}>
                <td>{p.user}</td>
                <td className="num">{p.count}</td>
                <td className="num">{m(p.total)}</td>
                <td>{p.flags.length ? p.flags.map((f) => FLAG[f]).join(', ') : <span className="muted">none</span>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {!!w.repeat_customers.length && (
        <p className="muted" style={{ margin: 0 }}>
          Customers written off more than once: {w.repeat_customers.slice(0, 4).map((c) => `${c.customer} (${c.count}, ${m(c.total)})`).join(', ')}
        </p>
      )}
      {!!w.repeat_items.length && (
        <p className="muted" style={{ margin: 0 }}>
          Items written off again and again: {w.repeat_items.slice(0, 4).map((i) => `${i.item} (${i.count}, ${m(i.total)})`).join(', ')}
        </p>
      )}
      <p className="muted" style={{ margin: 0 }}>A pattern is a reason to look, not proof.</p>
    </section>
  );
}
