import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dayText, moneyText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Campaign advisor (8250): a health score per email campaign from the last 90 days, with plain advice and the
// numbers behind it. Rules only; nothing is sent or changed. Hiding advice only hides it from this list.
export default function CampaignAdvisor() {
  return <AppShell><AdvisorApp /></AppShell>;
}

type Advice = { rule: string; title: string; why: string; points: number };
type Campaign = {
  id: string; name: string; sent: number; opened: number; clicked: number; open_pct: number; click_pct: number | null;
  bounce_pct: number; unsub_pct: number; cost: number; sales: number; orders: number; last_sent: string;
  roi_pct: number | null; score: number; advice: Advice[];
};
type Data = { as_of: string; campaigns: Campaign[] };

const scoreBadge = (s: number) => (s >= 80 ? 'good' : s >= 50 ? 'warn' : 'bad');
const scoreWord = (s: number) => (s >= 80 ? 'Healthy' : s >= 50 ? 'Could do better' : 'Needs work');

function AdvisorApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('marketing', 'ca8250_advice'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const hide = (c: Campaign, a: Advice) => run(async () => {
    try {
      await rpc('marketing', 'ca8250_hide', { p_campaign: c.id, p_rule: a.rule });
      toast.info('Advice hidden', { detail: `${a.title} on ${c.name}` });
      load();
    } catch (err: any) { toast.error('Couldn’t hide it', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Campaign advisor"
      line="A health score for each email campaign sent in the last 90 days, with simple advice for the next send. Every tip shows the numbers behind it." />
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="The advisor didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>;

  const list = data.campaigns;
  if (list.length === 0) {
    return (
      <div className="stack"><MarketingNav />{head}
        <EmptyState title="No campaigns to check yet"
          line="Campaigns show here once at least 20 emails have gone out in the last 90 days."
          action={{ label: 'Go to campaigns', href: '/dashboard/marketing' }} />
      </div>
    );
  }

  const avg = Math.round(list.reduce((s, c) => s + Number(c.score), 0) / list.length);
  const needWork = list.filter((c) => c.score < 50).length;
  const tips = list.reduce((s, c) => s + c.advice.length, 0);
  const cost = list.reduce((s, c) => s + Number(c.cost), 0);
  const sales = list.reduce((s, c) => s + Number(c.sales), 0);

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      <div className="stats">
        <Stat label="Average health" value={`${avg} / 100`} note={scoreWord(avg)} tone={avg >= 80 ? 'good' : avg >= 50 ? 'warn' : 'bad'} />
        <Stat label="Need work" value={needWork.toLocaleString()} note={`of ${list.length} campaigns`} tone={needWork ? 'warn' : undefined} />
        <Stat label="Tips to act on" value={tips.toLocaleString()} />
        <Stat label="Sales from clicks" value={moneyText(sales)} note={cost ? `Cost ${moneyText(cost)}` : 'No campaign costs entered'} />
      </div>

      <section className="card">
        <h2 className={m.title}>Campaigns</h2>
        <div className="table-wrap">
          <table>
            <thead>
              <tr><th>Campaign</th><th>Health</th><th>Opened</th><th>Clicked</th><th>Sales</th><th>Return</th><th>Tips</th></tr>
            </thead>
            <tbody>
              {list.map((c) => (
                <CampaignRow key={c.id} c={c} open={open === c.id} onToggle={() => setOpen(open === c.id ? null : c.id)}
                  onHide={(a) => hide(c, a)} canEdit={canEdit} busy={busy} />
              ))}
            </tbody>
          </table>
        </div>
        <p className="muted">
          How the score works: start at 100 and take points off for each problem found. Sales count when someone who
          clicked the email was invoiced within 30 days. Return = (sales - cost) / cost.
        </p>
      </section>
    </div>
  );
}

function CampaignRow({ c, open, onToggle, onHide, canEdit, busy }: {
  c: Campaign; open: boolean; onToggle: () => void; onHide: (a: Advice) => void; canEdit: boolean; busy: boolean;
}) {
  return (
    <>
      <tr>
        <td>
          <Link href={`/dashboard/marketing/campaign/${c.id}`}><strong>{c.name}</strong></Link>
          <div className="muted">{c.sent.toLocaleString()} sent, last {dayText(c.last_sent)}</div>
        </td>
        <td><span className={`badge ${scoreBadge(c.score)}`}>{c.score} - {scoreWord(c.score)}</span></td>
        <td>{c.open_pct}%</td>
        <td>{c.click_pct === null ? '-' : `${c.click_pct}%`}</td>
        <td>{moneyText(c.sales)}{c.orders ? <div className="muted">{c.orders} orders</div> : null}</td>
        <td>{c.roi_pct === null ? <span className="muted">No cost</span> : `${c.roi_pct}%`}</td>
        <td>
          {c.advice.length === 0 ? <span className="muted">None</span> : (
            <button type="button" className="button ghost" aria-expanded={open} onClick={onToggle}>
              {open ? 'Hide' : `Show ${c.advice.length}`}
            </button>
          )}
        </td>
      </tr>
      {open && c.advice.map((a) => (
        <tr key={a.rule}>
          <td colSpan={6}>
            <strong>{a.title}</strong>
            <div className="muted">Why? {a.why} (-{a.points} points)</div>
          </td>
          <td>
            {canEdit && (
              <button type="button" className="button ghost" disabled={busy} onClick={() => onHide(a)}>Done, hide</button>
            )}
          </td>
        </tr>
      ))}
    </>
  );
}
