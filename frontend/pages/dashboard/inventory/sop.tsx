import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { call, monthName, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

const monthKey = (offset: number) => {
  const d = new Date();
  const m = new Date(d.getFullYear(), d.getMonth() + offset, 1);
  return `${m.getFullYear()}-${String(m.getMonth() + 1).padStart(2, '0')}-01`;
};

export default function SopReview() {
  return <AppShell><Review /></AppShell>;
}

function Review() {
  const [month, setMonth] = useState(monthKey(1));
  const { data, error, reload } = useProcure<any>('df_sop', { p_month: month });
  const review = data?.review;
  const agreed = review?.status === 'agreed';
  const [notes, setNotes] = useState({ demand: '', supply: '', finance: '', decisions: '' });
  const [saveError, setSaveError] = useState('');
  const { busy, run } = useSubmit();
  const lines: any[] = data?.lines || [];
  const short = lines.filter((l) => Number(l.short) > 0);

  useEffect(() => {
    setNotes({ demand: review?.demand_note || '', supply: review?.supply_note || '', finance: review?.finance_note || '', decisions: review?.decisions || '' });
  }, [review?.id, review?.updated_at]);

  const save = (agree: boolean) => run(async () => {
    try {
      await call('df_save_sop', { p_month: month, p_demand: notes.demand, p_supply: notes.supply, p_finance: notes.finance, p_decisions: notes.decisions, p_agree: agree });
      setSaveError('');
      toast.success(agree ? 'Plan agreed' : 'Review saved');
      reload();
    } catch (err: any) {
      setSaveError(err.message);
    }
  });
  const submit = (e: FormEvent) => { e.preventDefault(); save(false); };
  const field = (key: keyof typeof notes, label: string, hint: string) => (
    <label>{label}<span className="muted small"> {hint}</span>
      <textarea rows={3} maxLength={4000} disabled={agreed} value={notes[key]} onChange={(e) => setNotes({ ...notes, [key]: e.target.value })} />
    </label>
  );

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Monthly plan review" line="Sales, buying and finance agree one plan for the month: what we expect to sell, whether we have the stock, and what it is worth.">
        <Link className="button" href="/dashboard/inventory/forecast-lab">Forecast lab</Link>
      </PageHead>
      <InventoryNav />
      <div className={styles.toolbar}>
        <label>Month
          <select value={month} onChange={(e) => setMonth(e.target.value)}>
            {[0, 1, 2, 3, 4, 5].map((k) => <option key={k} value={monthKey(k)}>{monthName(monthKey(k), true)}</option>)}
          </select>
        </label>
      </div>
      <ErrorNotice title="Could not load the plan" message={error} onRetry={reload} />

      {!data ? <SkeletonTable rows={5} columns={5} /> : (
        <>
          <div className={styles.statRow}>
            <Stat label="Expected to sell" value={`${qty(Math.round(data.plan_units))} units`} note="Best forecast per item" />
            <Stat label="Worth at sale price" value={money(data.plan_value)} />
            <Stat label="Items short" value={short.length} tone={short.length ? 'warn' : 'good'} note="Forecast above stock on hand" href="/dashboard/inventory/replenishment" />
            <Stat label="Status" value={agreed ? 'Agreed' : review ? 'Draft' : 'Not started'} tone={agreed ? 'good' : undefined}
              note={agreed && review.agreed_at ? `on ${new Date(review.agreed_at).toLocaleDateString()}` : undefined} />
          </div>

          <form className="card stack" onSubmit={submit}>
            <h2>Review for {monthName(data.month, true)}</h2>
            {field('demand', 'Sales view', 'Promotions, big orders, lost customers.')}
            {field('supply', 'Stock and buying view', 'Supplier delays, capacity, what must be ordered.')}
            {field('finance', 'Finance view', 'Cash for buying, margin, budget.')}
            {field('decisions', 'Decisions', 'What we agreed to do.')}
            <ErrorNotice message={saveError} />
            {!agreed && (
              <div className="form-actions">
                <button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save draft'}</button>
                <button type="button" className="primary" disabled={busy} onClick={() => save(true)}>Agree the plan</button>
                <span className="muted small">Owners and admins can agree. Once agreed, the plan figures are kept as they were.</span>
              </div>
            )}
          </form>

          {lines.length === 0 ? (
            <div className="card"><EmptyState compact icon="item" title="No forecast for this month" line="Items need a few months of sales before they can be planned." action={{ label: 'Open the forecast lab', href: '/dashboard/inventory/forecast-lab' }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Expected to sell</th><th className="num">In stock now</th><th className="num">Short</th><th className={`num ${styles.hideSm}`}>Value</th></tr></thead>
                <tbody>{lines.map((l) => (
                  <tr key={l.item_id}>
                    <td className="wrap"><span className={ops.title}>{l.name}</span><span className={ops.sub}>{l.sku}</span></td>
                    <td className="num">{qty(Math.round(l.demand))}</td>
                    <td className="num">{qty(l.on_hand)}</td>
                    <td className="num">{Number(l.short) > 0 ? <strong>{qty(Math.round(l.short))}</strong> : ''}</td>
                    <td className={`num ${styles.hideSm}`}>{money(l.value)}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}

          {(data.past || []).length > 0 && (
            <div className="card table-wrap">
              <h2>Earlier reviews</h2>
              <table>
                <thead><tr><th>Month</th><th>Status</th><th className="num">Planned units</th><th className="num">Planned value</th><th>Decisions</th></tr></thead>
                <tbody>{data.past.map((p: any) => (
                  <tr key={p.month}>
                    <td>{monthName(p.month, true)}</td>
                    <td><span className={p.status === 'agreed' ? 'badge paid' : 'badge draft'}>{p.status === 'agreed' ? 'Agreed' : 'Draft'}</span></td>
                    <td className="num">{qty(Math.round(Number(p.plan_units || 0)))}</td>
                    <td className="num">{money(p.plan_value || 0)}</td>
                    <td className="wrap small">{p.decisions}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}
