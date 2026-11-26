import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import TravelNav from '@/components/TravelNav';
import Icon from '@/components/Icon';
import Stat from '@/components/ui/Stat';
import Segmented from '@/components/ui/Segmented';
import tv from '@/styles/travel.module.css';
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

type Filter = 'upcoming' | 'approve' | 'past' | 'all';
const FILTERS: { key: Filter; label: string }[] = [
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
  const [filter, setFilterState] = useState<Filter>('upcoming');
  const [search, setSearch] = useState('');
  const [adding, setAdding] = useState(false);

  const load = useCallback(async () => {
    try {
      setData(await rpc<TravelData>('revenue', 'travel_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);
  // Deep link: /dashboard/travel?show=approve
  useEffect(() => {
    const q = router.query.show;
    if (!router.isReady) return;
    setFilterState(typeof q === 'string' && FILTERS.some((f) => f.key === q) ? (q as Filter) : 'upcoming');
  }, [router.isReady, router.query.show]);
  const setFilter = (next: Filter) => {
    setFilterState(next);
    router.replace({ pathname: router.pathname, query: next === 'upcoming' ? {} : { show: next } }, undefined, { shallow: true });
  };

  const inFilter = (t: TravelData['trips'][number], f: Filter) => {
    if (f === 'upcoming') return t.return_date >= today() && !['cancelled', 'rejected'].includes(t.status);
    if (f === 'approve') return t.my_turn;
    if (f === 'past') return t.return_date < today() || ['completed', 'cancelled'].includes(t.status);
    return true;
  };
  const words = search.trim().toLowerCase();
  const shown = useMemo(() => (data?.trips || [])
    .filter((t) => inFilter(t, filter))
    .filter((t) => !words || `${tripLabel(t.number)} ${t.employee} ${t.purpose} ${t.destination_city} ${t.destination_country}`.toLowerCase().includes(words)),
  [data, filter, words]); // eslint-disable-line react-hooks/exhaustive-deps

  const head = (
    <div className="page-head">
      <div>
        <h1>Travel</h1>
        <p className="muted">Ask for a trip with its costs, see straight away whether it fits the travel policy, and compare what was spent with the estimate afterwards.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setAdding(true)}>New trip request</button>}
    </div>
  );

  if (error && !data) return <div className={`stack ${tv.page}`}><TravelNav />{head}<ErrorNotice title="Travel didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className={`stack ${tv.page}`}><TravelNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={6} /></div>;

  const toApprove = data.trips.filter((t) => t.my_turn);
  const upcoming = data.trips.filter((t) => t.depart_date >= today() && ['approved', 'booked', 'submitted'].includes(t.status));
  const year = today().slice(0, 4);
  const spent = data.trips.filter((t) => t.depart_date.startsWith(year)).reduce((s, t) => s + Number(t.actual), 0);
  const currency = data.policy?.currency || 'USD';
  const soon = new Date(Date.now() + 7 * 864e5).toISOString().slice(0, 10);
  const unbooked = data.trips.filter((t) => t.status === 'approved' && t.depart_date >= today() && t.depart_date <= soon);
  const options = FILTERS.map((f) => ({ value: f.key, label: `${f.label} (${data.trips.filter((t) => inFilter(t, f.key)).length})` }));
  const attention = toApprove.length + unbooked.length;

  return (
    <div className={`stack ${tv.page}`}>
      <TravelNav />
      {head}
      {!data.policy_saved && data.can_manage && <p className="notice">The default travel policy is in use. <Link href="/dashboard/travel/policy">Set your own</Link> class of travel, hotel caps and per-diem rates.</p>}
      {data.trips.length > 0 && (
        <div className={`${tv.answer} ${attention ? tv.answerWarn : ''}`}>
          <Icon name={attention ? 'warn' : 'check'} size={20} />
          <span className={tv.answerText}>
            <strong>{toApprove.length ? `${toApprove.length} ${toApprove.length === 1 ? 'trip is' : 'trips are'} waiting for your approval` : unbooked.length ? `${unbooked.length} approved ${unbooked.length === 1 ? 'trip leaves' : 'trips leave'} within a week, not booked yet` : 'Nothing needs you right now'}</strong>
            <span>{toApprove.length && unbooked.length ? `Also ${unbooked.length} approved but not booked, leaving within a week.` : !attention ? `${upcoming.length} ${upcoming.length === 1 ? 'trip' : 'trips'} coming up.` : unbooked.length ? `First: ${tripLabel(unbooked[0].number)} to ${unbooked[0].destination_city} on ${day(unbooked[0].depart_date)}.` : 'Approve or say no so travellers can book in time.'}</span>
          </span>
          {toApprove.length > 0 && filter !== 'approve' ? <button type="button" className="small" onClick={() => setFilter('approve')}>Review them</button>
            : unbooked.length > 0 && !toApprove.length ? <Link className="button small" href={`/dashboard/travel/trips/${unbooked[0].id}`}>Open {tripLabel(unbooked[0].number)}</Link> : null}
        </div>
      )}

      <div className="stats">
        <Stat label="Waiting for you" value={toApprove.length} tone={toApprove.length ? 'warn' : undefined} note={toApprove.length ? 'Trips to approve' : 'Nothing to approve'} href="/dashboard/travel?show=approve" />
        <Stat label="Coming up" value={upcoming.length} note="Approved, booked or waiting" href="/dashboard/travel" />
        <Stat label={`Spent on trips in ${year}`} value={cur(spent, currency)} note="From expense claims linked to trips" />
      </div>

      {data.trips.length > 0 && (
        <div className={tv.toolbar}>
          <input type="search" aria-label="Search trips" placeholder="Search by trip, person, purpose or place" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show trips" options={options} value={filter} onChange={setFilter} />
        </div>
      )}

      {data.trips.length === 0 ? (
        <div className="card"><EmptyState icon="clock" title="No trips yet" line="Ask for one and the policy check runs as you type." action={canEdit ? { label: 'New trip request', onClick: () => setAdding(true) } : undefined} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact tone={filter === 'approve' && !words ? 'done' : 'plain'} icon={filter === 'approve' && !words ? 'check' : 'search'} title={filter === 'approve' && !words ? 'All caught up' : 'Nothing matches'} line={filter === 'approve' && !words ? 'No trip is waiting for your approval.' : 'No trip matches this search and filter.'} action={{ label: 'Clear filters', onClick: () => { setSearch(''); setFilter('all'); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <p className="sr-only" role="status" aria-live="polite" aria-atomic="true">{shown.length} {shown.length === 1 ? 'trip' : 'trips'} shown</p>
          <table>
            <thead><tr><th>Trip</th><th className={tv.optCol}>Who</th><th>To</th><th className={tv.optCol}>Dates</th><th className={`num ${tv.optCol}`}>Estimate</th><th className={`num ${tv.optCol}`}>Spent</th><th className={tv.optCol}>Policy</th><th>Status</th></tr></thead>
            <tbody>
              {shown.map((t) => {
                const [cls, label] = pill(TRIP_STATUS, t.status);
                return (
                  <tr key={t.id} className={tv.rowLink} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) router.push(`/dashboard/travel/trips/${t.id}`); }}>
                    <td><Link href={`/dashboard/travel/trips/${t.id}`}><strong>{tripLabel(t.number)}</strong></Link><div className="muted small">{t.purpose}</div></td>
                    <td className={tv.optCol}>{t.employee}</td>
                    <td>{t.destination_city}, {t.destination_country}<div className="muted small">{day(t.depart_date)}</div></td>
                    <td className={tv.optCol}>{day(t.depart_date)}<div className="muted small">to {day(t.return_date)}</div></td>
                    <td className={`num ${tv.optCol}`}>{cur(t.est_total, t.currency)}</td>
                    <td className={`num ${tv.optCol}`}>{Number(t.actual) ? cur(t.actual, t.currency) : '-'}</td>
                    <td className={tv.optCol}>{t.flags ? <span className="badge pending">{t.flags} outside</span> : <span className="badge active">Within</span>}</td>
                    <td><span className={`badge ${cls}`}>{label}</span>{t.my_turn && <div className="small"><span className="badge pending">Your turn</span></div>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className={`muted small ${r.sub}`}>Booking itself happens on your usual travel site or with your agent; Get-ly keeps the approval, the booking reference and the costs.</p>

      {adding && <TripForm employees={data.employees} onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/travel/trips/${id}`)} />}
    </div>
  );
}
