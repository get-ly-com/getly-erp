// Customers to offer a service agreement (migration 1586). Built from the company's own jobs and equipment:
// repeat call-outs, units that keep needing visits, and warranties ending. Rules only, no AI.
// Hides itself if the function is missing or fails, so the page is unchanged until the migration is applied.
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/field.module.css';

export type PlanCandidate = {
  customer_id: string | null;
  customer_name: string;
  site_address: string | null;
  customer_phone: string | null;
  customer_email: string | null;
  job_type_id: string | null;
  callouts: number;
  last_visit: string | null;
  revenue: number;
  currency: string;
  every_months: number;
  reasons: string[];
};

export default function PlanCandidates({ canOffer, refreshKey, onOffer }: { canOffer: boolean; refreshKey: number; onOffer: (draft: any) => void }) {
  const [rows, setRows] = useState<PlanCandidate[] | null>(null);
  const [open, setOpen] = useState(false);

  useEffect(() => {
    let live = true;
    rpc('field', 'plan_candidates').then((data) => { if (live) setRows(Array.isArray(data) ? data : []); }).catch(() => { if (live) setRows([]); });
    return () => { live = false; };
  }, [refreshKey]);

  if (!rows || rows.length === 0) return null;

  const offer = (row: PlanCandidate) => onOffer({
    title: `Service agreement: ${row.customer_name}`.slice(0, 200),
    customer_id: row.customer_id,
    customer_name: row.customer_name,
    site_address: row.site_address,
    customer_phone: row.customer_phone,
    customer_email: row.customer_email,
    job_type_id: row.job_type_id,
    every_months: row.every_months
  });

  return (
    <div className="card" style={{ padding: 0, overflow: 'hidden' }}>
      <button type="button" className={s.linkButton} onClick={() => setOpen(!open)} aria-expanded={open}
        style={{ display: 'flex', width: '100%', justifyContent: 'space-between', alignItems: 'center', padding: '14px 16px', textAlign: 'left' }}>
        <span>
          <strong>{rows.length} {rows.length === 1 ? 'customer' : 'customers'} to offer an agreement</strong>
          <span className={s.cellSub} style={{ display: 'block' }}>No agreement yet, but repeat call-outs, a unit that keeps needing visits, or a warranty ending</span>
        </span>
        <span aria-hidden="true">{open ? '▴' : '▾'}</span>
      </button>
      {open && (
        <div className={s.list} style={{ borderTop: '1px solid var(--border)' }}>
          {rows.map((row) => (
            <div key={`${row.customer_id || ''}${row.customer_name}`} className={s.agreement}>
              <div className={s.jobMain}>
                <strong>{row.customer_name}</strong>
                <span className={s.jobNumber}>{row.reasons.join(' · ')}</span>
              </div>
              <div className={s.cell}>
                <span>{row.callouts === 1 ? '1 call-out' : `${row.callouts} call-outs`}</span>
                <span className={s.cellSub}>{row.last_visit ? `Last visit ${formatDate(row.last_visit)}` : 'No call-outs in 12 months'}</span>
              </div>
              <div className={`${s.cell} ${s.hideSm}`}>
                <span>{Number(row.revenue) > 0 ? money(row.revenue, row.currency) : '—'}</span>
                <span className={s.cellSub}>Invoiced for those call-outs</span>
              </div>
              <div className={`${s.cell} ${s.hideSm}`}>
                <span>{row.every_months === 12 ? 'Yearly' : `Every ${row.every_months} months`}</span>
                <span className={s.cellSub}>Suggested visits</span>
              </div>
              <div className={s.pills}>
                {canOffer && <button type="button" className="small" onClick={() => offer(row)}>Offer an agreement</button>}
              </div>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
