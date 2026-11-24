import Link from 'next/link';
import Segmented from '@/components/ui/Segmented';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { Pill, REQUEST_STATUS, RequestForm, Skills, nameOf, perUnit, useLookups } from '@/components/WorkforceKit';
import WorkforceNav from '@/components/WorkforceNav';
import { formatDate, money } from '@/lib/api';
import { rows } from '@/lib/db';
import s from '@/styles/workforce.module.css';

export default function Requests() {
  return <AppShell><RequestsApp /></AppShell>;
}

const OPEN = ['submitted', 'approved', 'sourcing', 'rejected'];
const FILTERS = [
  { key: 'open', label: 'Open' },
  { key: 'waiting', label: 'Waiting for approval' },
  { key: 'sourcing', label: 'Finding people' },
  { key: 'filled', label: 'Filled' },
  { key: 'all', label: 'All' }
];

function RequestsApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const { costCenters } = useLookups();
  const [requests, setRequests] = useState<any[] | null>(null);
  const [candidates, setCandidates] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [show, setShow] = useState('open');
  const [search, setSearch] = useState('');

  useEffect(() => {
    const wanted = router.query.show;
    if (typeof wanted === 'string' && FILTERS.some((item) => item.key === wanted)) setShow(wanted);
  }, [router.query.show]);

  const load = async () => {
    try {
      const [list, people] = await Promise.all([
        rows('workforce', 'job_requests', (q) => q.order('created_at', { ascending: false })),
        rows('workforce', 'candidates')
      ]);
      setRequests(list);
      setCandidates(people);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const counts = useMemo(() => {
    const result: Record<string, { all: number; shortlisted: number }> = {};
    for (const row of candidates) {
      const entry = (result[row.request_id] ||= { all: 0, shortlisted: 0 });
      entry.all += 1;
      if (row.status === 'shortlisted') entry.shortlisted += 1;
    }
    return result;
  }, [candidates]);

  const passes = (row: any, key: string) => {
        if (key === 'open') return OPEN.includes(row.status);
        if (key === 'waiting') return row.status === 'submitted';
        if (key === 'sourcing') return ['approved', 'sourcing'].includes(row.status);
        if (key === 'filled') return row.status === 'filled';
        return true;
  };
  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (requests || [])
      .filter((row) => passes(row, show))
      .filter((row) => !words || `${row.request_number} ${row.role} ${row.project} ${(row.skills || []).join(' ')}`.toLowerCase().includes(words));
  }, [requests, show, search]);
  const total = (requests || []).length;

  return (
    <div className="stack">
      <WorkforceNav />
      <div className="page-head">
        <div>
          <h1>Job requests</h1>
          <p className="muted">Each request asks for one role. Once approved, agencies put people forward and you pick who to hire.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New job request</button>}
      </div>

      {error && <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search job requests" placeholder="Search by role, number or skill" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Show requests" value={show} onChange={setShow}
          options={FILTERS.map((item) => ({ value: item.key, label: `${item.label} ${(requests || []).filter((row) => passes(row, item.key)).length}` }))} />
        {requests && <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {total}</span>}
      </div>

      {!requests ? (error ? null : <SkeletonTable rows={4} columns={7} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="lead" title="No job requests yet" line="Need an extra pair of hands for the busy season? Ask for the role here and get it approved."
            action={canEdit ? { label: 'New job request', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all requests." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Role</th><th>Skills</th><th>Dates</th><th>Budget</th><th>Top rate</th><th>Candidates</th><th>Status</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const count = counts[row.id];
                return (
                  <tr key={row.id} className={s.clickable} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) router.push(`/dashboard/workforce/requests/${row.id}`); }}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/dashboard/workforce/requests/${row.id}`}>{row.role}</Link>
                        <span className={s.sub}>{row.request_number}{row.cost_center_id && nameOf(costCenters, row.cost_center_id) ? ` · ${nameOf(costCenters, row.cost_center_id)}` : ''}{row.project ? ` · ${row.project}` : ''}</span>
                      </div>
                    </td>
                    <td className="wrap"><Skills skills={row.skills} max={3} /></td>
                    <td>{formatDate(row.start_date)} – {formatDate(row.end_date)}</td>
                    <td className="num">{money(row.budget, row.currency)}</td>
                    <td className="num">{row.max_rate ? `${money(row.max_rate, row.currency)}${perUnit(row.unit)}` : <span className="muted">—</span>}</td>
                    <td className="num">{count ? <>{count.all}{count.shortlisted > 0 && <span className="muted"> · {count.shortlisted} shortlisted</span>}</> : <span className="muted">0</span>}</td>
                    <td><Pill map={REQUEST_STATUS} status={row.status} /></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {adding && <RequestForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/workforce/requests/${id}`)} />}
    </div>
  );
}
