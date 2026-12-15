import NewTag from '@/components/NewTag';
// Invoice number gaps (migration 6010): missing, duplicate and out-of-order document numbers, and voids with no reason,
// for invoices, credit notes and till/shop receipts, on the Tax returns page. Owners, admins and accountants only;
// for anyone else, or before 6010 is applied, nothing is drawn.
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

type Near = { number: string; date: string; party?: string | null; id?: string };
type Gap = { doc_type: string; missing: string; count: number; before: Near; after: Near; status: 'explained' | 'review' | 'unexplained'; explanation: string };
type Dup = { doc_type: string; docs: { number: string; date: string; party?: string | null; amount: number; id: string }[] };
type Late = { doc_type: string; number: string; date: string; days_back: number; explanation: string };
type Void = { doc_type: string; number: string; date: string; party?: string | null; id: string; explanation: string };
type Result = {
  status: 'clean' | 'attention' | 'empty'; days: number;
  counts: { gaps_unexplained: number; gaps_review: number; gaps_explained: number; duplicates: number; out_of_order: number; voided_no_reason: number; documents: number; unread_numbers: number };
  gaps: Gap[]; duplicates: Dup[]; out_of_order: Late[]; voids: Void[];
};

const TYPE: Record<string, string> = { invoice: 'Invoice', credit_note: 'Credit note', receipt: 'Till or shop receipt' };
const BADGE: Record<Gap['status'], [string, string]> = { unexplained: ['overdue', 'No explanation'], review: ['pending', 'Look again'], explained: ['approved', 'Explained'] };

export default function InvoiceGaps({ tenant }: { tenant?: string }) {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'invoice_gaps').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || !r.counts || r.status === 'empty') return null;
  const c = r.counts;
  const open = c.gaps_unexplained + c.gaps_review + c.duplicates + c.out_of_order + c.voided_no_reason;
  const gaps = r.gaps.filter((g) => g.status !== 'explained');
  const explained = r.gaps.filter((g) => g.status === 'explained');
  const docLink = (id?: string, text?: string) => (id ? <Link href={`/dashboard/accounting/invoice/${id}`}>{text}</Link> : <>{text}</>);

  return (
    <section className="card stack" id="invoice-gaps" aria-label="Invoice number gaps">
      <h3 style={{ marginTop: 0 }}><NewTag />
        Invoice numbers{' '}
        <span className="muted small">
          {open ? `${open} to look at` : 'No gaps, duplicates or out-of-order dates'} in the last {r.days} days. Auditors read numbers in order.
        </span>
      </h3>
      {gaps.length > 0 && (
        <div>
          <strong>Missing numbers</strong>
          <ul style={{ listStyle: 'none', padding: 0, margin: '6px 0 0', display: 'grid', gap: 10 }}>
            {gaps.map((g, i) => (
              <li key={`${g.doc_type}-${g.missing}-${i}`} style={{ display: 'grid', gap: 2 }}>
                <span>
                  <span className={`badge ${BADGE[g.status][0]}`}>{BADGE[g.status][1]}</span>{' '}
                  {TYPE[g.doc_type] || g.doc_type} <strong>{g.missing}</strong> {g.count > 1 ? `(${g.count} numbers)` : ''} is missing between{' '}
                  {docLink(g.before.id, g.before.number)} and {g.after.number}
                </span>
                <span className="small">{g.explanation}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {c.duplicates > 0 && (
        <div>
          <strong>Same number, written two ways</strong>
          <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>
            {r.duplicates.map((d, i) => (
              <li key={i}>
                {TYPE[d.doc_type] || d.doc_type}s{' '}
                {d.docs.map((x, j) => (
                  <span key={x.id}>{j > 0 ? ' and ' : ''}{docLink(d.doc_type === 'invoice' ? x.id : undefined, x.number)} ({formatDate(x.date)}{x.party ? `, ${x.party}` : ''})</span>
                ))}
              </li>
            ))}
          </ul>
        </div>
      )}
      {c.out_of_order > 0 && (
        <div>
          <strong>Out of date order</strong>
          <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>
            {r.out_of_order.map((o, i) => <li key={`${o.number}-${i}`}>{TYPE[o.doc_type] || o.doc_type} {o.number}: {o.explanation}</li>)}
          </ul>
        </div>
      )}
      {c.voided_no_reason > 0 && (
        <div>
          <strong>Voided or cancelled with no reason</strong>
          <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>
            {r.voids.map((v, i) => (
              <li key={`${v.number}-${i}`}>{TYPE[v.doc_type] || v.doc_type} {docLink(v.doc_type === 'invoice' ? v.id : undefined, v.number)} ({formatDate(v.date)}): {v.explanation}</li>
            ))}
          </ul>
        </div>
      )}
      {explained.length > 0 && (
        <details>
          <summary className="small">{explained.length} gap{explained.length === 1 ? '' : 's'} with a record of deletion</summary>
          <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>
            {explained.map((g, i) => <li key={`${g.missing}-${i}`}>{TYPE[g.doc_type] || g.doc_type} {g.missing}: {g.explanation}</li>)}
          </ul>
        </details>
      )}
      {c.unread_numbers > 0 && <p className="muted small" style={{ margin: 0 }}>{c.unread_numbers} document number{c.unread_numbers === 1 ? '' : 's'} with no digits at the end, or imported samples, can’t be checked.</p>}
    </section>
  );
}
