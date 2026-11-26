import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import sc from '@/styles/scheduler.module.css';

export default function Housekeeping() {
  return <AppShell><HousekeepingApp /></AppShell>;
}

const STATUS: Record<string, string> = { dirty: 'Dirty', clean: 'Clean', inspected: 'Inspected', out_of_order: 'Out of order' };
const BADGE: Record<string, string> = { dirty: 'overdue', clean: 'booked', inspected: 'completed', out_of_order: 'cancelled' };
const NEXT: Record<string, string> = { dirty: 'clean', clean: 'inspected' };
const NEXT_LABEL: Record<string, string> = { dirty: 'Mark clean', clean: 'Mark inspected' };

function HousekeepingApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'all' | 'dirty' | 'clean' | 'inspected' | 'out_of_order'>('all');
  const [picked, setPicked] = useState<string[]>([]);
  const [outOf, setOutOf] = useState<any>(null);
  const [assignTo, setAssignTo] = useState('');

  const load = async () => {
    try {
      setData(await rpc('scheduler', 'hotel_housekeeping_board'));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const rooms: any[] = data?.rooms || [];
  const listed = useMemo(() => rooms.filter((r) => show === 'all' || r.status === show), [rooms, show]);
  const count = (k: string) => rooms.filter((r) => r.status === k).length;
  const ready = rooms.filter((r) => r.status === 'inspected' && !r.occupied).length;
  const arrivingDirty = rooms.filter((r) => r.arriving && r.status !== 'inspected' && r.status !== 'clean');

  const setStatus = async (ids: string[], status: string, note?: string, until?: string) => {
    if (!ids.length) return;
    try {
      await rpc('scheduler', 'hotel_set_room_status', { p_rooms: ids, p_status: status, p_note: note || null, p_out_until: until || null });
      toast.success(`${ids.length === 1 ? 'Room' : `${ids.length} rooms`} marked ${STATUS[status].toLowerCase()}`);
      setPicked([]);
      load();
    } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
  };
  const assign = async () => {
    if (!picked.length) return;
    try {
      await rpc('scheduler', 'hotel_assign_attendant', { p_rooms: picked, p_employee: assignTo || null });
      toast.success(assignTo ? 'Attendant assigned' : 'Attendant cleared');
      setPicked([]);
      load();
    } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
  };
  const toggle = (id: string) => setPicked((p) => (p.includes(id) ? p.filter((x) => x !== id) : [...p, id]));

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div>
          <h1>Housekeeping</h1>
          <p className="muted">Every room’s state at a glance. A room turns dirty on its own when the guest checks out; clean it, inspect it, then it is ready to sell.</p>
        </div>
      </div>
      <ErrorNotice title={data ? undefined : 'Could not load housekeeping'} message={error} onRetry={() => { setError(''); load(); }} />

      {!data ? (error ? null : <div role="status" aria-label="Loading housekeeping"><SkeletonStats count={4} /><SkeletonTable rows={6} columns={5} /></div>) : rooms.length === 0 ? (
        <EmptyState icon="scheduler" title="Add your rooms first" line="Rooms you add on the Hotel page show up here with their cleaning status." />
      ) : (
        <>
          {arrivingDirty.length > 0 && (
            <section className={`${sc.attention} ${sc.danger}`} aria-labelledby="hk-attention">
              <h2 id="hk-attention"><Icon name="warn" size={16} />Needs attention</h2>
              <ul>
                {arrivingDirty.map((r) => <li key={r.id}>Room <strong>{r.number}</strong> is {STATUS[r.status].toLowerCase()} and {r.arriving} arrives today.</li>)}
              </ul>
            </section>
          )}
          <div className="stats">
            <Stat label="Dirty" value={<span className={sc.num}>{count('dirty')}</span>} note="Waiting to be cleaned" tone={count('dirty') ? 'warn' : 'good'} />
            <Stat label="Clean" value={<span className={sc.num}>{count('clean')}</span>} note="Waiting for inspection" />
            <Stat label="Ready to sell" value={<span className={sc.num}>{ready}</span>} note="Inspected and empty" tone="good" />
            <Stat label="Out of order" value={<span className={sc.num}>{count('out_of_order')}</span>} note={count('out_of_order') ? 'Not for sale until fixed' : 'Every room is usable'} tone={count('out_of_order') ? 'bad' : undefined} />
          </div>

          <div className="card stack">
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
              <div className={sc.phoneTargets} style={{ marginRight: 'auto' }}>
                <Segmented label="Show rooms" value={show} onChange={setShow} options={[
                  { value: 'all', label: `All (${rooms.length})` }, { value: 'dirty', label: `Dirty (${count('dirty')})` },
                  { value: 'clean', label: `Clean (${count('clean')})` }, { value: 'inspected', label: `Inspected (${count('inspected')})` },
                  { value: 'out_of_order', label: `Out of order (${count('out_of_order')})` }
                ]} />
              </div>
              {canEdit && picked.length > 0 && (
                <>
                  <select aria-label="Attendant" value={assignTo} onChange={(e) => setAssignTo(e.target.value)}>
                    <option value="">No attendant</option>
                    {(data.attendants || []).map((a: any) => <option key={a.id} value={a.id}>{a.name}{a.job_title ? `, ${a.job_title}` : ''}</option>)}
                  </select>
                  <button type="button" onClick={assign}>Assign to {picked.length} {picked.length === 1 ? 'room' : 'rooms'}</button>
                  <button type="button" onClick={() => setStatus(picked, 'dirty')}>Mark dirty</button>
                  <button type="button" onClick={() => setStatus(picked, 'clean')}>Mark clean</button>
                </>
              )}
            </div>
            <div className="table-wrap"><table>
              <caption className="sr-only">Rooms and their housekeeping status</caption>
              <thead><tr>{canEdit && <th aria-label="Select" />}<th>Room</th><th>Status</th><th className={sc.hidePhone}>Guest</th><th>Attendant</th><th className={sc.hidePhone}>Note</th>{canEdit && <th>Next</th>}</tr></thead>
              <tbody>
                {listed.map((r) => (
                  <tr key={r.id}>
                    {canEdit && <td><input type="checkbox" aria-label={`Select room ${r.number}`} checked={picked.includes(r.id)} onChange={() => toggle(r.id)} /></td>}
                    <td style={{ whiteSpace: 'nowrap' }}><strong>{r.number}</strong> <span className="muted">{r.room_type}{r.floor ? `, floor ${r.floor}` : ''}</span></td>
                    <td><span className={`badge ${BADGE[r.status]}`}>{STATUS[r.status]}</span>{r.out_until && <div className="muted">Until {r.out_until}</div>}</td>
                    <td className={sc.hidePhone}>{r.occupied ? (r.departing ? 'Due out today' : 'In house') : r.arriving ? `Arriving: ${r.arriving}` : <span className="muted">Empty</span>}</td>
                    <td>{r.attendant_name || <span className="muted">Not assigned</span>}</td>
                    <td className={sc.hidePhone}>{r.note || ''}</td>
                    {canEdit && (
                      <td style={{ whiteSpace: 'nowrap' }}>
                        {NEXT[r.status] && <button type="button" className="small" onClick={() => setStatus([r.id], NEXT[r.status])}>{NEXT_LABEL[r.status]}</button>}{' '}
                        {r.status === 'out_of_order'
                          ? <button type="button" className="small" onClick={() => setStatus([r.id], 'dirty', 'Back in service, needs a clean')}>Back in service</button>
                          : <button type="button" className="small ghost" onClick={() => setOutOf({ room: r, note: '', until: '' })}>Out of order</button>}
                      </td>
                    )}
                  </tr>
                ))}
                {listed.length === 0 && <tr><td colSpan={7} className="muted">No rooms with this status.</td></tr>}
              </tbody>
            </table></div>
          </div>

          {(data.log || []).length > 0 && (
            <div className="card stack">
              <h2>Recent changes</h2>
              <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                {data.log.slice(0, 12).map((l: any, i: number) => (
                  <li key={i}><strong>Room {l.room_number}</strong>: {STATUS[l.from_status] || l.from_status} to {STATUS[l.to_status]}{l.reason !== 'manual' ? ` (${l.reason})` : ''}{l.note ? `, ${l.note}` : ''} <span className="muted">{new Date(l.created_at).toLocaleString()}</span></li>
                ))}
              </ul>
            </div>
          )}
        </>
      )}
      {outOf && <OutOfOrder value={outOf} onClose={() => setOutOf(null)} onSave={async (note, until) => { await setStatus([outOf.room.id], 'out_of_order', note, until); setOutOf(null); }} />}
    </div>
  );
}

function OutOfOrder({ value, onClose, onSave }: { value: any; onClose: () => void; onSave: (note: string, until: string) => Promise<void> }) {
  const [note, setNote] = useState('');
  const [until, setUntil] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => { e.preventDefault(); run(() => onSave(note, until)); };
  return (
    <Modal title={`Room ${value.room.number} out of order`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label>Reason<input required maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Broken air conditioning, engineer booked" /></label>
        <label>Expected back<input type="date" value={until} onChange={(e) => setUntil(e.target.value)} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Take out of service</button>
        </div>
      </form>
    </Modal>
  );
}
