import Link from 'next/link';
import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { ScoreBadge, call, ops, pct, qty, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function Suppliers() {
  return <AppShell><SuppliersApp /></AppShell>;
}

function Meter({ value, invert }: { value: number | null; invert?: boolean }) {
  if (value === null || value === undefined) return <span className="muted">No data</span>;
  const good = invert ? 100 - Math.min(100, value * 5) : value;
  const tone = good >= 85 ? '' : good >= 65 ? ops.warn : ops.danger;
  return (
    <span className={ops.meter}>
      {pct(value)}
      <span className={ops.meterTrack}><span className={tone} style={{ width: `${Math.max(4, Math.min(100, invert ? Math.min(100, value * 5) : value))}%` }} /></span>
    </span>
  );
}

function SuppliersApp() {
  const { data, error, reload } = useProcure<any[]>('supplier_scorecard');
  const [editing, setEditing] = useState<any>(null);
  const [viewing, setViewing] = useState<any>(null);

  return (
    <div className="stack">
      <PageHead title="Suppliers" line="How each supplier really performs: on time, at the agreed price, and without damaged goods." />
      <InventoryNav />
      <ErrorNotice message={error} />
      <p className="muted small">
        Over the last 12 months. On time means delivered by the order's expected date (or the order date plus the supplier's lead time). Price is what the
        bills charged against the order prices. Returns are units rejected when goods came in. The score is half on time, 30% returns and 20% price.
      </p>

      {!data ? <SkeletonTable rows={4} columns={8} /> : data.length === 0 ? (
        <div className="card"><EmptyState icon="crm" title="No suppliers yet" line="Add suppliers under Vendors in Accounting." action={{ label: 'Add a vendor', href: '/saas/accounting/vendors' }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th>Supplier</th><th>Score</th><th className="num">On time</th><th className="num">Lead time</th><th className="num">Price vs order</th>
                <th className="num">Returns</th><th className="num">Quotes won</th><th className="num">Spend</th><th />
              </tr>
            </thead>
            <tbody>
              {data.map((row) => (
                <tr key={row.vendor_id} tabIndex={0} aria-label={`Open ${row.name}`} style={{ cursor: 'pointer' }}
                  onClick={(e) => { if (!(e.target as HTMLElement).closest('button, a')) setViewing(row); }}
                  onKeyDown={(e) => { if ((e.key === 'Enter' || e.key === ' ') && e.target === e.currentTarget) { e.preventDefault(); setViewing(row); } }}>
                  <td className="wrap"><span className={ops.title}>{row.name}</span>{row.notes && <span className={ops.sub}>{row.notes}</span>}</td>
                  <td><ScoreBadge score={row.score} /></td>
                  <td className="num"><Meter value={row.on_time_pct === null ? null : Number(row.on_time_pct)} />{row.deliveries > 0 && <span className={ops.sub}>{row.deliveries} {row.deliveries === 1 ? 'delivery' : 'deliveries'}</span>}</td>
                  <td className="num">
                    {row.lead_days ? `${row.lead_days} days` : <span className="muted">Not set</span>}
                    {row.observed_lead_days !== null && <span className={ops.sub}>{qty(row.observed_lead_days)} days in practice</span>}
                  </td>
                  <td className="num">
                    {row.price_variance_pct === null ? <span className="muted">No bills</span>
                      : <span className={Number(row.price_variance_pct) > 0 ? ops.bad : ops.ok}>{Number(row.price_variance_pct) > 0 ? '+' : ''}{pct(row.price_variance_pct, 2)}</span>}
                  </td>
                  <td className="num"><Meter value={row.return_pct === null ? null : Number(row.return_pct)} invert />{Number(row.rejected) > 0 && <span className={ops.sub}>{qty(row.rejected)} of {qty(row.received)} units</span>}</td>
                  <td className="num">{row.quotes ? `${row.quotes_won} of ${row.quotes}` : <span className="muted">None</span>}</td>
                  <td className="num">{money(row.spend)}<span className={ops.sub}>{row.orders} {row.orders === 1 ? 'order' : 'orders'}</span></td>
                  <td><div className="row-actions"><button className="small" onClick={() => setEditing(row)}>Lead time</button></div></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!viewing} title={viewing?.name} subtitle={viewing?.notes} onClose={() => setViewing(null)}
        footer={viewing && <button className="primary" onClick={() => { setEditing(viewing); setViewing(null); }}>Set lead time</button>}>
        {viewing && (
          <dl className="stack">
            <div><dt className="muted small">Score</dt><dd><ScoreBadge score={viewing.score} /></dd></div>
            <div><dt className="muted small">On time</dt><dd>{viewing.on_time_pct === null ? 'No data' : pct(viewing.on_time_pct)} ({viewing.deliveries} deliveries)</dd></div>
            <div><dt className="muted small">Lead time</dt><dd>{viewing.lead_days ? `${viewing.lead_days} days` : 'Not set'}</dd></div>
            <div><dt className="muted small">Returns</dt><dd>{viewing.return_pct === null ? 'No data' : pct(viewing.return_pct)}</dd></div>
            <div><dt className="muted small">Spend</dt><dd>{money(viewing.spend)} across {viewing.orders} orders</dd></div>
            <div><dd><Link href="/saas/accounting/vendors">Open vendors in Accounting</Link></dd></div>
          </dl>
        )}
      </Drawer>

      {editing && <TermsForm row={editing} onClose={() => setEditing(null)} onSaved={async () => { setEditing(null); await reload(); toast.success('Saved', { detail: `Planning uses this for ${editing.name}` }); }} />}
    </div>
  );
}

function TermsForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => void }) {
  const [lead, setLead] = useState(row.lead_days ? String(row.lead_days) : '');
  const [notes, setNotes] = useState(row.notes || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('save_vendor_terms', { p_vendor: row.vendor_id, p_lead_days: lead ? Number(lead) : null, p_notes: notes });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`${row.name}: lead time`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Days from order to delivery<input type="number" min="1" max="365" placeholder={row.observed_lead_days ? `${Math.ceil(row.observed_lead_days)} in practice` : 'e.g. 7'} value={lead} onChange={(e) => setLead(e.target.value)} /></label>
        </div>
        <label>Notes<input maxLength={500} placeholder="Delivery days, minimum order, contact" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        <p className="muted small">The replenishment plan uses this to work out safety stock and when to reorder. Leave it blank to use what deliveries show, or the company default.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
