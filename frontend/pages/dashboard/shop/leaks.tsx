import { Fragment, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Leak Detector (migration 5332): cash short at the till, refunds, discounts and cancellations per person, against the
// team's middle value, plus stock lost in counts. A flag is a reason to look, not proof.

export default function Leaks() {
  return <AppShell><LeaksApp /></AppShell>;
}

type Evidence = { type: string; ref: string; when: string; amount: number };
type Person = {
  user_id: string; name: string; flags: string[];
  shifts: number; cash_short: number; short_shifts: number; orders: number; takings: number;
  refunds: number; refund_amount: number; refund_rate_pct: number | null; refund_team_pct: number | null;
  discounts: number; discount_amount: number; discount_rate_pct: number | null; discount_team_pct: number | null;
  cancellations: number; cancel_rate_pct: number | null; cancel_team_pct: number | null;
  evidence: Evidence[];
};
type Lost = { item: string; sku: string | null; missing: number; value: number; count: number; on: string };
type Report = { days: number; people: number; flagged: number; cash_short: number; stock_lost_value: number; staff: Person[]; stock_lost: Lost[] };

const FLAG: Record<string, string> = { cash_short: 'Cash short', refunds: 'Many refunds', discounts: 'Many discounts', cancellations: 'Many cancellations' };
const pct = (v: number | null) => (v == null ? '—' : `${v}%`);

function LeaksApp() {
  const [days, setDays] = useState(30);
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(async () => {
    setR(null);
    try { setR(await rpc<Report>('commerce', 'leak_report', { p_days: days })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Leak detector</h1>
      <p className="muted">Cash short at the till, refunds, discounts and cancellations for each person, next to your team’s usual level, and stock that went missing in counts. Someone is flagged only when they stand out (at least 3 times, and twice the team’s usual level). A flag is a reason to look, not proof: check the evidence and talk to the person first.</p>
    </div></div>
  );
  const filter = (
    <label>Last{' '}
      <select value={days} onChange={(e) => setDays(Number(e.target.value))}>{[7, 30, 90, 180, 365].map((n) => <option key={n} value={n}>{n} days</option>)}</select>
    </label>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="The leak report didn’t load" message={error} onRetry={load} /></div>;
  if (!r) return <div className="stack"><ShopNav />{head}{filter}<SkeletonTable rows={5} columns={6} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {filter}
      <section className="card row" style={{ gap: 24, flexWrap: 'wrap' }}>
        <div><strong style={{ fontSize: 22, color: r.flagged ? 'var(--danger, #b42318)' : undefined }}>{r.flagged}</strong><div className="muted small">of {r.people} people flagged</div></div>
        <div><strong style={{ fontSize: 22 }}>{money(r.cash_short)}</strong><div className="muted small">cash short at the till</div></div>
        <div><strong style={{ fontSize: 22 }}>{money(r.stock_lost_value)}</strong><div className="muted small">stock lost in counts</div></div>
      </section>

      {r.staff.length === 0 ? (
        <EmptyState title="No till activity yet" line={`No sales, refunds or till shifts in the last ${r.days} days.`} />
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Cash short</th><th>Refunds</th><th>Discounts</th><th>Cancelled</th><th /></tr></thead>
          <tbody>{r.staff.map((p) => (
            <Fragment key={p.user_id}>
              <tr>
                <td><strong>{p.name}</strong>
                  <div className="row" style={{ gap: 4, flexWrap: 'wrap' }}>{p.flags.map((f) => <span key={f} className="badge failed">{FLAG[f] || f}</span>)}</div>
                  <div className="muted small">{p.orders} sales, {p.shifts} shifts</div></td>
                <td>{money(p.cash_short)}<div className="muted small">{p.short_shifts} short shift{p.short_shifts === 1 ? '' : 's'}</div></td>
                <td>{p.refunds} · {money(p.refund_amount)}<div className="muted small">{pct(p.refund_rate_pct)} of sales, team {pct(p.refund_team_pct)}</div></td>
                <td>{p.discounts} · {money(p.discount_amount)}<div className="muted small">{pct(p.discount_rate_pct)}, team {pct(p.discount_team_pct)}</div></td>
                <td>{p.cancellations}<div className="muted small">{pct(p.cancel_rate_pct)}, team {pct(p.cancel_team_pct)}</div></td>
                <td>{p.evidence.length > 0 && <button type="button" className="ghost small" onClick={() => setOpen(open === p.user_id ? null : p.user_id)}>{open === p.user_id ? 'Hide' : 'Evidence'}</button>}</td>
              </tr>
              {open === p.user_id && (
                <tr><td colSpan={6}>
                  <ul style={{ margin: 0 }}>{p.evidence.map((e, i) => <li key={i}>{e.type}: {e.ref}, {money(e.amount)} on {formatDate(e.when)}</li>)}</ul>
                </td></tr>
              )}
            </Fragment>))}</tbody>
        </table></div>
      )}

      {r.stock_lost.length > 0 && (
        <section className="card stack">
          <strong>Stock missing in counts</strong>
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th>Missing</th><th>Value</th><th>Count</th></tr></thead>
            <tbody>{r.stock_lost.map((s, i) => (
              <tr key={i}><td>{s.item}{s.sku && <span className="muted small"> {s.sku}</span>}</td><td>{s.missing}</td><td>{money(s.value)}</td><td>#{s.count}, {formatDate(s.on)}</td></tr>))}</tbody>
          </table></div>
        </section>
      )}
    </div>
  );
}
