import { useCallback, useEffect, useState } from 'react';
import { PageHead, FilterPills } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { pctText } from '@/lib/marketing';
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
        <FilterPills label="Period" value={days} onChange={(v) => setDays(v as any)} options={[{ id: '7', label: '7 days' }, { id: '30', label: '30 days' }, { id: '90', label: '90 days' }, { id: '365', label: 'Year' }]} />
      </PageHead>
      {error ? <div className="card"><EmptyState icon="error" title="The numbers didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div>
        : !p ? <SkeletonTable rows={5} columns={4} /> : <>
          <div className="stats">
            <div className="card"><div className="stat-label">Revenue</div><div className="stat-value">{money(p.revenue.amount)}</div><span className="muted">{p.revenue.orders} invoices</span></div>
            <div className="card"><div className="stat-label">After a marketing click</div><div className="stat-value">{money(p.revenue.from_marketing)}</div><span className="muted">Bought within 30 days of clicking an email</span></div>
            <div className="card"><div className="stat-label">Marketing spend</div><div className="stat-value">{money(p.spend)}</div><span className="muted">{p.spend > 0 ? `Return ${(p.revenue.from_marketing / p.spend).toFixed(1)}×` : 'Add spend under Attribution'}</span></div>
            <div className="card"><div className="stat-label">Journeys</div><div className="stat-value">{p.journeys.entered}</div><span className="muted">{p.journeys.finished} finished · {p.journeys.goal} bought</span></div>
          </div>
          <div className="card table-wrap"><table>
            <thead><tr><th>Channel</th><th>Reached</th><th>Engaged</th><th>Clicked</th><th /></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.ch}>
                <td><strong>{r.ch}</strong></td>
                <td>{r.reach}</td>
                <td>{r.engaged} <span className="muted small">{pctText(r.engaged, r.reach)} {r.a}</span></td>
                <td>{r.action == null ? '-' : <>{r.action} <span className="muted small">{pctText(r.action, r.reach)}</span></>}</td>
                <td className="small muted">{r.note}</td>
              </tr>
            ))}</tbody>
          </table></div>
          <div className="card"><div className={m.fields}>
            <strong>Ad platforms</strong>
            <span className="small">{p.ads.syncs} audiences sent, {p.ads.uploaded} people uploaded. Spend and ad results stay in each platform’s own reports.</span>
          </div></div>
        </>}
    </div>
  );
}
