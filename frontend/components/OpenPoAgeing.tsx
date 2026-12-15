import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Open PO ageing (migration 6770): approved purchase orders past their due date and not fully received, with the money still
// waiting, by supplier, plus orders open over 30 days with no date. Anyone who may see purchasing; for anyone else, or before
// 6770 is applied, or when nothing is late or undated, nothing is drawn.

type Order = {
  po_id: string; po_number: string; vendor: string | null; kind: 'late' | 'no_date'; due_date: string | null;
  days_late: number | null; days_open: number; value: number;
};
type Supplier = {
  vendor_id: string; name: string; late_orders: number; late_value: number; worst_days_late: number | null;
  no_date_orders: number; no_date_value: number;
};
type Ageing = {
  currency: string;
  summary: {
    late_orders: number; late_value: number; worst_days_late: number | null; no_date_orders: number; no_date_value: number;
    bands: { label: string; orders: number; value: number }[];
  };
  suppliers: Supplier[]; orders: Order[];
};

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

export default function OpenPoAgeing() {
  const [d, setD] = useState<Ageing | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Ageing>('analytics', 'open_po_ageing', {}).then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || (d.summary.late_orders === 0 && d.summary.no_date_orders === 0)) return null;
  const s = d.summary;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const shown = all ? d.suppliers : d.suppliers.slice(0, 5);
  const bands = s.bands.filter((b) => b.orders > 0);

  return (
    <section className="card stack" id="open-po-ageing" aria-label="Open purchase order ageing">
      <NewTag /><strong>Open orders past their date</strong>
      <p className="muted small" style={{ margin: 0 }}>
        Approved orders that are past the date the supplier promised (or the expected date) and not fully received. Value is what is
        still outstanding at the order price, before tax. Orders with no date are listed once they have been open for over 30 days.
      </p>
      <p style={{ margin: 0 }}>
        {s.late_orders > 0
          ? `${plural(s.late_orders, 'order is', 'orders are')} late with ${m(s.late_value)} still waiting, the longest ${plural(Number(s.worst_days_late) || 0, 'day', 'days')} late.`
          : 'No order is past its date.'}
        {s.no_date_orders > 0 ? ` ${plural(s.no_date_orders, 'order has', 'orders have')} been open for over 30 days with no expected date (${m(s.no_date_value)}).` : ''}
      </p>
      {bands.length > 0 && (
        <p className="muted small" style={{ margin: 0 }}>{bands.map((b) => `${b.label}: ${b.orders} (${m(b.value)})`).join(' · ')}</p>
      )}
      <table className="table">
        <thead><tr><th>Supplier</th><th>Late orders</th><th>Waiting</th><th>Longest late</th><th>No date, over 30 days</th></tr></thead>
        <tbody>
          {shown.map((x) => (
            <tr key={x.vendor_id}>
              <td>{x.name}</td>
              <td>{x.late_orders || ''}</td>
              <td>{x.late_orders ? m(x.late_value) : ''}</td>
              <td style={(x.worst_days_late ?? 0) > 30 ? { color: 'var(--danger, #b42318)' } : undefined}>
                {x.worst_days_late != null ? plural(x.worst_days_late, 'day', 'days') : ''}
              </td>
              <td>{x.no_date_orders ? `${x.no_date_orders} (${m(x.no_date_value)})` : ''}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {d.suppliers.length > 5 && (
        <button type="button" className="btn btn-ghost" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${d.suppliers.length}`}</button>
      )}
      {all && d.orders.length > 0 && (
        <table className="table">
          <thead><tr><th>Order</th><th>Supplier</th><th>Due</th><th>Late</th><th>Waiting</th></tr></thead>
          <tbody>
            {d.orders.map((o) => (
              <tr key={o.po_id}>
                <td><Link href={`/dashboard/accounting/purchase-orders?open=${o.po_id}`}>{o.po_number}</Link></td>
                <td>{o.vendor}</td>
                <td>{o.due_date ?? 'No date'}</td>
                <td>{o.days_late != null ? plural(o.days_late, 'day', 'days') : `open ${plural(o.days_open, 'day', 'days')}`}</td>
                <td>{m(o.value)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      <p className="muted small" style={{ margin: 0 }}>Nothing is changed for you. Receive goods in Inventory, or set a date on the order.</p>
    </section>
  );
}
