// "Did the reminder wording work?" (migration 1605): the company's own sent invoice
// reminders and whether a payment came in afterwards. Plain counts, no predictions.
// Hides itself if the function is missing or nothing has been sent yet.
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

type Counts = { sent: number; paid_7: number; paid_30: number };
type Step = { step: string; label: string; since: Counts; before: Counts };
type Result = { days: number; changed_at: string | null; steps: Step[] };

const pct = (n: number, of: number) => (of ? `${Math.round((n * 100) / of)}%` : '—');
const cell = (c: Counts, k: 'paid_7' | 'paid_30') => (c.sent ? `${c[k]} (${pct(c[k], c.sent)})` : '—');
const add = (a: Counts, b: Counts): Counts => ({ sent: a.sent + b.sent, paid_7: a.paid_7 + b.paid_7, paid_30: a.paid_30 + b.paid_30 });

export default function ReminderResults() {
  const [data, setData] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Result>('core', 'reminder_results').then((r) => { if (live) setData(r); }).catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, []);

  if (!data || !data.steps?.length) return null;
  const changed = data.changed_at ? new Date(data.changed_at).toLocaleDateString() : null;
  const split = !!changed && data.steps.some((s) => s.since.sent) && data.steps.some((s) => s.before.sent);

  return (
    <section className="card" aria-label="Invoice reminder results">
      <div>
        <h2>Invoice reminders: did they get paid?</h2>
        <p className="muted small">
          Reminders sent in the last {data.days} days and how many invoices got a payment within 7 and 30 days of each one.
          {changed
            ? ` You last changed your reminder wording on ${changed}${split ? ', so the numbers are split at that date.' : '.'}`
            : ' Save your own wording for the Accounting reminder emails on this page, then compare here.'}
        </p>
      </div>
      <div className="table-wrap">
        <table className="table">
          <thead>
            {split ? (
              <>
                <tr>
                  <th rowSpan={2} scope="col">Reminder</th>
                  <th colSpan={3} scope="colgroup">Before {changed}</th>
                  <th colSpan={3} scope="colgroup">Since {changed}</th>
                </tr>
                <tr>
                  {['Sent', 'Paid in 7 days', 'Paid in 30 days', 'Sent', 'Paid in 7 days', 'Paid in 30 days'].map((h, i) => <th key={i} scope="col" className="num">{h}</th>)}
                </tr>
              </>
            ) : (
              <tr>
                <th scope="col">Reminder</th>
                <th scope="col" className="num">Sent</th>
                <th scope="col" className="num">Paid in 7 days</th>
                <th scope="col" className="num">Paid in 30 days</th>
              </tr>
            )}
          </thead>
          <tbody>
            {data.steps.map((s) => {
              const all = add(s.before, s.since);
              return (
                <tr key={s.step}>
                  <td>{s.label}</td>
                  {split ? (
                    <>
                      <td className="num">{s.before.sent}</td>
                      <td className="num">{cell(s.before, 'paid_7')}</td>
                      <td className="num">{cell(s.before, 'paid_30')}</td>
                      <td className="num">{s.since.sent}</td>
                      <td className="num">{cell(s.since, 'paid_7')}</td>
                      <td className="num">{cell(s.since, 'paid_30')}</td>
                    </>
                  ) : (
                    <>
                      <td className="num">{all.sent}</td>
                      <td className="num">{cell(all, 'paid_7')}</td>
                      <td className="num">{cell(all, 'paid_30')}</td>
                    </>
                  )}
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <p className="small muted">
        A payment counts when it is recorded on or after the day the reminder went out. Small numbers can swing a lot, so give a change a few weeks.
        {' '}<Link href="/dashboard/accounting/reminders">Reminder settings</Link>
      </p>
    </section>
  );
}
