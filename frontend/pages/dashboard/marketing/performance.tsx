import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { CompareBars } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { pct, pctText } from '@/lib/marketing';
import m from '@/styles/marketing.module.css';

// Performance: every channel side by side, and the revenue that followed a marketing click.

export default function Performance() {
  return <AppShell><PerformanceApp /></AppShell>;
}

type P = {
  email: { sent: number; opened: number; clicked: number; bounced: number; unsubscribed: number; campaign: number; journey: number };
  sms: { sent: number; delivered: number; failed: number };
  whatsapp: { sent: number; delivered: number; read: number; failed: number };
  inapp: { created: number; seen: number; clicked: number };
  web: { visits: number; leads: number };
  experiences: { shown: number; clicked: number };
  journeys: { entered: number; finished: number; goal: number };
  ads: { syncs: number; uploaded: number };
  spend: number;
  revenue: { orders: number; amount: number; from_marketing: number };
};
const money = (n: number) => Math.round(Number(n || 0)).toLocaleString();

function PerformanceApp() {
  const [days, setDays] = useState<'7' | '30' | '90' | '365'>('30');
  const [p, setP] = useState<P | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setP(await rpc<P>('marketing', 'performance', { p_days: Number(days) })); setError(''); } catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const rows = p ? [
    { ch: 'Email', reach: p.email.sent, engaged: p.email.opened, action: p.email.clicked, note: `${p.email.campaign} from campaigns, ${p.email.journey} from journeys · ${p.email.bounced} bounced · ${p.email.unsubscribed} unsubscribed`, a: 'opened', b: 'clicked' },
    { ch: 'SMS', reach: p.sms.sent, engaged: p.sms.delivered, action: null, note: `${p.sms.failed} failed`, a: 'delivered', b: '' },
    { ch: 'WhatsApp', reach: p.whatsapp.sent, engaged: p.whatsapp.read, action: null, note: `${p.whatsapp.delivered} delivered · ${p.whatsapp.failed} failed`, a: 'read', b: '' },
    { ch: 'In-app', reach: p.inapp.created, engaged: p.inapp.seen, action: p.inapp.clicked, note: 'Cards shown by the site and app tracker', a: 'seen', b: 'clicked' },
    { ch: 'Website personalisation', reach: p.experiences.shown, engaged: p.experiences.clicked, action: null, note: 'Experiences shown and clicked', a: 'clicked', b: '' },
    { ch: 'Landing pages', reach: p.web.visits, engaged: p.web.leads, action: null, note: 'Visits and sign-ups', a: 'became leads', b: '' }
  ] : [];

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Performance" line="Every channel side by side, and the money that followed a marketing click.">
        <Segmented label="Period" value={days} onChange={setDays} options={[{ value: '7', label: '7 days' }, { value: '30', label: '30 days' }, { value: '90', label: '90 days' }, { value: '365', label: 'Year' }]} />
      </PageHead>
      {error ? <ErrorNotice title="The numbers didn’t load" message={error} onRetry={load} />
        : !p ? <div className="stack" aria-busy="true"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={4} /></div> : <>
          <p className="sr-only" role="status" aria-live="polite">Showing the last {days === '365' ? 'year' : `${days} days`}</p>
          {(() => {
            const used = rows.filter((r) => r.reach > 0);
            const failing = [
              p.sms.sent && p.sms.failed / p.sms.sent > 0.05 ? `${p.sms.failed} SMS failed (${pctText(p.sms.failed, p.sms.sent)})` : '',
              p.whatsapp.sent && p.whatsapp.failed / p.whatsapp.sent > 0.05 ? `${p.whatsapp.failed} WhatsApp messages failed (${pctText(p.whatsapp.failed, p.whatsapp.sent)})` : '',
              p.email.sent && p.email.bounced / p.email.sent > 0.02 ? `${p.email.bounced} emails bounced (${pctText(p.email.bounced, p.email.sent)}); clean the list before the next send` : ''
            ].filter(Boolean);
            const weakest = used.length > 1 ? [...used].sort((a, b) => pct(a.engaged, a.reach) - pct(b.engaged, b.reach))[0] : null;
            if (!failing.length && !weakest) return null;
            return (
              <section className="card" aria-labelledby="pf-next">
                <h2 id="pf-next" className={m.title}>Needs your attention</h2>
                <ul className={m.attention}>
                  {failing.map((f) => <li key={f}><span><span className="badge warn">Delivery</span> {f}</span></li>)}
                  {weakest && <li><span><span className="badge">Weakest channel</span> <strong>{weakest.ch}</strong>: only {pctText(weakest.engaged, weakest.reach)} {weakest.a}.</span></li>}
                </ul>
              </section>
            );
          })()}
          <div className="stats">
            <Stat label="After a marketing click" value={money(p.revenue.from_marketing)} note={`${pctText(p.revenue.from_marketing, p.revenue.amount)} of all revenue; bought within 30 days of clicking an email`} />
            <Stat label="Revenue" value={money(p.revenue.amount)} note={`${p.revenue.orders.toLocaleString()} invoices`} />
            <Stat label="Marketing spend" value={money(p.spend)} href={p.spend > 0 ? undefined : '/dashboard/marketing/attribution'}
              note={p.spend > 0 ? `Return ${(p.revenue.from_marketing / p.spend).toFixed(1)}×` : 'Add spend under Attribution'}
              tone={p.spend > 0 ? (p.revenue.from_marketing >= p.spend ? 'good' : 'bad') : undefined} />
            <Stat label="Journeys" value={p.journeys.entered.toLocaleString()} note={`${p.journeys.finished} finished · ${p.journeys.goal} bought`} />
          </div>
          {rows.some((r) => r.reach > 0) && (
            <section className="card" aria-labelledby="pf-rates">
              <h2 id="pf-rates" className={m.title}>Engagement rate by channel <span className="muted small">share of people reached who opened, read or clicked</span></h2>
              <CompareBars rows={rows.filter((r) => r.reach > 0).map((r) => ({ label: `${r.ch} (${r.a})`, pct: pct(r.engaged, r.reach), tone: 'accent' as const }))}
                note="The table below has the counts behind each bar." />
            </section>
          )}
          <div className="card table-wrap"><table>
            <caption className="sr-only">Reach and engagement by channel</caption>
            <thead><tr><th scope="col">Channel</th><th scope="col" className="num">Reached</th><th scope="col">Engaged</th><th scope="col" className={m.hideSm}>Clicked</th><th scope="col" className={m.hideSm}>Notes</th></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.ch}>
                <td><strong>{r.ch}</strong></td>
                <td className="num">{r.reach.toLocaleString()}</td>
                <td><span className="num">{r.engaged.toLocaleString()}</span> <span className="muted small">{pctText(r.engaged, r.reach)} {r.a}</span></td>
                <td className={m.hideSm}>{r.action == null ? '-' : <><span className="num">{r.action.toLocaleString()}</span> <span className="muted small">{pctText(r.action, r.reach)}</span></>}</td>
                <td className={`small muted ${m.hideSm}`}>{r.note}</td>
              </tr>
            ))}</tbody>
          </table></div>
          <div className="card"><div className={m.fields}>
            <h2 className={m.title} style={{ margin: 0 }}>Ad platforms</h2>
            <span className="small">{p.ads.syncs} audiences sent, {p.ads.uploaded} people uploaded. Spend and ad results stay in each platform’s own reports.</span>
          </div></div>
        </>}
    </div>
  );
}
