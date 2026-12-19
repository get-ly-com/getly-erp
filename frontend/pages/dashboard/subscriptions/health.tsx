import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Billing health (migration 6975): is subscription billing actually working for this company?
// Bills on time, card charges, declines recovered, provider notices booked, webhooks delivered, usage, emails.
export default function BillingHealth() {
  return <AppShell><HealthApp /></AppShell>;
}

const PERIODS = [7, 30, 90, 365];
type Tone = 'good' | 'warn' | 'bad' | '';

function Stat({ label, value, note, tone = '' }: { label: string; value: string; note?: string; tone?: Tone }) {
  const color = tone === 'bad' ? 'var(--danger, #b42318)' : tone === 'warn' ? 'var(--warning, #b54708)' : tone === 'good' ? 'var(--success, #067647)' : undefined;
  return (
    <div className="card" style={{ display: 'grid', gap: 4 }}>
      <span className="muted small">{label}</span>
      <strong style={{ fontSize: 'var(--text-lg, 1.25rem)', color }}>{value}</strong>
      {note && <span className="muted small">{note}</span>}
    </div>
  );
}

function Section({ title, children, line }: { title: string; line?: string; children: React.ReactNode }) {
  return (
    <section className="stack" aria-label={title}>
      <div>
        <h2 style={{ margin: 0, fontSize: 'var(--text-md)' }}>{title}</h2>
        {line && <p className="muted small" style={{ margin: '4px 0 0' }}>{line}</p>}
      </div>
      <div style={{ display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fill, minmax(180px, 1fr))' }}>{children}</div>
    </section>
  );
}

const pct = (n: number | null | undefined) => (n == null ? '—' : `${Number(n).toLocaleString(undefined, { maximumFractionDigits: 1 })}%`);
const secs = (n: number | null | undefined) => (n == null ? '—' : n < 90 ? `${Math.round(n)} s` : `${Math.round(n / 60)} min`);

function HealthApp() {
  const [days, setDays] = useState(30);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');

  const load = async (d = days) => {
    setData(null);
    try { setData(await rpc<any>('billing', 'billing_health', { p_days: d })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(days); }, [days]);

  const r = data?.runs || {};
  const c = data?.cards || {};
  const n = data?.notices || {};
  const w = data?.webhooks || {};
  const u = data?.usage || {};
  const e = data?.emails || {};
  const cur = data?.currency || 'USD';
  const regular = Number(r.on_time || 0) + Number(r.late || 0);

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Billing health</h1>
          <p className="muted">Whether subscription billing is working: bills on time, cards charged, failed payments won back, and notices that reached your books.</p>
        </div>
        <label>Period
          <select value={days} onChange={(ev) => setDays(Number(ev.target.value))}>
            {PERIODS.map((d) => <option key={d} value={d}>Last {d} days</option>)}
          </select>
        </label>
      </div>
      <ErrorNotice title="Could not load billing health" message={error} onRetry={() => load()} />
      {!data ? (error ? null : <SkeletonStats count={4} />) : (
        <>
          <Section title="Billing run" line="A bill should be made on the day its period starts. Bills for periods before a subscription was entered are counted as catch-up.">
            <Stat label="Bills on time" value={regular ? pct((100 * r.on_time) / regular) : '—'} note={`${r.on_time} of ${regular} regular bills`} tone={!regular ? '' : r.late ? 'warn' : 'good'} />
            <Stat label="Late bills" value={String(r.late)} note={r.late ? `Worst ${r.worst_days_late} days after the period started` : 'None'} tone={r.late ? 'warn' : 'good'} />
            <Stat label="Should have billed, not yet" value={String(r.unbilled_now)} note="Running subscriptions past their bill date" tone={r.unbilled_now ? 'bad' : 'good'} />
            <Stat label="Catch-up bills" value={String(r.catch_up)} note={r.last_bill_at ? `Last bill ${formatDate(r.last_bill_at)}` : 'No bills yet'} />
          </Section>

          <Section title="Saved cards and bank debits" line="Charges through your own payment provider.">
            <Stat label="Charged first time or after retry" value={pct(c.success_rate)} note={`${c.charged} of ${c.tries} tries · ${money(c.amount_charged, cur)}`} tone={c.success_rate == null ? '' : c.success_rate >= 90 ? 'good' : c.success_rate >= 75 ? 'warn' : 'bad'} />
            <Stat label="Failed bills won back" value={c.bills_failed ? pct((100 * c.bills_recovered) / c.bills_failed) : '—'} note={`${c.bills_recovered} of ${c.bills_failed} bills that failed at least once`} />
            <Stat label="Time to charge" value={secs(c.median_seconds)} note="Half of charges finish faster" />
            <Stat label="Waiting" value={String(c.waiting)} note={c.stuck ? `${c.stuck} stuck over an hour` : 'Bank debits and charges in progress'} tone={c.stuck ? 'bad' : ''} />
          </Section>
          {c.top_declines?.length > 0 && (
            <div className="card">
              <h3 style={{ margin: '0 0 8px', fontSize: 'var(--text-sm)' }}>Why payments failed</h3>
              <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>{c.top_declines.map((d: any) => <li key={d.reason}>{d.reason}: {d.n}</li>)}</ul>
            </div>
          )}

          <Section title="Notices from your payment provider" line={n.webhook_set ? (n.last_notice_at ? `Last notice ${formatDate(n.last_notice_at)}.` : 'Webhook set up, no notice received yet.') : 'No webhook set up yet: add it under Recovery.'}>
            <Stat label="Notices" value={String(n.notices)} tone={n.webhook_set ? '' : 'warn'} note={n.webhook_set ? undefined : 'Refunds and disputes won’t reach ErpJoy'} />
            <Stat label="Refunds" value={String(n.refunds)} />
            <Stat label="Disputes" value={String(n.disputes_opened)} note={`${n.disputes_won} won · ${n.disputes_lost} lost`} tone={n.disputes_lost ? 'warn' : ''} />
            <Stat label="Not in the books" value={String(n.not_booked)} note={n.not_booked ? 'See Recovery to fix and retry' : 'All booked'} tone={n.not_booked ? 'bad' : 'good'} />
          </Section>

          <Section title="Webhooks to your systems" line="Subscription events sent to your own webhooks (Integrations).">
            <Stat label="Delivered" value={w.sent ? pct((100 * w.delivered) / w.sent) : '—'} note={`${w.delivered} of ${w.sent}`} tone={!w.sent ? '' : w.failed ? 'warn' : 'good'} />
            <Stat label="Failed" value={String(w.failed)} note={w.retried ? `${w.retried} needed a retry` : undefined} tone={w.failed ? 'bad' : ''} />
            <Stat label="Delay" value={secs(w.median_delay_seconds)} note="From the change to your system receiving it" />
          </Section>

          <Section title="Usage and emails">
            <Stat label="Usage records" value={String(u.records)} note={`${u.from_api} from your app · ${u.unbilled_records} not billed yet`} />
            <Stat label="Prepaid units used" value={Number(u.prepaid_units_used).toLocaleString()} />
            <Stat label="Emails to customers" value={String(e.queued)} note={e.skipped ? `${e.skipped} skipped: ${e.skip_reasons.map((x: any) => x.reason).join('; ')}` : 'None skipped'} tone={e.skipped ? 'warn' : ''} />
          </Section>
        </>
      )}
    </div>
  );
}
