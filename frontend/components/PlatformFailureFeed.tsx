import { useEffect, useState } from 'react';
import { FailureFeed, FailureRow, statusApi } from '@/lib/help';
import a from '@/styles/access.module.css';

// Platform admin: what failed in the last 7 days (migration 1638). Failed scheduled jobs, outbound HTTP errors,
// webhook deliveries and messages that gave up, and failed status checks, grouped with a count and the last error.
// Hidden until the migration is applied (the call errors before then) and for anyone who is not a platform admin.
const SOURCE: Record<FailureRow['source'], string> = {
  cron: 'Scheduled job', http: 'Outbound request', webhook: 'Webhook delivery', message: 'Message', check: 'Status check'
};
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const duration = (secs: number) => (secs < 3600 ? `${Math.max(1, Math.round(secs / 60))} min` : `${(secs / 3600).toFixed(1)} h`);

export default function PlatformFailureFeed({ names }: { names: Record<string, string> }) {
  const [data, setData] = useState<FailureFeed | null>(null);
  const [failed, setFailed] = useState(false);
  useEffect(() => { statusApi.failures(7).then(setData).catch(() => setFailed(true)); }, []);

  if (failed || !data) return null;
  const total = data.rows.reduce((sum, r) => sum + r.failures, 0);

  return (
    <div className="card">
      <div className={a.section}>
        <h2>Failures in the last {data.days} days</h2>
        <p className="muted" style={{ margin: 0 }}>
          {data.rows.length === 0 ? 'Nothing failed.' : `${total.toLocaleString()} failures in ${data.rows.length} groups, newest first.`}
          {' '}Outbound request errors are only kept for a few hours, so older ones do not show here. Only platform admins see this.
        </p>
        {data.auto_incidents.length > 0 && (
          <div>
            <strong className="small">Opened automatically</strong>
            <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
              {data.auto_incidents.map((i) => (
                <li key={i.incident_id} className="small">
                  {names[i.component] || i.component}: failing from {when(i.started_at)}
                  {i.resolved_at && i.duration_seconds != null ? `, resolved after ${duration(i.duration_seconds)}` : ', still open'}
                  {i.first_error ? <span className="muted"> · first error: {i.first_error}</span> : null}
                </li>
              ))}
            </ul>
          </div>
        )}
        {data.rows.length > 0 && (
          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <thead>
                <tr><th>Type</th><th>Name</th><th style={{ textAlign: 'right' }}>Failures</th><th>Last failed</th><th>Last error</th></tr>
              </thead>
              <tbody>
                {data.rows.map((r) => (
                  <tr key={`${r.source}:${r.name}`}>
                    <td className="small">{SOURCE[r.source] || r.source}</td>
                    <td>{r.name}</td>
                    <td style={{ textAlign: 'right' }}>{r.failures.toLocaleString()}</td>
                    <td className="small" title={`First in this period: ${when(r.first_at)}`}>{when(r.last_at)}</td>
                    <td className="small muted" style={{ maxWidth: 420, wordBreak: 'break-word' }}>{r.last_error || '-'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
}
