import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Avatar } from '@/components/ProjectForms';
import { SkeletonTable } from '@/components/Skeleton';
import { ENGAGEMENT_STATUS, EngagementForm, Meter, Pill, daysUntil, rateText } from '@/components/WorkforceKit';
import WorkforceNav from '@/components/WorkforceNav';
import { formatDate, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import s from '@/styles/workforce.module.css';

export default function Engagements() {
  return <AppShell><EngagementsApp /></AppShell>;
}

const LIVE = ['planned', 'active'];
const FILTERS = [
  { key: 'live', label: 'Live' },
  { key: 'ending', label: 'Ending soon' },
  { key: 'approve', label: 'Time to approve' },
  { key: 'bill', label: 'Ready to bill' },
  { key: 'ended', label: 'Ended' },
  { key: 'all', label: 'All' }
];

function EngagementsApp() {
  const router = useRouter();
  const isManager = useAccount()?.isManager;
  const [engagements, setEngagements] = useState<any[] | null>(null);
  const [people, setPeople] = useState<Record<string, any>>({});
  const [totals, setTotals] = useState<Record<string, any>>({});
  const [warnDays, setWarnDays] = useState(30);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [show, setShow] = useState('live');
  const [search, setSearch] = useState('');

  useEffect(() => {
    const wanted = router.query.show;
    if (typeof wanted === 'string' && FILTERS.some((item) => item.key === wanted)) setShow(wanted);
  }, [router.query.show]);

  const load = async () => {
    try {
      const [list, contractors, sums, settings] = await Promise.all([
        rows('workforce', 'engagements', (q) => q.order('end_date')),
        rows('workforce', 'contractors'),
        rpc('workforce', 'engagement_totals'),
        rows('workforce', 'settings')
      ]);
      const map: Record<string, any> = {};
      for (const row of contractors) map[row.id] = row;
      setEngagements(list);
      setPeople(map);
      setTotals(sums || {});
      if (settings[0]?.expiry_warning_days) setWarnDays(settings[0].expiry_warning_days);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (engagements || [])
      .filter((row) => {
        const live = LIVE.includes(row.status);
        if (show === 'live') return live;
        if (show === 'ending') return live && daysUntil(row.end_date) >= 0 && daysUntil(row.end_date) <= warnDays;
        if (show === 'approve') return Number(totals[row.id]?.to_approve || 0) > 0;
        if (show === 'bill') return Number(totals[row.id]?.ready_to_bill || 0) > 0;
        if (show === 'ended') return ['ended', 'cancelled'].includes(row.status);
        return true;
      })
      .filter((row) => !words || `${row.title} ${row.role} ${row.project} ${people[row.contractor_id]?.full_name || ''}`.toLowerCase().includes(words));
  }, [engagements, show, search, totals, people, warnDays]);
  const total = (engagements || []).length;

  return (
    <div className="stack">
      <WorkforceNav />
      <div className="page-head">
        <div>
          <h1>Engagements</h1>
          <p className="muted">Each piece of work a contractor does for you: the dates, the rate, the hours and milestones, and what is ready to bill.</p>
        </div>
        {isManager && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New engagement</button>}
      </div>

      {error && <p className="error" role="alert">{error} <button className="small" onClick={() => { setError(''); load(); }}>Try again</button></p>}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search engagements" placeholder="Search by title, contractor or project" value={search} onChange={(e) => setSearch(e.target.value)} />
        <div className={s.segmented} role="group" aria-label="Show">
          {FILTERS.map((item) => (
            <button key={item.key} type="button" aria-pressed={show === item.key} onClick={() => setShow(item.key)}>{item.label}</button>
          ))}
        </div>
        {engagements && <span className={s.toolbarEnd}>{shown.length} of {total}</span>}
      </div>

      {!engagements ? (error ? null : <SkeletonTable rows={4} columns={7} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="projects" title="No engagements yet" line="Set one up for a contractor you already know, or hire from a job request and it is made for you."
            action={isManager ? { label: 'New engagement', onClick: () => setAdding(true) } : undefined}
            secondary={{ label: 'See job requests', href: '/saas/workforce/requests' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact tone={['approve', 'bill', 'ending'].includes(show) ? 'done' : 'plain'} icon={['approve', 'bill', 'ending'].includes(show) ? 'inbox' : 'search'}
          title={show === 'approve' ? 'No time waiting' : show === 'bill' ? 'Nothing to bill' : show === 'ending' ? 'Nothing ending soon' : 'Nothing matches'}
          line="Try another filter or show all engagements." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Engagement</th><th>Contractor</th><th>Rate</th><th>Ends</th><th>Spent</th><th>To do</th><th>Status</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const sums = totals[row.id] || {};
                const left = daysUntil(row.end_date);
                const live = LIVE.includes(row.status);
                const person = people[row.contractor_id];
                return (
                  <tr key={row.id} className={s.clickable} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) router.push(`/saas/workforce/engagements/${row.id}`); }}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/saas/workforce/engagements/${row.id}`}>{row.title}</Link>
                        <span className={s.sub}>{row.role}{row.project ? ` · ${row.project}` : ''}</span>
                      </div>
                    </td>
                    <td className="wrap">{person ? <span className={s.person}><Avatar name={person.full_name} size={24} />{person.full_name}</span> : '—'}</td>
                    <td className="num">{row.billing === 'milestones' ? <span>Milestones{Number(sums.milestones_total) > 0 && <span className="muted"> · {money(sums.milestones_total, row.currency)}</span>}</span> : rateText(row.rate, row.currency, row.unit)}</td>
                    <td>
                      {formatDate(row.end_date)}
                      {live && left >= 0 && left <= warnDays && <div className={left <= 7 ? s.soon : 'muted'}>{left === 0 ? 'today' : `in ${left} days`}</div>}
                      {live && left < 0 && <div className={s.late}>Past end date</div>}
                    </td>
                    <td>
                      {row.budget
                        ? <Meter value={Number(sums.spent || 0)} total={Number(row.budget)} label={`${row.title} spend against budget`} left={money(sums.spent, row.currency)} right={`of ${money(row.budget, row.currency)}`} />
                        : <span className="num">{money(sums.spent, row.currency)}</span>}
                    </td>
                    <td className="wrap">
                      {Number(sums.to_approve) > 0 && <div><span className="badge waiting">{sums.to_approve} {Number(sums.to_approve) === 1 ? 'week' : 'weeks'} to approve</span></div>}
                      {Number(sums.ready_to_bill) > 0 && <div><span className="badge approved">{money(sums.ready_to_bill, row.currency)} to bill</span></div>}
                      {!Number(sums.to_approve) && !Number(sums.ready_to_bill) && <span className="muted">—</span>}
                    </td>
                    <td><Pill map={ENGAGEMENT_STATUS} status={row.status} /></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {adding && <EngagementForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/saas/workforce/engagements/${id}`)} />}
    </div>
  );
}
