import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import { GLYPHS, Glyph, addDays, duration } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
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
  const [error, setError] = useState('');

  const pickRange = (key: string) => {
    const days = RANGES.find((row) => row.key === key)?.days || 30;
    setRange(key);
    setFrom(addDays(today(), -(days - 1)));
    setTo(today());
  };

  useEffect(() => {
    if (!from || !to) return;
    setData(null);
    rpc('field', 'reports', { p_from: from, p_to: to }).then((result) => { setData(result); setError(''); }).catch((err) => setError(err.message));
  }, [from, to]);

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
        <div className={s.segmented} role="group" aria-label="Period">
          {RANGES.map((row) => <button key={row.key} type="button" aria-pressed={range === row.key} onClick={() => pickRange(row.key)}>{row.label}</button>)}
        </div>
        <input type="date" aria-label="From" value={from} max={to} onChange={(e) => { setRange(''); setFrom(e.target.value); }} style={{ width: 'auto' }} />
        <span className="muted">to</span>
        <input type="date" aria-label="To" value={to} min={from} onChange={(e) => { setRange(''); setTo(e.target.value); }} style={{ width: 'auto' }} />
      </div>

      <ErrorNotice message={error} />

      {!data ? (error ? null : <><SkeletonStats count={4} /><SkeletonTable rows={3} columns={5} /></>) : (
        <>
          <div className={s.tiles}>
            <div className={s.tile}>
              <span className={s.tileLabel}><Icon name="check" size={15} /> Jobs completed</span>
              <span className={s.tileValue}>{data.completed}</span>
              <span className={s.tileNote}>{data.cancelled} cancelled</span>
            </div>
            <div className={s.tile}>
              <span className={s.tileLabel}><Glyph d={GLYPHS.wrench} size={15} /> Fixed first time</span>
              <span className={s.tileValue}>{pctText(data.first_time_fix)}</span>
              <span className={s.tileNote}>No return visit needed</span>
            </div>
            <div className={s.tile}>
              <span className={s.tileLabel}><Icon name="clock" size={15} /> Average time on site</span>
              <span className={s.tileValue}>{data.avg_on_site_minutes === null ? '—' : duration(data.avg_on_site_minutes)}</span>
              <span className={s.tileNote}>From arriving to finishing</span>
            </div>
            <div className={s.tile}>
              <span className={s.tileLabel}><Icon name="star" size={15} /> Customer rating</span>
              <span className={s.tileValue}>{data.avg_rating === null ? '—' : `${Number(data.avg_rating)} / 5`}</span>
              <span className={s.tileNote}>From signed-off visits</span>
            </div>
            <div className={s.tile}>
              <span className={s.tileLabel}><Icon name="money" size={15} /> Invoiced</span>
              <span className={s.tileValue}>{money(data.revenue, currency)}</span>
              <span className={s.tileNote}>Before tax, from job invoices</span>
            </div>
          </div>

          {data.completed === 0 && !sla.tracked ? (
            <div className="card">
              <EmptyState icon="analytics" title="Nothing finished in this period" line="Numbers show up here as technicians complete jobs." action={{ label: 'Show 12 months', onClick: () => pickRange('365') }} />
            </div>
          ) : (
            <>
              <div className={s.layout}>
                <section className={`card ${s.panel}`} aria-labelledby="per-day">
                  <div className={s.panelHead}><h2 id="per-day">Jobs completed per day</h2><span className="muted" style={{ fontSize: 'var(--text-sm)' }}>Busiest day: {busiest}</span></div>
                  <div className={s.bars} role="img" aria-label={`Jobs completed per day, ${data.completed} in total`}>
                    {days.map((row) => (
                      <div key={row.date} title={`${formatDate(row.date)}: ${row.completed}`}>
                        <span style={{ height: `${(row.completed / peak) * 100}%`, opacity: row.completed ? 1 : 0.25 }} />
                      </div>
                    ))}
                  </div>
                  <div className={s.barsAxis}><span>{formatDate(from)}</span><span>{formatDate(to)}</span></div>
                </section>

                <section className={`card ${s.panel}`} aria-labelledby="targets">
                  <div className={s.panelHead}><h2 id="targets">Agreement targets</h2></div>
                  {!sla.tracked ? <p className="muted" style={{ margin: 0 }}>No jobs with targets in this period.</p> : (
                    <>
                      <div className={s.ratio}>
                        <div className={s.statLine}><span>Kept to target</span><strong>{pctText(sla.compliance)}</strong></div>
                        <div className={s.meterBar}><span style={{ width: `${Number(sla.compliance || 0)}%` }} /></div>
                      </div>
                      <div className={s.statLine}><span className="muted">Arrived in time</span><span>{responseRate === null ? '—' : `${responseRate}%`} <span className="muted">({sla.response_met} of {sla.response_tracked})</span></span></div>
                      <div className={s.statLine}><span className="muted">Fixed in time</span><span>{fixRate === null ? '—' : `${fixRate}%`} <span className="muted">({sla.resolution_met} of {sla.resolution_tracked})</span></span></div>
                      <div className={s.statLine}><span className="muted">Missed</span><span className={sla.breached ? s.late : ''}>{sla.breached}</span></div>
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
                      <thead><tr><th>Technician</th><th>Completed</th><th>Fixed first time</th><th>Avg on site</th><th>Rating</th><th>Invoiced</th></tr></thead>
                      <tbody>
                        {data.by_technician.map((row: any) => (
                          <tr key={row.technician_id}>
                            <td><strong>{row.name}</strong></td>
                            <td className="num">{row.completed}</td>
                            <td className="num">{pctText(row.first_time_fix)}</td>
                            <td className="num">{row.avg_on_site_minutes === null ? '—' : duration(row.avg_on_site_minutes)}</td>
                            <td className="num">{row.avg_rating === null ? '—' : `${Number(row.avg_rating)} / 5`}</td>
                            <td className="num">{money(row.revenue, currency)}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>

              <section className="card" aria-labelledby="by-type">
                <div className="page-head"><h2 id="by-type">By job type</h2></div>
                {(data.by_type || []).length === 0 ? <p className="muted">No jobs completed.</p> : (
                  <div className="table-wrap">
                    <table>
                      <thead><tr><th>Job type</th><th>Completed</th><th>Avg on site</th><th>Invoiced</th><th>Per job</th></tr></thead>
                      <tbody>
                        {data.by_type.map((row: any) => (
                          <tr key={row.job_type}>
                            <td><strong>{row.job_type}</strong></td>
                            <td className="num">{row.completed}</td>
                            <td className="num">{row.avg_on_site_minutes === null ? '—' : duration(row.avg_on_site_minutes)}</td>
                            <td className="num">{money(row.revenue, currency)}</td>
                            <td className="num">{money(row.avg_revenue, currency)}</td>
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
