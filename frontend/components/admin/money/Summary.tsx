import { useCallback, useEffect, useRef, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate } from '@/lib/api';
import { Env, num, usd } from '@/lib/platformAdmin';
import { RevenueSummary, STATUS_LABEL, changeLine, funnelSteps, revenueApi, runwayLine } from '@/lib/platformRevenue';
import a from '@/styles/access.module.css';
import { AsOf, Banner, Kpi, Section } from '../AdminKit';

// Money → Summary. What comes in, what we keep, what is signed, prices, what may come next, and cash. Live shows only
// real companies; the numbers are refreshed every 15 minutes in the database.
export default function Summary({ env, onOpenContracts }: { env: Env; onOpenContracts: () => void }) {
  const [d, setD] = useState<RevenueSummary | null>(null);
  const [error, setError] = useState('');
  const [askCash, setAskCash] = useState(false);
  const seq = useRef(0);
  const load = useCallback(() => {
    const mine = ++seq.current;
    setError('');
    return revenueApi.summary(env)
      .then((r) => { if (mine === seq.current) setD(r); })
      .catch((err) => { if (mine === seq.current) setError(err.message); });
  }, [env]);
  useEffect(() => { setD(null); load(); }, [load]);

  const saveCash = async (v: Record<string, string>) => {
    setAskCash(false);
    try {
      await revenueApi.saveCash(`${v.month}-01`, Number(v.spend), Number(v.cash), v.note);
      toast.success('Cash saved');
      await load();
    } catch (err: any) { toast.error(err.message); }
  };

  return (
    <div className="stack">
      <div className={a.row} style={{ justifyContent: 'space-between', alignItems: 'center' }}>
        {d && <AsOf asOf={d.as_of} rebuilding={d.rebuilding_from && formatDate(d.rebuilding_from)} />}
      </div>
      {env === 'test' && (
        <Banner tone="warn">Test companies: our own demo and practice companies, and every company from before the first real customer. Never counted as revenue.</Banner>
      )}
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!d && !error && <SkeletonTable rows={6} />}
      {d && <Body d={d} env={env} onOpenContracts={onOpenContracts} onCash={() => setAskCash(true)} />}
      {askCash && (
        <PlatformAskModal
          title="Month-end cash" line="From your bank: what you spent in the month and what was left at its end, in US dollars." confirm="Save"
          fields={[
            { key: 'month', label: 'Month (YYYY-MM)', initial: new Date().toISOString().slice(0, 7), required: true },
            { key: 'spend', label: 'Spent in the month (USD)', type: 'number', min: 0, required: true },
            { key: 'cash', label: 'Cash at month end (USD)', type: 'number', min: 0, required: true },
            { key: 'note', label: 'Note' }
          ]}
          validate={(v) => {
            const e: Record<string, string> = {};
            if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(v.month.trim())) e.month = 'Like 2026-12.';
            if (v.spend.trim() && !(Number(v.spend) >= 0)) e.spend = 'Enter 0 or more.';
            if (v.cash.trim() && !(Number(v.cash) >= 0)) e.cash = 'Enter 0 or more.';
            return Object.keys(e).length ? e : null;
          }}
          onSubmit={saveCash} onClose={() => setAskCash(false)}
        />
      )}
    </div>
  );
}

function Body({ d, env, onOpenContracts, onCash }: { d: RevenueSummary; env: Env; onOpenContracts: () => void; onCash: () => void }) {
  const { money, keep, locked, price, next, cash, trust } = d;
  const noRevenue = !money.mrr && !locked.active_contracts && !next.quotes_out && !next.trials;
  const maxMrr = Math.max(1, ...money.series.map((s) => s.mrr));
  const pct = (n: number | null) => (n == null ? '—' : `${n}%`);

  return (
    <div className="card stack">
      {env === 'live' && noRevenue && (
        <EmptyState compact icon="chart" title="No paying customers yet"
          line="When a quote goes out or a contract is signed, add it under Contracts. Every number here comes from those contracts and from real AI use, never from guesses."
          action={{ label: 'Add a contract', onClick: onOpenContracts }} />
      )}

      <Section title="Money in" line="Monthly revenue from contracts that are signed and started, in US dollars at each contract’s signing-day rate.">
        <div className={a.kpis}>
          <Kpi value={usd(money.mrr)} label="Revenue a month" hint={changeLine(money.mrr, money.mrr_30d_ago, '30 days before')} />
          <Kpi value={usd(money.arr)} label="Over a year at this rate" />
          <Kpi value={usd(money.signed_not_live)} label="Signed, not started yet" />
        </div>
        <figure style={{ margin: 0 }}>
          <div aria-hidden="true" style={{ display: 'flex', gap: 4, alignItems: 'flex-end', height: 64 }}>
            {money.series.map((s) => (
              <div key={s.month} title={`${s.month}: ${usd(s.mrr)}`}
                style={{ flex: 1, height: `${Math.max(2, (s.mrr / maxMrr) * 64)}px`, background: s.mrr ? 'var(--accent)' : 'var(--border)', borderRadius: 2 }} />
            ))}
          </div>
          <figcaption className="muted small">Monthly revenue at each month end, last 12 months</figcaption>
          <table className="sr-only"><caption>Revenue by month</caption><tbody>
            {money.series.map((s) => <tr key={s.month}><th scope="row">{s.month}</th><td>{usd(s.mrr)}</td></tr>)}
          </tbody></table>
        </figure>
      </Section>

      <Section title="What we keep" line="This month: what companies were charged for AI against what the AI providers cost us.">
        <div className={a.kpis}>
          <Kpi value={usd(keep.ai_charge)} label="AI charged" hint={`Last month ${usd(keep.ai_charge_prev)}`} />
          <Kpi value={usd(keep.ai_cost)} label="AI provider cost" hint={`Last month ${usd(keep.ai_cost_prev)}`} />
          <Kpi value={usd(keep.ai_margin)} label={`Left over from AI${keep.ai_margin_pct == null ? '' : ` (${keep.ai_margin_pct}%)`}`} bad={keep.ai_margin < 0} />
        </div>
      </Section>

      <Section title="Signed" line="Contracts paying today, what ended this month, and what last year’s customers pay now against then.">
        <div className={a.kpis}>
          <Kpi value={num(locked.active_contracts)} label="Paying contracts" />
          <Kpi value={num(locked.churned_this_month)} label="Cancelled this month" hint={locked.churned_this_month ? `${usd(locked.churned_mrr_this_month)} a month lost` : undefined} bad={locked.churned_this_month > 0} />
          <Kpi value={pct(locked.nrr_pct)} label="Last year’s customers, paying now" hint={locked.nrr_pct == null ? 'Needs a customer paying a year ago' : undefined} />
        </div>
      </Section>

      <Section title="Prices" line="The price asked against the price agreed, across paying contracts.">
        <div className={a.kpis}>
          <Kpi value={usd(price.list_mrr)} label="Asked (monthly)" />
          <Kpi value={usd(price.actual_mrr)} label="Agreed (monthly)" />
          <Kpi value={pct(price.discount_pct)} label="Average discount" />
        </div>
      </Section>

      <Section title="Coming next" line="Quotes out, trials, and what companies that signed up in the last 30 days did.">
        <div className={a.kpis}>
          <Kpi value={num(next.quotes_out)} label="Quotes out" hint={next.quotes_out ? `${usd(next.quotes_out_usd)} a month if all sign` : undefined} />
          <Kpi value={num(next.trials)} label="On trial" />
          <Kpi value={num(next.signups_30d)} label="Signed up, 30 days" hint={changeLine(next.signups_30d, next.signups_prev_30d)} />
          <Kpi value={num(next.activated_30d)} label="Did real work, 30 days" hint={changeLine(next.activated_30d, next.activated_prev_30d)} />
        </div>
        <ol className={a.row} aria-label="Last 30 days, from signup to contract" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
          {funnelSteps(next.funnel).map((s, i) => (
            <li key={s.label} className={a.kpi} style={{ flex: 1 }}>
              <strong>{num(s.n)}</strong>
              <span>{i > 0 ? '→ ' : ''}{s.label}{s.pct != null && i > 0 ? ` · ${s.pct}%` : ''}</span>
            </li>
          ))}
        </ol>
      </Section>

      <Section title="Cash" line="Entered by you from the bank at each month end.">
        <div className={a.kpis}>
          <Kpi value={cash.cash == null ? '—' : usd(cash.cash)} label={cash.month ? `Cash at end of ${cash.month.slice(0, 7)}` : 'Cash'} />
          <Kpi value={cash.avg_spend_3m == null ? '—' : usd(cash.avg_spend_3m)} label="Average monthly spend" />
          <Kpi value={cash.runway_months == null ? '—' : `${cash.runway_months} months`} label="How long the cash lasts" hint={runwayLine(cash)} />
        </div>
        <div><button type="button" className="ghost" onClick={onCash}>Enter month-end numbers</button></div>
      </Section>

      <Section title="Service problems" line="Problems reported on the public status page.">
        <div className={a.kpis}>
          <Kpi value={num(trust.open_incidents)} label="Open now" bad={trust.open_incidents > 0} />
          <Kpi value={num(trust.incidents_30d)} label="In the last 30 days" />
        </div>
      </Section>

      <Section title="Per customer" line="What each company pays and what its AI cost us this month. What is left is the subscription plus AI charged, less the AI cost.">
        {d.customers.length === 0 ? (
          <p className="muted small" style={{ margin: 0 }}>No open contracts in {env === 'live' ? 'live' : 'test'} companies.</p>
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th scope="col">Company</th><th scope="col">Plan</th><th scope="col">Status</th><th scope="col" className="num">Pays a month</th><th scope="col" className="num">In USD</th><th scope="col" className="num">AI cost</th><th scope="col" className="num">What is left</th><th scope="col">Started</th></tr></thead>
              <tbody>
                {d.customers.map((c) => (
                  <tr key={c.id}>
                    <td>{c.company}</td>
                    <td>{c.plan_name}</td>
                    <td><StatusPill status={c.status === 'active' ? 'paid' : c.status === 'paused' ? 'overdue' : 'draft'} label={STATUS_LABEL[c.status]} /></td>
                    <td className="num">{Number(c.monthly).toLocaleString(undefined, { style: 'currency', currency: c.currency })}</td>
                    <td className="num">{usd(c.monthly_usd)}</td>
                    <td className="num">{usd(c.ai_cost_month)}</td>
                    <td className={`num ${c.margin_month < 0 ? a.no : ''}`}>{usd(c.margin_month)}</td>
                    <td>{c.starts_on ? formatDate(c.starts_on) : '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Section>

      <Section title="By country" line="Last 30 days, by each company's home country.">
        {d.by_country.length === 0 ? (
          <p className="muted small" style={{ margin: 0 }}>No signups, activity or revenue in the last 30 days.</p>
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th scope="col">Country</th><th scope="col" className="num">Signed up</th><th scope="col" className="num">Did real work</th><th scope="col" className="num">Revenue a month</th></tr></thead>
              <tbody>
                {d.by_country.map((r) => (
                  <tr key={r.country}>
                    <td>{r.country === '--' ? 'Not set' : r.country}</td>
                    <td className="num">{num(r.signups)}</td>
                    <td className="num">{num(r.activated)}</td>
                    <td className="num">{usd(r.mrr)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Section>
    </div>
  );
}
