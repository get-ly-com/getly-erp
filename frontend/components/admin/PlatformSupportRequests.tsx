import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, rememberCompany } from '@/lib/api';
import { SupportRequest, platformApi } from '@/lib/platform';
import { ADMIN_SUPPORT_LABEL, isOpenRequest, sortRequests } from '@/lib/platformAdmin';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

// The admin's own requests to look inside a company. A view opens only after the company approves,
// within 24 hours, for the minutes they approved. Finished requests stay listed as history.
export default function PlatformSupportRequests({ version }: { version: number }) {
  const [rows, setRows] = useState<SupportRequest[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => platformApi.supportRequests()
    .then((next) => { setRows(next || []); setError(''); })
    .catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load, version]);
  const { busy, run } = useSubmit();

  const begin = (r: SupportRequest) => run(async () => {
    try {
      const view = await platformApi.supportBegin(r.id);
      rememberCompany(view.tenant);
      window.location.href = '/dashboard/today';
    } catch (err: any) { toast.error(err.message); await load(); }
  });
  const cancel = (r: SupportRequest) => run(async () => {
    try {
      await platformApi.supportCancel(r.id);
      toast.success('Request cancelled');
    } catch (err: any) { toast.error(err.message); }
    await load();
  });

  return (
    <section className={a.section} aria-labelledby="support-requests-title">
      <h2 id="support-requests-title">Your requests to look inside</h2>
      <p className="muted small" style={{ margin: 0 }}>You can look inside a company only after its owner or an admin approves. They answer on their Access page. An approval lasts 24 hours.</p>
      {error && <ErrorNotice title="Your requests didn’t load" message={error} onRetry={load} />}
      {!rows && !error && <Skeleton width="100%" height={48} />}
      {rows?.length === 0 && <p className="muted small" style={{ margin: 0 }}>No requests yet. Find a company below and choose “Ask to look inside”.</p>}
      {rows && sortRequests(rows).map((r) => (
        <div key={r.id} className={a.rule}>
          <strong>{r.company}</strong>
          <span className={`badge ${ADMIN_SUPPORT_LABEL[r.status].badge}`}>{ADMIN_SUPPORT_LABEL[r.status].text}</span>
          <span className="muted small">
            {r.reason} · {r.minutes} min · asked {formatDate(r.created_at)}
            {r.status === 'approved' && r.start_by && ` · open it before ${new Date(r.start_by).toLocaleString()}`}
            {r.note ? ` · they wrote: “${r.note}”` : ''}
          </span>
          {r.status === 'approved' && (
            <button className="small primary" disabled={busy} onClick={() => begin(r)}>Open read-only view<span className="sr-only"> of {r.company}</span></button>
          )}
          {isOpenRequest(r) && (
            <button className="small ghost" disabled={busy} onClick={() => cancel(r)}>Cancel<span className="sr-only"> request to {r.company}</span></button>
          )}
        </div>
      ))}
    </section>
  );
}
