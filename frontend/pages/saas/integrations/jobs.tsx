import { plainError } from '../../../lib/plainError';
import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import IntegrationsNav, { IntegrationsLoading, OnlyManagers, dateTime } from '@/components/IntegrationsNav';
import { api } from '@/lib/api';

export default function Jobs() {
  return <AppShell><JobsApp /></AppShell>;
}

const SCHEDULES: Record<string, string> = {
  '* * * * *': 'Every minute',
  '5 * * * *': 'Every hour, 5 minutes past',
  '17 3 * * *': 'Every day at 03:17 UTC'
};

function JobsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<any>(null);

  const load = async () => {
    try {
      setData(await api.get('/api/integration/overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  if (!data) return <div className="stack"><IntegrationsNav />{error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <IntegrationsLoading />}</div>;
  if (!data.is_manager) return <div className="stack"><IntegrationsNav /><div className="page-head"><h1>Background jobs</h1></div><OnlyManagers /></div>;

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head">
        <div>
          <h1>Background jobs</h1>
          <p className="muted">Small tasks that run on a schedule for every company. None of them changes your books.</p>
        </div>
        <button type="button" onClick={load}><Icon name="clock" size={15} />Refresh</button>
      </div>
      <p className="muted small">
        Recurring invoices, depreciation, revenue schedules and payroll still only run when someone chooses to run them.
      </p>
      <ErrorNotice message={error} onRetry={() => { load(); }} />
      <p className="sr-only" role="status" aria-live="polite">{data.jobs.length} background jobs, {data.jobs.filter((j: any) => j.last_status === 'failed').length} failed on the last run</p>
      {data.jobs.some((j: any) => j.last_status === 'failed') ? (
        <p className="notice" role="status"><strong>Needs attention:</strong> {data.jobs.filter((j: any) => j.last_status === 'failed').length} {data.jobs.filter((j: any) => j.last_status === 'failed').length === 1 ? 'job' : 'jobs'} failed on the last run. They are listed first; open one to see the error.</p>
      ) : data.jobs.length > 0 && <p className="muted small">All jobs worked on their last run.</p>}
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Job</th><th>When</th><th>Last run</th><th>Result</th></tr></thead>
          <tbody>
            {data.jobs.length === 0 && <tr><td colSpan={4}><EmptyState compact icon="clock" title="No jobs found" line="Scheduled jobs show here once they are set up." /></td></tr>}
            {[...data.jobs].sort((a: any, b: any) => Number(b.last_status === 'failed') - Number(a.last_status === 'failed')).map((job: any) => (
              <tr key={job.name} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open details for ${job.description || job.name}`}
                onClick={() => setOpen(job)} onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpen(job); } }}>
                <td><strong>{job.description || job.name}</strong><div className="muted small" style={{ fontFamily: 'var(--font-mono)' }}>{job.name}</div></td>
                <td>{job.active ? SCHEDULES[job.schedule] || job.schedule : 'Paused'}</td>
                <td>{job.last_run ? dateTime(job.last_run) : 'Not yet'}</td>
                <td>
                  {job.last_status === 'succeeded' && <span className="badge delivered">Worked</span>}
                  {job.last_status === 'failed' && <span className="badge failed">Failed</span>}
                  {job.last_status && !['succeeded', 'failed'].includes(job.last_status) && <span className="badge">{job.last_status}</span>}
                  {Number(job.failed_today) > 0 && <div className="muted">{job.failed_today} failed in the last day</div>}
                  {job.last_error && <div className="small" style={{ color: 'var(--danger)' }}>{plainError(job.last_error)}</div>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <Drawer open={!!open} title={open?.description || open?.name} subtitle={open?.name} onClose={() => setOpen(null)}
        footer={<button onClick={() => { setOpen(null); load(); }}><Icon name="clock" size={15} />Refresh status</button>}>
        {open && (
          <dl className="stack">
            <div><dt className="muted small">Schedule</dt><dd>{open.active ? SCHEDULES[open.schedule] || open.schedule : 'Paused'}</dd></div>
            <div><dt className="muted small">Last run</dt><dd>{open.last_run ? dateTime(open.last_run) : 'Not yet'}</dd></div>
            <div><dt className="muted small">Result</dt><dd>{open.last_status || 'No result yet'}</dd></div>
            <div><dt className="muted small">Failed in the last day</dt><dd>{Number(open.failed_today) || 0}</dd></div>
            {open.last_error && <div><dt className="muted small">Last error</dt><dd style={{ color: 'var(--danger)' }}>{plainError(open.last_error)}</dd></div>}
          </dl>
        )}
      </Drawer>
    </div>
  );
}
