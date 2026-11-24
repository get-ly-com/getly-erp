import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { Pill, REQUEST_STATUS, RequestForm, rateText } from '@/components/WorkforceKit';
import WorkforceNav from '@/components/WorkforceNav';
import { formatDate, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import s from '@/styles/workforce.module.css';

export default function Workforce() {
  return <AppShell><WorkforceApp /></AppShell>;
}

function WorkforceApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const [data, setData] = useState<any>(null);
  const [requests, setRequests] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);

  const load = async () => {
    try {
      const [overview, list] = await Promise.all([
        rpc('workforce', 'dashboard'),
        rows('workforce', 'job_requests', (q) => q.in('status', ['submitted', 'approved', 'sourcing', 'rejected']).order('created_at', { ascending: false }).limit(6))
      ]);
      setData(overview);
      setRequests(list);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const head = data?.headcount || {};
  const waiting = (data?.requests_waiting || 0) + (data?.timesheets_waiting || 0) + (data?.milestones_waiting || 0);
  const nothingYet = data && !head.contractors && requests?.length === 0;

  return (
    <div className="stack">
      <WorkforceNav />
      <div className="page-head">
        <div>
          <h1>Hiring</h1>
          <p className="muted">Ask for help, pick the right person, and keep every contractor's time, work and bills in one place.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New job request</button>}
      </div>

      {error && <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />}

      {!data ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <Link href="/dashboard/workforce/contractors" className={s.tile}>
            <span className={s.tileLabel}><Icon name="team" size={15} /> Working now</span>
            <span className={s.tileValue}>{head.active || 0}</span>
            {(head.individual || head.agency) ? (
              <>
                <div className={s.split} aria-hidden="true">
                  {head.individual > 0 && <span style={{ flexGrow: head.individual, background: 'var(--accent)' }} />}
                  {head.agency > 0 && <span style={{ flexGrow: head.agency, background: 'var(--stage-3)' }} />}
                </div>
                <div className={s.legend}>
                  <span><i style={{ background: 'var(--accent)' }} />On their own {head.individual || 0}</span>
                  <span><i style={{ background: 'var(--stage-3)' }} />Through agencies {head.agency || 0}</span>
                </div>
              </>
            ) : <span className={s.tileNote}>{head.starting || 0} starting soon</span>}
          </Link>
          <Link href="/dashboard/workforce/requests?show=waiting" className={`${s.tile} ${waiting ? s.tileWarn : ''}`}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Waiting on a decision</span>
            <span className={s.tileValue}>{waiting}</span>
            <span className={s.tileNote}>{data.requests_waiting} requests · {data.timesheets_waiting} timesheets · {data.milestones_waiting} milestones</span>
          </Link>
          <Link href="/dashboard/workforce/contractors?show=onboarding" className={`${s.tile} ${data.onboarding_open ? s.tileWarn : ''}`}>
            <span className={s.tileLabel}><Icon name="check" size={15} /> Onboarding to finish</span>
            <span className={s.tileValue}>{data.onboarding_open}</span>
            <span className={s.tileNote}>{data.high_risk ? `${data.high_risk} high risk of being seen as staff` : 'No one looks like hidden staff'}</span>
          </Link>
          {data.can_see_money ? (
            <Link href="/dashboard/workforce/engagements?show=bill" className={`${s.tile} ${data.ready_to_bill ? s.tileGood : ''}`}>
              <span className={s.tileLabel}><Icon name="money" size={15} /> Ready to bill</span>
              <span className={s.tileValue}>{data.ready_to_bill}</span>
              <span className={s.tileNote}>{data.ready_to_bill === 1 ? 'engagement' : 'engagements'} · {money(data.spend_total, data.currency)} billed so far</span>
            </Link>
          ) : (
            <div className={s.tile}>
              <span className={s.tileLabel}><Icon name="clock" size={15} /> Ending soon</span>
              <span className={s.tileValue}>{data.expiring?.length || 0}</span>
              <span className={s.tileNote}>in the next {data.settings?.expiry_warning_days} days</span>
            </div>
          )}
        </div>
      )}

      {nothingYet && (
        <div className="card">
          <EmptyState icon="team" title="Bring in outside help" line="Start with a job request. Once it is approved, agencies can put people forward and you pick the best one."
            action={canEdit ? { label: 'New job request', onClick: () => setAdding(true) } : undefined}
            secondary={{ label: 'Add a contractor you know', href: '/dashboard/workforce/contractors?new=1' }} />
        </div>
      )}

      {data && !nothingYet && (
        <div className={s.panels}>
          <section className={`card ${s.panel}`} aria-labelledby="wf-requests">
            <div className={s.panelHead}>
              <h2 id="wf-requests">Open requests</h2>
              <Link href="/dashboard/workforce/requests">See all</Link>
            </div>
            {!requests ? <div style={{ padding: 16 }}><SkeletonTable rows={3} columns={2} /></div> : requests.length === 0 ? (
              <EmptyState compact icon="lead" title="No open requests" line="Ask for a role when the team needs a hand."
                action={canEdit ? { label: 'New job request', onClick: () => setAdding(true) } : undefined} />
            ) : requests.map((row) => (
              <Link key={row.id} href={`/dashboard/workforce/requests/${row.id}`} className={s.item}>
                <span className={`${s.dot} ${row.status === 'submitted' ? s.dotWarn : ''}`}><Icon name="lead" size={16} /></span>
                <span className={s.name}>
                  <span className={s.itemTitle}>{row.role}</span>
                  <span className={s.itemSub}>{row.request_number} · starts {formatDate(row.start_date)}</span>
                </span>
                <Pill map={REQUEST_STATUS} status={row.status} />
              </Link>
            ))}
          </section>

          <section className={`card ${s.panel}`} aria-labelledby="wf-ending">
            <div className={s.panelHead}>
              <h2 id="wf-ending">Ending soon</h2>
              <span className="muted">Next {data.settings?.expiry_warning_days} days</span>
            </div>
            {data.expiring.length === 0 ? (
              <EmptyState compact tone="done" icon="inbox" title="Nothing ending soon" line="Engagements that end in the next few weeks show up here, so you can extend or wrap up in time." />
            ) : data.expiring.map((row: any) => (
              <Link key={row.id} href={`/dashboard/workforce/engagements/${row.id}`} className={s.item}>
                <span className={`${s.dot} ${row.days_left <= 7 ? s.dotWarn : ''}`}><Icon name="clock" size={16} /></span>
                <span className={s.name}>
                  <span className={s.itemTitle}>{row.contractor}</span>
                  <span className={s.itemSub}>{row.title}</span>
                </span>
                <span className={row.days_left <= 7 ? s.soon : 'muted'}>{row.days_left === 0 ? 'Today' : `${row.days_left} days`}</span>
              </Link>
            ))}
          </section>

          {data.tenure_warnings.length > 0 && (
            <section className={`card ${s.panel}`} aria-labelledby="wf-tenure">
              <div className={s.panelHead}>
                <h2 id="wf-tenure">Long stays</h2>
                <span className="muted">Limit {data.settings?.max_tenure_months} months</span>
              </div>
              <p className="muted" style={{ margin: '12px 16px 0' }}>Contractors kept on for a long time can start to look like employees. Plan a break or a hire.</p>
              {data.tenure_warnings.map((row: any) => (
                <Link key={row.id} href={`/dashboard/workforce/contractors?open=${row.id}`} className={s.item}>
                  <span className={`${s.dot} ${s.dotWarn}`}><Icon name="warn" size={16} /></span>
                  <span className={s.name}>
                    <span className={s.itemTitle}>{row.full_name}</span>
                    <span className={s.itemSub}>Since {formatDate(row.first_start)} · {Number(row.planned_months)} months planned</span>
                  </span>
                  <span className={s.soon}>{Number(row.months)} mo</span>
                </Link>
              ))}
            </section>
          )}

          {data.can_see_money && data.average_rates.length > 0 && (
            <section className={`card ${s.panel}`} aria-labelledby="wf-rates">
              <div className={s.panelHead}>
                <h2 id="wf-rates">What you pay</h2>
                <Link href="/dashboard/workforce/rates">Rate cards</Link>
              </div>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Role</th><th>Average</th><th>Range</th><th>Jobs</th></tr></thead>
                  <tbody>
                    {data.average_rates.map((row: any) => (
                      <tr key={`${row.role}-${row.unit}-${row.currency}`}>
                        <td className="wrap">{row.role}</td>
                        <td className="num">{rateText(row.average, row.currency, row.unit)}</td>
                        <td className="num muted">{Number(row.low) === Number(row.high) ? '—' : `${money(row.low, row.currency)} – ${money(row.high, row.currency)}`}</td>
                        <td className="num">{row.engagements}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}

          {data.can_see_money && (data.spend_by_agency.length > 0 || data.spend_by_department.length > 0) && (
            <section className={`card ${s.panel}`} aria-labelledby="wf-spend">
              <div className={s.panelHead}>
                <h2 id="wf-spend">Where the money goes</h2>
                <span className="muted">{money(data.spend_total, data.currency)} billed</span>
              </div>
              <SpendBars title="By agency or contractor" items={data.spend_by_agency} currency={data.currency} />
              {data.spend_by_department.length > 0 && <SpendBars title="By department" items={data.spend_by_department} currency={data.currency} />}
            </section>
          )}
        </div>
      )}

      {adding && <RequestForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/workforce/requests/${id}`)} />}
    </div>
  );
}

function SpendBars({ title, items, currency }: { title: string; items: any[]; currency: string }) {
  const top = Math.max(...items.map((row) => Number(row.amount || 0)), 1);
  const total = items.reduce((sum, row) => sum + Number(row.amount || 0), 0) || 1;
  return (
    <div className={s.bars} role="list" aria-label={title}>
      <strong style={{ fontSize: 'var(--text-sm)' }}>{title}</strong>
      {items.map((row) => (
        <div key={row.name} className={s.bar} role="listitem" tabIndex={0} aria-label={`${row.name}: ${money(row.amount, currency)}, ${Math.round((Number(row.amount || 0) / total) * 100)}% of ${title.toLowerCase()}`}>
          <div className={s.barTop}><span>{row.name}</span><span className="num">{money(row.amount, currency)} <span className="muted">· {Math.round((Number(row.amount || 0) / total) * 100)}%</span></span></div>
          <div className={s.barTrack} aria-hidden="true"><span style={{ width: `${(Number(row.amount) / top) * 100}%` }} /></div>
        </div>
      ))}
    </div>
  );
}
