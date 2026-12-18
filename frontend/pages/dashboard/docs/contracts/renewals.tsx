import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import ContractRenewalRadar from '@/components/ContractRenewalRadar';
import Segmented from '@/components/ui/Segmented';
import dm from '@/styles/docs.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { cur, day, daysUntil, errorText, inDays } from '@/lib/revenue';
import r from '@/styles/revenue.module.css';
import { contractLabel } from './index';
import { ADVICE } from '@/components/ContractPerformance';

export default function Renewals() {
  return <AppShell><RenewalsApp /></AppShell>;
}

type Event = { contract_id: string; number: number; title: string; counterparty: string; status: string; auto_renew: boolean; value: number | null; currency: string | null;
  kind: 'notice' | 'renewal' | 'expiry' | 'obligation'; on_date: string; label: string };

type Advice = Record<string, { advice: 'renew' | 'renegotiate' | 'drop'; reason: string; alerts: number }>;
const KIND: Record<Event['kind'], string> = { notice: 'Notice deadline', renewal: 'Renews', expiry: 'Ends', obligation: 'Obligation due' };
type KindFilter = 'all' | Event['kind'];
const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

function RenewalsApp() {
  const [anchor, setAnchor] = useState(() => { const d = new Date(`${today()}T00:00:00`); d.setDate(1); return d; });
  const [view, setView] = useState<'month' | 'list'>('month');
  const [events, setEvents] = useState<Event[] | null>(null);
  const [error, setError] = useState('');
  const [openEvent, setOpenEvent] = useState<Event | null>(null);
  const [kind, setKind] = useState<KindFilter>('all');

  // The month grid starts on the Monday on or before the 1st and runs six weeks
  const grid = useMemo(() => {
    const first = new Date(anchor);
    const start = new Date(first);
    start.setDate(1 - ((first.getDay() + 6) % 7));
    return Array.from({ length: 42 }, (_, i) => { const d = new Date(start); d.setDate(start.getDate() + i); return d; });
  }, [anchor]);
  const range = useMemo(() => (view === 'month'
    ? [iso(grid[0]), iso(grid[41])]
    : [today(), iso(new Date(new Date(`${today()}T00:00:00`).setMonth(new Date().getMonth() + 12)))]), [grid, view]);

  const load = useCallback(async () => {
    try {
      setEvents(await rpc<Event[]>('revenue', 'contract_calendar', { p_from: range[0], p_to: range[1] }));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [range[0], range[1]]);
  useEffect(() => { load(); }, [load]);
  // Renew / renegotiate / drop from real bills, invoices and deliveries (8540). Hidden if it can't load.
  const [advice, setAdvice] = useState<Advice>({});
  useEffect(() => {
    const ids = Array.from(new Set((events || []).filter((e) => e.kind !== 'obligation').map((e) => e.contract_id))).slice(0, 200);
    if (!ids.length) return;
    rpc<Advice>('revenue', 'contract_advice', { p_ids: ids }).then(setAdvice).catch(() => setAdvice({}));
  }, [events]);

  const move = (by: number) => setAnchor((a) => { const d = new Date(a); d.setMonth(d.getMonth() + by); return d; });
  const head = (
    <div className="page-head">
      <div>
        <h1>Renewals calendar</h1>
        <p className="muted">Notice deadlines, renewals, end dates and obligations for every contract that is active or about to be signed.</p>
      </div>
    </div>
  );

  // The next 30 days, counted from what is loaded (the list view loads a full year ahead)
  const t0 = today();
  const soon = (events || []).filter((e) => e.on_date >= t0 && (daysUntil(e.on_date) ?? 999) <= 30).sort((a, b) => a.on_date.localeCompare(b.on_date));
  const notices = soon.filter((e) => e.kind === 'notice');
  const shownList = (events || []).filter((e) => kind === 'all' || e.kind === kind);
  const counts = Object.fromEntries((['all', 'notice', 'renewal', 'expiry', 'obligation'] as const).map((k) => [k, (events || []).filter((e) => k === 'all' || e.kind === k).length]));
  const badge = (k: Event['kind']) => (k === 'notice' ? 'pending' : k === 'expiry' ? 'overdue' : k === 'renewal' ? 'active' : 'new');

  return (
    <div className={`stack ${dm.page}`}>
      <DocsNav />
      {head}
      <ContractRenewalRadar />

      {events && (
        soon.length > 0 ? (
          <section className={`card ${dm.attention}`} aria-labelledby="ren-attention">
            <h2 id="ren-attention"><Icon name="warn" size={16} /> Coming up in the next 30 days{view === 'month' ? ' (this view)' : ''}</h2>
            <p className="muted small" style={{ margin: 0 }}>{notices.length ? `${notices.length} notice ${notices.length === 1 ? 'deadline' : 'deadlines'}: after that date the contract renews and you are bound for another term.` : 'No notice deadlines, just the dates below.'}</p>
            <ul className={dm.attentionList}>
              {soon.slice(0, 5).map((e, i) => (
                <li key={i}><span className={`${dm.flag} ${e.kind === 'notice' || e.kind === 'expiry' ? dm.flagWarn : ''}`}>{KIND[e.kind]} {inDays(e.on_date)}</span>
                  <Link href={`/dashboard/docs/contracts/${e.contract_id}`}>{contractLabel(e.number)}</Link><span className="muted">{e.counterparty}, {day(e.on_date)}</span></li>
              ))}
            </ul>
          </section>
        ) : (
          <p className={`${dm.flag} ${dm.flagGood}`}><Icon name="check" size={16} /> Nothing due in the next 30 days{view === 'month' ? ' in this view' : ''}.</p>
        )
      )}

      <div className={dm.filterBar}>
        <Segmented<'month' | 'list'> label="View" value={view} onChange={setView} options={[{ value: 'month', label: 'Month' }, { value: 'list', label: 'Next 12 months' }]} />
        {view === 'month' ? (
          <div className={r.row}>
            <button className="small" onClick={() => move(-1)} aria-label="Previous month">Previous</button>
            <strong aria-live="polite">{anchor.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</strong>
            <button className="small" onClick={() => move(1)} aria-label="Next month">Next</button>
            <button className="small ghost" onClick={() => { const d = new Date(`${today()}T00:00:00`); d.setDate(1); setAnchor(d); }}>This month</button>
          </div>
        ) : events && (
          <Segmented<KindFilter> label="Kind of date" value={kind} onChange={setKind}
            options={(['all', 'notice', 'renewal', 'expiry', 'obligation'] as const).map((k) => ({ value: k, label: `${k === 'all' ? 'All' : KIND[k]} ${counts[k]}` }))} />
        )}
        {view === 'month' && (
          <div className={r.legend} aria-hidden="true">
            <span><i style={{ background: 'var(--warn-soft)' }} />Notice deadline</span>
            <span><i style={{ background: 'var(--good-soft)' }} />Renews</span>
            <span><i style={{ background: 'var(--danger-soft)' }} />Ends</span>
            <span><i style={{ background: 'var(--accent-soft)' }} />Obligation</span>
          </div>
        )}
      </div>

      {error && !events ? <ErrorNotice title="The calendar didn’t load" message={error} onRetry={load} />
        : !events ? <div aria-busy="true"><SkeletonTable rows={6} columns={7} /></div>
        : view === 'month' ? (
          <div className="card">
            <div className={r.calendar} role="list" aria-label={`Key dates in ${anchor.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}`}>
              {['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((d) => <div key={d} className={r.dow} aria-hidden="true">{d}</div>)}
              {grid.map((d) => {
                const key = iso(d);
                const todays = events.filter((e) => e.on_date === key);
                return (
                  <div key={key} role="listitem" className={`${r.cell} ${d.getMonth() !== anchor.getMonth() ? r.out : ''} ${key === today() ? r.today : ''} ${todays.length ? '' : dm.calEmpty}`}
                    aria-label={`${d.toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' })}${key === today() ? ', today' : ''}: ${todays.length ? `${todays.length} ${todays.length === 1 ? 'date' : 'dates'}` : 'nothing'}`}>
                    <span className={r.num} aria-hidden="true">{d.toLocaleDateString(undefined, { weekday: 'short' })} {d.getDate()}</span>
                    {todays.map((e, i) => (
                      <Link key={i} href={`/dashboard/docs/contracts/${e.contract_id}`} className={`${r.event} ${r[e.kind]}`} title={`${KIND[e.kind]}: ${e.title} with ${e.counterparty}`}>
                        {KIND[e.kind]}: {e.kind === 'obligation' ? e.title : e.counterparty}
                      </Link>
                    ))}
                  </div>
                );
              })}
            </div>
            {events.length === 0 && <EmptyState compact tone="done" icon="check" title="Nothing this month" line="No key dates in this month." action={{ label: 'See the next 12 months', onClick: () => setView('list') }} />}
          </div>
        ) : events.length === 0 ? (
          <div className="card"><EmptyState compact tone="done" icon="check" title="Nothing coming up" line="No notice deadlines, renewals or obligations in the next 12 months." action={{ label: 'Go to contracts', href: '/dashboard/docs/contracts' }} /></div>
        ) : shownList.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="None of this kind" line="Nothing of this kind in the next 12 months." action={{ label: 'Clear filter', onClick: () => setKind('all') }} /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <caption className="sr-only">Key dates in the next 12 months</caption>
              <thead><tr><th scope="col">Date</th><th scope="col">What</th><th scope="col">Contract</th><th scope="col" className={dm.hideSm}>With</th><th scope="col" className={`num ${dm.hideSm}`}>Value</th></tr></thead>
              <tbody>
                {shownList.map((e, i) => (
                  <tr key={i} className={dm.clickRow} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button')) setOpenEvent(e); }}
                    onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setOpenEvent(e); } }}
                    tabIndex={0} aria-label={`${KIND[e.kind]} ${day(e.on_date)}, ${contractLabel(e.number)}`}>
                    <td>{day(e.on_date)}<div className="muted small">{inDays(e.on_date)}</div></td>
                    <td><span className={`badge ${badge(e.kind)}`}>{KIND[e.kind]}</span><div className="small">{e.kind === 'obligation' ? `${e.label}: ${e.title}` : e.label}</div></td>
                    <td><Link href={`/dashboard/docs/contracts/${e.contract_id}`}>{contractLabel(e.number)}</Link>{e.kind !== 'obligation' && <div className="muted small">{e.title}</div>}{e.kind !== 'obligation' && advice[e.contract_id] && <div className="small" title={advice[e.contract_id].reason}><span className={`${dm.flag} ${ADVICE[advice[e.contract_id].advice].flag}`}>{ADVICE[advice[e.contract_id].advice].label}</span> <span className="muted">{advice[e.contract_id].reason}</span></div>}<div className={`muted small ${dm.showSm}`}>{e.counterparty}</div></td>
                    <td className={dm.hideSm}>{e.counterparty}</td>
                    <td className={`num ${dm.hideSm}`}>{e.value === null ? '-' : cur(e.value, e.currency || 'USD')}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      <Drawer open={!!openEvent} title={openEvent ? `${KIND[openEvent.kind]}: ${day(openEvent.on_date)}` : ''} subtitle={openEvent ? `${contractLabel(openEvent.number)} · ${openEvent.title}` : undefined} onClose={() => setOpenEvent(null)}>
        {openEvent && (
          <div className="stack">
            <dl className="stack" style={{ margin: 0 }}>
              <div><dt className="muted small">When</dt><dd style={{ margin: 0 }}>{day(openEvent.on_date)} ({inDays(openEvent.on_date)})</dd></div>
              <div><dt className="muted small">What</dt><dd style={{ margin: 0 }}>{openEvent.label}</dd></div>
              <div><dt className="muted small">With</dt><dd style={{ margin: 0 }}>{openEvent.counterparty}</dd></div>
              <div><dt className="muted small">Value</dt><dd style={{ margin: 0 }}>{openEvent.value === null ? '-' : cur(openEvent.value, openEvent.currency || 'USD')}</dd></div>
              <div><dt className="muted small">Renews on its own</dt><dd style={{ margin: 0 }}>{openEvent.auto_renew ? 'Yes' : 'No'}</dd></div>
            </dl>
            <div className="row-actions"><Link className="button primary"
 href={`/dashboard/docs/contracts/${openEvent.contract_id}`}>Open contract</Link></div>
          </div>
        )}
      </Drawer>
    </div>
  );
}
