import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, openRow } from '@/components/GovKit';
import { addDays, hoursText, weekStart } from '@/components/HrWork';
import QrDay from '@/components/qr/QrDay';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { DayRow, STATUS, atWork, hoursSoFar, reportCsv, timeIn, varianceText, minutesText } from '@/lib/qrAttendance';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/qrAttendance.module.css';

type Report = { total: number; time_zone: string; can_manage: boolean; rows: DayRow[];
  totals: { hours: number; planned: number; variance: number; present: number; late: number; half_day: number; absent: number; early: number } };

const PAGE = 100;
const CSV_PAGE = 10000;

export default function QrReport() {
  const [from, setFrom] = useState(() => weekStart(today()));
  const [to, setTo] = useState(today);
  const [person, setPerson] = useState('');
  const [status, setStatus] = useState('');
  const [page, setPage] = useState(0);
  const [report, setReport] = useState<Report | null>(null);
  const [people, setPeople] = useState<{ id: string; name: string }[]>([]);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<DayRow | null>(null);
  const latest = useRef(0);
  const { busy, run } = useSubmit();

  const ask = useCallback((limit: number, offset: number) => rpc<Report>('hr', 'qr_report',
    { p_from: from, p_to: to, p_employee: person || null, p_status: status || null, p_limit: limit, p_offset: offset }), [from, to, person, status]);
  const load = useCallback(async () => {
    if (!from || !to) return;
    const mine = ++latest.current;  // a slow answer to old filters must not replace a newer one
    try {
      const next = await ask(PAGE, page * PAGE);
      if (mine === latest.current) { setReport(next); setError(''); }
    } catch (err: any) { if (mine === latest.current) setError(err.message); }
  }, [ask, page, from, to]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (from && to && from <= to) rpc<{ id: string; name: string }[]>('hr', 'qr_people', { p_from: from, p_to: to }).then(setPeople).catch(() => undefined);
  }, [from, to]);
  const change = <T,>(set: (v: T) => void) => (value: T) => { setPage(0); set(value); };

  const download = () => run(async () => {
    try {
      const rows: DayRow[] = [];
      let zone = report?.time_zone || 'UTC';
      for (let total = Infinity; rows.length < total;) {
        const part = await ask(CSV_PAGE, rows.length);
        if (!part.rows.length) break;
        rows.push(...part.rows);
        total = part.total;
        zone = part.time_zone;
      }
      await downloadCsv(`attendance-${from}-to-${to}.csv`, reportCsv(rows, zone));
    } catch (err: any) { toast.error('The report didn’t download', { detail: err.message }); }
  });

  const t = report?.totals;
  const tz = report?.time_zone || 'UTC';
  // The drawer shows the newest copy of the row it was opened on
  const shown = open && (report?.rows.find((r) => r.employee_id === open.employee_id && r.day === open.day) || open);
  const pages = report ? Math.ceil(report.total / PAGE) : 0;
  return (
    <div className="stack">
      <div className="report-filters">
        <label>From<input type="date" value={from} max={to} onChange={(e) => change(setFrom)(e.target.value)} /></label>
        <label>To<input type="date" value={to} min={from} onChange={(e) => change(setTo)(e.target.value)} /></label>
        <label>Person<select value={person} onChange={(e) => change(setPerson)(e.target.value)}><option value="">Everyone</option>{people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
        <label>Status<select value={status} onChange={(e) => change(setStatus)(e.target.value)}>
          <option value="">All</option>{(['present', 'late', 'half_day', 'absent', 'leave', 'holiday', 'off'] as const).map((k) => <option key={k} value={k}>{STATUS[k].label}</option>)}
          <option value="early">Left early</option><option value="open">No check-out</option></select></label>
        <button type="button" className="always" onClick={() => { setPage(0); setFrom(addDays(weekStart(today()), -7)); setTo(addDays(weekStart(today()), -1)); }}>Last week</button>
        <button type="button" className="always" disabled={busy || !report?.total} onClick={download}>{busy ? 'Preparing…' : 'Download CSV'}</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!report || !t ? !error && <><SkeletonStats count={4} /><SkeletonTable rows={8} columns={7} /></> : (
        <>
          <div className="stats">
            <Stat label="Hours worked" value={hoursText(t.hours)} note={`${hoursText(t.planned)} planned on finished days`} />
            <Stat label="Against the plan" value={varianceText(t.variance)} tone={t.variance < 0 ? 'warn' : 'good'} />
            <Stat label="Late" value={t.late} note={`${t.early} left early`} />
            <Stat label="Absent" value={t.absent} note={`${t.half_day} half days`} tone={t.absent ? 'bad' : undefined} />
          </div>
          <div className="card table-wrap">
            {report.rows.length === 0 ? <EmptyState compact icon="clock" title="Nothing for these filters" line="Try other dates, another person or all statuses." /> : (
              <table>
                <thead><tr><th>Day</th><th>Person</th><th>Status</th><th>In</th><th>Out</th><th className="num">Worked</th><th className="num">Planned</th><th className="num">+/-</th></tr></thead>
                <tbody>{report.rows.map((r) => (
                  <tr key={`${r.employee_id}${r.day}`} {...openRow(() => setOpen(r))}>
                    <td>{formatDate(r.day)}</td><td className="wrap">{r.name}</td>
                    <td><Pill tone={STATUS[r.status].tone}>{STATUS[r.status].label}</Pill>{r.late_min > 0 && <div className="muted small">{minutesText(r.late_min)} late</div>}{r.early_min > 0 && <div className="muted small">Left {minutesText(r.early_min)} early</div>}</td>
                    <td>{timeIn(r.first_in, tz)}</td><td>{atWork(r) ? <span className="badge working">At work</span> : r.is_open ? <span className="badge waiting">No check-out</span> : timeIn(r.last_out, tz)}</td>
                    <td className="num">{r.sessions ? hoursText(atWork(r) ? hoursSoFar(r) : r.hours) : '—'}{atWork(r) && <div className="muted small">So far</div>}{r.sessions > 1 && <div className="muted small">{r.sessions} sessions</div>}</td>
                    <td className="num">{Number(r.plan_hours) ? hoursText(r.plan_hours) : '—'}</td>
                    <td className={`num ${Number(r.variance) > 0 ? s.plus : Number(r.variance) < 0 ? s.minus : ''}`}>{varianceText(r.variance)}</td>
                  </tr>
                ))}</tbody>
              </table>
            )}
            {pages > 1 && <div className="form-actions">
              <button type="button" className="always" disabled={page === 0} onClick={() => setPage(page - 1)}>Previous</button>
              <span className="muted">Page {page + 1} of {pages}</span>
              <button type="button" className="always" disabled={page + 1 >= pages} onClick={() => setPage(page + 1)}>Next</button>
            </div>}
          </div>
          <p className="muted small">Times are in {tz}. Planned hours come from the published rota, or your usual hours when someone isn’t on the rota that week.</p>
        </>
      )}
      <QrDay row={shown} timeZone={tz} onClose={() => setOpen(null)} onChanged={load} />
    </div>
  );
}
