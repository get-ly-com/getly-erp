import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, openRow } from '@/components/GovKit';
import { hoursText } from '@/components/HrWork';
import QrDay from '@/components/qr/QrDay';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { DayRow, STATUS, ScanResult, hoursSoFar, onAttendanceChange, timeIn, minutesText } from '@/lib/qrAttendance';
import s from '@/styles/qrAttendance.module.css';

type Board = {
  day: string; time_zone: string; can_manage: boolean; topic: string | null; set_up: boolean;
  counts: { people: number; in_now: number; came: number; late: number; early: number; due: number; absent: number; away: number };
  rows: DayRow[]; scans: { id: number; at: string; result: ScanResult; message: string | null; device: string | null; name: string | null }[];
  devices: { id: string; name: string; is_active: boolean; online: boolean }[] | null;
};

const POLL_MS = 15000;
const LIVE_POLL_MS = 60000;
const SETTLE_MS = 400;

export default function QrToday({ onSetUp }: { onSetUp: (tab: 'screens' | 'rules') => void }) {
  const [board, setBoard] = useState<Board | null>(null);
  const [error, setError] = useState('');
  const [live, setLive] = useState(false);
  const [open, setOpen] = useState<DayRow | null>(null);
  const settle = useRef<ReturnType<typeof setTimeout>>(undefined);

  const load = useCallback(async () => {
    try { setBoard(await rpc<Board>('hr', 'qr_board')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  // Live when the connection is up; asks every 15 seconds when it isn't. A hidden tab doesn't ask.
  useEffect(() => {
    const timer = setInterval(() => { if (!document.hidden) load(); }, live ? LIVE_POLL_MS : POLL_MS);
    return () => clearInterval(timer);
  }, [live, load]);
  const topic = board?.topic;
  useEffect(() => {
    if (!topic) return undefined;
    // At the start of a shift many scans land together: ask once for all of them
    const stop = onAttendanceChange(topic, () => { clearTimeout(settle.current); settle.current = setTimeout(load, SETTLE_MS); }, setLive);
    return () => { clearTimeout(settle.current); stop(); };
  }, [topic, load]);

  if (error && !board) return <ErrorNotice message={error} onRetry={load} />;
  if (!board) return <div className="stack" role="status" aria-label="Loading today"><SkeletonStats count={4} /><SkeletonTable rows={6} columns={5} /></div>;
  const c = board.counts;
  const tz = board.time_zone;
  const down = (board.devices || []).filter((d) => d.is_active && !d.online);
  // The drawer shows the newest copy of the row it was opened on
  const shown = open && (board.rows.find((r) => r.employee_id === open.employee_id) || open);

  return (
    <div className="stack">
      {error && <ErrorNotice message={error} onRetry={load} />}
      {board.can_manage && board.devices?.length === 0 && (
        <div className="card"><EmptyState compact icon="clock" title="Add your first attendance screen" line="Put a tablet or monitor by the door. Staff scan its code with their phones to check in and out."
          action={{ label: 'Add a screen', onClick: () => onSetUp('screens') }} /></div>
      )}
      {board.can_manage && !board.set_up && (
        <p className="card">Late, absent and half day are worked out from a 09:00 to 17:00 day, Monday to Friday, in {tz}. <button type="button" className="link" onClick={() => onSetUp('rules')}>Set your own hours</button></p>
      )}
      {down.length > 0 && <p className="error" role="alert">{down.length === 1 ? `${down[0].name} isn’t` : `${down.map((d) => d.name).join(', ')} aren’t`} showing a code right now. Check the tablet is on and online.</p>}
      <div className="stats">
        <Stat label="In now" value={c.in_now} note={`${c.came} of ${c.people - c.away} came in today`} tone="good" />
        <Stat label="Not in yet" value={c.due} note={c.absent ? `${c.absent} absent` : undefined} tone={c.absent ? 'bad' : undefined} />
        <Stat label="Late" value={c.late} note={c.early ? `${c.early} left early` : undefined} tone={c.late ? 'warn' : undefined} />
        <Stat label="Away" value={c.away} note="Leave, holiday or day off" />
      </div>
      <div className={s.two}>
        <div className={`card table-wrap ${s.today}`}>
          <h2>Today</h2>
          {board.rows.length === 0 ? <EmptyState compact icon="hr" title="No one to show" line="You see your own time and the people who report to you." /> : (
            <table>
              <thead><tr><th>Person</th><th>Status</th><th>In</th><th>Out</th><th className="num">Worked</th></tr></thead>
              <tbody>{board.rows.map((r) => (
                <tr key={r.employee_id} {...openRow(() => setOpen(r))}>
                  <td className="wrap">{r.name}{r.department && <div className="muted small">{r.department}</div>}</td>
                  <td><Pill tone={STATUS[r.status].tone}>{STATUS[r.status].label}</Pill>{r.late_min > 0 && <div className="muted small">{minutesText(r.late_min)} late</div>}{r.early_min > 0 && <div className="muted small">Left {minutesText(r.early_min)} early</div>}</td>
                  <td>{timeIn(r.first_in, tz)}</td>
                  <td>{r.is_open ? <span className="badge working">At work</span> : timeIn(r.last_out, tz)}</td>
                  <td className="num">{r.sessions ? hoursText(hoursSoFar(r)) : '—'}{r.is_open && <div className="muted small">So far</div>}{r.sessions > 1 && <div className="muted small">{r.sessions} sessions</div>}</td>
                </tr>
              ))}</tbody>
            </table>
          )}
        </div>
        <section className="card">
          <h2>Latest scans</h2>
          {board.scans.length === 0 ? <p className="muted">No scans in the last 24 hours.</p> : (
            <ul className={s.feed}>{board.scans.map((x) => (
              <li key={x.id}><span>{x.name || 'Someone not linked to an employee'}</span><span>{timeIn(x.at, tz)}</span>
                <small>{x.result === 'refused' ? `Refused: ${x.message}` : `Checked ${x.result}${x.device ? ` at ${x.device}` : ''}`}</small></li>
            ))}</ul>
          )}
          <p className="muted small" role="status">{live ? 'Updates as people scan.' : 'Updates every 15 seconds.'}</p>
        </section>
      </div>
      <QrDay row={shown} timeZone={tz} onClose={() => setOpen(null)} onChanged={load} />
    </div>
  );
}
