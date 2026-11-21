import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav, { Attention, AttentionItem, Delta } from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, LineChart, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { compact, money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/analytics.module.css';
import p from '@/styles/planning.module.css';

// The CEO view: the handful of numbers an owner checks first, worked out from the company's own books
// (ledger, invoices, bills, staff), with alerts that say what to do. Recomputed every night at 02:15 UTC
// by the intelligence engine (migrations 838-840); owners and admins can refresh it on demand.

type Metrics = Partial<Record<
  'revenue_30d' | 'revenue_prev_30d' | 'revenue_growth_pct' | 'expenses_30d' | 'net_profit_30d' | 'net_margin_pct'
  | 'cash_balance' | 'monthly_burn' | 'cash_runway_months' | 'ar_outstanding' | 'ar_overdue' | 'ar_overdue_pct'
  | 'dso_days' | 'ap_outstanding' | 'ap_overdue' | 'headcount' | 'revenue_per_employee_annual' | 'top_customer_share_pct', number>>;

type Alert = {
  id: string; level: 'RED' | 'YELLOW'; metric: string; issue: string; value: number; target: number;
  impact: number | null; action: string; status: 'active' | 'acknowledged'; since: string; acknowledged_at: string | null;
};

type Overview = {
  role: string; can_act: boolean; base: string; as_of: string | null; computed_at: string | null;
  metrics: Metrics | null; prev: Metrics | null;
  trend: { date: string; revenue: number; expenses: number; profit: number; cash: number }[];
  forecast: Record<string, { next: number | null; direction: string; change: number | null }>;
  alerts: Alert[];
  resolved: { id: string; level: string; metric: string; issue: string; resolved_at: string }[];
};

const LABEL: Record<string, string> = {
  cash_runway_months: 'Cash runway', net_margin_pct: 'Net margin', revenue_growth_pct: 'Sales growth',
  ar_overdue_pct: 'Overdue receivables', dso_days: 'Days to get paid', top_customer_share_pct: 'Biggest customer share'
};

// Where each alert can be acted on in the ERP
const FIX: Record<string, { label: string; href: string }> = {
  cash_runway_months: { label: 'Cash flow', href: '/saas/finance' },
  net_margin_pct: { label: 'Profit and loss', href: '/saas/accounting/reports' },
  revenue_growth_pct: { label: 'Sales report', href: '/saas/analytics/reports' },
  ar_overdue_pct: { label: 'Overdue invoices', href: '/saas/accounting/invoices' },
  dso_days: { label: 'Invoices', href: '/saas/accounting/invoices' },
  top_customer_share_pct: { label: 'Customers', href: '/saas/crm' }
};

const pct = (v: number | undefined | null) => (v === undefined || v === null ? '—' : `${v}%`);
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

export default function CeoPage() {
  return <AppShell><CeoApp /></AppShell>;
}

function CeoApp() {
  const account = useAccount();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const busy = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('analytics', 'ceo_overview'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const refresh = () => busy.run(async () => {
    try {
      const r = await rpc<{ skipped?: boolean; new_alerts?: number }>('analytics', 'ceo_refresh');
      toast.success(r.skipped ? 'Already up to date (refreshed in the last 5 minutes)' : `Recalculated from your books${r.new_alerts ? `, ${r.new_alerts} new alert${r.new_alerts === 1 ? '' : 's'}` : ''}`);
      await load();
    } catch (err: any) { toast.error('Couldn’t recalculate', { detail: err.message }); }
  });

  const setStatus = (alert: Alert, status: 'acknowledged' | 'active') => busy.run(async () => {
    try {
      await rpc('analytics', 'ceo_alert_status', { p_alert: alert.id, p_status: status });
      toast.success(status === 'acknowledged' ? 'Marked as seen' : 'Back on the list');
      await load();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>CEO view</h1>
        <p className="muted">The numbers that matter most, from your own books, with what to do about them.</p>
      </div>
      {data?.can_act && data.metrics && (
        <button type="button" className="btn" onClick={refresh} disabled={busy.busy}>{busy.busy ? 'Working…' : 'Recalculate now'}</button>
      )}
    </div>
  );

  if (error) return <div className="stack"><AnalyticsNav />{head}<ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AnalyticsNav />{head}<SkeletonStats /></div>;

  if (!data.metrics) {
    return (
      <div className="stack">
        <AnalyticsNav />{head}
        <div className="card">
          <EmptyState icon="analytics" title="Nothing to work out yet"
            line="The CEO view reads your ledger. Record sales and costs in Accounting and it fills in overnight."
            action={data.can_act ? { label: 'Recalculate now', onClick: refresh } : { label: 'Go to Accounting', href: '/saas/accounting' }} />
        </div>
      </div>
    );
  }

  const m = data.metrics;
  const b = data.prev || {};
  const base = data.base || 'USD';
  const red = data.alerts.filter((x) => x.level === 'RED' && x.status === 'active').length;
  const risk = data.alerts.filter((x) => x.status === 'active').reduce((s, x) => s + Number(x.impact || 0), 0);

  const items: AttentionItem[] = data.alerts.map((x) => ({
    key: x.id,
    tone: x.level === 'RED' ? 'danger' : 'warn',
    flag: x.status === 'acknowledged' ? 'Seen' : x.level === 'RED' ? 'Urgent' : 'Watch',
    text: (
      <>
        <b>{LABEL[x.metric] || x.metric}: {x.metric.endsWith('_pct') ? `${x.value}%` : x.metric === 'dso_days' ? `${x.value} days` : x.metric === 'cash_runway_months' ? `${x.value} months` : x.value}</b>
        {' '}(target {x.metric.endsWith('_pct') ? `${x.target}%` : x.target}).{' '}{x.action}
        {Number(x.impact) > 0 && <span className="muted"> About {money(x.impact, base)} at stake.</span>}
      </>
    ),
    action: (
      <span style={{ display: 'inline-flex', gap: 8 }}>
        {FIX[x.metric] && <Link className="btn ghost small" href={FIX[x.metric].href}>{FIX[x.metric].label}</Link>}
        {data.can_act && (x.status === 'active'
          ? <button type="button" className="btn ghost small" disabled={busy.busy} onClick={() => setStatus(x, 'acknowledged')}>Mark seen</button>
          : <button type="button" className="btn ghost small" disabled={busy.busy} onClick={() => setStatus(x, 'active')}>Reopen</button>)}
      </span>
    )
  }));

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>CEO view</h1>
          <p className={a.headline}>
            <span>Profit, last 30 days</span>
            <strong>{money(m.net_profit_30d, base)} <span className={a.word}>{Number(m.net_profit_30d) >= 0 ? 'profit' : 'loss'}</span></strong>
            <span>
              {red ? `${red} urgent alert${red === 1 ? '' : 's'}` : 'No urgent alerts'}
              {risk > 0 ? `, about ${compact(risk, base)} at stake` : ''}. Worked out {data.computed_at ? when(data.computed_at) : 'today'} from your books.
            </span>
          </p>
        </div>
        {data.can_act && <button type="button" className="btn" onClick={refresh} disabled={busy.busy}>{busy.busy ? 'Working…' : 'Recalculate now'}</button>}
      </div>

      <Attention items={items} title="Needs your decision" clear="All key numbers are within target" />

      <div className="stats">
        <Stat label="Sales, last 30 days" value={money(m.revenue_30d, base)}
          note={<><Delta now={m.revenue_30d || 0} before={m.revenue_prev_30d || 0} /> against the 30 days before</>} />
        <Stat label="Net margin" value={pct(m.net_margin_pct)} tone={m.net_margin_pct === undefined ? undefined : m.net_margin_pct < 0 ? 'bad' : m.net_margin_pct < 5 ? 'warn' : 'good'}
          note={`Costs ${money(m.expenses_30d, base)}`} />
        <Stat label="Cash" value={money(m.cash_balance, base)}
          note={<><Delta now={m.cash_balance || 0} before={b.cash_balance || 0} /> since last month end</>} />
        <Stat label="Cash runway" value={m.cash_runway_months === undefined ? '—' : m.cash_runway_months < 0 ? 'Overdrawn' : `${m.cash_runway_months} months`}
          tone={m.cash_runway_months === undefined ? undefined : m.cash_runway_months < 3 ? 'bad' : m.cash_runway_months < 6 ? 'warn' : 'good'}
          note={`At ${money(m.monthly_burn, base)} a month`} />
      </div>

      <div className="stats">
        <Stat label="Customers owe you" value={money(m.ar_outstanding, base)}
          tone={(m.ar_overdue_pct || 0) > 30 ? 'bad' : (m.ar_overdue_pct || 0) > 15 ? 'warn' : undefined}
          note={`${money(m.ar_overdue, base)} overdue (${pct(m.ar_overdue_pct)})`} />
        <Stat label="Days to get paid" value={m.dso_days === undefined ? '—' : `${m.dso_days} days`}
          tone={m.dso_days === undefined ? undefined : m.dso_days > 75 ? 'bad' : m.dso_days > 45 ? 'warn' : 'good'} note="Average, from open invoices" />
        <Stat label="You owe suppliers" value={money(m.ap_outstanding, base)} note={`${money(m.ap_overdue, base)} overdue`} />
        <Stat label="Biggest customer" value={pct(m.top_customer_share_pct)}
          tone={(m.top_customer_share_pct || 0) > 50 ? 'bad' : (m.top_customer_share_pct || 0) > 30 ? 'warn' : undefined}
          note={m.headcount ? `${m.headcount} staff, ${compact(m.revenue_per_employee_annual || 0, base)} sales each a year` : 'Share of the last 12 months’ sales'} />
      </div>

      <Card title="Twelve months" aside={<span className="muted small">Rolling 30 days at each month end</span>}>
        <LineChart title="Sales, costs and cash over twelve months" months={data.trend.map((t) => t.date)}
          format={(v) => compact(v, base)}
          series={[
            { key: 'revenue', label: 'Sales', className: p.lineActual, values: data.trend.map((t) => Number(t.revenue)) },
            { key: 'expenses', label: 'Costs', className: p.linePipe, values: data.trend.map((t) => Number(t.expenses)) },
            { key: 'cash', label: 'Cash', className: p.lineBlend, values: data.trend.map((t) => Number(t.cash)) }
          ]} />
        <div className={p.chartLegend}>
          <span className={p.legendActual}><i />Sales</span>
          <span className={p.legendPipe}><i />Costs</span>
          <span className={p.legendBlend}><i />Cash</span>
        </div>
      </Card>

      {data.resolved.length > 0 && (
        <Card title="Recently fixed">
          <ul className="plain">
            {data.resolved.map((r) => (
              <li key={r.id}><span className="badge">Fixed</span> {LABEL[r.metric] || r.metric} back within target <span className="muted small">{when(r.resolved_at)}</span></li>
            ))}
          </ul>
        </Card>
      )}

      <p className="muted small">
        Thresholds: runway under 6 months, margin under 5%, sales down more than 5%, over 15% of receivables overdue,
        more than 45 days to get paid, or one customer over 30% of sales. Twice as bad is urgent. Compare with your plan in <Link href="/saas/analytics/variance">Variance</Link>.
      </p>
    </div>
  );
}
