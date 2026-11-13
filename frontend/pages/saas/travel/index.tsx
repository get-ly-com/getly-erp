import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import TravelNav from '@/components/TravelNav';
import TripForm from '@/components/TripForm';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { TRIP_STATUS, cur, day, errorText, pill } from '@/lib/revenue';
import r from '@/styles/revenue.module.css';

export default function Travel() {
  return <AppShell><TravelApp /></AppShell>;
}

export type TravelData = {
  role: string; can_manage: boolean; sees_all: boolean; policy: any; policy_saved: boolean;
  tiers: { id: string; city: string; country: string; tier: number }[];
  per_diems: { id: string; country: string; country_name: string; city: string | null; daily_rate: number }[];
  trips: { id: string; number: number; employee_id: string; employee: string; purpose: string; destination_city: string; destination_country: string;
    depart_date: string; return_date: string; status: string; est_total: number; currency: string; flags: number; actual: number; my_turn: boolean }[];
  employees: { id: string; name: string; job_title: string | null; is_me: boolean }[];
};

export const tripLabel = (n: number) => `T-${String(n).padStart(4, '0')}`;

const FILTERS = [
  { key: 'upcoming', label: 'Coming up' },
  { key: 'approve', label: 'To approve' },
  { key: 'past', label: 'Past' },
  { key: 'all', label: 'All' }
];

function TravelApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<TravelData | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState('upcoming');
  const [adding, setAdding] = useState(false);

  const load = useCallback(async () => {
    try {
      setData(await rpc<TravelData>('revenue', 'travel_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const shown = useMemo(() => (data?.trips || []).filter((t) => {
    if (filter === 'upcoming') return t.return_date >= today() && !['cancelled', 'rejected'].includes(t.status);
    if (filter === 'approve') return t.my_turn;
    if (filter === 'past') return t.return_date < today() || ['completed', 'cancelled'].includes(t.status);
    return true;
  }), [data, filter]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Travel</h1>
        <p className="muted">Ask for a trip with its costs, see straight away whether it fits the travel policy, and compare what was spent with the estimate afterwards.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setAdding(true)}>New trip request</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><TravelNav />{head}<ErrorNotice title="Travel didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><TravelNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={6} /></div>;

  const toApprove = data.trips.filter((t) => t.my_turn);
  const upcoming = data.trips.filter((t) => t.depart_date >= today() && ['approved', 'booked', 'submitted'].includes(t.status));
  const year = today().slice(0, 4);
  const spent = data.trips.filter((t) => t.depart_date.startsWith(year)).reduce((s, t) => s + Number(t.actual), 0);
  const currency = data.policy?.currency || 'USD';

  return (
    <div className="stack">
      <TravelNav />
      {head}
      {!data.policy_saved && data.can_manage && <p className="notice">The default travel policy is in use. <Link href="/saas/travel/policy">Set your own</Link> class of travel, hotel caps and per-diem rates.</p>}
      <div className="stats">
        <button className="card stat-link" onClick={() => setFilter('approve')}><div className="stat-label">Waiting for you</div><div className="stat-value">{toApprove.length}</div><span className="muted">{toApprove.length ? 'Trips to approve' : 'Nothing to approve'}</span></button>
        <button className="card stat-link" onClick={() => setFilter('upcoming')}><div className="stat-label">Coming up</div><div className="stat-value">{upcoming.length}</div><span className="muted">Approved, booked or waiting</span></button>
        <div className="card"><div className="stat-label">Spent on trips in {year}</div><div className="stat-value">{cur(spent, currency)}</div><span className="muted">From expense claims linked to trips</span></div>
      </div>

      <div className="tabs" role="tablist">
        {FILTERS.map((f) => <button key={f.key} role="tab" aria-selected={filter === f.key} className={filter === f.key ? 'active' : ''} onClick={() => setFilter(f.key)}>{f.label}</button>)}
      </div>

      {data.trips.length === 0 ? (
        <div className="card"><EmptyState icon="clock" title="No trips yet" line="Ask for one and the policy check runs as you type." action={canEdit ? { label: 'New trip request', onClick: () => setAdding(true) } : undefined} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact tone={filter === 'approve' ? 'done' : 'plain'} icon={filter === 'approve' ? 'check' : 'inbox'} title={filter === 'approve' ? 'All caught up' : 'Nothing here'} line={filter === 'approve' ? 'No trip is waiting for your approval.' : 'Try another filter.'} /></div>
      ) : (
        <div className="card table-wrap">
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'trip' : 'trips'} shown</p>
          <table>
            <thead><tr><th>Trip</th><th>Who</th><th>To</th><th>Dates</th><th className="num">Estimate</th><th className="num">Spent</th><th>Policy</th><th>Status</th></tr></thead>
            <tbody>
              {shown.map((t) => {
                const [cls, label] = pill(TRIP_STATUS, t.status);
                return (
                  <tr key={t.id} onClick={() => router.push(`/saas/travel/trips/${t.id}`)} style={{ cursor: 'pointer' }}>
                    <td><Link href={`/saas/travel/trips/${t.id}`}><strong>{tripLabel(t.number)}</strong></Link><div className="muted small">{t.purpose}</div></td>
                    <td>{t.employee}</td>
                    <td>{t.destination_city}, {t.destination_country}</td>
                    <td>{day(t.depart_date)}<div className="muted small">to {day(t.return_date)}</div></td>
                    <td className="num">{cur(t.est_total, t.currency)}</td>
                    <td className="num">{Number(t.actual) ? cur(t.actual, t.currency) : '-'}</td>
                    <td>{t.flags ? <span className="badge pending">{t.flags} outside</span> : <span className="badge active">Within</span>}</td>
                    <td><span className={`badge ${cls}`}>{label}</span>{t.my_turn && <div className="small"><span className="badge pending">Your turn</span></div>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className={`muted small ${r.sub}`}>Booking itself happens on your usual travel site or with your agent; Get-ly keeps the approval, the booking reference and the costs.</p>

      {adding && <TripForm employees={data.employees} onClose={() => setAdding(false)} onSaved={(id) => router.push(`/saas/travel/trips/${id}`)} />}
    </div>
  );
}
