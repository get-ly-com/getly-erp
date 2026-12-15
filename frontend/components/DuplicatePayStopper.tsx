import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Duplicate payment stopper (5660): likely duplicate supplier bills and payments, found by rules (same supplier and
// currency, same invoice number once formatting is ignored, same amount close in date, same purchase order, same
// reference). A person marks a pair "not a duplicate" or goes and fixes it. It does not block a payment.
// Owners, admins and accountants. Hides until 5660 is applied.

type BillCard = { id: string; number: string; ref: string | null; vendor: string; date: string; due: string | null;
  amount: number; paid: number; status: string };
type PayCard = { id: string; bill_id: string; bill: string; vendor: string; date: string; amount: number; reference: string | null };
type BillPair = { a: BillCard; b: BillCard; score: number; reasons: string[]; suspect: string; currency: string;
  exposure: number; paid_on_suspect: number; class: 'stop' | 'recover' | 'review' };
type PayPair = { a: PayCard; b: PayCard; score: number; reasons: string[]; suspect: string; amount: number; currency: string };
type Totals = { currency: string; pairs: number; amount: number }[];
type Report = { bills: BillPair[]; payments: PayPair[]; stop: Totals; recover: Totals; dismissed: number };
export type DupFlag = { bill_id: string; other_id: string; score: number; reasons: string[] };

const WHY: Record<string, string> = {
  same_number: 'Same invoice number',
  same_number_other_amount: 'Same invoice number, different amount',
  same_amount_close_dates: 'Same amount, dates a few days apart',
  same_order_same_amount: 'Same purchase order and amount',
  same_reference: 'Same payment reference',
  same_bill_same_amount: 'Same bill, same amount',
  same_supplier_same_amount: 'Same supplier, same amount',
  within_3_days: 'Within 3 days'
};
export const dupWhy = (reasons: string[]) => reasons.map((r) => WHY[r] || r).join(', ');
const sum = (t: Totals) => t.map((x) => money(x.amount, x.currency)).join(' + ');

// For a screen that picks bills to pay: which of these bills look like a second copy of another one?
export function useDupFlags(billIds: string[]) {
  const [flags, setFlags] = useState<Record<string, DupFlag>>({});
  const key = billIds.join(',');
  useEffect(() => {
    if (billIds.length === 0) { setFlags({}); return; }
    rpc<DupFlag[]>('analytics', 'dup_pay_bill_flags', { p_bill_ids: billIds })
      .then((rows) => setFlags(Object.fromEntries(rows.map((f) => [f.bill_id, f]))))
      .catch(() => setFlags({}));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  return flags;
}

export default function DuplicatePayStopper() {
  const [r, setR] = useState<Report | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => { rpc<Report>('analytics', 'dup_pay_report').then(setR).catch(() => setR(null)); }, []);
  useEffect(load, [load]);
  if (!r) return null;

  const dismiss = async (kind: 'bill' | 'payment', a: string, b: string) => {
    setBusy(true);
    try {
      setR(await rpc<Report>('analytics', 'dup_pay_dismiss', { p_kind: kind, p_a: a, p_b: b, p_note: null }));
      toast.success('Marked as not a duplicate');
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally { setBusy(false); }
  };

  const cls = { stop: 'Not paid yet: check before paying', recover: 'Already paid twice: ask for the money back', review: 'Worth a look' } as const;
  const groups = (['stop', 'recover', 'review'] as const).map((c) => ({ c, rows: r.bills.filter((p) => p.class === c) })).filter((g) => g.rows.length > 0);
  const nothing = r.bills.length === 0 && r.payments.length === 0;

  const bill = (x: BillCard, later: boolean, cur: string) => (
    <div className="small" style={{ flex: '1 1 220px' }}>
      <b><Link href={`/dashboard/accounting/bills?open=${x.id}`}>{x.ref || x.number}</Link></b>{later && <span className="muted"> · later copy</span>}
      <div>{x.vendor} · {formatDate(x.date)} · {money(x.amount, cur)}</div>
      <div className="muted">{x.status === 'paid' ? 'Paid' : x.paid > 0 ? `Part paid ${money(x.paid, cur)}` : x.status === 'draft' ? 'Draft' : 'Unpaid'}</div>
    </div>
  );
  const pay = (x: PayCard, later: boolean, cur: string) => (
    <div className="small" style={{ flex: '1 1 220px' }}>
      <b>{money(x.amount, cur)}</b> on {formatDate(x.date)}{later && <span className="muted"> · later payment</span>}
      <div>{x.vendor} · bill {x.bill}</div>
      <div className="muted">{x.reference ? `Reference ${x.reference}` : 'No reference'}</div>
    </div>
  );

  return (
    <section className="card" id="duplicates">
      <h3 style={{ marginTop: 0 }}><NewTag />Duplicate payment stopper</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        Bills and payments that look like the same thing twice: same supplier and amount, the same invoice number written differently, or the same reference.
        These are reasons to look, not proof. It warns, it does not block a payment.
      </p>
      {nothing ? (
        <p className="muted">Nothing looks doubled in the last 60 days{r.dismissed > 0 ? ` (${r.dismissed} marked not a duplicate)` : ''}.</p>
      ) : (
        <p className="small">
          {r.stop.length > 0 && <><b className="text-danger">{sum(r.stop)}</b> still to be paid on a possible second copy · </>}
          {r.recover.length > 0 && <><b className="text-danger">{sum(r.recover)}</b> may already have been paid twice · </>}
          <b>{r.payments.length}</b> possible double payment{r.payments.length === 1 ? '' : 's'}
        </p>
      )}

      {groups.map((g) => (
        <div key={g.c} className="stack" style={{ gap: 6, marginBottom: 10 }}>
          <div className="small"><b>{cls[g.c]}</b></div>
          {g.rows.map((p) => (
            <div key={`${p.a.id}-${p.b.id}`} className="card" style={{ borderColor: g.c === 'review' ? undefined : 'var(--warn)' }}>
              <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                {bill(p.a, p.suspect === p.a.id, p.currency)}{bill(p.b, p.suspect === p.b.id, p.currency)}
              </div>
              <div className="small muted" style={{ marginTop: 4 }}>
                {dupWhy(p.reasons)} · {p.score >= 90 ? 'very likely' : p.score >= 75 ? 'likely' : 'possible'}
                {p.exposure > 0 && <> · {money(p.exposure, p.currency)} still to pay on the later copy</>}
                {p.paid_on_suspect > 0 && <> · {money(p.paid_on_suspect, p.currency)} already paid on the later copy</>}
              </div>
              <p style={{ margin: '6px 0 0' }}>
                <button type="button" className="button small ghost" disabled={busy} onClick={() => dismiss('bill', p.a.id, p.b.id)}>Not a duplicate</button>
              </p>
            </div>
          ))}
        </div>
      ))}

      {r.payments.length > 0 && (
        <div className="stack" style={{ gap: 6 }}>
          <div className="small"><b>Payments that look doubled: ask for the money back if the second was a mistake</b></div>
          {r.payments.map((p) => (
            <div key={`${p.a.id}-${p.b.id}`} className="card" style={{ borderColor: 'var(--warn)' }}>
              <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                {pay(p.a, p.suspect === p.a.id, p.currency)}{pay(p.b, p.suspect === p.b.id, p.currency)}
              </div>
              <div className="small muted" style={{ marginTop: 4 }}>{dupWhy(p.reasons)}</div>
              <p style={{ margin: '6px 0 0' }}>
                <button type="button" className="button small ghost" disabled={busy} onClick={() => dismiss('payment', p.a.id, p.b.id)}>Not a duplicate</button>
              </p>
            </div>
          ))}
        </div>
      )}
    </section>
  );
}
