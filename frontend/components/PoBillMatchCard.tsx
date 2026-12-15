import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// PO-to-bill price match (6430): supplier bills charged above the agreed purchase order price or quantity, and the money
// overpaid, by supplier. Reuses the three-way match rules and tolerances (Procurement settings); adds the money, paid bills
// and the by-supplier view. Owners, admins and accountants. Hides until 6430 is applied. It warns, it does not block a payment.

type Line = { description: string; ordered: number; received: number; billed: number; po_price: number | null; bill_price: number | null;
  price_money: number; qty_money: number; ahead_money: number };
type Po = { po_id: string; po_number: string; vendor: string; currency: string; order_amount: number; billed: number; paid: number;
  bill_count: number; last_bill: string; overcharge: number; overpaid: number; to_stop: number; ahead: number; approved: string | null; lines: Line[] };
type Supplier = { vendor_id: string; vendor: string; currency: string; orders: number; overcharge: number; overpaid: number; to_stop: number; ahead: number };
type Total = { currency: string; orders: number; overcharge: number; overpaid: number; to_stop: number; ahead: number };
type Report = { days: number; tolerance: { price_pct: number; qty_pct: number; amount: number }; pos: Po[]; agreed: Po[];
  by_supplier: Supplier[]; totals: Total[]; skipped_currency: number };

const AGREED: Record<string, string> = { supplier_agreed: 'Marked agreed', override: 'Approved on the bill', released: 'Released from hold' };
const sum = (t: Total[], k: 'overpaid' | 'to_stop' | 'ahead') => t.filter((x) => x[k] > 0).map((x) => money(x[k], x.currency)).join(' + ');

export default function PoBillMatchCard() {
  const [r, setR] = useState<Report | null>(null);
  const [busy, setBusy] = useState(false);
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(() => { rpc<Report>('analytics', 'pom_report').then(setR).catch(() => setR(null)); }, []);
  useEffect(load, [load]);
  if (!r) return null;

  const act = async (fn: 'pom_agree' | 'pom_unagree', poId: string, msg: string) => {
    setBusy(true);
    try {
      setR(await rpc<Report>('analytics', fn, fn === 'pom_agree' ? { p_po: poId, p_note: null } : { p_po: poId }));
      toast.success(msg);
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally { setBusy(false); }
  };

  const paidOut = r.pos.filter((p) => p.overpaid > 0);
  const toPay = r.pos.filter((p) => p.overpaid <= 0 && p.to_stop > 0);
  const ahead = r.pos.filter((p) => p.overcharge <= 0 && p.ahead > 0);
  const groups = [
    { key: 'recover', title: 'Already paid above the order: ask the supplier for a credit or refund', rows: paidOut },
    { key: 'stop', title: 'Not paid yet: check before paying', rows: toPay },
    { key: 'ahead', title: 'Billed for more than has been received', rows: ahead }
  ].filter((g) => g.rows.length > 0);
  const nothing = r.pos.length === 0;

  const row = (p: Po, kind: string) => (
    <div key={p.po_id} className="card" style={{ borderColor: kind === 'ahead' ? undefined : 'var(--warn)' }}>
      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', justifyContent: 'space-between' }}>
        <div className="small">
          <b>{p.vendor}</b> · order {p.po_number}
          <div className="muted">{p.bill_count} bill{p.bill_count === 1 ? '' : 's'} · last {formatDate(p.last_bill)} · ordered {money(p.order_amount, p.currency)} · billed {money(p.billed, p.currency)}</div>
        </div>
        <div className="small" style={{ textAlign: 'right' }}>
          {p.overcharge > 0 && <div><b className="text-danger">{money(p.overcharge, p.currency)}</b> above the order</div>}
          {p.overpaid > 0 && <div>{money(p.overpaid, p.currency)} already paid</div>}
          {p.to_stop > 0 && p.overpaid > 0 && <div className="muted">{money(p.to_stop, p.currency)} still to pay</div>}
          {p.ahead > 0 && <div className="muted">{money(p.ahead, p.currency)} billed ahead of receipt</div>}
        </div>
      </div>
      <p style={{ margin: '6px 0 0' }}>
        <button type="button" className="button small ghost" onClick={() => setOpen(open === p.po_id ? null : p.po_id)}>{open === p.po_id ? 'Hide lines' : 'Show lines'}</button>{' '}
        {p.overcharge > 0 && <button type="button" className="button small ghost" disabled={busy} onClick={() => act('pom_agree', p.po_id, 'Marked as agreed with the supplier')}>Supplier agreed</button>}
      </p>
      {open === p.po_id && (
        <table className="table small" style={{ marginTop: 6 }}>
          <thead><tr><th>Line</th><th>Ordered</th><th>Received</th><th>Billed</th><th>Order price</th><th>Billed price</th><th>Over</th></tr></thead>
          <tbody>
            {p.lines.map((l, i) => (
              <tr key={i}>
                <td>{l.description}</td><td>{l.ordered}</td><td>{l.received}</td><td>{l.billed}</td>
                <td>{l.po_price == null ? '' : money(l.po_price, p.currency)}</td><td>{l.bill_price == null ? '' : money(l.bill_price, p.currency)}</td>
                <td>{l.price_money + l.qty_money > 0 ? money(l.price_money + l.qty_money, p.currency) : l.ahead_money > 0 ? `${money(l.ahead_money, p.currency)} ahead` : ''}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );

  return (
    <section className="card" id="po-match">
      <h3 style={{ marginTop: 0 }}><NewTag />Bills above the purchase order</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        Supplier bills that charge more than the order says: a higher unit price or more units than ordered, on bills that are paid and unpaid.
        Tolerance: {r.tolerance.price_pct}% on price, {r.tolerance.qty_pct}% on quantity{r.tolerance.amount > 0 ? `, and nothing under ${r.tolerance.amount}` : ''} (set in Procurement settings).
        Amounts are before tax. It warns, it does not block a payment. <Link href="/dashboard/accounting/bill-approvals">Open bill approvals</Link> for the line-by-line match on unpaid bills.
      </p>
      {nothing ? (
        <p className="muted">No bill in the last {r.days} days is above its order{r.agreed.length > 0 ? ` (${r.agreed.length} accepted)` : ''}.</p>
      ) : (
        <p className="small">
          {r.totals.some((t) => t.overpaid > 0) && <><b className="text-danger">{sum(r.totals, 'overpaid')}</b> already paid above the order · </>}
          {r.totals.some((t) => t.to_stop > 0) && <><b className="text-danger">{sum(r.totals, 'to_stop')}</b> still to pay above the order · </>}
          {r.totals.some((t) => t.ahead > 0) && <><b>{sum(r.totals, 'ahead')}</b> billed ahead of goods received</>}
        </p>
      )}

      {r.by_supplier.length > 0 && (
        <table className="table small" style={{ marginBottom: 10 }}>
          <thead><tr><th>Supplier</th><th>Orders</th><th>Above the order</th><th>Already paid</th><th>Still to pay</th></tr></thead>
          <tbody>
            {r.by_supplier.filter((s) => s.overcharge > 0).map((s) => (
              <tr key={`${s.vendor_id}-${s.currency}`}>
                <td>{s.vendor}</td><td>{s.orders}</td><td>{money(s.overcharge, s.currency)}</td><td>{money(s.overpaid, s.currency)}</td><td>{money(s.to_stop, s.currency)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}

      {groups.map((g) => (
        <div key={g.key} className="stack" style={{ gap: 6, marginBottom: 10 }}>
          <div className="small"><b>{g.title}</b></div>
          {g.rows.map((p) => row(p, g.key))}
        </div>
      ))}

      {r.agreed.length > 0 && (
        <details className="small">
          <summary>{r.agreed.length} accepted</summary>
          {r.agreed.map((p) => (
            <div key={p.po_id} style={{ marginTop: 4 }}>
              {p.vendor} · {p.po_number} · {money(p.overcharge, p.currency)} · {AGREED[p.approved || ''] || p.approved}{' '}
              {p.approved === 'supplier_agreed' && <button type="button" className="button small ghost" disabled={busy} onClick={() => act('pom_unagree', p.po_id, 'Back in the list')}>Undo</button>}
            </div>
          ))}
        </details>
      )}
      {r.skipped_currency > 0 && <p className="small muted">{r.skipped_currency} order{r.skipped_currency === 1 ? '' : 's'} billed in another currency than the order {r.skipped_currency === 1 ? 'was' : 'were'} left out.</p>}
    </section>
  );
}
