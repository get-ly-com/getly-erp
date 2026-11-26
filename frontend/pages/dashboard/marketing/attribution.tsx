import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { dayText, moneyText, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Attribution() {
  return <AppShell><AttributionApp /></AppShell>;
}

type Row = {
  key: string; label: string | null; first_deals: number; first_revenue: number; last_deals: number; last_revenue: number;
  spend: number; leads: number; roi_first: number | null; roi_last: number | null; email: { sent: number | null; opened: number | null; clicked: number | null } | null;
};
type Data = {
  from: string; to: string; currency: string; won: number; revenue: number; attributed: number; spend: number; campaigns: Row[];
  deals: { id: string; title: string; contact: string | null; value: number; closed_at: string; first: string | null; last: string | null; touches: number }[];
  spend_rows: { id: string; utm_campaign: string; amount: number; spent_on: string; note: string | null }[];
};

const daysAgo = (n: number) => {
  const d = new Date(Date.now() - n * 86400000);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};
const RANGES = [{ label: '30 days', days: '30' }, { label: '90 days', days: '90' }, { label: '12 months', days: '365' }] as const;
type RangeKey = typeof RANGES[number]['days'];

function Roi({ value }: { value: number | null }) {
  if (value === null || value === undefined) return <span className="muted">-</span>;
  const n = Number(value);
  // Arrow plus sign, so a loss never relies on red alone.
  return <span className={n >= 0 ? m.roiGood : m.roiBad}><span aria-hidden="true">{n >= 0 ? '▲ ' : '▼ '}</span>{n >= 0 ? '+' : ''}{Math.round(n * 100)}%<span className="sr-only">{n >= 0 ? ' gain' : ' loss'}</span></span>;
}

function AttributionApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rangeKey, setRangeKey] = useState<RangeKey>('90');
  const [range, setRange] = useState({ from: daysAgo(90), to: today() });
  const pickRange = (k: RangeKey) => { setRangeKey(k); setRange({ from: daysAgo(Number(k)), to: today() }); };
  const [model, setModel] = useState<'first' | 'last'>('first');
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [spend, setSpend] = useState({ utm_campaign: '', amount: '', spent_on: today(), note: '' });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('marketing', 'attribution', { p_from: range.from, p_to: range.to }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [range]);
  useEffect(() => { load(); }, [load]);

  const addSpend = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'save_spend', { p_data: spend });
        toast.success('Spend added', { detail: `${moneyText(spend.amount, data?.currency)} on ${spend.utm_campaign}` });
        setSpend({ ...spend, amount: '', note: '' });
        load();
      } catch (err: any) { toast.error('Couldn’t add it', { detail: err.message }); }
    });
  };
  const removeSpend = (id: string, label: string) => run(async () => {
    if (!(await confirmDialog(`Remove ${label}? This can’t be undone.`))) return;
    try {
      await rpc('marketing', 'delete_spend', { p_id: id });
      toast.info('Spend removed');
      load();
    } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Attribution and return on spend" line="Which campaigns brought in the deals you won. First touch credits the campaign that first brought someone in; last touch credits the one just before they bought.">
      <Segmented label="Date range" value={rangeKey} onChange={pickRange} options={RANGES.map((r) => ({ value: r.days, label: r.label }))} />
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="The report didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={7} /></div>;

  const cur = data.currency;
  const rows = [...data.campaigns].sort((a, b) => (model === 'first' ? b.first_revenue - a.first_revenue : b.last_revenue - a.last_revenue) || b.spend - a.spend);
  const credited = rows.reduce((sum, r) => sum + Number(model === 'first' ? r.first_revenue : r.last_revenue), 0);
  const revOf = (r: Row) => Number(model === 'first' ? r.first_revenue : r.last_revenue) || 0;
  const roiOf = (r: Row) => (model === 'first' ? r.roi_first : r.roi_last);
  const fmt = (n: number) => moneyText(n, cur);
  // Paid campaigns that are losing money under the chosen model: the first thing to look at.
  const losing = rows.filter((r) => r.spend > 0 && roiOf(r) !== null && Number(roiOf(r)) < 0);
  const top = rows.filter((r) => revOf(r) > 0).slice(0, 8);
  const untraced = data.won - data.attributed;

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <Stat label="Return on spend" value={<Roi value={data.spend ? (credited - data.spend) / data.spend : null} />}
          note={data.spend ? `${fmt(credited)} credited, ${model === 'first' ? 'first' : 'last'} touch` : 'Add spend below to see the return'}
          tone={data.spend ? (credited >= data.spend ? 'good' : 'bad') : undefined} />
        <Stat label="Deals won" value={data.won.toLocaleString()} note={fmt(data.revenue)} />
        <Stat label="Traced to a campaign" value={pctText(data.attributed, data.won)} note={`${data.attributed} of ${data.won} deals`}
          tone={data.won && data.attributed / data.won < 0.5 ? 'warn' : undefined} />
        <Stat label="Marketing spend" value={fmt(data.spend)} note="Campaign costs and ads in this period" />
      </div>

      {(losing.length > 0 || untraced > 0) && (
        <section className="card" aria-labelledby="at-next">
          <h2 id="at-next" className={m.title}>Needs your attention</h2>
          <ul className={m.attention}>
            {losing.map((r) => (
              <li key={r.key}><span><span className="badge warn">Losing money</span> <strong>{r.label || r.key}</strong>: spent {fmt(r.spend)}, brought in {fmt(revOf(r))} ({model} touch).</span></li>
            ))}
            {untraced > 0 && (
              <li><span>{untraced} won {untraced === 1 ? 'deal isn’t' : 'deals aren’t'} traced to any campaign. Add utm tags to the links you share so they are.</span>
                <Link className="button ghost" href="/dashboard/marketing/pages">Landing pages</Link></li>
            )}
          </ul>
        </section>
      )}

      <section className="card">
        <div className={m.row} style={{ justifyContent: 'space-between', marginBottom: 'var(--s-3)' }}>
          <h3 className={m.title} style={{ margin: 0 }}>By campaign</h3>
          <Segmented label="Credit model" value={model} onChange={setModel} size="sm"
            options={[{ value: 'first', label: 'First touch' }, { value: 'last', label: 'Last touch' }]} />
        </div>
        {top.length > 0 && (
          <BarChart label="Revenue credited by campaign" fmt={fmt} rows={top.map((r) => ({ key: r.key, label: r.label || r.key, value: revOf(r) }))}
            summary={<><b>{fmt(credited)}</b> credited to {rows.filter((r) => revOf(r) > 0).length} campaigns. Hover or use arrow keys for each.</>} />
        )}
        {rows.length === 0 ? (
          <EmptyState compact icon="analytics" title="Nothing to credit yet" line="Share links with utm_campaign tags, use landing pages and email campaigns, and won deals show up here." />
        ) : (
          <div className="table-wrap"><table>
            <caption className="sr-only">Revenue, spend and return by campaign</caption>
            <thead><tr><th scope="col">Campaign</th><th scope="col" className={`num ${m.hideSm}`}>Sign-ups</th><th scope="col" className={`num ${m.hideSm}`}>Deals</th><th scope="col" className="num">Revenue</th><th scope="col" className={`num ${m.hideSm}`}>Spend</th><th scope="col" className="num">Return</th><th scope="col" className={m.hideSm}>Email</th></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.key}>
                <td className="wrap"><strong>{r.label || r.key}</strong><div className="muted small">{r.key}</div></td>
                <td className={`num ${m.hideSm}`}>{r.leads}</td>
                <td className={`num ${m.hideSm}`}>{model === 'first' ? r.first_deals : r.last_deals}</td>
                <td className="num">{moneyText(model === 'first' ? r.first_revenue : r.last_revenue, cur)}</td>
                <td className={`num ${m.hideSm}`}>{r.spend ? moneyText(r.spend, cur) : <span className="muted">-</span>}</td>
                <td className="num"><Roi value={model === 'first' ? r.roi_first : r.roi_last} /></td>
                <td className={m.hideSm}>{r.email && r.email.sent ? <span className="small">{r.email.sent} sent · {pctText(r.email.opened || 0, r.email.sent)} opened · {pctText(r.email.clicked || 0, r.email.sent)} clicked</span> : <span className="muted">-</span>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <div className={m.grid}>
        <section className="card">
          <h3 className={m.title}>Won deals</h3>
          {data.deals.length === 0 ? <p className="muted" style={{ margin: 0 }}>No deals won in this period.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th scope="col">Deal</th><th scope="col" className="num">Value</th><th scope="col" className={model === 'first' ? '' : m.hideSm}>First touch</th><th scope="col" className={model === 'last' ? '' : m.hideSm}>Last touch</th></tr></thead>
              <tbody>{data.deals.map((d) => (
                <tr key={d.id}>
                  <td className="wrap"><Link href={`/dashboard/crm/deal/${d.id}`}><strong>{d.title}</strong></Link><div className="muted small">{d.contact || 'No contact'} · {dayText(d.closed_at)}</div></td>
                  <td className="num">{moneyText(d.value, cur)}</td>
                  <td className={model === 'first' ? '' : m.hideSm}>{d.first || <span className="muted">Not traced</span>}</td>
                  <td className={model === 'last' ? '' : m.hideSm}>{d.last || <span className="muted">Not traced</span>}</td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
        </section>

        <section className="card">
          <h3 className={m.title}>Spend outside the app <span className="muted small">Ads, printing, sponsorships</span></h3>
          {canEdit && (
            <form onSubmit={addSpend} className={m.fields} style={{ marginBottom: 'var(--s-3)' }}>
              <div className="form-grid">
                <label>Campaign tag<input required value={spend.utm_campaign} maxLength={100} placeholder="spring-offer" list="campaign-tags" onChange={(e) => setSpend({ ...spend, utm_campaign: e.target.value })} /></label>
                <label>Amount ({cur})<input required inputMode="decimal" type="number" min="0.01" step="0.01" value={spend.amount} onChange={(e) => setSpend({ ...spend, amount: e.target.value })} /></label>
                <label>Date<input type="date" value={spend.spent_on} onChange={(e) => setSpend({ ...spend, spent_on: e.target.value })} /></label>
                <label>Note<input value={spend.note} maxLength={200} placeholder="LinkedIn ads" onChange={(e) => setSpend({ ...spend, note: e.target.value })} /></label>
              </div>
              <datalist id="campaign-tags">{data.campaigns.map((c) => <option key={c.key} value={c.key} />)}</datalist>
              <div className="form-actions"><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add spend'}</button></div>
            </form>
          )}
          {data.spend_rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>No spend recorded in this period.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th scope="col">When</th><th scope="col">Campaign</th><th scope="col" className="num">Amount</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{data.spend_rows.map((s) => (
                <tr key={s.id}><td>{dayText(s.spent_on)}</td><td>{s.utm_campaign}{s.note && <div className="muted small">{s.note}</div>}</td><td className="num">{moneyText(s.amount, cur)}</td>
                  <td className="row-actions">{canEdit && <button className="ghost small" aria-label={`Remove ${moneyText(s.amount, cur)} on ${s.utm_campaign}`} onClick={() => removeSpend(s.id, `${moneyText(s.amount, cur)} on ${s.utm_campaign}`)} disabled={busy}><Icon name="x" size={14} /></button>}</td></tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      </div>
    </div>
  );
}
