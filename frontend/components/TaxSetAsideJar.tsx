import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';
import { formatDate } from '@/lib/api';

// Tax set-aside jar (migration 5780): VAT / sales tax owed since the last filed return plus an income tax estimate,
// set against the cash in the bank, with the amount to keep back each day. Owners, admins and accountants only; for
// anyone else, before 5780 is applied, or when the company has nothing taxable set up, nothing is drawn.

type Jar = {
  currency: string; tax_name: string; status: 'none' | 'nothing_owed' | 'short' | 'covered'; sentence: string;
  vat: { from: string; never_filed: boolean; last_filed_to: string | null; output: number; input: number; net: number; owed: number; active: boolean; available: boolean };
  income_tax: { rate: number | null; fiscal_year_start: string; profit: number; losses_used: number; estimate: number; paid: number; owed: number };
  total_owed: number; cash: number; shortfall: number; cash_cover_pct: number | null;
  per_day_keep: number; catch_up_per_day: number | null;
  next_due: { title: string; due_on: string; days_left: number } | null;
};

export default function TaxSetAsideJar({ tenant }: { tenant?: string }) {
  const [j, setJ] = useState<Jar | null>(null);

  useEffect(() => {
    let live = true;
    setJ(null);
    rpc<Jar>('analytics', 'tax_jar').then((d) => live && setJ(d)).catch(() => live && setJ(null));
    return () => { live = false; };
  }, [tenant]);

  if (!j || j.status === 'none') return null;
  const m = (v: number) => compactMoney(Number(v) || 0, j.currency);
  const short = j.status === 'short';
  const pct = Math.round(j.cash_cover_pct ?? 100);
  const n = j.next_due;

  return (
    <section className="card stack" id="tax-jar" aria-label="Tax set-aside jar" role={short ? 'alert' : undefined}
      style={short ? { borderColor: 'var(--danger, #b42318)' } : undefined}>
      <span><NewTag /><span className="muted">Tax set-aside jar</span></span>
      <strong style={{ fontSize: 28, color: short ? 'var(--danger, #b42318)' : undefined }}>{m(j.total_owed)} owed</strong>
      <span className="muted" style={{ margin: 0 }}>
        {n ? `Next date: ${n.title}, ${formatDate(n.due_on)}${n.days_left < 0 ? ` (${-n.days_left} days late)` : n.days_left === 0 ? ' (today)' : ` (in ${n.days_left} days)`}` : 'No open tax date on file'}
      </span>
      {j.total_owed > 0 && (
        <div role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct} aria-label="Share of the tax owed that your cash covers"
          style={{ height: 8, borderRadius: 4, background: 'var(--border, #e4e7ec)', overflow: 'hidden' }}>
          <div style={{ width: `${Math.min(100, pct)}%`, height: '100%', background: short ? 'var(--warn, #b54708)' : 'var(--ok, #067647)' }} />
        </div>
      )}
      <p style={{ margin: 0 }}>{j.sentence}</p>
      <ul className="muted" style={{ margin: 0 }}>
        {j.vat.available && (
          <li>
            {j.tax_name}: {m(j.vat.owed)} ({m(j.vat.output)} charged less {m(j.vat.input)} paid on purchases, {j.vat.never_filed ? 'since ' : 'since the last filed return, from '}{formatDate(j.vat.from)})
          </li>
        )}
        {j.income_tax.rate != null
          ? <li>Income tax estimate: {m(j.income_tax.owed)} ({j.income_tax.rate}% of {m(Math.max(j.income_tax.profit - j.income_tax.losses_used, 0))} profit this year{j.income_tax.paid > 0 ? `, ${m(j.income_tax.paid)} already paid` : ''})</li>
          : <li>Income tax: not estimated, no corporate tax rate is set</li>}
        <li>Cash in the bank: {m(j.cash)}</li>
        {j.per_day_keep > 0 && <li>Keep back about {m(j.per_day_keep)} a day from your takings</li>}
        {j.catch_up_per_day != null && j.catch_up_per_day > 0 && <li>To close the gap by the due date, add {m(j.catch_up_per_day)} a day</li>}
      </ul>
      <p className="muted" style={{ margin: 0 }}>An estimate from your books, not a tax return. Check the figures with your accountant before paying.</p>
    </section>
  );
}
