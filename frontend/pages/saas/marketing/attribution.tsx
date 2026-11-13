import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { dayText, moneyText, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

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
const RANGES = [{ label: 'Last 30 days', days: 30 }, { label: 'Last 90 days', days: 90 }, { label: 'Last 12 months', days: 365 }];

function Roi({ value }: { value: number | null }) {
  if (value === null || value === undefined) return <span className="muted">-</span>;
  const n = Number(value);
  return <span className={n >= 0 ? m.roiGood : m.roiBad}>{n >= 0 ? '+' : ''}{Math.round(n * 100)}%</span>;
}

function AttributionApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [range, setRange] = useState({ from: daysAgo(90), to: today() });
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
  const removeSpend = (id: string) => run(async () => {
    try {
      await rpc('marketing', 'delete_spend', { p_id: id });
      load();
    } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Attribution and return on spend" line="Which campaigns brought in the deals you won. First touch credits the campaign that first brought someone in; last touch credits the one just before they bought.">
      <div className={m.model} role="group" aria-label="Date range">
        {RANGES.map((r) => <button key={r.days} type="button" aria-pressed={range.from === daysAgo(r.days) && range.to === today()} onClick={() => setRange({ from: daysAgo(r.days), to: today() })}>{r.label}</button>)}
      </div>
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<div className="card"><EmptyState icon="error" title="The report didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data) return <div className="stack"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={7} /></div>;

  const cur = data.currency;
  const rows = [...data.campaigns].sort((a, b) => (model === 'first' ? b.first_revenue - a.first_revenue : b.last_revenue - a.last_revenue) || b.spend - a.spend);
  const credited = rows.reduce((sum, r) => sum + Number(model === 'first' ? r.first_revenue : r.last_revenue), 0);

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <div className="card"><div className="stat-label">Deals won</div><div className="stat-value">{data.won}</div><span className="muted">{moneyText(data.revenue, cur)}</span></div>
        <div className="card"><div className="stat-label">Traced to a campaign</div><div className="stat-value">{pctText(data.attributed, data.won)}</div><span className="muted">{data.attributed} of {data.won} deals</span></div>
        <div className="card"><div className="stat-label">Marketing spend</div><div className="stat-value">{moneyText(data.spend, cur)}</div><span className="muted">Campaign costs and ads in this period</span></div>
        <div className="card"><div className="stat-label">Return on spend</div><div className="stat-value"><Roi value={data.spend ? (credited - data.spend) / data.spend : null} /></div><span className="muted">{model === 'first' ? 'First touch' : 'Last touch'}</span></div>
      </div>

      <section className="card">
        <div className={m.row} style={{ justifyContent: 'space-between', marginBottom: 'var(--s-3)' }}>
          <h3 className={m.title} style={{ margin: 0 }}>By campaign</h3>
          <div className={m.model} role="group" aria-label="Credit">
            <button type="button" aria-pressed={model === 'first'} onClick={() => setModel('first')}>First touch</button>
            <button type="button" aria-pressed={model === 'last'} onClick={() => setModel('last')}>Last touch</button>
          </div>
        </div>
        {rows.length === 0 ? (
          <EmptyState compact icon="analytics" title="Nothing to credit yet" line="Share links with utm_campaign tags, use landing pages and email campaigns, and won deals show up here." />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>Campaign</th><th className="num">Sign-ups</th><th className="num">Deals</th><th className="num">Revenue</th><th className="num">Spend</th><th className="num">Return</th><th>Email</th></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.key}>
                <td className="wrap"><strong>{r.label || r.key}</strong><div className="muted small">{r.key}</div></td>
                <td className="num">{r.leads}</td>
                <td className="num">{model === 'first' ? r.first_deals : r.last_deals}</td>
                <td className="num">{moneyText(model === 'first' ? r.first_revenue : r.last_revenue, cur)}</td>
                <td className="num">{r.spend ? moneyText(r.spend, cur) : <span className="muted">-</span>}</td>
                <td className="num"><Roi value={model === 'first' ? r.roi_first : r.roi_last} /></td>
                <td>{r.email && r.email.sent ? <span className="small">{r.email.sent} sent · {pctText(r.email.opened || 0, r.email.sent)} opened · {pctText(r.email.clicked || 0, r.email.sent)} clicked</span> : <span className="muted">-</span>}</td>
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
              <thead><tr><th>Deal</th><th className="num">Value</th><th>First touch</th><th>Last touch</th></tr></thead>
              <tbody>{data.deals.map((d) => (
                <tr key={d.id}>
                  <td className="wrap"><Link href={`/saas/crm/deal/${d.id}`}><strong>{d.title}</strong></Link><div className="muted small">{d.contact || 'No contact'} · {dayText(d.closed_at)}</div></td>
                  <td className="num">{moneyText(d.value, cur)}</td>
                  <td>{d.first || <span className="muted">Not traced</span>}</td>
                  <td>{d.last || <span className="muted">Not traced</span>}</td>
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
                <label>Amount<input required type="number" min="0.01" step="0.01" value={spend.amount} onChange={(e) => setSpend({ ...spend, amount: e.target.value })} /></label>
                <label>Date<input type="date" value={spend.spent_on} onChange={(e) => setSpend({ ...spend, spent_on: e.target.value })} /></label>
                <label>Note<input value={spend.note} maxLength={200} placeholder="LinkedIn ads" onChange={(e) => setSpend({ ...spend, note: e.target.value })} /></label>
              </div>
              <datalist id="campaign-tags">{data.campaigns.map((c) => <option key={c.key} value={c.key} />)}</datalist>
              <div className="form-actions"><button className="primary" disabled={busy}>Add spend</button></div>
            </form>
          )}
          {data.spend_rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>No spend recorded in this period.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th>When</th><th>Campaign</th><th className="num">Amount</th><th /></tr></thead>
              <tbody>{data.spend_rows.map((s) => (
                <tr key={s.id}><td>{dayText(s.spent_on)}</td><td>{s.utm_campaign}{s.note && <div className="muted small">{s.note}</div>}</td><td className="num">{moneyText(s.amount, cur)}</td>
                  <td className="row-actions">{canEdit && <button className="ghost small" aria-label="Remove" onClick={() => removeSpend(s.id)} disabled={busy}><Icon name="x" size={14} /></button>}</td></tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      </div>
    </div>
  );
}
