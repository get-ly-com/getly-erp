import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { Avatar } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function Approvals() {
  return <AppShell><ApprovalsApp /></AppShell>;
}

// Time people sent for approval on the projects you lead. Approved time can then be invoiced.
function ApprovalsApp() {
  const [rows, setRows] = useState<any[] | null>(null);
  const [chosen, setChosen] = useState<Set<string>>(new Set());
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const list = await api.get('/api/projects/approvals');
      setRows(list);
      setChosen(new Set(list.map((row: any) => row.id)));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const total = useMemo(() => (rows || []).filter((row) => chosen.has(row.id)).reduce((sum, row) => sum + Number(row.hours || 0), 0), [rows, chosen]);

  const decide = (status: 'approved' | 'rejected') => run(async () => {
    let note: string | null = null;
    if (status === 'rejected') {
      note = window.prompt('Why is this going back? The person sees this note.');
      if (note === null) return;
    }
    try {
      const result = await api.post('/api/projects/time/decide', { entries: Array.from(chosen), status, note });
      toast.success(status === 'approved' ? 'Time approved' : 'Time sent back', { detail: `${Number(result.hours || total)} hours` });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const toggle = (id: string) => setChosen((current) => {
    const next = new Set(current);
    if (next.has(id)) next.delete(id); else next.add(id);
    return next;
  });

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Approvals</h1>
          <p className="muted">Hours people sent for approval on projects you manage. Approved hours are ready to invoice.</p>
        </div>
        {rows && rows.length > 0 && (
          <div style={{ display: 'flex', gap: 8 }}>
            <button disabled={busy || chosen.size === 0} onClick={() => decide('rejected')}>Send back</button>
            <button className="primary" disabled={busy || chosen.size === 0} onClick={() => decide('approved')}>Approve {total} hours</button>
            <span className="sr-only" role="status" aria-live="polite">{`${chosen.size} chosen, ${total} hours`}</span>
          </div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {!rows ? (error ? null : <SkeletonTable rows={4} columns={6} />) : rows.length === 0 ? (
        <div className="card"><EmptyState tone="done" icon="inbox" title="Nothing waiting" line="When someone sends their week, their hours show up here." action={{ label: 'Go to timesheet', href: '/saas/projects/timesheet' }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th><input type="checkbox" aria-label="Choose all" checked={chosen.size === rows.length} onChange={(e) => setChosen(new Set(e.target.checked ? rows.map((row) => row.id) : []))} /></th>
                <th>Person</th><th>Day</th><th>Project</th><th>Task</th><th>Hours</th><th>Value</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.id}>
                  <td><input type="checkbox" aria-label={`Choose ${row.person} ${row.entry_date}`} checked={chosen.has(row.id)} onChange={() => toggle(row.id)} /></td>
                  <td><span style={{ display: 'inline-flex', alignItems: 'center', gap: 8 }}><Avatar name={row.person || 'Someone'} size={24} />{row.person}</span></td>
                  <td>{formatDate(row.entry_date)}</td>
                  <td className="wrap"><Link href={`/saas/projects/${row.project_id}`}>{row.project_number} {row.project_name}</Link></td>
                  <td className="wrap">{row.task_title || <span className="muted">—</span>}{row.note && <div className="muted">{row.note}</div>}</td>
                  <td className="num">{Number(row.hours)}</td>
                  <td className="num">{row.billable ? money(row.value) : <span className="muted">Not billed</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
