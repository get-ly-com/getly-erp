import { useCallback, useEffect, useRef, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { TimeEntryForm, hoursText } from '@/components/HrWork';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { DayRow, STATUS, ScanResult, atWork, hoursSoFar, timeIn, varianceText } from '@/lib/qrAttendance';
import s from '@/styles/qrAttendance.module.css';

// One person's day: every session, the scans behind it, and fixing it by hand. The database decides who may change time.
type Session = { id: string; employee_id: string; check_in: string; check_out: string | null; break_minutes: number; hours: number | null; source: string; note: string | null; approved_at: string | null };
type Scan = { id: number; at: string; result: ScanResult; message: string | null; device: string | null; distance_m: number | null };
type Data = { can_edit: boolean; sessions: Session[]; scans: Scan[] };

const HOW: Record<string, string> = { qr: 'QR code', kiosk: 'Kiosk', self: 'Clocked', manual: 'Added by hand' };
const RESULT: Record<ScanResult, string> = { in: 'Checked in', out: 'Checked out', refused: 'Refused' };

export default function QrDay({ row, timeZone, onClose, onChanged }: { row: DayRow | null; timeZone: string; onClose: () => void; onChanged: () => void }) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Session | 'new' | null>(null);
  const person = row?.employee_id;
  const day = row?.day;

  const latest = useRef(0);
  const load = useCallback(async () => {
    const mine = ++latest.current;  // a slow answer for one person must not show under another's name
    if (!person || !day) return;
    try {
      const next = await rpc<Data>('hr', 'qr_day', { p_employee: person, p_day: day });
      if (mine === latest.current) { setData(next); setError(''); }
    } catch (err: any) { if (mine === latest.current) setError(err.message); }
  }, [person, day]);
  useEffect(() => { setData(null); setEditing(null); load(); }, [load]);

  const remove = async (entry: Session) => {
    if (!(await confirmDialog('Delete this time entry? This can’t be undone.'))) return;
    try {
      await api.delete(`/api/hr/attendance/${entry.id}`);
      toast.success('Time entry deleted');
    } catch (err: any) { toast.error('Could not delete it', { detail: err.message }); }
    await load();
    onChanged();
  };

  return (
    <>
      <Drawer open={Boolean(row)} title={row?.name} subtitle={row ? `${formatDate(row.day)}, ${STATUS[row.status].label.toLowerCase()}` : ''} onClose={onClose}
        footer={data?.can_edit ? <button type="button" className="primary" onClick={() => setEditing('new')}>Add time</button> : undefined}>
        {error ? <ErrorNotice message={error} onRetry={load} /> : !data || !row ? <SkeletonTable rows={3} columns={3} /> : (
          <div className="stack">
            <p className="muted">
              {row.plan_start ? `Planned ${timeIn(row.plan_start, timeZone)} to ${timeIn(row.plan_end, timeZone)}${row.plan === 'rota' ? ' (from the rota)' : ''}. ` : ''}
              Worked {hoursText(atWork(row) ? hoursSoFar(row) : row.hours)}{atWork(row) ? ' so far' : ''}{row.variance !== null ? `, ${varianceText(row.variance)} against the plan` : ''}.
            </p>
            {data.sessions.length === 0 ? <EmptyState compact icon="clock" title="No time recorded" line="Nobody scanned in or added time for this day." /> : (
              <div className="table-wrap"><table>
                <thead><tr><th>In</th><th>Out</th><th className="num">Hours</th><th>How</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{data.sessions.map((e) => (
                  <tr key={e.id}>
                    <td>{timeIn(e.check_in, timeZone)}</td>
                    <td>{e.check_out ? timeIn(e.check_out, timeZone) : atWork({ is_open: true, open_since: e.check_in }) ? <span className="badge working">At work</span> : <span className="badge waiting">No check-out</span>}</td>
                    <td className="num">{e.hours === null ? '—' : hoursText(e.hours)}</td>
                    <td className="wrap">{HOW[e.source] || e.source}{e.approved_at ? ', approved' : ''}{e.note && <div className="muted small">{e.note}</div>}</td>
                    <td>{data.can_edit && <div className="row-actions"><button type="button" className="small" onClick={() => setEditing(e)}>Change</button><button type="button" className="danger small" onClick={() => remove(e)}>Delete</button></div>}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            )}
            {data.scans.length > 0 && (
              <section><h3>Scans</h3>
                <ul className={s.feed}>{data.scans.map((x) => (
                  <li key={x.id}><span>{RESULT[x.result]}{x.device ? ` at ${x.device}` : ''}</span><span>{timeIn(x.at, timeZone)}</span>
                    {(x.message || x.distance_m !== null) && <small>{x.message || `${x.distance_m} m from the screen`}</small>}</li>
                ))}</ul>
              </section>
            )}
          </div>
        )}
      </Drawer>
      {editing && row && <TimeEntryForm entry={editing === 'new' ? null : editing} employeeId={row.employee_id} day={row.day} zone={timeZone} onClose={() => setEditing(null)}
        onSaved={async () => { toast.success(editing === 'new' ? 'Time added' : 'Time changed', { detail: row.name }); await load(); onChanged(); }} />}
    </>
  );
}
