import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Credit note ratio (migration 6640): credit notes as a share of sales over 90 days, by issuing person and by customer,
// with the ones far above the company average marked. Owners, admins and accountants only; for anyone else, when there
// are no credit notes, or before 6640 is applied, nothing is drawn.

type Row = { label: string; notes: number; credits: number; sales: number; ratio_pct: number | null; times_avg: number | null; flagged: boolean };
type Ratio = {
  currency: string; days: number; sales: number; credits: number; notes: number; ratio_pct: number | null;
  flagged: number; users: Row[]; customers: Row[]; sentence: string;
};

function List({ title, rows, money }: { title: string; rows: Row[]; money: (v: number) => string }) {
  const shown = rows.filter((r) => r.ratio_pct != null).slice(0, 5);
  if (!shown.length) return null;
  return (
    <div>
      <span className="muted">{title}</span>
      <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
        {shown.map((r) => (
          <li key={r.label} style={{ color: r.flagged ? 'var(--danger, #b42318)' : undefined }}>
            <strong>{r.label}</strong>: {r.ratio_pct}% ({money(r.credits)} of {money(r.sales)}, {r.notes} credit note{r.notes === 1 ? '' : 's'})
            {r.flagged && r.times_avg != null ? ` · ${r.times_avg}x the company average` : ''}
          </li>
        ))}
      </ul>
    </div>
  );
}

export default function CreditNoteRatio({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Ratio | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Ratio>('analytics', 'credit_note_ratio').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || d.notes === 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);

  return (
    <section className="card stack" id="credit-note-ratio" aria-label="Credit note ratio">
      <span><NewTag /><span className="muted">Credit note ratio, last {d.days} days</span></span>
      <strong style={{ fontSize: 28, color: d.flagged > 0 ? 'var(--danger, #b42318)' : undefined }}>
        {d.ratio_pct != null ? `${d.ratio_pct}%` : 'n/a'}
      </strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      <List title="By person who issued them" rows={d.users} money={m} />
      <List title="By customer" rows={d.customers} money={m} />
    </section>
  );
}
