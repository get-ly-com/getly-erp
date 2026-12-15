import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';
import { formatDate } from '@/lib/api';

// Deferred revenue release (migration 6790): invoices that cover more than a month of service but were booked fully as
// revenue on the invoice date, what should still be deferred today and the monthly release schedule.
// A suggestion only: nothing is posted. The existing Revenue schedules page does the posting.
// Owners, admins and accountants only; for anyone else, before 6790 is applied, or when nothing is found, nothing is drawn.

type Item = {
  invoice_id: string; invoice_number: string; customer: string; invoice_date: string; what: string;
  basis: 'service_dates' | 'description'; service_start: string; months: number; revenue: number; earned: number;
  deferred: number; monthly: number; months_earned: number; releases_from: string; ends: string;
};
type Release = {
  currency: string; count: number; invoices: number; booked: number; earned: number; deferred: number;
  items: Item[]; more: number; schedule: { month: string; amount: number }[]; later: number; sentence: string; link: string;
};

const monthLabel = (d: string) => new Date(d + 'T00:00:00Z').toLocaleDateString('en-GB', { month: 'short', year: 'numeric', timeZone: 'UTC' });

export default function DeferredRevenueRelease({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Release | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Release>('analytics', 'deferred_revenue_release').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || !r.count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const peak = Math.max(...r.schedule.map((s) => Number(s.amount)), 1);

  return (
    <section className="card stack" id="deferred-revenue" aria-label="Deferred revenue release">
      <span><NewTag /><span className="muted">Deferred revenue release</span></span>
      <strong style={{ fontSize: 28 }}>{m(r.deferred)}</strong>
      <span className="muted" style={{ margin: 0 }}>
        still to defer today, from {r.invoices} {r.invoices === 1 ? 'invoice' : 'invoices'} booked fully as revenue on the invoice date
      </span>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Booked {m(r.booked)}, of which {m(r.earned)} is already earned by now. This is a suggestion: nothing has been posted.
        To act on an invoice, create its schedule on <Link href={r.link}>Revenue schedules</Link>.
      </p>

      {!!r.schedule.length && (
        <div className="table-wrap">
          <table aria-label="Monthly release schedule">
            <caption className="muted" style={{ textAlign: 'left' }}>Release schedule, next months</caption>
            <thead><tr><th>Month</th><th style={{ textAlign: 'right' }}>Release</th><th aria-hidden="true" /></tr></thead>
            <tbody>
              {r.schedule.map((s) => (
                <tr key={s.month}>
                  <td>{monthLabel(s.month)}</td>
                  <td style={{ textAlign: 'right' }}>{m(s.amount)}</td>
                  <td style={{ width: '40%' }} aria-hidden="true">
                    <div style={{ height: 6, borderRadius: 3, width: `${Math.max(2, (100 * Number(s.amount)) / peak)}%`, background: 'var(--accent, #2563eb)' }} />
                  </td>
                </tr>
              ))}
              {r.later > 0 && <tr><td>Later</td><td style={{ textAlign: 'right' }}>{m(r.later)}</td><td /></tr>}
            </tbody>
          </table>
        </div>
      )}

      <div className="table-wrap">
        <table aria-label="Invoices that look booked too early">
          <caption className="muted" style={{ textAlign: 'left' }}>Largest first</caption>
          <thead><tr><th>Invoice</th><th>Why</th><th style={{ textAlign: 'right' }}>Still to defer</th><th>Released from</th></tr></thead>
          <tbody>
            {r.items.map((i) => (
              <tr key={`${i.invoice_id}-${i.what}`}>
                <td>{i.invoice_number}<div className="muted">{i.customer}, {formatDate(i.invoice_date)}</div></td>
                <td>
                  {i.basis === 'service_dates' ? `Service dates: ${i.months} months from ${formatDate(i.service_start)}` : `"${i.what}": ${i.months} months`}
                </td>
                <td style={{ textAlign: 'right' }}>{m(i.deferred)}<div className="muted">of {m(i.revenue)}, {m(i.monthly)} a month</div></td>
                <td>{monthLabel(i.releases_from)}<div className="muted">to {monthLabel(i.ends)}</div></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {r.more > 0 && <p className="muted" style={{ margin: 0 }}>and {r.more} more.</p>}
      <p className="muted" style={{ margin: 0 }}>
        How it is found: a subscription invoice with service dates longer than a month, or an invoice line that names a term
        (annual, quarterly, 12 months, 2-year...) together with a service (subscription, licence, support, membership, hosting...).
        The service is taken to start on the invoice date, and each month is earned once it has passed.
      </p>
    </section>
  );
}
