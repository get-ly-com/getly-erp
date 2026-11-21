import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav, { Attention, AttentionItem, Delta } from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, LineChart, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { compact, money, monthLabel } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/analytics.module.css';
import c from '@/styles/ceo.module.css';
import p from '@/styles/planning.module.css';

// The CEO view: the handful of numbers an owner checks first, worked out from the company's own books
// (ledger, invoices, bills, staff), with alerts that say what to do, the decisions those alerts call for
// (options side by side with their effect) and ranked opportunities. Recomputed every night at 02:15 UTC
// by the intelligence engine (migrations 838-840, 923, 924); owners and admins can refresh it on demand.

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
  opportunities: Opportunity[];
  decisions: Decision[];
};

type Opportunity = {
  id: string; key: string; title: string; description: string; category: 'cash' | 'cost' | 'sales';
  cash: number | null; annual: number | null; confidence: number | null; days: number | null; link: string | null;
  detail: Record<string, any>; status: 'open' | 'in_progress' | 'done' | 'dismissed'; priority: number | null; auto: boolean;
};

type DecisionOption = { id: string; label: string; effect: number | null; effect_label: string; detail: string };
type Decision = {
  id: string; key: string; question: string; context: string; options: DecisionOption[]; recommended: string | null;
  actions: string[]; status: 'open' | 'decided' | 'dismissed'; chosen: string | null; note: string | null;
  decided_at: string | null; decided_by: string | null;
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
  const [why, setWhy] = useState<Alert | null>(null);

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
        <button type="button" className="btn ghost small" onClick={() => setWhy(x)}>Why?</button>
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

      <Attention items={items} title="Needs attention" clear="All key numbers are within target" />

      <Decisions items={data.decisions} base={base} canAct={data.can_act} onChanged={load} />

      <Opportunities items={data.opportunities} base={base} canAct={data.can_act} onChanged={load} />

      <Benchmarks base={base} />

      <WhatIf m={m} base={base} />

      <Reports base={base} />

      <WhyPanel alert={why} base={base} onClose={() => setWhy(null)} />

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

// What the option does, in the unit it is measured in
const effectText = (o: DecisionOption, base: string) => {
  if (o.effect === null || o.effect === undefined) return <small>{o.effect_label}</small>;
  if (o.effect_label === 'months of runway') return <>{o.effect} months<small>of runway</small></>;
  if (o.effect_label === '% margin') return <>{o.effect}%<small>margin after</small></>;
  if (o.effect_label === 'overdue') return <>{money(o.effect, base)}<small>overdue</small></>;
  return <>{o.effect}<small>{o.effect_label}</small></>;
};

function Decisions({ items, base, canAct, onChanged }: { items: Decision[]; base: string; canAct: boolean; onChanged: () => Promise<void> }) {
  const open = items.filter((d) => d.status === 'open');
  const done = items.filter((d) => d.status !== 'open');
  if (!items.length) return null;
  return (
    <section className={c.section} aria-label="Decisions">
      <div className={c.sectionHead}>
        <h2>{open.length ? `Decisions to make: ${open.length}` : 'No decisions waiting'}</h2>
        <span className="muted small">Each option is worked out from your books. The recommended one is marked.</span>
      </div>
      {open.map((d) => <DecisionCard key={d.id} d={d} base={base} canAct={canAct} onChanged={onChanged} />)}
      {done.length > 0 && (
        <Card title="Decided">
          <ul className={c.history}>
            {done.map((d) => {
              const pick = d.options.find((o) => o.id === d.chosen);
              return (
                <li key={d.id}>
                  <span className={`badge ${d.status === 'decided' ? 'done' : ''}`}>{d.status === 'decided' ? 'Decided' : 'Not now'}</span>
                  <span><b>{d.question}</b>{pick ? <> {pick.label}</> : null}{d.note ? <span className="muted"> “{d.note}”</span> : null}</span>
                  <span className="muted small">{d.decided_by ? `${d.decided_by}, ` : ''}{d.decided_at ? when(d.decided_at) : ''}</span>
                  {canAct && <ReopenDecision d={d} onChanged={onChanged} />}
                </li>
              );
            })}
          </ul>
        </Card>
      )}
    </section>
  );
}

function ReopenDecision({ d, onChanged }: { d: Decision; onChanged: () => Promise<void> }) {
  const busy = useSubmit();
  const reopen = () => busy.run(async () => {
    try {
      await rpc('analytics', 'ceo_decide', { p_id: d.id, p_status: 'open' });
      toast.success('Back on the list');
      await onChanged();
    } catch (err: any) { toast.error('Not reopened', { detail: err.message }); }
  });
  return <button type="button" className="btn ghost small" disabled={busy.busy} onClick={reopen}>Reopen</button>;
}

function DecisionCard({ d, base, canAct, onChanged }: { d: Decision; base: string; canAct: boolean; onChanged: () => Promise<void> }) {
  const [pick, setPick] = useState<string>(d.recommended || '');
  const [note, setNote] = useState('');
  const busy = useSubmit();
  useEffect(() => { setPick(d.recommended || ''); }, [d.id, d.recommended]);

  const save = (status: 'decided' | 'dismissed') => busy.run(async () => {
    try {
      await rpc('analytics', 'ceo_decide', { p_id: d.id, p_status: status, p_option: status === 'decided' ? pick : null, p_note: note || null });
      toast.success(status === 'decided' ? 'Decision recorded' : 'Set aside for 30 days');
      setNote('');
      await onChanged();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  return (
    <article className={`card ${c.decision}`}>
      <div>
        <h3 className={c.question}>{d.question}</h3>
        <p className={c.context}>{d.context}</p>
      </div>
      <fieldset className={c.options} disabled={!canAct || busy.busy}>
        <legend className="sr-only">{d.question}</legend>
        {d.options.map((o) => (
          <label key={o.id} className={`${c.option} ${pick === o.id ? c.picked : ''} ${canAct ? '' : c.readonly}`}>
            <input type="radio" name={`decision-${d.id}`} value={o.id} checked={pick === o.id} onChange={() => setPick(o.id)} />
            <span className={c.optionLabel}>{o.label}{o.id === d.recommended && <span className={c.recommended}>Recommended</span>}</span>
            <span className={c.effect}>{effectText(o, base)}</span>
            <span className={c.optionDetail}>{o.detail}</span>
          </label>
        ))}
      </fieldset>
      {d.actions?.length > 0 && (
        <div>
          <span className="stat-label">First steps</span>
          <ol className={c.steps}>{d.actions.map((s) => <li key={s}>{s}</li>)}</ol>
        </div>
      )}
      {canAct ? (
        <div className={c.noteRow}>
          <label className="small">Note for the record (optional)
            <textarea value={note} maxLength={2000} onChange={(e) => setNote(e.target.value)} placeholder="Why this option, who does it, by when" />
          </label>
          <div className={c.actions}>
            <button type="button" className="btn" disabled={!pick || busy.busy} onClick={() => save('decided')}>
              {busy.busy ? 'Saving…' : 'Record decision'}
            </button>
            <button type="button" className="btn ghost" disabled={busy.busy} onClick={() => save('dismissed')}>Not now</button>
            <span className="muted small">“Not now” hides this question for 30 days.</span>
          </div>
        </div>
      ) : <p className="muted small">The owner or an admin records the decision.</p>}
    </article>
  );
}

const STATUS_TEXT: Record<Opportunity['status'], string> = { open: 'Not started', in_progress: 'In progress', done: 'Done', dismissed: 'Not for us' };

function Opportunities({ items, base, canAct, onChanged }: { items: Opportunity[]; base: string; canAct: boolean; onChanged: () => Promise<void> }) {
  const busy = useSubmit();
  if (!items.length) return null;
  const live = items.filter((o) => o.status === 'open' || o.status === 'in_progress');
  const yearly = live.reduce((s, o) => s + Number(o.annual || 0), 0);
  const cash = live.reduce((s, o) => s + Number(o.cash || 0), 0);

  const setStatus = (o: Opportunity, status: Opportunity['status']) => busy.run(async () => {
    try {
      await rpc('analytics', 'ceo_opportunity_status', { p_id: o.id, p_status: status });
      toast.success(`Marked ${STATUS_TEXT[status].toLowerCase()}`);
      await onChanged();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  return (
    <Card title={live.length ? `Opportunities: ${live.length}` : 'Opportunities'}
      aside={<span className="muted small">
        {[cash > 0 ? `${compact(cash, base)} cash to collect` : '', yearly > 0 ? `${compact(yearly, base)} a year` : ''].filter(Boolean).join(' · ') || 'Nothing open'}
      </span>}>
      <ol className={c.opps}>
        {items.map((o, i) => {
          const closed = o.status === 'done' || o.status === 'dismissed';
          return (
            <li key={o.id} className={`${c.opp} ${closed ? c.closed : ''}`}>
              <span className={c.rank} aria-label={closed ? STATUS_TEXT[o.status] : `Priority ${o.priority ?? i + 1}`}>{closed ? '✓' : o.priority ?? i + 1}</span>
              <div>
                <p className={c.oppTitle}>{o.title}</p>
                <p className={c.oppText}>{o.description}</p>
                {o.key === 'win_back' && Array.isArray(o.detail?.top) && (
                  <p className={c.oppMeta}>Biggest: {o.detail.top.map((t: any) => `${t.name} (${compact(t.sales_12m, base)})`).join(', ')}</p>
                )}
                <p className={c.oppMeta}>
                  {o.confidence !== null ? `${Math.round(Number(o.confidence) * 100)}% likely` : ''}
                  {o.days ? ` · about ${o.days} days` : ''}
                  {o.auto ? ' · Cleared by your books' : ''}
                </p>
              </div>
              <div className={c.money}>
                {o.cash ? <><strong>{money(o.cash, base)}</strong><span>cash in</span></> : null}
                {o.annual ? <><strong>{money(o.annual, base)}</strong><span>a year</span></> : null}
              </div>
              <div className={c.oppActions}>
                {canAct ? (
                  <select aria-label={`Status of ${o.title}`} value={o.status} disabled={busy.busy}
                    onChange={(e) => setStatus(o, e.target.value as Opportunity['status'])}>
                    {(Object.keys(STATUS_TEXT) as Opportunity['status'][]).map((k) => <option key={k} value={k}>{STATUS_TEXT[k]}</option>)}
                  </select>
                ) : <span className={`badge ${o.status}`}>{o.auto ? 'Cleared' : STATUS_TEXT[o.status]}</span>}
                {o.link && !closed && <Link className="btn ghost small" href={o.link}>Open</Link>}
              </div>
            </li>
          );
        })}
      </ol>
    </Card>
  );
}

type ReportCol = { key: string; label: string; type: 'text' | 'money' | 'pct' | 'num' | 'date' | 'month' };
type ReportEntry = { key: string; group: string; title: string; question: string; available: boolean };
type ReportData = { key: string; title: string; summary: string; columns: ReportCol[]; rows: Record<string, any>[]; base: string; generated_at: string;
  param?: string; options?: { value: string; label: string }[]; option_label?: string };
type Coverage = { module_areas: number; measures: number; trades: number; countries: number; countries_verified: number; your_trade: string | null; your_country: string | null };

const cell = (v: any, type: ReportCol['type'], base: string) => {
  if (v === null || v === undefined || v === '') return '—';
  if (type === 'money') return money(v, base);
  if (type === 'pct') return `${v}%`;
  if (type === 'num') return typeof v === 'number' ? v.toLocaleString() : String(v);
  if (type === 'month') return monthLabel(String(v), true);
  if (type === 'date') return new Date(String(v)).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
  return String(v);
};

// Report library: each one runs a real query on the books when opened (migration 925)
function Reports({ base }: { base: string }) {
  const [list, setList] = useState<{ industry: { code: string; name: string } | null; coverage?: Coverage; reports: ReportEntry[] } | null>(null);
  const [optQuery, setOptQuery] = useState('');
  const [error, setError] = useState('');
  const [open, setOpen] = useState<ReportEntry | null>(null);
  const [report, setReport] = useState<ReportData | null>(null);
  const [reportError, setReportError] = useState('');
  const [showAll, setShowAll] = useState(false);

  useEffect(() => {
    rpc<{ industry: { code: string; name: string } | null; coverage?: Coverage; reports: ReportEntry[] }>('analytics', 'ceo_reports')
      .then(setList).catch((err) => setError(err.message));
  }, []);

  const show = async (r: ReportEntry, param: string | null = null) => {
    setOpen(r); setReport(null); setReportError('');
    if (!param) setOptQuery('');
    try { setReport(await rpc<ReportData>('analytics', 'ceo_report', { p_key: r.key, p_param: param })); }
    catch (err: any) { setReportError(err.message); }
  };

  const saveCsv = () => {
    if (!report) return;
    downloadCsv(`${report.key}-${new Date().toISOString().slice(0, 10)}.csv`, [
      report.columns.map((c2) => c2.label),
      ...report.rows.map((row) => report.columns.map((c2) => (row[c2.key] ?? '') as any))
    ]);
  };

  if (error) return <ErrorNotice message={error} />;
  if (!list) return null;
  const ready = list.reports.filter((r) => r.available);
  const missing = list.reports.filter((r) => !r.available);
  const groups = Array.from(new Set(ready.map((r) => r.group)));

  return (
    <Card title={`Reports: ${ready.length}`} aside={<span className="muted small">Worked out from your books when you open one</span>}>
      {list.coverage && (
        <p className="muted small" style={{ marginTop: 0 }}>
          Built for your business: {list.coverage.module_areas} module areas ({list.coverage.measures} measures), your trade out of {list.coverage.trades.toLocaleString()} and
          your country out of {list.coverage.countries} ({list.coverage.countries_verified} with verified tax rules). Open the trade or country report to switch to any other.
        </p>
      )}
      <div className={c.reportGroups}>
        {groups.map((g) => (
          <div key={g} className={c.reportGroup}>
            <span className="stat-label">{g}</span>
            <ul className={c.reportList}>
              {ready.filter((r) => r.group === g).map((r) => (
                <li key={r.key}>
                  <button type="button" className={c.reportBtn} onClick={() => show(r)}>
                    <strong>{r.title}</strong>
                    <span>{r.question}</span>
                  </button>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </div>
      {missing.length > 0 && (
        <p className="muted small" style={{ marginTop: 12 }}>
          {missing.length} more report{missing.length === 1 ? '' : 's'} appear once you have the records they need
          {showAll ? <>: {missing.map((r) => r.title).join(', ')}.</> : <> (<button type="button" className="link" onClick={() => setShowAll(true)}>which</button>).</>}
        </p>
      )}

      <Drawer open={!!open} title={open?.title || ''} subtitle={open?.question} onClose={() => setOpen(null)} width={880}
        footer={report && report.rows.length > 0 ? <button type="button" className="btn ghost" onClick={saveCsv}>Download CSV</button> : undefined}>
        {reportError ? <ErrorNotice message={reportError} onRetry={() => open && show(open)} />
          : !report ? <SkeletonStats />
            : (
              <div className="stack">
                {report.options && report.options.length > 0 && (
                  <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
                    <label className="small" style={{ minWidth: 200 }}>Find {String(report.option_label || '').toLowerCase()}
                      <input type="search" value={optQuery} placeholder={`Type to filter ${report.options.length.toLocaleString()}`} onChange={(e) => setOptQuery(e.target.value)} />
                    </label>
                    <label className="small" style={{ flex: 1, minWidth: 220 }}>{report.option_label}
                      <select value={report.param || ''} onChange={(e) => open && show(open, e.target.value)}>
                        {report.options.filter((o) => o.value === report.param || !optQuery || o.label.toLowerCase().includes(optQuery.toLowerCase())).slice(0, 400)
                          .map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
                      </select>
                    </label>
                  </div>
                )}
                <p>{report.summary}</p>
                {report.rows.length === 0 ? <EmptyState icon="analytics" title="Nothing to show" line="There are no records for this report yet." /> : (
                  <div className="table-wrap">
                    <table>
                      <thead><tr>{report.columns.map((col) => <th key={col.key} className={col.type === 'text' || col.type === 'month' || col.type === 'date' ? '' : 'num'}>{col.label}</th>)}</tr></thead>
                      <tbody>
                        {report.rows.map((row, i) => (
                          <tr key={i}>{report.columns.map((col) => <td key={col.key} className={col.type === 'text' || col.type === 'month' || col.type === 'date' ? '' : 'num'}>{cell(row[col.key], col.type, report.base || base)}</td>)}</tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
                <p className="muted small">Worked out {when(report.generated_at)}.</p>
              </div>
            )}
      </Drawer>
    </Card>
  );
}

type Explain = {
  metric: string; headline: string; causes: string[]; checks: string[];
  drivers: {
    accounts: { account: string; type: string; now: number; before: number; change: number }[];
    customers: { customer: string; now: number; before: number; change: number }[];
    overdue_invoices: { invoice: string | null; customer: string; amount: number; due: string; days_late: number }[];
    cash_out_90d?: { account: string; amount: number }[];
  };
};

// "Why?" on an alert: what moved the number, worked out by rules from the books (migration 926/927)
function WhyPanel({ alert, base, onClose }: { alert: Alert | null; base: string; onClose: () => void }) {
  const [data, setData] = useState<Explain | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    if (!alert) return;
    setData(null); setError('');
    rpc<Explain>('analytics', 'ceo_explain', { p_metric: alert.metric }).then(setData).catch((err) => setError(err.message));
  }, [alert]);
  const d = data?.drivers;
  const Table = ({ head, rows }: { head: string[]; rows: (string | number)[][] }) => (
    <div className={`table-wrap ${c.tableBox}`}><table>
      <thead><tr>{head.map((h, i) => <th key={h} className={i ? 'num' : ''}>{h}</th>)}</tr></thead>
      <tbody>{rows.map((r, i) => <tr key={i}>{r.map((v, j) => <td key={j} className={j ? 'num' : ''}>{v}</td>)}</tr>)}</tbody>
    </table></div>
  );
  return (
    <Drawer open={!!alert} title={alert ? `Why: ${LABEL[alert.metric] || alert.metric}` : ''} subtitle="What moved this number, from your books" onClose={onClose} width={760}>
      {error ? <ErrorNotice message={error} /> : !data ? <SkeletonStats /> : (
        <div className="stack">
          <p className={c.question}>{data.headline}</p>
          {data.causes.length > 0 && (
            <div><span className="stat-label">Biggest causes</span><ol className={c.steps}>{data.causes.map((t) => <li key={t}>{t}</li>)}</ol></div>
          )}
          {data.checks.length > 0 && (
            <div className="card" style={{ background: 'var(--warn-soft)' }}>
              <span className="stat-label">Check before acting</span>
              <ul className={c.steps}>{data.checks.map((t) => <li key={t}>{t}</li>)}</ul>
            </div>
          )}
          {d && d.accounts.length > 0 && (data.metric === 'net_margin_pct' || data.metric === 'revenue_growth_pct') && (
            <div><span className="stat-label">Accounts, last 30 days against the 30 before</span>
              <Table head={['Account', 'Before', 'Now', 'Change']} rows={d.accounts.map((a2) => [a2.account, money(a2.before, base), money(a2.now, base), money(a2.change, base)])} /></div>
          )}
          {d && d.customers.length > 0 && (
            <div><span className="stat-label">Customers, last 30 days against the 30 before</span>
              <Table head={['Customer', 'Before', 'Now', 'Change']} rows={d.customers.map((x) => [x.customer, money(x.before, base), money(x.now, base), money(x.change, base)])} /></div>
          )}
          {d && d.overdue_invoices.length > 0 && (
            <div><span className="stat-label">Overdue invoices</span>
              <Table head={['Customer', 'Invoice', 'Amount', 'Days late']} rows={d.overdue_invoices.map((x) => [x.customer, x.invoice || '—', money(x.amount, base), x.days_late])} /></div>
          )}
          {d?.cash_out_90d && d.cash_out_90d.length > 0 && (
            <div><span className="stat-label">Where cash went, last 90 days</span>
              <Table head={['Paid for', 'Amount']} rows={d.cash_out_90d.map((x) => [x.account, money(x.amount, base)])} /></div>
          )}
          <p className="muted small">Worked out by fixed rules from your ledger and invoices. Nothing here is guessed.</p>
        </div>
      )}
    </Drawer>
  );
}

type Bench = {
  industry: string | null; sector: string | null; computed_at: string | null;
  metrics: { metric: string; higher_is_better: boolean; you: number | null; group: string | null; group_key: string | null; n: number | null;
    p25: number | null; p50: number | null; p75: number | null; quartile: 'top' | 'upper' | 'lower' | 'bottom' | null }[];
};
const BENCH_LABEL: Record<string, string> = { ...LABEL, revenue_per_employee_annual: 'Sales per employee' };
const QUARTILE: Record<string, { text: string; cls: string }> = {
  top: { text: 'Top quarter', cls: 'done' }, upper: { text: 'Above middle', cls: 'info' },
  lower: { text: 'Below middle', cls: 'pending' }, bottom: { text: 'Bottom quarter', cls: 'overdue' }
};
const benchValue = (metric: string, v: number | null, base: string) =>
  v === null || v === undefined ? '—' : metric.endsWith('_pct') ? `${v}%` : metric === 'dso_days' ? `${v} days` : metric === 'cash_runway_months' ? `${v} months` : money(v, base);

// How the company compares with other Get-ly companies: quartiles only, groups of 5 or more, nobody named
function Benchmarks({ base }: { base: string }) {
  const [b, setB] = useState<Bench | null>(null);
  useEffect(() => { rpc<Bench>('analytics', 'ceo_benchmarks').then(setB).catch(() => setB(null)); }, []);
  if (!b) return null;
  const rows = b.metrics.filter((x) => x.n);
  const groupName = (x: Bench['metrics'][number]) => x.group === 'industry' ? 'your industry' : x.group === 'sector' ? `${x.group_key}` : 'all Get-ly companies';
  return (
    <Card title="How you compare" aside={<span className="muted small">Other Get-ly companies, never named, groups of 5 or more</span>}>
      {rows.length === 0 ? <p className="muted">Not enough similar companies yet to compare fairly.</p> : (
        <div className={`table-wrap ${c.tableBox}`}><table>
          <thead><tr><th>Measure</th><th className="num">You</th><th className="num">Middle</th><th className="num">Middle half</th><th>Where you sit</th><th>Compared with</th></tr></thead>
          <tbody>
            {rows.map((x) => (
              <tr key={x.metric}>
                <td>{BENCH_LABEL[x.metric] || x.metric}</td>
                <td className="num">{benchValue(x.metric, x.you, base)}</td>
                <td className="num">{benchValue(x.metric, x.p50, base)}</td>
                <td className="num">{benchValue(x.metric, x.p25, base)} to {benchValue(x.metric, x.p75, base)}</td>
                <td>{x.quartile ? <span className={`badge ${QUARTILE[x.quartile].cls}`}>{QUARTILE[x.quartile].text}</span> : '—'}</td>
                <td className="muted small">{groupName(x)} ({x.n})</td>
              </tr>
            ))}
          </tbody>
        </table></div>
      )}
      <p className="muted small" style={{ marginTop: 8 }}>
        {b.industry ? 'Your own industry is used once 5 or more active companies share it; until then the wider group is shown. ' : ''}
        Only companies with sales in the last 90 days count. Updated nightly.
      </p>
    </Card>
  );
}

function Slider({ label, value, set, min, max, hint }: { label: string; value: number; set: (v: number) => void; min: number; max: number; hint: string }) {
  return (
    <label className={c.noteRow}>
      <span className="small"><b>{label}: {value > 0 ? '+' : ''}{value}%</b> <span className="muted">{hint}</span></span>
      <input type="range" min={min} max={max} step={1} value={value} onChange={(e) => set(Number(e.target.value))} aria-label={label} />
    </label>
  );
}

// What if: move the levers and see profit, margin and runway. Plain arithmetic on this month's numbers.
function WhatIf({ m, base }: { m: Metrics; base: string }) {
  const [price, setPrice] = useState(0);
  const [volume, setVolume] = useState(0);
  const [cut, setCut] = useState(0);
  const [collect, setCollect] = useState(0);
  const rev = Number(m.revenue_30d || 0);
  const cost = Number(m.expenses_30d || 0);
  const burn = Number(m.monthly_burn || 0);
  const cash = Number(m.cash_balance || 0);
  const overdue = Number(m.ar_overdue || 0);
  const rev2 = rev * (1 + price / 100) * (1 + volume / 100);
  const cost2 = cost * (1 - cut / 100);
  const profit = rev - cost, profit2 = rev2 - cost2;
  const margin2 = rev2 > 0 ? Math.round((profit2 / rev2) * 1000) / 10 : null;
  const cash2 = cash + overdue * (collect / 100);
  const burn2 = burn * (1 - cut / 100);
  const runway = burn > 0 ? cash / burn : null;
  const runway2 = burn2 > 0 ? cash2 / burn2 : null;
  const reset = () => { setPrice(0); setVolume(0); setCut(0); setCollect(0); };
  const changed = price || volume || cut || collect;
  return (
    <Card title="What if" aside={changed ? <button type="button" className="btn ghost small" onClick={reset}>Reset</button> : <span className="muted small">Move a lever to see the effect</span>}>
      <div className={c.reportGroups}>
        <div className="stack">
          <Slider label="Prices" value={price} set={setPrice} min={-20} max={30} hint="same customers, new prices" />
          <Slider label="Sales volume" value={volume} set={setVolume} min={-50} max={100} hint="more or fewer orders" />
          <Slider label="Costs" value={cut} set={setCut} min={0} max={50} hint="cut from this month's costs" />
          <Slider label="Overdue collected" value={collect} set={setCollect} min={0} max={100} hint={`of ${money(overdue, base)} overdue`} />
        </div>
        <div className="stats" style={{ alignContent: 'start' }}>
          <Stat label="Profit, a month" value={money(profit2, base)} tone={profit2 < 0 ? 'bad' : 'good'} note={changed ? `Now ${money(profit, base)}` : 'Last 30 days'} />
          <Stat label="Margin" value={margin2 === null ? '—' : `${margin2}%`} tone={margin2 !== null && margin2 < 5 ? (margin2 < 0 ? 'bad' : 'warn') : 'good'} note={changed ? `Now ${pct(m.net_margin_pct)}` : 'Last 30 days'} />
          <Stat label="Cash runway" value={runway2 === null ? '—' : `${Math.round(runway2 * 10) / 10} months`} tone={runway2 !== null && runway2 < 6 ? (runway2 < 3 ? 'bad' : 'warn') : 'good'}
            note={changed && runway !== null ? `Now ${Math.round(runway * 10) / 10} months` : `Cash ${money(cash2, base)}`} />
        </div>
      </div>
      <p className="muted small" style={{ marginTop: 8 }}>
        Sales = last 30 days × prices × volume. Costs = last 30 days less your cut; costs that grow with volume are not added, so a big volume rise looks better here than it will be.
      </p>
    </Card>
  );
}
