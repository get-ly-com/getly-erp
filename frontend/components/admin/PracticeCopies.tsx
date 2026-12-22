import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { Section, errorText } from '@/components/admin/AdminKit';
import { shortDate } from '@/lib/companyLifecycle';
import { JOB_LABEL, JOB_STATUS, PracticeCopiesOverview, jobLine, loadPracticeCopies } from '@/lib/practiceCopies';

const count = (n: number, one: string, many: string) => `${n.toLocaleString()} ${n === 1 ? one : many}`;

// Every practice copy, the jobs that are waiting, and what failed in the last 30 days. Read only.
export default function PracticeCopies() {
  const [data, setData] = useState<PracticeCopiesOverview | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => {
    setError('');
    loadPracticeCopies().then(setData).catch((err) => setError(errorText(err)));
  }, []);
  useEffect(() => { load(); }, [load]);

  if (error) return <ErrorNotice title="Practice copies did not load" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={3} />;
  return (
    <div className="stack">
      <div className="card">
        <Section title="Practice copies"
          line={`${count(data.copies.length, 'copy', 'copies')}, ${count(data.waiting, 'job', 'jobs')} waiting or running, ${data.failed_30d.toLocaleString()} failed in the last 30 days. Copies count as test companies, never as customers.`}>
          {data.copies.length === 0
            ? <EmptyState compact icon="settings" title="No practice copies yet" line="Only a company's owner can make one, and the app has no screen for that yet. Copies will be listed here." />
            : (
              <div className="table-wrap">
                <table className="table">
                  <thead><tr><th scope="col">Live company</th><th scope="col">Practice copy</th><th scope="col">Made</th><th scope="col">Refreshed</th></tr></thead>
                  <tbody>
                    {data.copies.map((c) => (
                      <tr key={c.test_tenant_id}>
                        <td>{c.source_name || 'Removed company'}</td><td>{c.test_name || 'Removed copy'}</td>
                        <td>{shortDate(c.created_at)}</td><td>{shortDate(c.refreshed_at) || 'Never'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
        </Section>
      </div>
      <div className="card">
        <Section title="Jobs in the last 30 days">
          {data.jobs.length === 0
            ? <p className="muted small" style={{ margin: 0 }}>None.</p>
            : (
              <div className="table-wrap">
                <table className="table">
                  <thead><tr><th scope="col">Company</th><th scope="col">Job</th><th scope="col">Status</th><th scope="col">What happened</th></tr></thead>
                  <tbody>
                    {data.jobs.map((j) => (
                      <tr key={j.id}>
                        <td>{j.source_name || 'Removed company'}</td><td>{JOB_LABEL[j.kind]}</td>
                        <td><span className={`badge ${JOB_STATUS[j.status].badge}`}>{JOB_STATUS[j.status].text}</span></td>
                        <td className="small">{jobLine(j)}{j.state ? ` (database error ${j.state})` : ''}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
        </Section>
      </div>
    </div>
  );
}
