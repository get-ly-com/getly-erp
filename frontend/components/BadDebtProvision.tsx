import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Bad debt provision (migration 6500): expected loss on what customers owe, by age, from the company's own write-off history,
// against the allowance in the books. Owners, admins and accountants only; for anyone else, or before 6500 is applied, nothing is drawn.

type Bucket = {
  min_days: number; label: string; invoices: number; owed: number; rate: number; rate_now: number;
  basis: 'history' | 'thin_history'; sample_invoices: number; provision: number;
};
type Provision = {
  currency: string; status: 'ok' | 'under' | 'over' | 'no_receivables'; sentence: string;
  receivables: number; provision_needed: number; provision_at_your_rates: number; allowance_booked: number; to_book: number;
  write_offs_last_2y: number; buckets: Bucket[]; customers: { customer: string; owed: number; oldest_days: number; provision: number }[];
};

export default function BadDebtProvision({ tenant }: { tenant: string }) {
  const [p, setP] = useState<Provision | null>(null);

  useEffect(() => {
    let live = true;
    setP(null);
    rpc<Provision>('analytics', 'bad_debt_provision').then((d) => live && setP(d)).catch(() => live && setP(null));
    return () => { live = false; };
  }, [tenant]);

  if (!p || p.status === 'no_receivables') return null;
  const m = (v: number) => compactMoney(Number(v) || 0, p.currency);
  const pct = (r: number) => `${Math.round(Number(r) * 1000) / 10}%`;
  const short = p.status === 'under';
  const rows = p.buckets.filter((b) => Number(b.owed) > 0);

  return (
    <section className="card stack" id="bad-debt" aria-label="Bad debt provision">
      <span><NewTag /><span className="muted">Bad debt provision</span></span>
      <strong style={{ fontSize: 28, color: short ? 'var(--danger, #b42318)' : undefined }}>
        {short ? `${m(p.to_book)} more to set aside` : m(p.provision_needed)}
      </strong>
      <span className="muted" style={{ margin: 0 }}>
        {short ? 'Provision still to book' : p.status === 'over' ? 'Provision needed (your allowance is more than enough)' : 'Provision needed (your allowance covers it)'}
      </span>
      <p style={{ margin: 0 }}>{p.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Needed {m(p.provision_needed)} · In your books {m(p.allowance_booked)} · At your saved loss rates {m(p.provision_at_your_rates)}
      </p>
      {!!rows.length && (
        <table className="table" aria-label="Provision by age">
          <thead><tr><th>Age</th><th>Owed</th><th>Loss rate</th><th>Provision</th></tr></thead>
          <tbody>
            {rows.map((b) => (
              <tr key={b.min_days}>
                <td>{b.label}</td>
                <td>{m(b.owed)}</td>
                <td>{pct(b.rate)}{b.basis === 'thin_history' ? ' (saved rate, too little history)' : ` (from ${b.sample_invoices} invoices)`}</td>
                <td>{m(b.provision)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {!!p.customers.length && (
        <p className="muted" style={{ margin: 0 }}>
          Biggest exposure: {p.customers.slice(0, 3).map((c) => `${c.customer} ${m(c.provision)}`).join(', ')}
        </p>
      )}
    </section>
  );
}
