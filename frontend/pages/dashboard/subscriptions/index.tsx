import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount, useWords } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { REASONS, RUNNING, addDays, RunBillingForm, SubscriptionForm, SubscriptionStatus, percent } from '@/components/SubscriptionForms';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/subscriptions.module.css';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import BillingForecast from '@/components/BillingForecast';
import MrrHealth from '@/components/MrrHealth';
import SubscriptionSetupCheck from '@/components/SubscriptionSetupCheck';

export default function SubscriptionsOverview() {
  return <AppShell><OverviewApp /></AppShell>;
}

const MOVES = [
  { key: 'new', label: 'New', tone: 'var(--good)' },
  { key: 'expansion', label: 'Expansion', tone: 'var(--accent)' },
  { key: 'reactivation', label: 'Won back', tone: 'var(--stage-3)' },
  { key: 'contraction', label: 'Contraction', tone: 'var(--warn)' },
  { key: 'churn', label: 'Churn', tone: 'var(--danger)' }
];

const SUGGESTED: Record<string, string> = {
  remind: 'Send a reminder',
  send_link: 'Send the pay link',
  call: 'Give them a call',
  pause: 'Consider pausing'
};

const monthName = (key: string, style: 'short' | 'long' = 'short') => {
  const [year, month] = key.split('-').map(Number);
  return new Date(year, month - 1, 1).toLocaleDateString(undefined, { month: style, ...(style === 'long' ? { year: 'numeric' } : {}) });
};

function OverviewApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit;
  const words = useWords();
  const [span, setSpan] = useState<'6' | '12'>('12');
  const [month, setMonth] = useState(today().slice(0, 7));
  const [metrics, setMetrics] = useState<any>(null);
  const [subs, setSubs] = useState<any[] | null>(null);
  const [dunning, setDunning] = useState<any>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [billing, setBilling] = useState(false);

  const load = async () => {
    try {
      const [m, list, late] = await Promise.all([
        rpc('billing', 'metrics', { p_month: `${month}-01` }),
        rpc<any[]>('billing', 'list_subscriptions'),
        rpc('billing', 'dunning_list')
      ]);
      setMetrics(m);
      setSubs(list);
      setDunning(late);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [month]);

  const cur = metrics?.currency;
  const due = useMemo(() => (subs || []).filter((row) => RUNNING.includes(row.status) && row.next_billing_date <= today()), [subs]);
  const upcoming = useMemo(() => {
    const limit = addDays(today(), 30);
    return (subs || []).filter((row) => RUNNING.includes(row.status) && row.next_billing_date > today() && row.next_billing_date <= limit)
      .sort((a, b) => a.next_billing_date.localeCompare(b.next_billing_date)).slice(0, 6);
  }, [subs]);
  const running = (subs || []).filter((row) => RUNNING.includes(row.status)).length;

  const celebrate = async () => {
    try {
      await rpc('billing', 'mark_milestone', { p_value: metrics.milestone });
      toast.success(`${money(metrics.milestone, cur)} MRR`, { detail: 'Milestone saved. On to the next one.' });
      load();
    } catch (err: any) {
      toast.error('Could not save the milestone', { detail: err.message });
    }
  };

  const empty = subs && subs.length === 0;
  const change = metrics ? Number(metrics.mrr) - Number(metrics.mrr_start) : 0;
  const trend: any[] = metrics?.trend || [];
  const shownTrend = trend.slice(-Number(span));
  const reasons: any[] = metrics?.churn_reasons || [];
  const reasonMax = Math.max(1, ...reasons.map((row) => Number(row.count)));
  const cohorts: any[] = (metrics?.cohorts || []).filter((row: any) => Number(row.size) > 0);
  const lateRows: any[] = dunning?.rows || [];

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Subscriptions</h1>
          <p className="muted">Recurring revenue at a glance: what you bill each month, who joined, who left and who owes you.</p>
        </div>
        <div className={s.heroActions}>
          <input type="month" aria-label="Month to show" value={month} max={today().slice(0, 7)} onChange={(e) => e.target.value && setMonth(e.target.value)} style={{ width: 'auto' }} />
          {canEdit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New subscription</button>}
        </div>
      </div>

      <ErrorNotice title="Could not load index" message={error} onRetry={load} />
      <SubscriptionSetupCheck canManage={!!account?.isManager} />

      {metrics?.milestone && (
        <div className={s.banner}>
          <p><Icon name="party" size={18} /><span><strong>You passed {money(metrics.milestone, cur)} in monthly recurring revenue.</strong> That is {money(Number(metrics.milestone) * 12, cur)} a year.</span></p>
          <button type="button" className="small" onClick={celebrate}>Nice, thanks</button>
        </div>
      )}

      {canEdit && due.length > 0 && (
        <div className={`${s.banner} ${s.bannerWarn}`}>
          <p><Icon name="invoice" size={18} /><span><strong>{due.length} subscription{due.length === 1 ? ' is' : 's are'} due for billing.</strong> Create the invoices so nobody is missed.</span></p>
          <button type="button" className="small" onClick={() => setBilling(true)}>Bill now</button>
        </div>
      )}

      {!metrics ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="money" size={15} /> Monthly recurring revenue</span>
            <span className={s.tileValue}>{money(metrics.mrr, cur)}</span>
            <span className={s.tileNote}>
              {change === 0 ? 'No change this month' : <><span className={change > 0 ? s.up : s.down}>{change > 0 ? '+' : '−'}{money(Math.abs(change), cur)}</span> since {monthName(metrics.month)} 1</>}
            </span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="analytics" size={15} /> Annual run rate</span>
            <span className={s.tileValue}>{money(metrics.arr, cur)}</span>
            <span className={s.tileNote}>{metrics.paying_customers} paying {metrics.paying_customers === 1 ? words.customer.toLowerCase() : words.customers.toLowerCase()}{metrics.arpu ? ` · ${money(metrics.arpu, cur)} each` : ''}</span>
          </div>
          <Link href="/dashboard/subscriptions/list" className={s.tile}>
            <span className={s.tileLabel}><Icon name="check" size={15} /> Running subscriptions</span>
            <span className={s.tileValue}>{running}</span>
            <span className={s.tileNote}>{metrics.active_trials} on free trial{metrics.trial_conversion !== null ? ` · ${percent(metrics.trial_conversion, 0)} of trials convert` : ''}</span>
          </Link>
          <div className={`${s.tile} ${Number(metrics.churn_rate) > 0.05 ? s.tileBad : ''}`}>
            <span className={s.tileLabel}><Icon name="leave" size={15} /> Churn in {monthName(metrics.month, 'long')}</span>
            <span className={s.tileValue}>{metrics.churn_rate === null ? '—' : percent(metrics.churn_rate)}</span>
            <span className={s.tileNote}>
              {metrics.start_count ? `${metrics.churned} of ${metrics.start_count} left` : 'No subscriptions at the start of the month'}
              {metrics.revenue_churn !== null && metrics.revenue_churn !== undefined ? ` · ${percent(metrics.revenue_churn)} of revenue` : ''}
            </span>
          </div>
          {(Number(metrics.past_due) > 0 || lateRows.length > 0) && (
            <a href="#overdue" className={`${s.tile} ${s.tileWarn}`}>
              <span className={s.tileLabel}><Icon name="warn" size={15} /> Past due</span>
              <span className={s.tileValue}>{lateRows.length}</span>
              <span className={s.tileNote}>{money(lateRows.reduce((sum, row) => sum + Number(row.balance || 0), 0), cur)} overdue on {metrics.past_due} subscription{Number(metrics.past_due) === 1 ? '' : 's'}</span>
            </a>
          )}
          {metrics.ltv && (
            <div className={s.tile}>
              <span className={s.tileLabel}><Icon name="star" size={15} /> {words.customer} lifetime value</span>
              <span className={s.tileValue}>{money(metrics.ltv, cur)}</span>
              <span className={s.tileNote}>Average revenue per {words.customer.toLowerCase()} over their lifetime</span>
            </div>
          )}
        </div>
      )}

      {empty ? (
        <div className="card">
          <EmptyState icon="money" title="No subscriptions yet"
            line={`Make a plan for what you sell on repeat, then subscribe a ${words.customer.toLowerCase()}. Invoices, MRR and churn take care of themselves.`}
            action={canEdit ? { label: 'New plan', href: '/dashboard/subscriptions/plans?new=1' } : undefined}
            secondary={canEdit ? { label: 'New subscription', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : !metrics ? (error ? null : <SkeletonTable rows={4} columns={4} />) : (
        <>
          <div className={s.panels}>
            <section className={`card ${s.panel}`} aria-labelledby="mrr-trend">
              <div className={s.panelHead}>
                <h2 id="mrr-trend">MRR over the last {span} months</h2>
              </div>
              <BarChart label="Monthly recurring revenue by month" fmt={(n) => money(n, cur)}
                rows={shownTrend.map((row) => ({ key: row.month, label: monthName(row.month).slice(0, 3), value: Number(row.mrr) }))}
                summary={<><b>{money(metrics.mrr, cur)}</b> now</>}
                toolbar={<Segmented label="Months shown" size="sm" value={span} onChange={setSpan} options={[{ value: '6', label: '6 mo' }, { value: '12', label: '12 mo' }]} />} />
            </section>

            <section className={`card ${s.panel}`} aria-labelledby="mrr-moves">
              <div className={s.panelHead}>
                <h2 id="mrr-moves">What moved in {monthName(metrics.month)}</h2>
              </div>
              <dl className={s.moves}>
                <div className={s.move}><i style={{ background: 'var(--faint)' }} /><dt>Start of month</dt><dd>{money(metrics.mrr_start, cur)}</dd></div>
                {MOVES.map((move) => {
                  const value = Number(metrics.movements?.[move.key] || 0);
                  return (
                    <div key={move.key} className={s.move}>
                      <i style={{ background: move.tone }} /><dt>{move.label}</dt>
                      <dd className={value > 0 ? s.up : value < 0 ? s.down : 'muted'}>{value > 0 ? '+' : value < 0 ? '−' : ''}{money(Math.abs(value), cur)}</dd>
                    </div>
                  );
                })}
                <div className={`${s.move} ${s.moveTotal}`}><i style={{ background: 'var(--accent)' }} /><dt><strong>Now</strong></dt><dd>{money(metrics.mrr, cur)}</dd></div>
              </dl>
            </section>
          </div>

          <section id="overdue" className="card" aria-labelledby="overdue-title" style={{ display: 'grid', gap: 12 }}>
            <div className={s.panelHead}>
              <h2 id="overdue-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Overdue invoices</h2>
              <span className="muted small">Subscriptions turn past due {dunning?.dunning_days ?? 7} days after the due date</span>
            </div>
            {lateRows.length === 0 ? (
              <EmptyState compact tone="done" icon="paid" title="Everyone is paid up" line="No subscription invoice is past its due date." />
            ) : (
              <div className="table-wrap">
                <table className={s.collapse}>
                  <thead><tr><th>{words.customer}</th><th className={s.lo}>Invoice</th><th className="num">Owed</th><th>Late by</th><th>Next step</th></tr></thead>
                  <tbody>
                    {lateRows.map((row) => (
                      <tr key={row.invoice_id}>
                        <td className="wrap">
                          <div className={s.name}>
                            <Link href={`/dashboard/subscriptions/${row.subscription_id}`}>{row.customer_name}</Link>
                            <span className={s.sub}>{row.number}{row.customer_email ? ` · ${row.customer_email}` : ''}</span>
                          </div>
                        </td>
                        <td className={s.lo}>{row.invoice_number}<div className={s.sub}>Due {formatDate(row.due_date)}</div></td>
                        <td className="num">{money(row.balance, row.currency)}</td>
                        <td><span className={row.days_overdue > (dunning?.dunning_days ?? 7) ? s.late : s.due}>{row.days_overdue} day{row.days_overdue === 1 ? '' : 's'}</span></td>
                        <td className="wrap">
                          {SUGGESTED[row.suggested] || row.suggested}
                          {row.pay_token && (
                            <button type="button" className="link" style={{ marginLeft: 8 }} onClick={() => {
                              navigator.clipboard?.writeText(`${window.location.origin}/pay/${row.pay_token}`)
                                .then(() => toast.success('Pay link copied', { detail: `Paste it into a message to ${row.customer_name}.` }))
                                .catch(() => toast.error('Could not copy the link'));
                            }}>Copy pay link</button>
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          <div className={s.panels}>
            <section className={`card ${s.panel}`} aria-labelledby="upcoming">
              <div className={s.panelHead}>
                <h2 id="upcoming">Bills in the next 30 days</h2>
                <Link href="/dashboard/subscriptions/list" className="small">All subscriptions</Link>
              </div>
              {upcoming.length === 0 ? (
                <p className="muted" style={{ margin: 0 }}>Nothing bills in the next 30 days.</p>
              ) : (
                <div className="table-wrap">
                  <table>
                    <tbody>
                      {upcoming.map((row) => (
                        <tr key={row.id} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a')) router.push(`/dashboard/subscriptions/${row.id}`); }} style={{ cursor: 'pointer' }}>
                          <td className="wrap"><div className={s.name}><Link href={`/dashboard/subscriptions/${row.id}`}>{row.customer_name}</Link><span className={s.sub}>{row.number}</span></div></td>
                          <td><SubscriptionStatus sub={row} /></td>
                          <td>{formatDate(row.next_billing_date)}</td>
                          <td className="num">{money(row.period_amount, row.currency)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </section>

            <section className={`card ${s.panel}`} aria-labelledby="why-leave">
              <h2 id="why-leave">Why {words.customers.toLowerCase()} leave</h2>
              {reasons.length === 0 ? (
                <p className="muted" style={{ margin: 0 }}>Nobody has cancelled in the last 12 months.</p>
              ) : (
                <div className={s.reasons}>
                  {reasons.map((row) => (
                    <div key={row.reason} className={s.reason}>
                      <div className={s.reasonTop}><span>{REASONS[row.reason] || row.reason}</span><strong className="num">{row.count}</strong></div>
                      <div className={s.reasonBar} aria-hidden="true"><span style={{ width: `${(Number(row.count) / reasonMax) * 100}%` }} /></div>
                    </div>
                  ))}
                </div>
              )}
            </section>
          </div>

          <MrrHealth />

          <BillingForecast />

          {cohorts.length > 0 && (
            <section className="card" aria-labelledby="cohorts" style={{ display: 'grid', gap: 12 }}>
              <div className={s.panelHead}>
                <h2 id="cohorts" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Retention by start month</h2>
                <span className="muted small">Share of each month’s new subscriptions still running, month by month</span>
              </div>
              <div className="table-wrap">
                <table className={s.cohorts}>
                  <thead>
                    <tr><th>Started</th><th>Count</th>{Array.from({ length: Math.max(...cohorts.map((row) => (row.retained || []).length)) }, (_, n) => <th key={n}>M{n}</th>)}</tr>
                  </thead>
                  <tbody>
                    {cohorts.map((row) => (
                      <tr key={row.cohort}>
                        <td>{monthName(row.cohort, 'long')}</td>
                        <td>{row.size}</td>
                        {(row.retained || []).map((value: number | null, n: number) => (
                          <td key={n}>
                            {value === null ? '' : (
                              <span className={s.cell} style={{ display: 'block', padding: '2px 0', background: `color-mix(in srgb, var(--good) ${Math.round(Number(value) * 0.45)}%, var(--surface))` }}>{value}%</span>
                            )}
                          </td>
                        ))}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}
        </>
      )}

      {adding && <SubscriptionForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/subscriptions/${id}`)} />}
      {billing && <RunBillingForm due={due.length} onClose={() => setBilling(false)} onSaved={load} />}
    </div>
  );
}
