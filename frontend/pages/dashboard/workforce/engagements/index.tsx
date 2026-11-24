import Link from 'next/link';
import Segmented from '@/components/ui/Segmented';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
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
  const [peek, setPeek] = useState<any>(null);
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

  const passes = (row: any, key: string) => {
        const live = LIVE.includes(row.status);
        if (key === 'live') return live;
        if (key === 'ending') return live && daysUntil(row.end_date) >= 0 && daysUntil(row.end_date) <= warnDays;
        if (key === 'approve') return Number(totals[row.id]?.to_approve || 0) > 0;
        if (key === 'bill') return Number(totals[row.id]?.ready_to_bill || 0) > 0;
        if (key === 'ended') return ['ended', 'cancelled'].includes(row.status);
        return true;
  };
  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (engagements || [])
      .filter((row) => passes(row, show))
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

      {error && <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search engagements" placeholder="Search by title, contractor or project" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Show engagements" value={show} onChange={setShow}
          options={FILTERS.map((item) => ({ value: item.key, label: `${item.label} ${(engagements || []).filter((row) => passes(row, item.key)).length}` }))} />
        {engagements && <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {total}</span>}
      </div>

      {!engagements ? (error ? null : <SkeletonTable rows={4} columns={7} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="projects" title="No engagements yet" line="Set one up for a contractor you already know, or hire from a job request and it is made for you."
            action={isManager ? { label: 'New engagement', onClick: () => setAdding(true) } : undefined}
            secondary={{ label: 'See job requests', href: '/dashboard/workforce/requests' }} />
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
                  <tr key={row.id} className={s.clickable} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) setPeek(row); }}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/dashboard/workforce/engagements/${row.id}`} onClick={(e) => { if (!e.metaKey && !e.ctrlKey) { e.preventDefault(); setPeek(row); } }}>{row.title}</Link>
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

      <Drawer open={!!peek} title={peek?.title} subtitle={peek ? [peek.role, peek.project].filter(Boolean).join(' · ') : undefined}
        onClose={() => setPeek(null)}
        footer={peek && <Link href={`/dashboard/workforce/engagements/${peek.id}`} className="button primary always">Open engagement</Link>}>
        {peek && (() => {
          const sums = totals[peek.id] || {};
          const person = people[peek.contractor_id];
          return (
            <div className="stack">
              <div><Pill map={ENGAGEMENT_STATUS} status={peek.status} /></div>
              <dl className={s.facts2}>
                <div><dt>Contractor</dt><dd>{person ? person.full_name : '—'}</dd></div>
                <div><dt>Rate</dt><dd className="num">{peek.billing === 'milestones' ? 'Milestones' : rateText(peek.rate, peek.currency, peek.unit)}</dd></div>
                <div><dt>Starts</dt><dd>{formatDate(peek.start_date)}</dd></div>
                <div><dt>Ends</dt><dd>{formatDate(peek.end_date)}</dd></div>
                <div><dt>Spent</dt><dd className="num">{money(sums.spent, peek.currency)}{peek.budget ? ` of ${money(peek.budget, peek.currency)}` : ''}</dd></div>
                <div><dt>Ready to bill</dt><dd className="num">{money(sums.ready_to_bill, peek.currency)}</dd></div>
              </dl>
              {peek.budget ? <Meter value={Number(sums.spent || 0)} total={Number(peek.budget)} label={`${peek.title} spend against budget`} left={money(sums.spent, peek.currency)} right={`of ${money(peek.budget, peek.currency)}`} /> : null}
              {Number(sums.to_approve) > 0 && <p><span className="badge waiting">{sums.to_approve} {Number(sums.to_approve) === 1 ? 'week' : 'weeks'} of time to approve</span></p>}
            </div>
          );
        })()}
      </Drawer>

      {adding && <EngagementForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/workforce/engagements/${id}`)} />}
    </div>
  );
}
