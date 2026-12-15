import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Late order predictor (migration 5800): open sales orders and jobs likely to miss their date, with the reason.
// Owners, admins and accountants only; for anyone else, or before 5800 is applied, nothing is drawn.

type Row = {
  kind: 'order' | 'job'; id: string; ref: string; customer: string; due: string; days_left: number;
  status: 'late' | 'order_by'; reason: 'stock_short' | 'supplier_late' | 'no_staff' | 'overdue';
  days_at_risk: number; detail: string; link: string;
};
type Undated = { id: string; ref: string; customer: string; order_date: string };
type Result = { late: number; overdue: number; order_by: number; rows: Row[]; undated_count: number; undated: Undated[] };

const REASON: Record<Row['reason'], string> = {
  stock_short: 'Stock short', supplier_late: 'Supplier arrives late', no_staff: 'No staff free', overdue: 'Already late',
};

export default function LateOrders({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Result | null>(null);
  const [saving, setSaving] = useState('');

  const load = useCallback(() => {
    let live = true;
    rpc<Result>('analytics', 'late_orders').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);
  useEffect(() => { setD(null); return load(); }, [tenant, load]);

  const setDate = async (id: string, date: string) => {
    if (!date) return;
    setSaving(id);
    try { await rpc('analytics', 'late_order_set_promise', { p_order: id, p_date: date }); load(); } catch { /* card stays as it was */ }
    setSaving('');
  };

  if (!d || (!d.rows.length && !d.undated_count)) return null;
  const rows = d.rows.slice(0, 8);

  return (
    <section className="card stack" id="late-orders" aria-label="Late order predictor">
      <strong>Likely late</strong>
      <span><NewTag /><span className="muted" style={{ margin: 0 }}>
        {d.late} likely late{d.order_by ? `, ${d.order_by} to order this week` : ''}{d.overdue ? `, ${d.overdue} already past their date` : ''}
      </span></span>
      {rows.map((r) => (
        <div key={`${r.kind}${r.id}`} style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
          <Link href={r.link}><strong>{r.ref}</strong></Link> · {r.customer} · due {r.due}
          <span className="badge" style={{ marginLeft: 8 }}>{REASON[r.reason]}</span>
          <span style={{ marginLeft: 8, color: r.days_at_risk > 0 ? 'var(--danger, #b42318)' : undefined }}>
            {r.days_at_risk > 0 ? `${r.days_at_risk} day${r.days_at_risk === 1 ? '' : 's'} at risk` : 'order soon'}
          </span>
          <p className="muted" style={{ margin: '4px 0 0' }}>{r.detail}</p>
        </div>
      ))}
      {d.undated_count > 0 && (
        <div style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
          <span className="muted">{d.undated_count} open order{d.undated_count === 1 ? ' has' : 's have'} no promised date, so they cannot be checked. Add one:</span>
          {d.undated.slice(0, 5).map((u) => (
            <div key={u.id} style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 4 }}>
              <span>{u.ref} · {u.customer}</span>
              <input type="date" aria-label={`Promised date for ${u.ref}`} disabled={saving === u.id} min={u.order_date}
                onChange={(e) => setDate(u.id, e.target.value)} />
            </div>
          ))}
        </div>
      )}
    </section>
  );
}
