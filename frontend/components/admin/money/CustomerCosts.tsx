import { useCallback, useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import type { Env } from '@/lib/platformAdmin';
import { Billing, UnitEconomics, econHeadline, gateText, moneyApi, monthLabel, ratioText, usd0 } from '@/lib/platformMoney';
import a from '@/styles/access.module.css';
import { AsOf, Banner, GatedKpi, Kpi, Section } from '../AdminKit';

// Money → Cost per customer. What we keep from each customer, what it costs to win one and how long that takes to earn
// back. Each number stays hidden until there is enough data for it, and lists what is missing instead.
export default function CustomerCosts({ env, onEnterCosts }: { env: Env; onEnterCosts?: () => void }) {
  const [d, setD] = useState<UnitEconomics | null>(null);
  const [billing, setBilling] = useState<Billing | null>(null);
  const [error, setError] = useState('');
  const [billingError, setBillingError] = useState('');
  const seq = useRef(0);
  const load = useCallback(() => {
    const mine = ++seq.current;
    setError('');
    moneyApi.billing(env)
      .then((b) => { if (mine === seq.current) { setBilling(b); setBillingError(''); } })
      .catch((err) => { if (mine === seq.current) setBillingError(err.message); });
    return moneyApi.unitEconomics(env, 12)
      .then((r) => { if (mine === seq.current) setD(r); })
      .catch((err) => { if (mine === seq.current) setError(err.message); });
  }, [env]);
  useEffect(() => { setD(null); setBilling(null); load(); }, [load]);

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!d) return <SkeletonTable rows={6} />;

  const gm = gateText(d.gross_margin_3m, 'pct');
  const cac = gateText(d.cac, 'usd');
  const payback = gateText(d.cac_payback_months, 'months');
  const ltv = gateText(d.ltv, 'usd');
  const arpa = ratioText(d.arpa, 'usd');

  return (
    <div className="card stack">
      <div className={a.row} style={{ justifyContent: 'space-between', alignItems: 'center' }}>
        <p style={{ margin: 0, fontWeight: 600 }}>{econHeadline(d)}</p>
        <AsOf asOf={d.as_of} />
      </div>
      {env === 'test' && <Banner tone="warn">Test companies: the revenue here is not real, but the costs are ErpJoy’s real costs.</Banner>}

      <Section title="Is each customer worth it?" line="Profit from the last 3 finished months. Cost to win a customer from the last 12.">
        <div className={a.kpis}>
          <GatedKpi label="Kept after direct costs, 3 months" value={gm.value} needs={gm.needs} kind={gm.kind}
            hint={gm.value ? `Revenue ${usd0(Number(d.gross_margin_3m.parts.revenue))}, direct costs ${usd0(Number(d.gross_margin_3m.parts.cost_of_revenue))}` : undefined} />
          <Kpi value={arpa.main} label="Average revenue per customer" hint={arpa.detail} />
          <GatedKpi label="Cost to win a customer" value={cac.value} needs={cac.needs} kind={cac.kind}
            hint={cac.value ? `${usd0(Number(d.cac.parts.spend))} ÷ ${d.cac.parts.new_accounts} new companies` : undefined} />
          <GatedKpi label="Time to earn that back" value={payback.value} needs={payback.needs} kind={payback.kind} hint={payback.value ? 'Target: under 12 months' : undefined} />
          <GatedKpi label="What a customer brings in over time" value={ltv.value} needs={ltv.needs} kind={ltv.kind}
            hint={ltv.value ? `With ${Math.round(Number(d.ltv.parts.monthly_logo_churn) * 1000) / 10}% of customers leaving each month` : undefined} />
        </div>
        {onEnterCosts && <div><button type="button" className="ghost" onClick={onEnterCosts}>Enter monthly costs</button></div>}
      </Section>

      <Section title="Month by month" line="Revenue is subscriptions earned in the month plus AI use charged. Direct costs are hosting, AI, payment fees and support.">
        <div className="table-wrap">
          <table className="table">
            <thead><tr><th scope="col">Month</th><th scope="col" className="num">Revenue</th><th scope="col" className="num">Hosting</th>
              <th scope="col" className="num">AI</th><th scope="col" className="num">Fees</th><th scope="col" className="num">Support</th>
              <th scope="col" className="num">Kept</th><th scope="col" className="num">Sales + marketing</th></tr></thead>
            <tbody>
              {[...d.months].reverse().map((m) => {
                const g = gateText(m.gross_margin, 'pct');
                const blank = (v: number | null) => (v == null ? <span className="muted">not entered</span> : usd0(v));
                return (
                  <tr key={m.month}>
                    <th scope="row">{monthLabel(m.month)}{m.complete ? '' : ' (so far)'}</th>
                    <td className="num">{usd0(m.revenue)}</td>
                    <td className="num">{blank(m.hosting)}</td>
                    <td className="num" title={m.ai_cost_source === 'entered' ? 'From the providers’ invoices' : 'Metered from AI use'}>{usd0(m.ai_cost)}{m.ai_cost_source === 'metered' ? ' (metered)' : ''}</td>
                    <td className="num">{blank(m.payment_fees)}</td>
                    <td className="num">{blank(m.support)}</td>
                    <td className="num" title={g.needs.join('; ')}>{g.value ?? <span className="muted">—</span>}</td>
                    <td className="num">{m.sales == null && m.marketing == null ? <span className="muted">not entered</span> : usd0((m.sales || 0) + (m.marketing || 0))}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </Section>

      <Section title="Card billing" line="Invoices and card payments for ErpJoy’s own plans, as reported by the card provider.">
        {billingError ? <ErrorNotice title="Card billing didn’t load" message={billingError} onRetry={load} /> : !billing ? <SkeletonTable rows={1} /> : !billing.connected ? (
          <p className="muted small" style={{ margin: 0 }}>No invoice or payment has been reported here yet.</p>
        ) : (
          <div className={a.kpis}>
            <Kpi value={String(billing.open_invoices)} label="Open invoices" hint={`${usd0(billing.open_invoices_due)} due`} />
            <Kpi value={String(billing.failed_payments_30d)} label="Failed payments, 30 days" bad={billing.failed_payments_30d > 0} />
            <Kpi value={String(billing.unmatched_events)} label="Payments not matched to a company" bad={billing.unmatched_events > 0} />
          </div>
        )}
      </Section>
    </div>
  );
}
