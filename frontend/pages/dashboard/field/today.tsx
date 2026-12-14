import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import WhatsAppDoor from '@/components/WhatsAppDoor';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Live job board (migration 5361): every job today by technician, where each one is, and what needs attention.
// Refreshes itself every minute.

export default function FieldToday() {
  return <AppShell><TodayApp /></AppShell>;
}

type Job = { id: string; number: number; title: string; customer: string; address: string | null; technician: string; technician_id: string | null;
  status: string; scheduled_start: string | null; estimated_minutes: number | null; arrived_at: string | null; completed_at: string | null;
  minutes_on_site: number | null; photos: number; signed: boolean; flags: string[] };
type Board = { date: string; jobs: number; done: number; on_site: number; travelling: number; waiting: number; needs_attention: number; technicians: number; rows: Job[] };

const STATUS: Record<string, string> = { new: 'Not started', scheduled: 'Not started', travelling: 'On the way', on_site: 'On site', completed: 'Done' };
const time = (iso: string | null) => (iso ? new Date(iso).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' }) : '—');
const REFRESH_MS = 60_000;

function TodayApp() {
  const [b, setB] = useState<Board | null>(null);
  const [error, setError] = useState('');
  const [onlyFlagged, setOnlyFlagged] = useState(false);

  const load = useCallback(async () => {
    try { setB(await rpc<Board>('field', 'today_board', {})); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => {
    load();
    const timer = setInterval(load, REFRESH_MS);
    return () => clearInterval(timer);
  }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Today in the field</h1>
      <p className="muted">Every job today, who has it and where they are, with anything that needs you: late starts, jobs running long, and work finished without a photo or signature.</p>
    </div></div>
  );
  if (error) return <div className="stack"><FieldNav />{head}<ErrorNotice title="Today’s board didn’t load" message={error} onRetry={load} /></div>;
  if (!b) return <div className="stack"><FieldNav />{head}<SkeletonTable rows={6} columns={5} /></div>;

  const rows = onlyFlagged ? b.rows.filter((j) => j.flags.length) : b.rows;
  const techs = Array.from(new Set(rows.map((j) => j.technician)));
  return (
    <div className="stack">
      <FieldNav />
      {head}
      <p>
        <strong>{b.jobs}</strong> job{b.jobs === 1 ? '' : 's'} · {b.done} done · {b.on_site} on site · {b.travelling} on the way · {b.waiting} not started
        {b.needs_attention > 0 && <> · <strong className="text-danger">{b.needs_attention} need attention</strong></>}
      </p>
      <WhatsAppDoor />
      <label><input type="checkbox" checked={onlyFlagged} onChange={(e) => setOnlyFlagged(e.target.checked)} /> Only jobs that need attention</label>
      {rows.length === 0 ? (
        <EmptyState title={onlyFlagged ? 'Nothing needs you' : 'No jobs today'} line={onlyFlagged ? 'Every job today is on track.' : 'Jobs scheduled for today will show here.'} />
      ) : techs.map((tech) => (
        <div key={tech} className="card stack">
          <h3 style={{ margin: 0 }}>{tech}</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Time</th><th>Job</th><th>Customer</th><th>Where</th><th>On site</th><th>Needs attention</th></tr></thead>
            <tbody>{rows.filter((j) => j.technician === tech).map((j) => (
              <tr key={j.id}>
                <td>{time(j.scheduled_start)}</td>
                <td><Link href={`/dashboard/field/jobs/${j.id}`}>#{j.number} {j.title}</Link></td>
                <td>{j.customer}{j.address && <div className="muted small">{j.address}</div>}</td>
                <td>{STATUS[j.status] || j.status}{j.status === 'completed' && <div className="muted small">{j.photos} photo{j.photos === 1 ? '' : 's'} · {j.signed ? 'signed' : 'not signed'}</div>}</td>
                <td>{j.minutes_on_site === null ? '—' : `${j.minutes_on_site} min${j.estimated_minutes ? ` of ${j.estimated_minutes}` : ''}`}</td>
                <td>{j.flags.length ? <span className="text-danger">{j.flags.join(' · ')}</span> : <span className="muted">—</span>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        </div>
      ))}
    </div>
  );
}
