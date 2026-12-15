import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Unbilled work finder (migration 5960): finished jobs, approved project time, delivered goods and accepted quotes
// that have no live invoice, with value, age and a link to where the invoice is made. Rules only, no AI.
// Owners, admins and accountants only; hides itself before 5960 is applied, for anyone else, or when nothing is waiting.

type Item = {
  kind: 'job' | 'time' | 'delivery' | 'quote'; id: string; ref: string; customer: string; done_on: string;
  value: number | null; age_days: number; late: boolean; link: string; detail: string | null;
};
type Kind = { kind: string; label: string; count: number; value: number; oldest_days: number };
type Result = {
  currency: string; days: number; total: number; count: number; late_total: number; late_count: number;
  no_rate_count: number; sentence: string; by_kind: Kind[]; items: Item[];
};

const ACTION: Record<Item['kind'], string> = { job: 'Invoice the job', time: 'Invoice the time', delivery: 'Invoice the delivery', quote: 'Invoice the quote' };
const SHOWN = 8;

export default function UnbilledWork({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Result | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'unbilled_work').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || (r.count === 0 && r.no_rate_count === 0)) return null;
  const m = (v: number | null) => (v == null ? 'No rate' : compactMoney(Number(v) || 0, r.currency));
  const rows = all ? r.items : r.items.slice(0, SHOWN);

  return (
    <section className="card stack" id="unbilled" aria-label="Unbilled work">
      <span><NewTag /><span className="muted">Unbilled work</span></span>
      <strong style={{ fontSize: 28, color: r.late_count > 0 ? 'var(--warn, #b54708)' : undefined }}>{m(r.total)}</strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        {r.by_kind.map((k) => `${k.label}: ${k.count} (${m(k.value)}, oldest ${k.oldest_days} days)`).join(' · ')}
      </p>
      <div style={{ overflowX: 'auto' }}>
        <table className="table">
          <thead><tr><th>Work</th><th>Customer</th><th style={{ textAlign: 'right' }}>Value</th><th style={{ textAlign: 'right' }}>Age</th><th /></tr></thead>
          <tbody>
            {rows.map((i) => (
              <tr key={`${i.kind}-${i.id}`}>
                <td>{i.ref}{i.detail && <div className="muted">{i.detail}</div>}</td>
                <td>{i.customer}</td>
                <td style={{ textAlign: 'right' }}>{m(i.value)}</td>
                <td style={{ textAlign: 'right', color: i.late ? 'var(--danger, #b42318)' : undefined }}>{i.age_days} d</td>
                <td><Link href={i.link}>{ACTION[i.kind]}</Link></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {r.items.length > SHOWN && (
        <button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${r.items.length}`}</button>
      )}
    </section>
  );
}
