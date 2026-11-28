import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Three-way match for one supplier bill: bill vs purchase order vs goods received, plus a duplicate check.
// It only reports; people decide whether to pay. Renders nothing if procure.bill_match is not there yet.

const LABEL: Record<string, string> = {
  matched: 'Matched',
  price_variance: 'Price differs',
  quantity_variance: 'Quantity differs',
  not_received: 'Not received',
  no_po: 'No order',
  possible_duplicate: 'Possible duplicate',
};

function n(v: unknown) {
  return v === null || v === undefined ? '-' : String(Number(v));
}

export default function BillMatch({ billId, compact = false }: { billId: string; compact?: boolean }) {
  const [m, setM] = useState<any>(null);
  const [tol, setTol] = useState<{ q: number; p: number } | null>(null);

  useEffect(() => {
    let live = true;
    setM(null);
    if (!billId) return;
    rpc<any>('procure', 'bill_match', { p_bill: billId })
      .then((r) => {
        if (!live) return;
        setM(r?.bills?.[0] || null);
        setTol({ q: Number(r?.qty_tolerance_pct || 0), p: Number(r?.price_tolerance_pct || 0) });
      })
      .catch(() => live && setM(null));
    return () => { live = false; };
  }, [billId]);

  if (!m) return null;
  const good = m.status === 'matched';
  const badge = (
    <span className={`badge ${good ? 'approved' : m.approved_exception ? 'pending' : 'rejected'}`}>
      {LABEL[m.status] || m.status}{m.approved_exception ? ' (released)' : ''}
    </span>
  );
  if (compact) return badge;

  const lines: any[] = Array.isArray(m.lines) ? m.lines : [];
  return (
    <section style={{ margin: '12px 0' }}>
      <h4 style={{ margin: '0 0 6px' }}>Three-way match {badge}</h4>
      {m.status === 'possible_duplicate' && m.duplicate_of && (
        <p className="small">
          Looks like {m.duplicate_of.bill_number}{m.duplicate_of.vendor_ref ? ` (ref ${m.duplicate_of.vendor_ref})` : ''}: {m.duplicate_of.reason}, {n(m.duplicate_of.amount)} on {String(m.duplicate_of.bill_date || '').slice(0, 10)}.
        </p>
      )}
      {m.status === 'no_po' && <p className="small muted">This bill is not linked to a purchase order, so there is nothing to match it against.</p>}
      {lines.length > 0 && (
        <table className="small">
          <thead><tr><th>Line</th><th className="num">Ordered</th><th className="num">Received</th><th className="num">Billed</th><th className="num">Order price</th><th className="num">Bill price</th><th /></tr></thead>
          <tbody>
            {lines.map((l, i) => (
              <tr key={i}>
                <td>{l.description}</td>
                <td className="num">{l.stock ? n(l.ordered) : '-'}</td>
                <td className="num">{l.stock ? n(l.received) : '-'}</td>
                <td className="num">{l.stock ? n(l.billed) : n(l.billed_amount)}</td>
                <td className="num">{l.stock ? n(l.po_price) : n(l.po_amount)}</td>
                <td className="num">{l.stock ? n(l.bill_price) : '-'}</td>
                <td>{l.issue ? <span className="badge rejected">{LABEL[l.issue]}{l.issue === 'price_variance' && l.price_diff_pct != null ? ` +${n(l.price_diff_pct)}%` : ''}</span> : <span className="muted">OK</span>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {(Array.isArray(m.not_on_order) ? m.not_on_order : []).map((t: string, i: number) => <div key={i} className="small">{t}</div>)}
      <p className="muted small">
        {m.pay_ready ? 'Ready to pay on these checks.' : 'Check this before paying.'} Nothing is held automatically; you decide.
        {tol ? ` Tolerance: quantity ${tol.q}%, price ${tol.p}%.` : ''}
      </p>
    </section>
  );
}
