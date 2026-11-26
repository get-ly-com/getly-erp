import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { PageHead, FilterPills } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import Stat from '@/components/ui/Stat';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { RFM_LABEL, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Behaviour: real-time activity from your website and app, funnels with drop-off, and RFM churn groups
// from what customers actually bought.

export default function Behaviour() {
  return <AppShell><BehaviourApp /></AppShell>;
}

type Overview = {
  site_key: string | null; events: number; visitors: number; identified: number; sessions: number; live: number;
  top: { name: string; n: number; people: number }[]; pages: { url: string; n: number; exits: number }[];
  feed: { name: string; who: string; url: string | null; at: string }[]; daily: { d: string; n: number; people: number }[];
};
type Rfm = { segment: string; people: number; revenue: number; top: { key: string; name: string | null; revenue: number; orders: number; last_order: string }[] };
const RFM_LINE: Record<string, string> = {
  champions: 'Bought recently and often. Reward them, ask for reviews.',
  loyal: 'Buy regularly. Upsell and invite to a loyalty programme.',
  new_customer: 'First order was recent. Welcome them and make the second order easy.',
  needs_attention: 'Middling recency and frequency. A timely offer keeps them.',
  at_risk: 'Used to buy often, haven’t lately. Win them back before they go.',
  hibernating: 'Long gone. A last win-back try, then stop spending on them.'
};

function BehaviourApp() {
  const [days, setDays] = useState<'7' | '30' | '90'>('30');
  const [data, setData] = useState<Overview | null>(null);
  const [rfm, setRfm] = useState<Rfm[] | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      const [o, r] = await Promise.all([rpc<Overview>('marketing', 'behavior_overview', { p_days: Number(days) }), rpc<Rfm[]>('marketing', 'rfm_overview')]);
      setData(o); setRfm(r); setError('');
    } catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); const t = setInterval(load, 15000); return () => clearInterval(t); }, [load]);

  const origin = typeof window !== 'undefined' ? window.location.origin : 'https://app.get-ly.com';
  const snippet = data?.site_key ? `<script async src="${origin}/api/t?k=${data.site_key}"></script>` : '';
  const copy = (text: string) => navigator.clipboard.writeText(text).then(() => toast.success('Copied'), () => toast.error('Couldn’t copy'));

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Behaviour" line="What people do on your website and app as it happens, where they drop off, and which customers are about to leave." >
        <Segmented label="Period" value={days} onChange={setDays} options={[{ value: '7', label: '7 days' }, { value: '30', label: '30 days' }, { value: '90', label: '90 days' }]} />
      </PageHead>
      {error && <ErrorNotice title="Behaviour didn’t load" message={error} onRetry={load} />}
      {!data ? (!error && <div aria-busy="true"><SkeletonTable rows={4} columns={4} /></div>) : <>
        <div className="stats">
          <Stat label="On your site now" value={data.live.toLocaleString()} note="Last 5 minutes" />
          <Stat label="Visitors" value={data.visitors.toLocaleString()} note={`${pctText(data.identified, data.visitors)} known by email (${data.identified.toLocaleString()})`} />
          <Stat label="Sessions" value={data.sessions.toLocaleString()} />
          <Stat label="Events" value={data.events.toLocaleString()} />
        </div>

        {(() => {
          // What to act on: the page people leave from most, and customers about to go.
          const leaky = [...data.pages].filter((p) => p.n >= 20).sort((a, b) => b.exits / b.n - a.exits / a.n)[0];
          const risk = (rfm || []).find((g) => g.segment === 'at_risk' && g.people > 0);
          if (!leaky && !risk) return null;
          return (
            <section className="card" aria-labelledby="bh-next">
              <h2 id="bh-next" className={m.title}>Needs your attention</h2>
              <ul className={m.attention}>
                {risk && <li><span><span className="badge warn">At risk</span> {risk.people.toLocaleString()} customers used to buy often and haven’t lately. Win them back before they go.</span>
                  <Link className="button ghost" href="/dashboard/marketing/journeys">Start a win-back journey</Link></li>}
                {leaky && <li><span><span className="badge warn">Drop-off</span> {pctText(leaky.exits, leaky.n)} of visits end on <strong>{leaky.url.replace(/^https?:\/\//, '')}</strong>.</span></li>}
              </ul>
            </section>
          );
        })()}

        {data.daily.length > 1 && (
          <section className="card" aria-labelledby="bh-daily">
            <h2 id="bh-daily" className={m.title}>Visitors by day</h2>
            <BarChart label="Visitors by day" fmt={(n) => `${Math.round(n).toLocaleString()} people`} axisFmt={(n) => Math.round(n).toLocaleString()}
              rows={data.daily.map((d) => ({ key: d.d, label: new Date(d.d).toLocaleDateString(undefined, { day: 'numeric', month: 'short' }), value: d.people }))}
              summary={<><b>{data.visitors.toLocaleString()}</b> visitors in the last {days} days. Hover or use arrow keys for each day.</>} />
          </section>
        )}

        {data.events === 0 && (
          <div className="card"><div className={m.fields}>
            <h3 className={m.title}>Start tracking your website or app</h3>
            <span className={m.hint}>Paste this before {'</head>'} on every page. Page views and clicks are tracked by themselves.</span>
            <pre className="small" style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}>{snippet}</pre>
            <div className={m.row}><button className="small" onClick={() => copy(snippet)} aria-label="Copy the tracking snippet">Copy</button></div>
            <span className={m.hint}>Custom events: <code>getly(&apos;track&apos;, &apos;cart_abandoned&apos;, {'{'} value: 49 {'}'})</code>. When someone signs in or signs up: <code>getly(&apos;identify&apos;, &apos;anna@example.com&apos;)</code>. Apps and servers can POST JSON to <code>{origin}/api/t</code> with <code>{'{'} k, v, n, p, e {'}'}</code>.</span>
          </div></div>
        )}

        <div className={m.grid}>
          <div className="card table-wrap">
            <h3 className={m.title}>Top events</h3>
            {data.top.length === 0 ? <p className="muted small">Nothing yet.</p> : <table>
              <thead><tr><th scope="col">Event</th><th scope="col" className={`num ${m.hideSm}`}>Times</th><th scope="col" className="num">People</th></tr></thead>
              <tbody>{data.top.map((t) => <tr key={t.name}><td><code>{t.name}</code></td><td className={`num ${m.hideSm}`}>{t.n.toLocaleString()}</td><td className="num">{t.people.toLocaleString()}</td></tr>)}</tbody>
            </table>}
          </div>
          <div className="card table-wrap">
            <h3 className={m.title}>Pages and drop-off <span className="muted">exit = last page of a visit</span></h3>
            {data.pages.length === 0 ? <p className="muted small">Nothing yet.</p> : <table>
              <thead><tr><th scope="col">Page</th><th scope="col" className={`num ${m.hideSm}`}>Views</th><th scope="col" className="num">Exit rate</th></tr></thead>
              <tbody>{data.pages.map((p) => <tr key={p.url}><td className="small wrap">{p.url.replace(/^https?:\/\//, '')}</td><td className={`num ${m.hideSm}`}>{p.n.toLocaleString()}</td><td className="num">{pctText(p.exits, p.n)}</td></tr>)}</tbody>
            </table>}
          </div>
        </div>

        <Funnel known={data.top.map((t) => t.name)} days={Number(days)} />

        <div className="card table-wrap">
          <h3 className={m.title}>Live activity <span className="muted">updates every 15 seconds</span></h3>
          {data.feed.length === 0 ? <p className="muted small">Nothing yet.</p> : <table>
            <caption className="sr-only">Latest events</caption>
            <thead><tr><th scope="col">Event</th><th scope="col">Who</th><th scope="col" className={m.hideSm}>Page</th><th scope="col">When</th></tr></thead>
            <tbody>{data.feed.map((f, i) => <tr key={i}><td><code>{f.name}</code></td><td className="small">{f.who}</td><td className={`small muted ${m.hideSm}`}>{(f.url || '').replace(/^https?:\/\//, '').slice(0, 60)}</td><td className="small">{new Date(f.at).toLocaleTimeString()}</td></tr>)}</tbody>
          </table>}
        </div>
      </>}

      <div className="card">
        <h3 className={m.title}>Customers by RFM <span className="muted">recency, frequency and money, from Accounting invoices</span></h3>
        {!rfm ? <SkeletonTable rows={3} columns={3} /> : rfm.length === 0 ? <EmptyState icon="inbox" title="No customers with emails on invoices yet" line="RFM groups appear once invoices have the customer’s email." /> : (
          <div className={m.grid}>{rfm.map((g) => (
            <div key={g.segment} className={m.block}>
              <div className={m.blockHead}><strong>{RFM_LABEL[g.segment] || g.segment}</strong><span className={`badge ${g.segment === 'at_risk' || g.segment === 'hibernating' ? 'failed' : g.segment === 'champions' || g.segment === 'loyal' ? 'paid' : 'draft'}`}>{g.people.toLocaleString()} people</span></div>
              <span className="small muted">{RFM_LINE[g.segment]}</span>
              <span className="small">Revenue <span className="num">{Math.round(Number(g.revenue)).toLocaleString()}</span></span>
              <div className="small muted">{g.top.slice(0, 4).map((t) => t.name || t.key).join(', ')}{g.people > 4 ? ` and ${g.people - 4} more` : ''}</div>
            </div>
          ))}</div>
        )}
        <p className={m.hint}>Use these groups in Journeys (win-back, loyalty), Personalize experiences and Ad audiences.</p>
      </div>
    </div>
  );
}

function Funnel({ known, days }: { known: string[]; days: number }) {
  const [steps, setSteps] = useState<string[]>(['page_view', 'signup']);
  const [out, setOut] = useState<{ step: string; people: number }[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const go = () => run(async () => {
    try { setOut(await rpc('marketing', 'funnel', { p_steps: steps.filter(Boolean), p_days: days })); setError(''); }
    catch (err: any) { setError(err.message); }
  });
  return (
    <div className="card"><div className={m.fields}>
      <h3 className={m.title}>Funnel <span className="muted">people who did each step, in order</span></h3>
      <datalist id="getly-events">{known.map((k) => <option key={k} value={k} />)}</datalist>
      <div className={m.row}>
        {steps.map((s, i) => (
          <input key={i} list="getly-events" value={s} style={{ maxWidth: 170 }} aria-label={`Step ${i + 1}`}
            onChange={(e) => setSteps(steps.map((x, k) => (k === i ? e.target.value : x)))} />
        ))}
        {steps.length < 8 && <button className="small ghost" onClick={() => setSteps([...steps, ''])}>+ Step</button>}
        {steps.length > 2 && <button className="small ghost" onClick={() => setSteps(steps.slice(0, -1))}>− Step</button>}
        <button className="small" onClick={go} disabled={busy} aria-busy={busy || undefined}>{busy ? 'Working…' : 'Show funnel'}</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={go} />}
      {out && <p className="sr-only" role="status">Funnel ready: {out.length} steps.</p>}
      {out && out.map((s, i) => (
        <div key={i} className={m.rate}>
          <span><strong>{i + 1}. {s.step}</strong> · {s.people} people{i > 0 && ` · ${pctText(s.people, out[i - 1].people)} carried on, ${out[i - 1].people - s.people} dropped off`}</span>
          <div className={`${m.bar} ${m.good}`} aria-hidden="true"><i style={{ width: `${out[0].people ? (s.people / out[0].people) * 100 : 0}%` }} /></div>
        </div>
      ))}
    </div></div>
  );
}
