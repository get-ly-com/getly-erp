import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Failed-payment recovery (migration 6971): how much failed, how much came back, why cards fail, and the disputes and
// refunds the company's own payment provider reports back.
export default function Recovery() {
  return <AppShell><RecoveryApp /></AppShell>;
}

const REASONS: Record<string, string> = {
  insufficient_funds: 'Not enough money', expired_card: 'Card expired', do_not_honor: 'Bank refused', card_declined: 'Card declined', other: 'Other'
};
const EVENTS: Record<string, string> = {
  dispute_opened: 'Dispute opened', dispute_won: 'Dispute won', dispute_lost: 'Dispute lost', refunded: 'Refunded'
};
const MONTHS = [3, 6, 12];

function Stat({ label, value }: { label: string; value: string }) {
  return <div className="card"><span className="muted small">{label}</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{value}</strong></div>;
}

function RecoveryApp() {
  const canEdit = !!useAccount()?.isManager;
  const [months, setMonths] = useState(6);
  const [report, setReport] = useState<any>(null);
  const [hook, setHook] = useState<any>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      const [r, h] = await Promise.all([rpc<any>('billing', 'recovery_report', { p_months: months }), rpc<any>('billing', 'gateway_hook_info', { p_create: false })]);
      setReport(r); setHook(h); setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [months]);

  const hookUrl = hook?.token && typeof window !== 'undefined' ? `${window.location.origin}/api/billing/gateway-events/${hook.token}` : '';
  const makeHook = async () => {
    try {
      const h = await rpc<any>('billing', 'gateway_hook_info', { p_create: true });
      setHook(h);
      await navigator.clipboard?.writeText(`${window.location.origin}/api/billing/gateway-events/${h.token}`);
      toast.success('Address copied', { detail: 'Paste it into your Stripe webhook settings.' });
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  };

  const cur = report?.currency;
  const reasons: any[] = report?.by_reason || [];
  const byMonth: any[] = report?.by_month || [];
  const events: any[] = hook?.events || [];
  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Failed payment recovery</h1>
          <p className="muted">Subscription bills whose payment failed at least once, and how many were paid in the end.</p>
        </div>
        <label>Period
          <select value={months} onChange={(e) => setMonths(Number(e.target.value))}>
            {MONTHS.map((m) => <option key={m} value={m}>Last {m} months</option>)}
          </select>
        </label>
      </div>
      <ErrorNotice title="Could not load the report" message={error} onRetry={load} />

      {!report ? (error ? null : <SkeletonStats count={4} />) : (
        <>
          <div className="stats">
            <Stat label="Bills that failed" value={`${report.failed_count} · ${money(report.failed_amount, cur)}`} />
            <Stat label="Recovered" value={`${report.recovered_count} · ${money(report.recovered_amount, cur)}`} />
            <Stat label="Recovery rate" value={report.recovery_rate == null ? '—' : `${report.recovery_rate}%`} />
            <Stat label="Still unpaid" value={money(report.still_open_amount, cur)} />
          </div>
          {report.failed_count === 0 ? (
            <div className="card"><EmptyState icon="money" title="No failed payments" line={`No subscription bill failed since ${formatDate(report.since)}.`} /></div>
          ) : (
            <div className="grid-2">
              <div className="card table-wrap">
                <h2 style={{ marginTop: 0, fontSize: 'var(--text-md)' }}>Why payments failed</h2>
                <table>
                  <thead><tr><th>Reason</th><th className="num">Failed</th><th className="num">Recovered</th><th className="num">Tries</th></tr></thead>
                  <tbody>{reasons.map((r) => (
                    <tr key={r.code}><td>{REASONS[r.code] || r.code}</td><td className="num">{r.failed}</td><td className="num">{r.recovered}</td><td className="num">{r.avg_tries}</td></tr>
                  ))}</tbody>
                </table>
              </div>
              <div className="card table-wrap">
                <h2 style={{ marginTop: 0, fontSize: 'var(--text-md)' }}>By month</h2>
                <table>
                  <thead><tr><th>Month</th><th className="num">Failed</th><th className="num">Recovered</th><th className="num">Amount back</th></tr></thead>
                  <tbody>{byMonth.map((m) => (
                    <tr key={m.month}><td>{m.month}</td><td className="num">{m.failed}</td><td className="num">{m.recovered}</td><td className="num">{money(m.recovered_amount, cur)}</td></tr>
                  ))}</tbody>
                </table>
              </div>
            </div>
          )}
          <p className="muted small">Card charges in this period: {report.card_charges?.charged ?? 0} paid, {report.card_charges?.declined ?? 0} declined. Lost bills (cancelled or written off): {money(report.lost_amount, cur)}.</p>
        </>
      )}

      <section className="card stack" aria-labelledby="events-title">
        <h2 id="events-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Disputes and refunds from your payment provider</h2>
        {hook && !hook.supported ? (
          <p className="muted small" style={{ margin: 0 }}>
            {hook.provider ? `Automatic dispute and refund updates work with Stripe for now. You use ${hook.provider}: check disputes in its dashboard.` : 'Connect Stripe in Shop settings to get dispute and refund updates here.'}
          </p>
        ) : hook?.token ? (
          <p className="small" style={{ margin: 0 }}>
            In Stripe, add a webhook to <code style={{ wordBreak: 'break-all' }}>{hookUrl}</code> for <code>charge.dispute.created</code>, <code>charge.dispute.closed</code> and <code>charge.refunded</code>.
            {' '}{hook.last_event_at ? `Last update ${formatDate(hook.last_event_at)}.` : 'No update received yet.'}
          </p>
        ) : canEdit ? (
          <div><button type="button" className="small" onClick={makeHook}>Get the webhook address</button></div>
        ) : null}
        {events.length > 0 && (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>What</th><th>Subscription</th><th>Bill</th><th className="num">Amount</th></tr></thead>
              <tbody>{events.map((e, i) => (
                <tr key={i}>
                  <td>{formatDate(e.at)}</td>
                  <td><span className={`badge ${e.kind === 'dispute_lost' ? 'danger' : e.kind === 'dispute_won' ? 'active' : 'pending'}`}>{EVENTS[e.kind] || e.kind}</span>{e.reason && <div className="muted small">{e.reason}</div>}</td>
                  <td>{e.subscription_id ? <a href={`/dashboard/subscriptions/${e.subscription_id}`}>{e.subscription}</a> : '—'}</td>
                  <td>{e.invoice_number || '—'}</td>
                  <td className="num">{e.amount == null ? '—' : money(e.amount, e.currency)}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
