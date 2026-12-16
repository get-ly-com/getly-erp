import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { stageOf } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';

export default function ManagerReview() {
  return <AppShell><ManagerReviewApp /></AppShell>;
}

type Decision = { decision: 'advance' | 'hold' | 'decline'; reason: string | null; by: string | null; at: string };
type Row = {
  id: string; full_name: string; stage: string; job_id: string; job: string;
  days_waiting: number; urgency: 'new' | 'soon' | 'overdue'; last_decision: Decision | null;
};
type Data = { sees_all: boolean; applicants: Row[] };

const DECISIONS: Record<Decision['decision'], { label: string; badge: string }> = {
  advance: { label: 'Move forward', badge: 'won' },
  hold: { label: 'On hold', badge: 'pending' },
  decline: { label: 'Not a fit', badge: 'declined' }
};
const URGENCY: Record<Row['urgency'], { label: string; badge: string; why: string }> = {
  overdue: { label: 'Overdue', badge: 'overdue', why: 'Waiting 7 days or more in this stage.' },
  soon: { label: 'Needs you soon', badge: 'pending', why: 'Waiting 3 to 6 days in this stage.' },
  new: { label: 'New', badge: 'new', why: 'Moved into this stage in the last 2 days.' }
};

function ManagerReviewApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<'waiting' | 'all'>('waiting');
  const [deciding, setDeciding] = useState<{ row: Row; decision: Decision['decision']; reason: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('hr', 'manager_queue'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!deciding) return;
    return run(async () => {
      try {
        await rpc('hr', 'record_manager_decision', { p_applicant: deciding.row.id, p_decision: deciding.decision, p_reason: deciding.reason || null });
        toast.success('Decision saved', { detail: `${deciding.row.full_name}: ${DECISIONS[deciding.decision].label}. The hiring team can see it on this page.` });
        setDeciding(null);
        await load();
      } catch (err: any) {
        toast.error('Could not save', { detail: err.message });
      }
    });
  };

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={5} columns={5} />}</div>;

  const waiting = data.applicants.filter((r) => !r.last_decision || r.last_decision.decision === 'hold');
  const rows = filter === 'waiting' ? waiting : data.applicants;
  const overdue = waiting.filter((r) => r.urgency === 'overdue').length;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/recruitment">Recruitment</Link> / Hiring manager review</div>
          <h1 style={{ margin: '4px 0' }}>Hiring manager review</h1>
          <p className="muted">
            {data.sees_all ? 'Everyone in screening, interview or offer across all jobs.' : 'People waiting on you for the jobs where you are the hiring manager.'}
            {' '}Say whether each person should move forward. The recruiter moves them on the job board.
          </p>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Waiting for a decision</div><div className="stat-value">{waiting.length}</div></div>
        <div className="card"><div className="stat-label">Overdue (7+ days)</div><div className="stat-value">{overdue}</div></div>
        <div className="card"><div className="stat-label">Decided</div><div className="stat-value">{data.applicants.length - waiting.length}</div></div>
      </div>

      <div className="row-actions">
        <button className={filter === 'waiting' ? 'primary small' : 'small'} onClick={() => setFilter('waiting')}>Waiting ({waiting.length})</button>
        <button className={filter === 'all' ? 'primary small' : 'small'} onClick={() => setFilter('all')}>Everyone ({data.applicants.length})</button>
      </div>

      {rows.length === 0 ? (
        <div className="card">
          <EmptyState icon="team" title={filter === 'waiting' ? 'Nothing waiting on you' : 'Nobody in review'}
            line={data.sees_all ? 'When applicants reach screening, interview or offer, they show up here.' : 'When applicants for your jobs reach screening, interview or offer, they show up here.'} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Applicant</th><th>Job</th><th>Stage</th><th>Waiting</th><th>Decision</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td><strong>{r.full_name}</strong></td>
                  <td className="wrap"><Link href={`/dashboard/hr/recruitment/${r.job_id}`}>{r.job}</Link></td>
                  <td><span className={`badge ${stageOf(r.stage).badge}`}>{stageOf(r.stage).label}</span></td>
                  <td>
                    <span className={`badge ${URGENCY[r.urgency].badge}`} title={URGENCY[r.urgency].why}>{URGENCY[r.urgency].label}</span>
                    <div className="muted small">{r.days_waiting} day{r.days_waiting === 1 ? '' : 's'} in this stage</div>
                  </td>
                  <td className="wrap">
                    {r.last_decision ? (
                      <>
                        <span className={`badge ${DECISIONS[r.last_decision.decision].badge}`}>{DECISIONS[r.last_decision.decision].label}</span>
                        <div className="muted small">{r.last_decision.by || 'Someone'}, {formatDate(r.last_decision.at)}{r.last_decision.reason ? `: ${r.last_decision.reason}` : ''}</div>
                      </>
                    ) : <span className="muted">Not decided</span>}
                  </td>
                  <td className="row-actions">
                    <button className="small primary" disabled={busy} onClick={() => setDeciding({ row: r, decision: 'advance', reason: '' })}>Move forward</button>
                    <button className="small" disabled={busy} onClick={() => setDeciding({ row: r, decision: 'hold', reason: '' })}>Hold</button>
                    <button className="small ghost" disabled={busy} onClick={() => setDeciding({ row: r, decision: 'decline', reason: '' })}>Not a fit</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {deciding && (
        <Modal title={`${DECISIONS[deciding.decision].label}: ${deciding.row.full_name}`} onClose={() => setDeciding(null)}>
          <form className="stack" onSubmit={save}>
            <p className="muted small" style={{ margin: 0 }}>For {deciding.row.job}, at the {stageOf(deciding.row.stage).label.toLowerCase()} stage.</p>
            <label>Decision
              <select value={deciding.decision} onChange={(e) => setDeciding({ ...deciding, decision: e.target.value as Decision['decision'] })}>
                {Object.entries(DECISIONS).map(([key, d]) => <option key={key} value={key}>{d.label}</option>)}
              </select>
            </label>
            <label>{deciding.decision === 'decline' ? 'Why not a fit (required)' : 'Note for the hiring team (optional)'}
              <textarea maxLength={1000} rows={3} required={deciding.decision === 'decline'} value={deciding.reason}
                onChange={(e) => setDeciding({ ...deciding, reason: e.target.value })} />
            </label>
            <div className="row-actions">
              <button type="button" onClick={() => setDeciding(null)}>Cancel</button>
              <button className="primary" type="submit" disabled={busy}>{busy ? 'Saving...' : 'Save decision'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
