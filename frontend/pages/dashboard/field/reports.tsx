import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import { GLYPHS, Glyph, addDays, duration } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { BarChart, CompareBars } from '@/components/ui/DataViz';
import s from '@/styles/field.module.css';

export default function FieldReports() {
  return <AppShell><ReportsApp /></AppShell>;
}

const RANGES = [
  { key: '7', label: '7 days', days: 7 },
  { key: '30', label: '30 days', days: 30 },
  { key: '90', label: '90 days', days: 90 },
  { key: '365', label: '12 months', days: 365 }
];

const pctText = (value: any) => (value === null || value === undefined ? '—' : `${Number(value)}%`);
const ratio = (met: number, tracked: number) => (tracked ? Math.round((met / tracked) * 100) : null);

// How the field team is doing: jobs done, fixed first time, time on site, ratings, targets
function ReportsApp() {
  const [range, setRange] = useState('30');
  const [from, setFrom] = useState(addDays(today(), -29));
  const [to, setTo] = useState(today());
  const [data, setData] = useState<any>(null);
  const [more, setMore] = useState<any>(null);
  const [returnDays, setReturnDays] = useState('30');
  const [error, setError] = useState('');

  const pickRange = (key: string) => {
    const days = RANGES.find((row) => row.key === key)?.days || 30;
    setRange(key);
    setFrom(addDays(today(), -(days - 1)));
    setTo(today());
  };

  const load = () => {
    if (!from || !to) return;
    setData(null);
    setError('');
    setMore(null);
    Promise.all([
      rpc('field', 'reports', { p_from: from, p_to: to }),
      rpc('field', 'reports_v2', { p_from: from, p_to: to, p_days: Number(returnDays) })
    ]).then(([result, extra]) => { setData(result); setMore(extra); setError(''); }).catch((err) => setError(err.message));
  };
  useEffect(load, [from, to, returnDays]);

  const currency = data?.currency;
  const sla = data?.sla || {};
  const byDay: any[] = data?.by_day || [];
  // Every day in the range gets a bar, even days with nothing done
  const days: { date: string; completed: number }[] = [];
  if (data) {
    const counts = Object.fromEntries(byDay.map((row) => [row.date, Number(row.completed)]));
    for (let day = from, n = 0; day <= to && n < 400; day = addDays(day, 1), n += 1) days.push({ date: day, completed: counts[day] || 0 });
  }
  const busiest = Math.max(0, ...days.map((row) => row.completed));
  const peak = Math.max(1, busiest);
  // Long ranges are grouped into weeks or months so every bar keeps a readable label
  const buckets = useMemo(() => {
    const size = days.length <= 31 ? 'day' : days.length <= 120 ? 'week' : 'month';
    const out: { key: string; label: string; value: number }[] = [];
    days.forEach((row, index) => {
      const key = size === 'day' ? row.date : size === 'week' ? `w${Math.floor(index / 7)}` : row.date.slice(0, 7);
      const last = out[out.length - 1];
      if (last && last.key === key) { last.value += row.completed; return; }
      const d = new Date(`${row.date}T00:00:00`);
      const label = size === 'month' ? d.toLocaleDateString(undefined, { month: 'short' })
        : d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
      out.push({ key, label: size === 'week' ? `Wk ${label}` : label, value: row.completed });
    });
    return { size, rows: out };
  }, [data, from, to]);
  const count = (n: number) => `${n} ${n === 1 ? 'job' : 'jobs'}`;
  const responseRate = ratio(Number(sla.response_met || 0), Number(sla.response_tracked || 0));
  const fixRate = ratio(Number(sla.resolution_met || 0), Number(sla.resolution_tracked || 0));

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Reports</h1>
          <p className="muted">Jobs finished between {formatDate(from)} and {formatDate(to)}.</p>
        </div>
      </div>

      <div className={s.toolbar}>
        <div className={s.segWrap}>
          <Segmented label="Period" value={range} onChange={pickRange} options={RANGES.map((row) => ({ value: row.key, label: row.label }))} />
        </div>
        <label className={s.inlineCheck}><span className="muted">From</span><input type="date" value={from} max={to} onChange={(e) => { setRange(''); setFrom(e.target.value); }} style={{ width: 'auto' }} /></label>
        <label className={s.inlineCheck}><span className="muted">to</span><input type="date" value={to} min={from} onChange={(e) => { setRange(''); setTo(e.target.value); }} style={{ width: 'auto' }} /></label>
        <label className={s.inlineCheck}><span className="muted">Return visit within</span>
          <select value={returnDays} onChange={(e) => setReturnDays(e.target.value)} style={{ width: 'auto' }}>
            {['7', '14', '30', '60', '90'].map((d) => <option key={d} value={d}>{d} days</option>)}
          </select>
        </label>
        <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{data ? `${count(Number(data.completed))} finished` : error ? '' : 'Loading the report'}</span>
      </div>

      <ErrorNotice message={error} onRetry={load} />

      {data && (Number(sla.breached) > 0 || Number(sla.at_risk) > 0 || (data.first_time_fix !== null && Number(data.first_time_fix) < 80)) && (
        <div className={`${s.attention} ${Number(sla.breached) ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[
              Number(sla.breached) ? `${count(Number(sla.breached))} missed an agreement target` : '',
              Number(sla.at_risk) ? `${count(Number(sla.at_risk))} at risk now` : '',
              data.first_time_fix !== null && Number(data.first_time_fix) < 80 ? `only ${pctText(data.first_time_fix)} fixed first time` : ''
            ].filter(Boolean).join(' · ')}
          </span>
          {Number(sla.at_risk) > 0 && <a className="button small" href="/dashboard/field">See at-risk jobs</a>}
        </div>
      )}

      {!data ? (error ? null : <><SkeletonStats count={4} /><SkeletonTable rows={3} columns={5} /></>) : (
        <>
          <div className={s.tiles}>
            <Stat label="Jobs completed" value={<span className={s.num}>{data.completed}</span>} note={`${data.cancelled} cancelled`} />
            <Stat label="Fixed first time" value={<span className={s.num}>{pctText(data.first_time_fix)}</span>} note="No return visit needed"
              tone={data.first_time_fix === null ? undefined : Number(data.first_time_fix) >= 80 ? 'good' : 'warn'} />
            <Stat label="Average time on site" value={<span className={s.num}>{data.avg_on_site_minutes === null ? '—' : duration(data.avg_on_site_minutes)}</span>} note="From arriving to finishing" />
            <Stat label="Customer rating" value={<span className={s.num}>{data.avg_rating === null ? '—' : `${Number(data.avg_rating)} / 5`}</span>} note="From signed-off visits" />
            <Stat label="Invoiced" value={<span className={s.num}>{money(data.revenue, currency)}</span>} note="Before tax, from job invoices" />
          </div>

          {data.completed === 0 && !sla.tracked ? (
            <div className="card">
              <EmptyState icon="analytics" title="Nothing finished in this period" line="Numbers show up here as technicians complete jobs." action={{ label: 'Show 12 months', onClick: () => pickRange('365') }} />
            </div>
          ) : (
            <>
              <div className={s.layout}>
                <section className={`card ${s.panel}`} aria-labelledby="per-day">
                  <div className={s.panelHead}><h2 id="per-day">Jobs completed per day</h2><span className={`muted ${s.num}`} style={{ fontSize: 'var(--text-sm)' }}>Busiest day: {count(busiest)}</span></div>
                  <BarChart label={`Jobs completed per ${buckets.size}`} rows={buckets.rows} fmt={count} axisFmt={(n) => String(Math.round(n))}
                    summary={<><b>{count(Number(data.completed))}</b> between {formatDate(from)} and {formatDate(to)}</>} />
                  <details>
                    <summary className="muted" style={{ fontSize: 'var(--text-sm)', cursor: 'pointer' }}>Show as a list</summary>
                    <ul className={s.num} style={{ margin: '8px 0 0', paddingLeft: 18, fontSize: 'var(--text-sm)' }}>
                      {buckets.rows.map((row) => <li key={row.key}>{row.label}: {count(row.value)}</li>)}
                    </ul>
                  </details>
                </section>

                <section className={`card ${s.panel}`} aria-labelledby="targets">
                  <div className={s.panelHead}><h2 id="targets">Agreement targets</h2></div>
                  {!sla.tracked ? <p className="muted" style={{ margin: 0 }}>No jobs with targets in this period.</p> : (
                    <>
                      <div className={s.statLine}><span>Kept to target</span><strong className={s.num}>{pctText(sla.compliance)}</strong></div>
                      <CompareBars rows={[
                        { label: 'Kept to target', pct: Number(sla.compliance || 0), tone: Number(sla.compliance || 0) >= 90 ? 'good' : 'warn' },
                        ...(responseRate === null ? [] : [{ label: 'Arrived in time', pct: responseRate, tone: (responseRate >= 90 ? 'good' : 'warn') as 'good' | 'warn' }]),
                        ...(fixRate === null ? [] : [{ label: 'Fixed in time', pct: fixRate, tone: (fixRate >= 90 ? 'good' : 'warn') as 'good' | 'warn' }])
                      ]} />
                      <div className={s.statLine}><span className="muted">Arrived in time</span><span>{responseRate === null ? '—' : `${responseRate}%`} <span className="muted">({sla.response_met} of {sla.response_tracked})</span></span></div>
                      <div className={s.statLine}><span className="muted">Fixed in time</span><span>{fixRate === null ? '—' : `${fixRate}%`} <span className="muted">({sla.resolution_met} of {sla.resolution_tracked})</span></span></div>
                      <div className={s.statLine}><span className="muted">Missed</span><span className={`${s.num} ${sla.breached ? s.late : ''}`}>{sla.breached}{Number(sla.breached) ? ' missed' : ''}</span></div>
                      <div className={s.statLine}><span className="muted">At risk now</span><span>{sla.at_risk}</span></div>
                    </>
                  )}
                </section>
              </div>

              <section className="card" aria-labelledby="by-tech">
                <div className="page-head"><h2 id="by-tech">By technician</h2></div>
                {(data.by_technician || []).length === 0 ? <p className="muted">No jobs completed.</p> : (
                  <div className="table-wrap">
                    <table>
                      <thead><tr><th>Technician</th><th className="num">Completed</th><th className="num">Fixed first time</th><th className={`num ${s.hidePhone}`}>Avg on site</th><th className={`num ${s.hidePhone}`}>Rating</th><th className="num">Invoiced</th></tr></thead>
                      <tbody>
                        {data.by_technician.map((row: any) => (
                          <tr key={row.technician_id}>
                            <td><strong>{row.name}</strong></td>
                            <td className="num">{row.completed}</td>
                            <td className="num">{pctText(row.first_time_fix)}</td>
                            <td className={`num ${s.hidePhone}`}>{row.avg_on_site_minutes === null ? '—' : duration(row.avg_on_site_minutes)}</td>
                            <td className={`num ${s.hidePhone}`}>{row.avg_rating === null ? '—' : `${Number(row.avg_rating)} / 5`}</td>
                            <td className="num">{money(row.revenue, currency)}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>

              {more && <TeamPanel more={more} />}

              <section className="card" aria-labelledby="by-type">
                <div className="page-head"><h2 id="by-type">By job type</h2></div>
                {(data.by_type || []).length === 0 ? <p className="muted">No jobs completed.</p> : (
                  <div className="table-wrap">
                    <table>
                      <thead><tr><th>Job type</th><th className="num">Completed</th><th className={`num ${s.hidePhone}`}>Avg on site</th><th className="num">Invoiced</th><th className={`num ${s.hidePhone}`}>Per job</th></tr></thead>
                      <tbody>
                        {data.by_type.map((row: any) => (
                          <tr key={row.job_type}>
                            <td><strong>{row.job_type}</strong></td>
                            <td className="num">{row.completed}</td>
                            <td className={`num ${s.hidePhone}`}>{row.avg_on_site_minutes === null ? '—' : duration(row.avg_on_site_minutes)}</td>
                            <td className="num">{money(row.revenue, currency)}</td>
                            <td className={`num ${s.hidePhone}`}>{money(row.avg_revenue, currency)}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>
            </>
          )}
        </>
      )}
    </div>
  );
}

const mins = (value: any) => (value === null || value === undefined ? '—' : duration(Number(value)));

// Measured from the jobs themselves: return visits, time on jobs against working hours, arrival speed, missed targets
function TeamPanel({ more }: { more: any }) {
  const sla = more.sla || {};
  const rows: any[] = more.by_technician || [];
  const util = more.utilisation === null || more.utilisation === undefined ? null : Number(more.utilisation);
  return (
    <>
      <div className={s.tiles}>
        <Stat label="Fixed with no return visit" value={<span className={s.num}>{pctText(more.first_time_fix)}</span>}
          note={`${more.repeat_visits} return ${Number(more.repeat_visits) === 1 ? 'visit' : 'visits'} within ${more.return_days} days`}
          tone={more.first_time_fix === null ? undefined : Number(more.first_time_fix) >= 80 ? 'good' : 'warn'} />
        <Stat label="Team time used" value={<span className={s.num}>{util === null ? '—' : `${util}%`}</span>}
          note="Travel and on-site time out of working hours" tone={util === null ? undefined : util >= 60 ? 'good' : 'warn'} />
        <Stat label="Average time to arrive" value={<span className={s.num}>{mins(more.avg_response_minutes)}</span>} note="From the job being made to arriving" />
        <Stat label="Average travel" value={<span className={s.num}>{mins(more.avg_travel_minutes)}</span>} note="From setting off to arriving" />
        <Stat label="Missed targets" value={<span className={s.num}>{sla.breached ?? 0}</span>}
          note={`${sla.escalations ?? 0} escalations, ${sla.escalations_open ?? 0} not yet seen`} tone={Number(sla.breached) ? 'warn' : 'good'} />
      </div>

      <section className="card" aria-labelledby="team-use">
        <div className="page-head"><h2 id="team-use">Technician time and return visits</h2></div>
        <p className="muted" style={{ marginTop: 0 }}>
          A return visit is a later job for the same customer or unit within {more.return_days} days. Planned service visits do not count.
          Working hours come from each technician&apos;s days and hours.
        </p>
        {rows.length === 0 ? <p className="muted">No technicians with work in this period.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Technician</th><th className="num">Completed</th><th className="num">No return visit</th><th className="num">Return visits</th>
                <th className="num">Time used</th><th className={`num ${s.hidePhone}`}>On site</th><th className={`num ${s.hidePhone}`}>Travel</th>
                <th className={`num ${s.hidePhone}`}>Working hours</th><th className={`num ${s.hidePhone}`}>Avg to arrive</th><th className="num">Missed targets</th></tr></thead>
              <tbody>
                {rows.map((row) => (
                  <tr key={row.technician_id}>
                    <td><strong>{row.name}</strong></td>
                    <td className="num">{row.completed}</td>
                    <td className="num">{pctText(row.first_time_fix)}</td>
                    <td className="num">{row.repeat_visits}</td>
                    <td className="num">{pctText(row.utilisation)}</td>
                    <td className={`num ${s.hidePhone}`}>{mins(row.on_job_minutes)}</td>
                    <td className={`num ${s.hidePhone}`}>{mins(row.travel_minutes)}</td>
                    <td className={`num ${s.hidePhone}`}>{mins(row.available_minutes)}</td>
                    <td className={`num ${s.hidePhone}`}>{mins(row.avg_response_minutes)}</td>
                    <td className={`num ${Number(row.sla_breaches) ? s.late : ''}`}>{row.sla_breaches}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </>
  );
}
