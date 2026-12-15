import Link from 'next/link';
import { EstimateBadge } from '@/components/OriginBadge';
import { useEffect, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import CrmNav from '@/components/CrmNav';
import ChurnRadar from '@/components/ChurnRadar';
import ContractRadar from '@/components/ContractRadar';
import ContactGaps from '@/components/ContactGaps';
import OneOrderCustomers from '@/components/OneOrderCustomers';
import SpendDrop from '@/components/SpendDrop';
import { DealForm } from '@/components/CrmForms';
import CustomerValueMap from '@/components/CustomerValueMap';
import RepScoreboard from '@/components/RepScoreboard';
import PipelineHygiene from '@/components/PipelineHygiene';
import ServeCostCard from '@/components/ServeCostCard';
import SecondOrderCard from '@/components/SecondOrderCard';
import ReorderDue from '@/components/ReorderDue';
import { BarChart } from '@/components/ui/DataViz';
import { ActivityChecklist, Bars, ChecklistSkeleton, RecordDrawer, StatTile, openInDrawer } from '@/components/CrmRecord';
import EmptyState from '@/components/EmptyState';
import { scoreBadge, scoreLabel } from '@/components/LeadForms';
import SourceRoi from '@/components/SourceRoi';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { plural } from '@/lib/format';
import { store } from '@/lib/ui';
import styles from '@/styles/crm.module.css';
import ErrorNotice from '@/components/ErrorNotice';

const monthName = (month: string) =>
  new Date(`${month}-01T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

const cheeredKey = (tenant: string, day: string) => `getly:crm-caught-up:${tenant}:${day}`;

export default function Crm() {
  return <AppShell><TodayApp /></AppShell>;
}

function TodayApp() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [data, setData] = useState<any>(null);
  const [leads, setLeads] = useState<any>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [lead, setLead] = useState<any>(null);
  const [cleared, setCleared] = useState(false);
  const [dateLine, setDateLine] = useState('');
  const box = useRef<HTMLElement>(null);

  const load = async () => {
    try {
      const [overview, summary] = await Promise.all([api.get('/api/crm/overview'), api.get('/api/crm/leads/summary')]);
      setData(overview);
      setLeads(summary);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
    setDateLine(new Date().toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric' }));
  }, []);

  // Ticking off the last one is a real win: a burst of confetti, once a day
  const allDone = (from: Element | null) => {
    setCleared(true);
    const key = cheeredKey(tenant, today());
    if (store.get(key, false)) return;
    store.set(key, true);
    setTimeout(() => celebrate({ from: box.current?.querySelector('.empty-art') || from }), 260);
  };

  const decided = data ? Number(data.won_90) + Number(data.lost_90) : 0;
  const tasks: any[] = data?.my_tasks || [];
  const overdue = tasks.filter((task) => task.due_on && task.due_on < today()).length;
  const quiet = data ? data.stale_deals.length : 0;
  const late = data ? Number(data.late_deals) : 0;
  const waitingLeads = leads ? Number(leads.new) : 0;
  const focus = [
    overdue > 0 && { text: `${plural(overdue, 'activity', 'activities')} overdue`, href: '/dashboard/crm/tasks' },
    late > 0 && { text: `${plural(late, 'deal')} past expected close`, href: '/dashboard/crm/pipeline' },
    quiet > 0 && { text: `${plural(quiet, 'deal')} going quiet`, href: '#attention-title' },
    waitingLeads > 0 && { text: `${plural(waitingLeads, 'new lead')} to contact`, href: '/dashboard/crm/leads' }
  ].filter(Boolean) as { text: string; href: string }[];
  const stageMax = data ? Math.max(0, ...data.stages.map((stage: any) => Number(stage.value || 0))) : 0;

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Today</h1>
          <p className="muted">{dateLine || ' '}</p>
        </div>
        <button className="primary" onClick={() => setAdding(true)}>New deal</button>
      </div>

      <ErrorNotice message={error} onRetry={load} />

      {!data ? !error && (
        <>
          <SkeletonStats count={4} />
          <section className="card todo"><Skeleton width={160} height={16} style={{ marginBottom: 14 }} /><ChecklistSkeleton rows={3} /></section>
        </>
      ) : (
        <>
          <div className={`${styles.attention} ${focus.length ? '' : styles.attentionGood}`} role="status" aria-live="polite">
            <span className="grow">
              {focus.length ? <><strong>Start here:</strong> {focus.map((item, i) => (
                <span key={item.text}>{i > 0 && ' · '}<Link href={item.href}>{item.text}</Link></span>
              ))}</> : <><strong>Nothing is slipping.</strong> No overdue activities, late deals or new leads waiting.</>}
            </span>
          </div>

          <div className="stats">
            <StatTile label="Open pipeline" icon="deal" href="/dashboard/crm/pipeline" value={money(data.open_value)} note={plural(Number(data.open_count), 'deal')} />
            <StatTile label="Weighted forecast" icon="target" href="/dashboard/crm/forecast" value={money(data.weighted_value)} note="Value × stage chance" />
            <StatTile label="Won this month" icon="paid" tone="good" value={money(data.won_this_month)} note={Number(data.won_this_month) > 0 ? 'Nice going' : 'Your next win goes here'} />
            <StatTile label="Win rate, 90 days" icon="star" href="/dashboard/crm/reports" value={decided ? `${Math.round((Number(data.won_90) / decided) * 100)}%` : '—'} note={`${data.won_90} won, ${data.lost_90} lost`} />
          </div>

          <ChurnRadar />
          <ContractRadar />
          <ContactGaps />
          <ReorderDue />
          <OneOrderCustomers />
          <SpendDrop />

          <section className="card todo" ref={box} aria-labelledby="mine-title">
            <div className="section-head">
              <div>
                <h2 id="mine-title">Your activities</h2>
                <p className="muted">Due today and overdue. Tick one off when it&apos;s done.</p>
              </div>
              <div className="row-actions">
                {tasks.length > 0 && !cleared && <span className="count-pill" aria-label={`${tasks.length} due${overdue ? `, ${overdue} overdue` : ''}`}>{tasks.length}{overdue > 0 && ` · ${overdue} late`}</span>}
                <Link href="/dashboard/crm/tasks" className="button ghost small always">All activities</Link>
              </div>
            </div>
            <ActivityChecklist
              items={tasks}
              onChanged={load}
              onCleared={allDone}
              empty={(
                <EmptyState
                  tone="done"
                  icon="inbox"
                  compact
                  title="All caught up"
                  line={cleared ? 'Every call and to-do for today is done. Time is yours again.' : 'Nothing due today. A good moment to plan the next step on a deal.'}
                  action={{ label: 'Open the pipeline', href: '/dashboard/crm/pipeline' }}
                />
              )}
            />
          </section>

          {leads && Number(leads.open) > 0 && (
            <section className="card table-wrap" aria-labelledby="leads-title">
              <div className={styles.cardHead}>
                <div>
                  <h2 id="leads-title">Leads to work</h2>
                  <p className="muted">
                    {leads.open} open, {leads.new} new{Number(leads.unassigned) > 0 && `, ${leads.unassigned} unassigned`}. Hottest first.
                  </p>
                </div>
                <Link href="/dashboard/crm/leads" className="button ghost small always">All leads</Link>
              </div>
              <table>
                <tbody>
                  {leads.top.map((row: any) => (
                    <tr key={row.id}>
                      <td className="wrap"><Link href={`/dashboard/crm/lead/${row.id}`} className={styles.rowOpen} onClick={openInDrawer(() => setLead(row))}>{row.name}</Link></td>
                      <td className={`wrap ${styles.hideSm}`}>{row.company_name || '—'}</td>
                      <td className="num">{row.score} <span className={`badge ${scoreBadge(row.score)}`}>{scoreLabel(row.score)}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </section>
          )}

          {(data.stale_deals.length > 0 || Number(data.late_deals) > 0 || Number(data.undated_deals) > 0) && (
            <section className="card table-wrap" aria-labelledby="attention-title">
              <div className={styles.cardHead}>
                <div>
                  <h2 id="attention-title">Needs attention</h2>
                  {Number(data.late_deals) > 0 && <p className="muted">{plural(Number(data.late_deals), 'open deal')} past the expected close.</p>}
                  {Number(data.undated_deals) > 0 && <p className="muted">{plural(Number(data.undated_deals), 'open deal')} with no expected close, so not in the forecast below.</p>}
                </div>
              </div>
              {data.stale_deals.length > 0 && (
                <table>
                  <thead><tr><th>Going quiet</th><th className={styles.hideSm}>Stage</th><th>Last touched</th><th className="num">Value</th></tr></thead>
                  <tbody>
                    {data.stale_deals.map((deal: any) => (
                      <tr key={deal.id} className="stale">
                        <td className="wrap"><Link href={`/dashboard/crm/deal/${deal.id}`}>{deal.title}</Link></td>
                        <td className={styles.hideSm}>{deal.stage_name}</td>
                        <td>{formatDate(deal.last_touch)}</td>
                        <td className="num">{money(deal.value)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </section>
          )}

          <section className="card" aria-labelledby="forecast-title">
            <div className={styles.cardHead}>
              <div>
                <h2 id="forecast-title">Forecast, next three months <EstimateBadge /></h2>
                <p className="muted">Weighted value of deals expected to close.</p>
              </div>
              <Link href="/dashboard/crm/forecast" className="button ghost small always">Full forecast</Link>
            </div>
            {data.forecast.length === 0 ? (
              <EmptyState compact icon="calendar" title="No closes expected yet" line="Give open deals an expected close date and they show up here." />
            ) : (
              <>
                <BarChart label="Weighted forecast by month" fmt={money}
                  summary={<>Hover or use arrow keys for each month. <b>{money(data.forecast.reduce((sum: number, row: any) => sum + Number(row.weighted || 0), 0))}</b> weighted over three months.</>}
                  rows={data.forecast.map((row: any) => ({
                    key: row.month,
                    label: monthName(row.month),
                    value: Number(row.weighted || 0),
                    detail: `weighted, of ${money(row.value)} across ${plural(Number(row.deals), 'deal')}`
                  }))}
                />
                <details className="small">
                  <summary>Show as list</summary>
                <Bars
                  max={Math.max(...data.forecast.map((row: any) => Number(row.value || 0)))}
                  rows={data.forecast.map((row: any) => ({
                    key: row.month,
                    label: monthName(row.month),
                    value: Number(row.weighted || 0),
                    text: money(row.weighted),
                    extra: `of ${money(row.value)} · ${plural(Number(row.deals), 'deal')}`,
                    title: `${monthName(row.month)}: ${money(row.weighted)} weighted of ${money(row.value)} across ${plural(Number(row.deals), 'deal')}`
                  }))}
                />
                </details>
              </>
            )}
          </section>

          <section className="card" aria-labelledby="stages-title">
            <div className={styles.cardHead}>
              <div>
                <h2 id="stages-title">Pipeline by stage</h2>
                <p className="muted">Open value sitting in each stage.</p>
              </div>
            </div>
            {data.stages.length === 0 ? (
              <EmptyState compact icon="deal" title="No stages yet" action={{ label: 'Set up a pipeline', href: '/dashboard/crm/settings' }} />
            ) : (
              <>
                <BarChart label="Open value by stage" fmt={money}
                  summary={<>Hover or use arrow keys for each stage.</>}
                  rows={data.stages.map((stage: any) => ({
                    key: stage.name,
                    label: stage.name,
                    value: Number(stage.value || 0),
                    detail: plural(Number(stage.deals), 'deal')
                  }))}
                />
                <details className="small">
                  <summary>Show as list</summary>
                <Bars
                  max={stageMax}
                  rows={data.stages.map((stage: any) => ({
                    key: stage.name,
                    label: stage.name,
                    value: Number(stage.value || 0),
                    text: money(stage.value),
                    extra: plural(Number(stage.deals), 'deal'),
                    title: `${stage.name}: ${money(stage.value)} across ${plural(Number(stage.deals), 'deal')}`
                  }))}
                />
                </details>
              </>
            )}
          </section>
        </>
      )}

      <CustomerValueMap />
      <RepScoreboard />
      <PipelineHygiene />
      <SourceRoi />
      <ServeCostCard />

      {adding && <DealForm onClose={() => setAdding(false)} onSaved={async () => { toast.success('Deal added'); await load(); }} />}
      <SecondOrderCard />
      <RecordDrawer kind="lead" record={lead} onClose={() => setLead(null)} onChanged={load} />
    </div>
  );
}
